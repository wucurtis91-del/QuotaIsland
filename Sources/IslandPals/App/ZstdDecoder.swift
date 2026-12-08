// Zstandard（zstd，RFC 8878）解压，纯 Swift，只用 Foundation。
// Codex 会把存档里的旧会话压成 .jsonl.zst，而 macOS 自带的 Compression / libarchive 都不支持 zstd。
// 用法：ZstdDecoder.decompress(data)，多个帧首尾相接、夹着可跳过帧都行；坏数据只抛错，不会崩溃。
// 不支持字典（Codex 没用）。测试在 Tools/zstd-check（官方 zstd 1.5.7 压的各级别样本逐字节对照，外加截断、翻转字节的坏数据）。
import Foundation

enum ZstdError: Error {
    case truncated
    case corrupt(String)
    case unsupported(String)
}

enum ZstdDecoder {
    private static let zstdMagic: UInt32 = 0xFD2F_B528
    private static let skippableMagicMask: UInt32 = 0xFFFF_FFF0
    private static let skippableMagicBase: UInt32 = 0x184D_2A50

    private static let maxBlockSizeLimit = 128 * 1024
    private static let maxWindowSizeLimit: UInt64 = 256 * 1024 * 1024 // Supports up to 128 MiB (--long=27) with headroom
    private static let maxHuffmanBits = 11

    // RFC 8878 §3.1.1.3.2.1.1 — Literals Length baseline & extra bits (codes 0...35)
    private static let llBase: [UInt32] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
        16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256,
        512, 1024, 2048, 4096, 8192, 16384, 32768, 65536
    ]
    private static let llExtraBits: [UInt8] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8,
        9, 10, 11, 12, 13, 14, 15, 16
    ]

    // RFC 8878 §3.1.1.3.2.1.1 — Match Length baseline & extra bits (codes 0...52)
    private static let mlBase: [UInt32] = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18,
        19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34,
        35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131,
        259, 515, 1027, 2051, 4099, 8195, 16387, 32771, 65539
    ]
    private static let mlExtraBits: [UInt8] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7,
        8, 9, 10, 11, 12, 13, 14, 15, 16
    ]

    // RFC 8878 §3.1.1.3.2.2 — Predefined FSE distributions
    private static let predefinedLLTable: SeqFSETable = {
        let norm: [Int16] = [
            4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
            2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
            -1, -1, -1, -1
        ]
        return try! buildSeqFSETable(counts: norm, accuracyLog: 6, kind: .ll)
    }()

    private static let predefinedMLTable: SeqFSETable = {
        let norm: [Int16] = [
            1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
            1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
            1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
            -1, -1, -1, -1, -1
        ]
        return try! buildSeqFSETable(counts: norm, accuracyLog: 6, kind: .ml)
    }()

    private static let predefinedOFTable: SeqFSETable = {
        let norm: [Int16] = [
            1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
            1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1
        ]
        return try! buildSeqFSETable(counts: norm, accuracyLog: 5, kind: .of)
    }()

    private enum SeqKind {
        case ll, ml, of
    }

    private struct SeqFSEEntry {
        var baseValue: UInt32
        var baseline: UInt16
        var extraBits: UInt8
        var numBits: UInt8
    }

    private struct SeqFSETable {
        var accuracyLog: Int
        var entries: [SeqFSEEntry]
    }

    private struct WeightFSEEntry {
        var baseline: UInt16
        var symbol: UInt8
        var numBits: UInt8
    }

    private struct HuffmanTable {
        var maxBits: Int
        // Packed: low byte = symbol, high byte = nbBits
        var entries: [UInt16]
    }

    /// Mutable owned byte buffer that converts to Data without an extra copy on success.
    private final class OutputBuffer {
        var ptr: UnsafeMutablePointer<UInt8>
        var count: Int = 0
        var capacity: Int
        private var owned: Bool = true

        init(initialCapacity: Int) {
            let cap = max(initialCapacity, 4096)
            self.ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
            self.capacity = cap
        }

        deinit {
            if owned {
                ptr.deallocate()
            }
        }

        @inline(__always)
        func ensureAdditional(_ additional: Int) throws {
            guard additional >= 0 else {
                throw ZstdError.corrupt("Negative allocation size")
            }
            let (needed, overflow) = count.addingReportingOverflow(additional)
            if overflow || needed < 0 {
                throw ZstdError.corrupt("Output size overflow")
            }
            if needed <= capacity { return }
            var newCap = capacity
            while newCap < needed {
                let (doubled, ov) = newCap.multipliedReportingOverflow(by: 2)
                if ov {
                    newCap = needed
                    break
                }
                newCap = doubled
            }
            let newPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: newCap)
            if count > 0 {
                newPtr.initialize(from: ptr, count: count)
            }
            ptr.deallocate()
            ptr = newPtr
            capacity = newCap
        }

        @inline(__always)
        func appendBytes(_ src: UnsafePointer<UInt8>, count n: Int) throws {
            if n == 0 { return }
            try ensureAdditional(n)
            (ptr + count).initialize(from: src, count: n)
            count += n
        }

        @inline(__always)
        func appendRepeated(_ byte: UInt8, count n: Int) throws {
            if n == 0 { return }
            try ensureAdditional(n)
            (ptr + count).initialize(repeating: byte, count: n)
            count += n
        }

        func takeData() -> Data {
            if count == 0 {
                return Data()
            }
            let takenPtr = ptr
            let takenCount = count
            owned = false
            return Data(bytesNoCopy: takenPtr, count: takenCount, deallocator: .custom { p, _ in
                p.assumingMemoryBound(to: UInt8.self).deallocate()
            })
        }
    }

    /// Top-aligned backward bit reader (RFC 8878 §4.2.2 & §3.1.1.3.2.1.2).
    private struct BackwardBitReader {
        let base: UnsafePointer<UInt8>
        var byteCursor: Int
        var bits: UInt64
        var bitsInBuf: Int

        init(base: UnsafePointer<UInt8>, length: Int) throws {
            guard length >= 1 else {
                throw ZstdError.corrupt("Empty backward bitstream")
            }
            let lastByte = base[length - 1]
            guard lastByte != 0 else {
                throw ZstdError.corrupt("Invalid backward bitstream padding byte 0")
            }
            self.base = base
            if length >= 8 {
                let v = UnsafeRawPointer(base + (length - 8)).loadUnaligned(as: UInt64.self).littleEndian
                let pad = lastByte.leadingZeroBitCount + 1 // 1...8
                self.bits = v &<< pad
                self.bitsInBuf = 64 - pad // 56...63
                self.byteCursor = length - 8
            } else {
                var v: UInt64 = 0
                for i in 0..<length {
                    v |= UInt64(base[i]) << (i << 3)
                }
                let sentinelPos = 7 - lastByte.leadingZeroBitCount
                let validBits = ((length - 1) << 3) + sentinelPos // 0...63
                if validBits == 0 {
                    self.bits = 0
                    self.bitsInBuf = 0
                } else {
                    self.bits = v << (64 - validBits)
                    self.bitsInBuf = validBits
                }
                self.byteCursor = 0
            }
        }

        @inline(__always)
        var totalBitsRemaining: Int {
            bitsInBuf + (byteCursor << 3)
        }

        @inline(__always)
        mutating func refill() {
            if bitsInBuf > 56 || byteCursor == 0 {
                return
            }
            if byteCursor >= 8 {
                let raw = UnsafeRawPointer(base + (byteCursor - 8)).loadUnaligned(as: UInt64.self).littleEndian
                if bitsInBuf == 0 {
                    bits = raw
                    bitsInBuf = 64
                    byteCursor -= 8
                } else {
                    let loadBytes = (64 - bitsInBuf) >> 3 // 1...7
                    let shift = 64 - (loadBytes << 3) // 8...56
                    let aligned = (raw >> shift) << (shift - bitsInBuf)
                    bits |= aligned
                    bitsInBuf += loadBytes << 3
                    byteCursor -= loadBytes
                }
            } else {
                while byteCursor > 0 && bitsInBuf <= 56 {
                    byteCursor -= 1
                    bits |= UInt64(base[byteCursor]) << (56 - bitsInBuf)
                    bitsInBuf += 8
                }
            }
        }

        @inline(__always)
        func peekBits(_ n: Int) -> Int {
            // Requires 1 <= n <= 56. Low bits below bitsInBuf are always 0.
            return Int(bits &>> (64 - n))
        }

        @inline(__always)
        mutating func consumeBits(_ n: Int) {
            bits &<<= n
            bitsInBuf -= n
        }

        @inline(__always)
        mutating func readBits(_ n: Int) throws -> Int {
            if n == 0 { return 0 }
            if bitsInBuf < n {
                refill()
                if bitsInBuf < n {
                    throw ZstdError.corrupt("Backward bitstream underrun")
                }
            }
            let val = Int(bits &>> (64 - n))
            bits &<<= n
            bitsInBuf -= n
            return val
        }

        @inline(__always)
        mutating func readBitsUInt32(_ n: Int) throws -> UInt32 {
            if n == 0 { return 0 }
            if bitsInBuf < n {
                refill()
                if bitsInBuf < n {
                    throw ZstdError.corrupt("Backward bitstream underrun")
                }
            }
            let val = UInt32(truncatingIfNeeded: bits &>> (64 - n))
            bits &<<= n
            bitsInBuf -= n
            return val
        }
    }

    /// Forward LSB-first bit reader for FSE distribution headers (RFC 8878 §4.1.1).
    private struct ForwardBitReader {
        let base: UnsafePointer<UInt8>
        let length: Int
        var bitPos: Int = 0

        var totalBits: Int { length << 3 }
        var bytesConsumed: Int { (bitPos + 7) >> 3 }

        @inline(__always)
        func peekBits(_ n: Int) -> UInt32 {
            let byteIdx = bitPos >> 3
            let bitOff = bitPos & 7
            var acc: UInt64 = 0
            let avail = min(8, length - byteIdx)
            if avail == 8 {
                acc = UnsafeRawPointer(base + byteIdx).loadUnaligned(as: UInt64.self).littleEndian
            } else if avail > 0 {
                for i in 0..<avail {
                    acc |= UInt64(base[byteIdx + i]) << (i << 3)
                }
            }
            let shifted = acc >> bitOff
            let mask: UInt64 = (n >= 32) ? 0xFFFF_FFFF : ((UInt64(1) << n) - 1)
            return UInt32(shifted & mask)
        }

        @inline(__always)
        mutating func readBits(_ n: Int) throws -> UInt32 {
            if bitPos + n > totalBits {
                throw ZstdError.truncated
            }
            let v = peekBits(n)
            bitPos += n
            return v
        }

        @inline(__always)
        mutating func consume(_ n: Int) throws {
            if bitPos + n > totalBits {
                throw ZstdError.truncated
            }
            bitPos += n
        }
    }

    // MARK: - Public Entry Point

    /// 解压整段：可能有多个帧首尾相接，也可能夹着可跳过帧（skippable frame，魔数 0x184D2A50...0x184D2A5F），可跳过帧直接略过。
    static func decompress(_ input: Data) throws -> Data {
        if input.isEmpty {
            throw ZstdError.truncated
        }
        return try input.withUnsafeBytes { rawBuf -> Data in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                throw ZstdError.truncated
            }
            let totalLen = rawBuf.count
            let initialCap = min(max(totalLen * 4, 4096), 16 * 1024 * 1024)
            let output = OutputBuffer(initialCapacity: initialCap)

            // Reusable scratch buffer for block literals (max 128 KiB)
            let literalsScratch = UnsafeMutablePointer<UInt8>.allocate(capacity: maxBlockSizeLimit)
            defer { literalsScratch.deallocate() }

            var pos = 0
            while pos < totalLen {
                guard pos + 4 <= totalLen else {
                    throw ZstdError.truncated
                }
                let magic = loadUInt32LE(base, pos)
                pos += 4

                if (magic & skippableMagicMask) == skippableMagicBase {
                    guard pos + 4 <= totalLen else {
                        throw ZstdError.truncated
                    }
                    let skipSize = Int(loadUInt32LE(base, pos))
                    pos += 4
                    guard skipSize >= 0 && skipSize <= totalLen - pos else {
                        throw ZstdError.truncated
                    }
                    pos += skipSize
                    continue
                }

                guard magic == zstdMagic else {
                    throw ZstdError.corrupt(String(format: "Invalid frame magic 0x%08X", magic))
                }

                pos = try decompressFrame(
                    base: base,
                    totalLen: totalLen,
                    startPos: pos,
                    output: output,
                    literalsScratch: literalsScratch
                )
            }

            return output.takeData()
        }
    }

    // MARK: - Frame Decoding

    private static func decompressFrame(
        base: UnsafePointer<UInt8>,
        totalLen: Int,
        startPos: Int,
        output: OutputBuffer,
        literalsScratch: UnsafeMutablePointer<UInt8>
    ) throws -> Int {
        var pos = startPos
        guard pos < totalLen else { throw ZstdError.truncated }

        let fhd = base[pos]
        pos += 1

        let fcsFlag = Int((fhd >> 6) & 0x03)
        let singleSegment = ((fhd >> 5) & 0x01) != 0
        let unusedBit = (fhd >> 4) & 0x01
        let reservedBit = (fhd >> 3) & 0x01
        let hasChecksum = ((fhd >> 2) & 0x01) != 0
        let dictIDFlag = Int(fhd & 0x03)

        if unusedBit != 0 {
            throw ZstdError.corrupt("Frame header unused bit is set")
        }
        if reservedBit != 0 {
            throw ZstdError.unsupported("Frame header reserved bit is set")
        }

        // Window_Descriptor
        var windowSize: UInt64 = 0
        if !singleSegment {
            guard pos < totalLen else { throw ZstdError.truncated }
            let wd = base[pos]
            pos += 1
            let exponent = UInt64(wd >> 3)
            let mantissa = UInt64(wd & 0x07)
            let windowLog = 10 + exponent
            let windowBase = UInt64(1) << windowLog
            let windowAdd = (windowBase >> 3) * mantissa
            windowSize = windowBase + windowAdd
            if windowSize > maxWindowSizeLimit {
                throw ZstdError.unsupported("Window size \(windowSize) exceeds decoder limit")
            }
        }

        // Dictionary_ID
        let dictIDSize: Int
        switch dictIDFlag {
        case 0: dictIDSize = 0
        case 1: dictIDSize = 1
        case 2: dictIDSize = 2
        default: dictIDSize = 4
        }
        if dictIDSize > 0 {
            guard pos + dictIDSize <= totalLen else { throw ZstdError.truncated }
            let dictID: UInt32
            switch dictIDSize {
            case 1: dictID = UInt32(base[pos])
            case 2: dictID = UInt32(loadUInt16LE(base, pos))
            default: dictID = loadUInt32LE(base, pos)
            }
            pos += dictIDSize
            if dictID != 0 {
                throw ZstdError.unsupported("Dictionary ID \(dictID) is not supported")
            }
        }

        // Frame_Content_Size
        var frameContentSize: UInt64? = nil
        switch fcsFlag {
        case 0:
            if singleSegment {
                guard pos + 1 <= totalLen else { throw ZstdError.truncated }
                frameContentSize = UInt64(base[pos])
                pos += 1
            }
        case 1:
            guard pos + 2 <= totalLen else { throw ZstdError.truncated }
            frameContentSize = UInt64(loadUInt16LE(base, pos)) + 256
            pos += 2
        case 2:
            guard pos + 4 <= totalLen else { throw ZstdError.truncated }
            frameContentSize = UInt64(loadUInt32LE(base, pos))
            pos += 4
        default: // 3
            guard pos + 8 <= totalLen else { throw ZstdError.truncated }
            frameContentSize = loadUInt64LE(base, pos)
            pos += 8
        }

        if singleSegment {
            guard let fcs = frameContentSize else {
                throw ZstdError.corrupt("Single segment frame missing content size")
            }
            windowSize = fcs
        }

        let maxBlockSize = Int(min(windowSize, UInt64(maxBlockSizeLimit)))

        // Safe bounded preallocation if content size is known
        if let fcs = frameContentSize, fcs > 0 {
            let scaledInput = UInt64(totalLen).multipliedReportingOverflow(by: 8)
            let inputBound = scaledInput.overflow ? UInt64(128 * 1024 * 1024) : max(scaledInput.partialValue, 1 << 20)
            let safeHint = min(fcs, inputBound, 128 * 1024 * 1024)
            try output.ensureAdditional(Int(safeHint))
        }

        // Per-frame state (reset for every frame)
        let frameStartOut = output.count
        var rep1 = 1
        var rep2 = 4
        var rep3 = 8
        var prevHuffman: HuffmanTable? = nil
        var prevLL: SeqFSETable? = nil
        var prevOF: SeqFSETable? = nil
        var prevML: SeqFSETable? = nil

        var lastBlock = false
        while !lastBlock {
            guard pos + 3 <= totalLen else { throw ZstdError.truncated }
            let bh = Int(base[pos]) | (Int(base[pos + 1]) << 8) | (Int(base[pos + 2]) << 16)
            pos += 3

            lastBlock = (bh & 1) != 0
            let blockType = (bh >> 1) & 3
            let blockSize = bh >> 3

            switch blockType {
            case 0: // Raw_Block
                guard blockSize <= maxBlockSize else {
                    throw ZstdError.corrupt("Raw block size \(blockSize) exceeds maxBlockSize \(maxBlockSize)")
                }
                guard blockSize <= totalLen - pos else { throw ZstdError.truncated }
                try output.appendBytes(base + pos, count: blockSize)
                pos += blockSize

            case 1: // RLE_Block
                guard blockSize <= maxBlockSize else {
                    throw ZstdError.corrupt("RLE block size \(blockSize) exceeds maxBlockSize \(maxBlockSize)")
                }
                guard pos < totalLen else { throw ZstdError.truncated }
                let byte = base[pos]
                pos += 1
                try output.appendRepeated(byte, count: blockSize)

            case 2: // Compressed_Block
                guard blockSize <= maxBlockSize else {
                    throw ZstdError.corrupt("Compressed block size \(blockSize) exceeds maxBlockSize \(maxBlockSize)")
                }
                guard blockSize <= totalLen - pos else { throw ZstdError.truncated }
                try decompressCompressedBlock(
                    blockBase: base + pos,
                    blockSize: blockSize,
                    maxBlockSize: maxBlockSize,
                    windowSize: windowSize,
                    frameStartOut: frameStartOut,
                    output: output,
                    literalsScratch: literalsScratch,
                    rep1: &rep1,
                    rep2: &rep2,
                    rep3: &rep3,
                    prevHuffman: &prevHuffman,
                    prevLL: &prevLL,
                    prevOF: &prevOF,
                    prevML: &prevML
                )
                pos += blockSize

            default: // 3 = Reserved
                throw ZstdError.corrupt("Reserved block type 3")
            }

            if let fcs = frameContentSize {
                let produced = UInt64(output.count - frameStartOut)
                if produced > fcs {
                    throw ZstdError.corrupt("Frame output exceeded Frame_Content_Size")
                }
            }
        }

        let frameLen = output.count - frameStartOut
        if let fcs = frameContentSize {
            if UInt64(frameLen) != fcs {
                throw ZstdError.corrupt("Frame content size mismatch: expected \(fcs), got \(frameLen)")
            }
        }

        if hasChecksum {
            guard pos + 4 <= totalLen else { throw ZstdError.truncated }
            let expectedChecksum = loadUInt32LE(base, pos)
            pos += 4
            let computed = UInt32(truncatingIfNeeded: xxh64(output.ptr + frameStartOut, length: frameLen))
            if computed != expectedChecksum {
                throw ZstdError.corrupt(
                    String(format: "Content checksum mismatch: expected 0x%08X, got 0x%08X", expectedChecksum, computed)
                )
            }
        }

        return pos
    }

    // MARK: - Compressed Block Decoding

    private static func decompressCompressedBlock(
        blockBase: UnsafePointer<UInt8>,
        blockSize: Int,
        maxBlockSize: Int,
        windowSize: UInt64,
        frameStartOut: Int,
        output: OutputBuffer,
        literalsScratch: UnsafeMutablePointer<UInt8>,
        rep1: inout Int,
        rep2: inout Int,
        rep3: inout Int,
        prevHuffman: inout HuffmanTable?,
        prevLL: inout SeqFSETable?,
        prevOF: inout SeqFSETable?,
        prevML: inout SeqFSETable?
    ) throws {
        guard blockSize >= 2 else {
            throw ZstdError.corrupt("Compressed block too small")
        }

        // 1. Literals Section
        let (litPtr, litCount, seqOffset) = try decodeLiteralsSection(
            blockBase: blockBase,
            blockSize: blockSize,
            maxBlockSize: maxBlockSize,
            literalsScratch: literalsScratch,
            prevHuffman: &prevHuffman
        )

        // 2. Sequences Section
        var pos = seqOffset
        guard pos < blockSize else {
            throw ZstdError.corrupt("Missing sequences section")
        }

        let seqByte0 = Int(blockBase[pos])
        pos += 1

        let numSequences: Int
        if seqByte0 == 0 {
            numSequences = 0
        } else if seqByte0 < 128 {
            numSequences = seqByte0
        } else if seqByte0 < 255 {
            guard pos < blockSize else { throw ZstdError.corrupt("Truncated sequence count") }
            numSequences = ((seqByte0 - 128) << 8) + Int(blockBase[pos])
            pos += 1
        } else {
            guard pos + 2 <= blockSize else { throw ZstdError.corrupt("Truncated sequence count") }
            numSequences = Int(blockBase[pos]) + (Int(blockBase[pos + 1]) << 8) + 0x7F00
            pos += 2
        }

        if numSequences == 0 {
            guard pos == blockSize else {
                throw ZstdError.corrupt("Trailing bytes in zero-sequence block")
            }
            guard litCount <= maxBlockSize else {
                throw ZstdError.corrupt("Literals exceed maxBlockSize")
            }
            try output.appendBytes(litPtr, count: litCount)
            return
        }

        guard pos < blockSize else {
            throw ZstdError.corrupt("Missing sequence compression modes")
        }
        let modesByte = blockBase[pos]
        pos += 1
        if (modesByte & 0x03) != 0 {
            throw ZstdError.corrupt("Reserved bits in Symbol_Compression_Modes are non-zero")
        }

        let llMode = Int((modesByte >> 6) & 0x03)
        let ofMode = Int((modesByte >> 4) & 0x03)
        let mlMode = Int((modesByte >> 2) & 0x03)

        let llTable = try resolveSeqTable(
            mode: llMode, kind: .ll, maxSymbol: 35, maxAccuracyLog: 9,
            blockBase: blockBase, blockSize: blockSize, pos: &pos, prev: &prevLL
        )
        let ofTable = try resolveSeqTable(
            mode: ofMode, kind: .of, maxSymbol: 31, maxAccuracyLog: 8,
            blockBase: blockBase, blockSize: blockSize, pos: &pos, prev: &prevOF
        )
        let mlTable = try resolveSeqTable(
            mode: mlMode, kind: .ml, maxSymbol: 52, maxAccuracyLog: 9,
            blockBase: blockBase, blockSize: blockSize, pos: &pos, prev: &prevML
        )

        let bitstreamLen = blockSize - pos
        var reader = try BackwardBitReader(base: blockBase + pos, length: bitstreamLen)

        // Init FSE states: LL -> OF -> ML
        var llState = try reader.readBits(llTable.accuracyLog)
        var ofState = try reader.readBits(ofTable.accuracyLog)
        var mlState = try reader.readBits(mlTable.accuracyLog)

        let blockStartOut = output.count
        var litPos = 0
        var r1 = rep1
        var r2 = rep2
        var r3 = rep3

        // Ensure worst-case capacity for this block so the hot loop can write directly via raw pointers
        try output.ensureAdditional(maxBlockSize)
        let outBase = output.ptr
        var outPos = output.count
        let blockEndLimit = blockStartOut + maxBlockSize

        try llTable.entries.withUnsafeBufferPointer { llBuf in
            try ofTable.entries.withUnsafeBufferPointer { ofBuf in
                try mlTable.entries.withUnsafeBufferPointer { mlBuf in
                    let llPtr = llBuf.baseAddress!
                    let ofPtr = ofBuf.baseAddress!
                    let mlPtr = mlBuf.baseAddress!
                    let lastIdx = numSequences - 1

                    for i in 0..<numSequences {
                        let ofEntry = ofPtr[ofState]
                        let mlEntry = mlPtr[mlState]
                        let llEntry = llPtr[llState]

                        // Extra bits order: OF -> ML -> LL
                        reader.refill()
                        let ofExtraBits = Int(ofEntry.extraBits)
                        let ofExtra = try reader.readBitsUInt32(ofExtraBits)
                        let offsetValue = Int(ofEntry.baseValue) + Int(ofExtra)

                        // Refill before ML + LL since OF alone can consume up to 31 bits
                        reader.refill()
                        let mlExtraBits = Int(mlEntry.extraBits)
                        let mlExtra = try reader.readBits(mlExtraBits)
                        let matchLength = Int(mlEntry.baseValue) + mlExtra

                        let llExtraBits = Int(llEntry.extraBits)
                        let llExtra = try reader.readBits(llExtraBits)
                        let literalsLength = Int(llEntry.baseValue) + llExtra

                        // State update order (not for last sequence): LL -> ML -> OF
                        if i < lastIdx {
                            reader.refill()
                            let llBits = Int(llEntry.numBits)
                            let mlBits = Int(mlEntry.numBits)
                            let ofBits = Int(ofEntry.numBits)
                            llState = Int(llEntry.baseline) + (try reader.readBits(llBits))
                            mlState = Int(mlEntry.baseline) + (try reader.readBits(mlBits))
                            ofState = Int(ofEntry.baseline) + (try reader.readBits(ofBits))
                        }

                        // Bounds check literals & block output limit
                        if literalsLength > litCount - litPos {
                            throw ZstdError.corrupt("Sequence literalsLength exceeds remaining literals")
                        }
                        if literalsLength + matchLength > blockEndLimit - outPos {
                            throw ZstdError.corrupt("Block decompressed size exceeds maxBlockSize")
                        }

                        // Copy literals
                        if literalsLength > 0 {
                            (outBase + outPos).initialize(from: litPtr + litPos, count: literalsLength)
                            litPos += literalsLength
                            outPos += literalsLength
                        }

                        // Resolve offset and update repeat offsets (RFC 8878 §3.1.1.5)
                        let actualOffset: Int
                        if offsetValue > 3 {
                            actualOffset = offsetValue - 3
                            r3 = r2
                            r2 = r1
                            r1 = actualOffset
                        } else if literalsLength > 0 {
                            if offsetValue == 1 {
                                actualOffset = r1
                            } else if offsetValue == 2 {
                                actualOffset = r2
                                r2 = r1
                                r1 = actualOffset
                            } else {
                                actualOffset = r3
                                r3 = r2
                                r2 = r1
                                r1 = actualOffset
                            }
                        } else {
                            // Special case: literalsLength == 0
                            if offsetValue == 1 {
                                actualOffset = r2
                                r2 = r1
                                r1 = actualOffset
                            } else if offsetValue == 2 {
                                actualOffset = r3
                                r3 = r2
                                r2 = r1
                                r1 = actualOffset
                            } else {
                                actualOffset = r1 - 1
                                if actualOffset <= 0 {
                                    throw ZstdError.corrupt("Repeat offset became zero")
                                }
                                r3 = r2
                                r2 = r1
                                r1 = actualOffset
                            }
                        }

                        let frameProduced = outPos - frameStartOut
                        if actualOffset <= 0 || actualOffset > frameProduced || UInt64(actualOffset) > windowSize {
                            throw ZstdError.corrupt("Match offset \(actualOffset) out of range (frame=\(frameProduced), window=\(windowSize))")
                        }

                        // Copy match (supports overlapping copies)
                        let dst = outBase + outPos
                        let src = outBase + (outPos - actualOffset)
                        if actualOffset >= matchLength {
                            dst.initialize(from: src, count: matchLength)
                        } else if actualOffset == 1 {
                            dst.initialize(repeating: src.pointee, count: matchLength)
                        } else {
                            // Exponential doubling copy for overlapping matches
                            dst.initialize(from: src, count: actualOffset)
                            var copied = actualOffset
                            while copied < matchLength {
                                let step = min(copied, matchLength - copied)
                                (dst + copied).initialize(from: dst, count: step)
                                copied += step
                            }
                        }
                        outPos += matchLength
                    }
                }
            }
        }

        if reader.totalBitsRemaining != 0 {
            throw ZstdError.corrupt("Unconsumed bits remaining in sequence bitstream: \(reader.totalBitsRemaining)")
        }

        // Copy trailing literals
        let trailingLit = litCount - litPos
        if trailingLit > 0 {
            if trailingLit > blockEndLimit - outPos {
                throw ZstdError.corrupt("Trailing literals exceed maxBlockSize")
            }
            (outBase + outPos).initialize(from: litPtr + litPos, count: trailingLit)
            outPos += trailingLit
        }

        output.count = outPos
        rep1 = r1
        rep2 = r2
        rep3 = r3
    }

    // MARK: - Literals Section Decoding

    private static func decodeLiteralsSection(
        blockBase: UnsafePointer<UInt8>,
        blockSize: Int,
        maxBlockSize: Int,
        literalsScratch: UnsafeMutablePointer<UInt8>,
        prevHuffman: inout HuffmanTable?
    ) throws -> (UnsafePointer<UInt8>, Int, Int) {
        let b0 = blockBase[0]
        let litType = b0 & 0x03
        let sizeFormat = (b0 >> 2) & 0x03

        switch litType {
        case 0, 1: // Raw_Literals_Block (0) or RLE_Literals_Block (1)
            let regenSize: Int
            let headerSize: Int
            if (sizeFormat & 1) == 0 {
                regenSize = Int(b0 >> 3)
                headerSize = 1
            } else if sizeFormat == 1 {
                guard blockSize >= 2 else { throw ZstdError.corrupt("Truncated literals header") }
                regenSize = Int(b0 >> 4) | (Int(blockBase[1]) << 4)
                headerSize = 2
            } else {
                guard blockSize >= 3 else { throw ZstdError.corrupt("Truncated literals header") }
                regenSize = Int(b0 >> 4) | (Int(blockBase[1]) << 4) | (Int(blockBase[2]) << 12)
                headerSize = 3
            }

            guard regenSize <= maxBlockSize else {
                throw ZstdError.corrupt("Literals regenerated size \(regenSize) exceeds maxBlockSize")
            }

            if litType == 0 { // Raw
                guard headerSize + regenSize <= blockSize else {
                    throw ZstdError.corrupt("Raw literals exceed block size")
                }
                return (blockBase + headerSize, regenSize, headerSize + regenSize)
            } else { // RLE
                guard headerSize + 1 <= blockSize else {
                    throw ZstdError.corrupt("Truncated RLE literal byte")
                }
                let byte = blockBase[headerSize]
                if regenSize > 0 {
                    literalsScratch.initialize(repeating: byte, count: regenSize)
                }
                return (UnsafePointer(literalsScratch), regenSize, headerSize + 1)
            }

        case 2, 3: // Compressed_Literals_Block (2) or Treeless_Literals_Block (3)
            let numStreams: Int
            let regenSize: Int
            let compSize: Int
            let headerSize: Int

            switch sizeFormat {
            case 0, 1:
                guard blockSize >= 3 else { throw ZstdError.corrupt("Truncated compressed literals header") }
                let v = UInt32(blockBase[0]) | (UInt32(blockBase[1]) << 8) | (UInt32(blockBase[2]) << 16)
                regenSize = Int((v >> 4) & 0x3FF)
                compSize = Int((v >> 14) & 0x3FF)
                numStreams = (sizeFormat == 0) ? 1 : 4
                headerSize = 3
            case 2:
                guard blockSize >= 4 else { throw ZstdError.corrupt("Truncated compressed literals header") }
                let v = loadUInt32LE(blockBase, 0)
                regenSize = Int((v >> 4) & 0x3FFF)
                compSize = Int((v >> 18) & 0x3FFF)
                numStreams = 4
                headerSize = 4
            default: // 3
                guard blockSize >= 5 else { throw ZstdError.corrupt("Truncated compressed literals header") }
                let v = UInt64(loadUInt32LE(blockBase, 0)) | (UInt64(blockBase[4]) << 32)
                regenSize = Int((v >> 4) & 0x3FFFF)
                compSize = Int((v >> 22) & 0x3FFFF)
                numStreams = 4
                headerSize = 5
            }

            guard regenSize <= maxBlockSize else {
                throw ZstdError.corrupt("Compressed literals regenerated size \(regenSize) exceeds maxBlockSize")
            }
            guard headerSize + compSize <= blockSize else {
                throw ZstdError.corrupt("Compressed literals size exceeds block size")
            }

            var pos = headerSize
            let litEnd = headerSize + compSize

            let huffTable: HuffmanTable
            if litType == 2 {
                let (table, treeBytes) = try readHuffmanTree(base: blockBase + pos, maxLen: litEnd - pos)
                pos += treeBytes
                prevHuffman = table
                huffTable = table
            } else {
                guard let prev = prevHuffman else {
                    throw ZstdError.corrupt("Treeless literals without previous Huffman table")
                }
                huffTable = prev
            }

            let streamsStart = pos
            let streamsTotalLen = litEnd - streamsStart

            if numStreams == 1 {
                try decodeHuffmanStream(
                    src: blockBase + streamsStart,
                    srcLen: streamsTotalLen,
                    dst: literalsScratch,
                    dstLen: regenSize,
                    table: huffTable
                )
            } else {
                guard streamsTotalLen >= 6 else {
                    throw ZstdError.corrupt("4-stream literals missing jump table")
                }
                let s1 = Int(loadUInt16LE(blockBase, streamsStart))
                let s2 = Int(loadUInt16LE(blockBase, streamsStart + 2))
                let s3 = Int(loadUInt16LE(blockBase, streamsStart + 4))
                let dataStart = streamsStart + 6
                let dataAvail = streamsTotalLen - 6
                guard s1 + s2 + s3 <= dataAvail else {
                    throw ZstdError.corrupt("4-stream jump table exceeds compressed literals size")
                }
                let s4 = dataAvail - s1 - s2 - s3

                let segSize = (regenSize + 3) >> 2
                let seg4Size = regenSize - 3 * segSize
                guard seg4Size >= 0 else {
                    throw ZstdError.corrupt("Invalid regenerated size \(regenSize) for 4-stream literals")
                }

                try decodeHuffmanStream(
                    src: blockBase + dataStart, srcLen: s1,
                    dst: literalsScratch, dstLen: segSize, table: huffTable
                )
                try decodeHuffmanStream(
                    src: blockBase + dataStart + s1, srcLen: s2,
                    dst: literalsScratch + segSize, dstLen: segSize, table: huffTable
                )
                try decodeHuffmanStream(
                    src: blockBase + dataStart + s1 + s2, srcLen: s3,
                    dst: literalsScratch + segSize * 2, dstLen: segSize, table: huffTable
                )
                try decodeHuffmanStream(
                    src: blockBase + dataStart + s1 + s2 + s3, srcLen: s4,
                    dst: literalsScratch + segSize * 3, dstLen: seg4Size, table: huffTable
                )
            }

            return (UnsafePointer(literalsScratch), regenSize, litEnd)

        default:
            throw ZstdError.corrupt("Invalid literals block type")
        }
    }

    // MARK: - Huffman Tree & Stream Decoding

    private static func readHuffmanTree(
        base: UnsafePointer<UInt8>,
        maxLen: Int
    ) throws -> (HuffmanTable, Int) {
        guard maxLen >= 1 else {
            throw ZstdError.corrupt("Empty Huffman tree description")
        }
        let headerByte = Int(base[0])
        var weights = [UInt8]()
        weights.reserveCapacity(256)
        let bytesConsumed: Int

        if headerByte < 128 {
            // FSE-compressed weights
            let compLen = headerByte
            guard compLen >= 1 && 1 + compLen <= maxLen else {
                throw ZstdError.corrupt("Truncated FSE-compressed Huffman weights")
            }
            let fseStart = base + 1
            let (normCounts, accLog, fseHeaderBytes) = try readFSECounts(
                base: fseStart, maxLen: compLen, maxSymbol: 12, maxAccuracyLog: 6
            )
            let fseTable = try buildWeightFSETable(counts: normCounts, accuracyLog: accLog)

            let streamLen = compLen - fseHeaderBytes
            var reader = try BackwardBitReader(base: fseStart + fseHeaderBytes, length: streamLen)

            var state1 = try reader.readBits(accLog)
            var state2 = try reader.readBits(accLog)

            while true {
                let e1 = fseTable[state1]
                weights.append(e1.symbol)
                let nb1 = Int(e1.numBits)
                if reader.totalBitsRemaining < nb1 {
                    let e2 = fseTable[state2]
                    weights.append(e2.symbol)
                    break
                }
                state1 = Int(e1.baseline) + (try reader.readBits(nb1))
                if weights.count >= 255 {
                    throw ZstdError.corrupt("Too many FSE-decoded Huffman weights")
                }

                let e2 = fseTable[state2]
                weights.append(e2.symbol)
                let nb2 = Int(e2.numBits)
                if reader.totalBitsRemaining < nb2 {
                    let e1Next = fseTable[state1]
                    weights.append(e1Next.symbol)
                    break
                }
                state2 = Int(e2.baseline) + (try reader.readBits(nb2))
                if weights.count >= 255 {
                    throw ZstdError.corrupt("Too many FSE-decoded Huffman weights")
                }
            }

            if weights.count > 255 {
                throw ZstdError.corrupt("Huffman weight count \(weights.count) exceeds 255")
            }
            bytesConsumed = 1 + compLen
        } else {
            // Direct 4-bit weights
            let numWeights = headerByte - 127 // 1...128
            let packedBytes = (numWeights + 1) >> 1
            guard 1 + packedBytes <= maxLen else {
                throw ZstdError.corrupt("Truncated direct Huffman weights")
            }
            for i in 0..<numWeights {
                let b = base[1 + (i >> 1)]
                let w: UInt8 = ((i & 1) == 0) ? (b >> 4) : (b & 0x0F)
                weights.append(w)
            }
            bytesConsumed = 1 + packedBytes
        }

        // Compute implied last weight and build canonical Huffman table
        var weightSum: UInt64 = 0
        var rankCount = [Int](repeating: 0, count: maxHuffmanBits + 2)
        for w in weights {
            let wi = Int(w)
            if wi > maxHuffmanBits {
                throw ZstdError.corrupt("Huffman weight \(wi) exceeds maximum \(maxHuffmanBits)")
            }
            if wi > 0 {
                weightSum += UInt64(1) << (wi - 1)
                rankCount[wi] += 1
            }
        }

        guard weightSum > 0 else {
            throw ZstdError.corrupt("Huffman tree has zero total weight")
        }

        let maxBits = UInt64.bitWidth - weightSum.leadingZeroBitCount
        guard maxBits >= 1 && maxBits <= maxHuffmanBits else {
            throw ZstdError.corrupt("Huffman maxBits \(maxBits) out of range 1...\(maxHuffmanBits)")
        }

        let totalSlots = UInt64(1) << maxBits
        let leftover = totalSlots - weightSum
        guard leftover > 0 && (leftover & (leftover - 1)) == 0 else {
            throw ZstdError.corrupt("Huffman leftover weight \(leftover) is not a power of 2")
        }
        let lastWeight = leftover.trailingZeroBitCount + 1
        guard lastWeight <= maxBits else {
            throw ZstdError.corrupt("Implied last Huffman weight exceeds maxBits")
        }
        weights.append(UInt8(lastWeight))
        rankCount[lastWeight] += 1

        var rankStart = [Int](repeating: 0, count: maxBits + 1)
        var nextStart = 0
        for w in 1...maxBits {
            rankStart[w] = nextStart
            nextStart += rankCount[w] << (w - 1)
        }
        let tableSize = 1 << maxBits
        guard nextStart == tableSize else {
            throw ZstdError.corrupt("Huffman table slot sum mismatch")
        }

        var entries = [UInt16](repeating: 0, count: tableSize)
        entries.withUnsafeMutableBufferPointer { buf in
            let p = buf.baseAddress!
            for sym in 0..<weights.count {
                let w = Int(weights[sym])
                if w == 0 { continue }
                let nbBits = maxBits + 1 - w
                let packed = UInt16(sym) | (UInt16(nbBits) << 8)
                let start = rankStart[w]
                let len = 1 << (w - 1)
                for j in start..<(start + len) {
                    p[j] = packed
                }
                rankStart[w] = start + len
            }
        }

        return (HuffmanTable(maxBits: maxBits, entries: entries), bytesConsumed)
    }

    private static func decodeHuffmanStream(
        src: UnsafePointer<UInt8>,
        srcLen: Int,
        dst: UnsafeMutablePointer<UInt8>,
        dstLen: Int,
        table: HuffmanTable
    ) throws {
        var reader = try BackwardBitReader(base: src, length: srcLen)
        let maxBits = table.maxBits
        let shift = 64 - maxBits

        try table.entries.withUnsafeBufferPointer { tblBuf in
            let tbl = tblBuf.baseAddress!
            var i = 0

            // Fast 4-symbol unrolled loop: 4 * 11 = 44 <= 56 bits after refill
            let fastLimit = dstLen &- 3
            while i < fastLimit {
                reader.refill()
                if reader.bitsInBuf < 44 { break }

                var b = reader.bits
                let e0 = tbl[Int(b &>> shift)]
                let n0 = Int(e0 >> 8)
                dst[i] = UInt8(truncatingIfNeeded: e0)
                b &<<= n0

                let e1 = tbl[Int(b &>> shift)]
                let n1 = Int(e1 >> 8)
                dst[i + 1] = UInt8(truncatingIfNeeded: e1)
                b &<<= n1

                let e2 = tbl[Int(b &>> shift)]
                let n2 = Int(e2 >> 8)
                dst[i + 2] = UInt8(truncatingIfNeeded: e2)
                b &<<= n2

                let e3 = tbl[Int(b &>> shift)]
                let n3 = Int(e3 >> 8)
                dst[i + 3] = UInt8(truncatingIfNeeded: e3)
                b &<<= n3

                reader.bits = b
                reader.bitsInBuf -= (n0 + n1 + n2 + n3)
                i += 4
            }

            // Tail loop with exact bounds checking
            while i < dstLen {
                reader.refill()
                let idx = Int(reader.bits &>> shift)
                let entry = tbl[idx]
                let nb = Int(entry >> 8)
                if nb > reader.bitsInBuf {
                    throw ZstdError.corrupt("Huffman bitstream underrun")
                }
                dst[i] = UInt8(truncatingIfNeeded: entry)
                reader.bits &<<= nb
                reader.bitsInBuf -= nb
                i += 1
            }
        }

        if reader.totalBitsRemaining != 0 {
            throw ZstdError.corrupt("Trailing bits in Huffman stream: \(reader.totalBitsRemaining)")
        }
    }

    // MARK: - FSE Table Parsing & Construction

    private static func resolveSeqTable(
        mode: Int,
        kind: SeqKind,
        maxSymbol: Int,
        maxAccuracyLog: Int,
        blockBase: UnsafePointer<UInt8>,
        blockSize: Int,
        pos: inout Int,
        prev: inout SeqFSETable?
    ) throws -> SeqFSETable {
        let table: SeqFSETable
        switch mode {
        case 0: // Predefined
            switch kind {
            case .ll: table = predefinedLLTable
            case .ml: table = predefinedMLTable
            case .of: table = predefinedOFTable
            }
        case 1: // RLE
            guard pos < blockSize else {
                throw ZstdError.corrupt("Truncated RLE sequence symbol")
            }
            let sym = Int(blockBase[pos])
            pos += 1
            guard sym <= maxSymbol else {
                throw ZstdError.corrupt("RLE sequence symbol \(sym) exceeds max \(maxSymbol)")
            }
            let entry = makeSeqEntry(symbol: sym, kind: kind, baseline: 0, numBits: 0)
            table = SeqFSETable(accuracyLog: 0, entries: [entry])
        case 2: // FSE_Compressed
            let (counts, accLog, consumed) = try readFSECounts(
                base: blockBase + pos,
                maxLen: blockSize - pos,
                maxSymbol: maxSymbol,
                maxAccuracyLog: maxAccuracyLog
            )
            pos += consumed
            table = try buildSeqFSETable(counts: counts, accuracyLog: accLog, kind: kind)
        default: // 3 = Repeat
            guard let existing = prev else {
                throw ZstdError.corrupt("Repeat sequence table mode without previous table")
            }
            table = existing
        }
        prev = table
        return table
    }

    /// Reads an FSE normalized probability table (RFC 8878 §4.1.1).
    private static func readFSECounts(
        base: UnsafePointer<UInt8>,
        maxLen: Int,
        maxSymbol: Int,
        maxAccuracyLog: Int
    ) throws -> ([Int16], Int, Int) {
        guard maxLen >= 1 else {
            throw ZstdError.truncated
        }
        var reader = ForwardBitReader(base: base, length: maxLen)
        let accuracyLog = Int(try reader.readBits(4)) + 5
        guard accuracyLog <= maxAccuracyLog else {
            throw ZstdError.corrupt("FSE accuracyLog \(accuracyLog) exceeds max \(maxAccuracyLog)")
        }

        var counts = [Int16](repeating: 0, count: maxSymbol + 1)
        var remaining = (1 << accuracyLog) + 1
        var threshold = 1 << accuracyLog
        var nbBits = accuracyLog + 1
        var symbol = 0
        var previousIsZero = false

        while remaining > 1 && symbol <= maxSymbol {
            if previousIsZero {
                while true {
                    let rep = Int(try reader.readBits(2))
                    symbol += rep
                    if rep < 3 { break }
                    if symbol > maxSymbol {
                        throw ZstdError.corrupt("FSE zero-run exceeds maxSymbol")
                    }
                }
                if symbol > maxSymbol {
                    throw ZstdError.corrupt("FSE symbol exceeds maxSymbol after zero-run")
                }
                previousIsZero = false
            }

            let maxVal = (2 * threshold - 1) - remaining
            let lowBits = nbBits - 1
            if reader.bitPos + lowBits > reader.totalBits {
                throw ZstdError.truncated
            }
            let small = Int(reader.peekBits(lowBits))
            var value: Int
            if small < maxVal {
                try reader.consume(lowBits)
                value = small
            } else {
                if reader.bitPos + nbBits > reader.totalBits {
                    throw ZstdError.truncated
                }
                value = Int(reader.peekBits(nbBits))
                try reader.consume(nbBits)
                if value >= threshold {
                    value -= maxVal
                }
            }

            let prob = value - 1
            if prob == -1 {
                remaining -= 1
            } else {
                remaining -= prob
            }
            if remaining < 1 {
                throw ZstdError.corrupt("FSE probability sum exceeds table size")
            }

            counts[symbol] = Int16(prob)
            symbol += 1
            previousIsZero = (prob == 0)

            if remaining < threshold {
                if remaining <= 1 { break }
                nbBits = (Int.bitWidth - remaining.leadingZeroBitCount) // highbit(remaining) + 1
                threshold = 1 << (nbBits - 1)
            }
        }

        guard remaining == 1 else {
            throw ZstdError.corrupt("Incomplete FSE probability distribution (remaining=\(remaining))")
        }

        let consumed = reader.bytesConsumed
        guard consumed <= maxLen else {
            throw ZstdError.truncated
        }
        return (Array(counts[0..<symbol]), accuracyLog, consumed)
    }

    private static func buildWeightFSETable(
        counts: [Int16],
        accuracyLog: Int
    ) throws -> [WeightFSEEntry] {
        let tableSize = 1 << accuracyLog
        let mask = tableSize - 1
        let step = (tableSize >> 1) + (tableSize >> 3) + 3

        var tableSymbols = [UInt8](repeating: 0, count: tableSize)
        var symbolNext = [Int](repeating: 0, count: counts.count)
        var highThreshold = tableSize - 1

        for s in 0..<counts.count {
            let c = Int(counts[s])
            if c == -1 {
                guard highThreshold >= 0 else { throw ZstdError.corrupt("FSE table overflow") }
                tableSymbols[highThreshold] = UInt8(s)
                highThreshold -= 1
                symbolNext[s] = 1
            } else {
                symbolNext[s] = c
            }
        }

        var pos = 0
        for s in 0..<counts.count {
            let c = Int(counts[s])
            if c <= 0 { continue }
            guard highThreshold >= 0 else {
                throw ZstdError.corrupt("FSE highThreshold underflow")
            }
            for _ in 0..<c {
                tableSymbols[pos] = UInt8(s)
                repeat {
                    pos = (pos + step) & mask
                } while pos > highThreshold
            }
        }
        guard pos == 0 else {
            throw ZstdError.corrupt("FSE symbol spread did not close cycle")
        }

        var entries = [WeightFSEEntry](
            repeating: WeightFSEEntry(baseline: 0, symbol: 0, numBits: 0),
            count: tableSize
        )
        for u in 0..<tableSize {
            let s = Int(tableSymbols[u])
            let nextState = symbolNext[s]
            symbolNext[s] = nextState + 1
            let highBit = Int.bitWidth - 1 - nextState.leadingZeroBitCount
            let nbBits = accuracyLog - highBit
            let baseline = (nextState << nbBits) - tableSize
            entries[u] = WeightFSEEntry(
                baseline: UInt16(baseline),
                symbol: UInt8(s),
                numBits: UInt8(nbBits)
            )
        }
        return entries
    }

    @inline(__always)
    private static func makeSeqEntry(
        symbol: Int,
        kind: SeqKind,
        baseline: Int,
        numBits: Int
    ) -> SeqFSEEntry {
        switch kind {
        case .ll:
            return SeqFSEEntry(
                baseValue: llBase[symbol],
                baseline: UInt16(baseline),
                extraBits: llExtraBits[symbol],
                numBits: UInt8(numBits)
            )
        case .ml:
            return SeqFSEEntry(
                baseValue: mlBase[symbol],
                baseline: UInt16(baseline),
                extraBits: mlExtraBits[symbol],
                numBits: UInt8(numBits)
            )
        case .of:
            return SeqFSEEntry(
                baseValue: UInt32(1) << symbol,
                baseline: UInt16(baseline),
                extraBits: UInt8(symbol),
                numBits: UInt8(numBits)
            )
        }
    }

    private static func buildSeqFSETable(
        counts: [Int16],
        accuracyLog: Int,
        kind: SeqKind
    ) throws -> SeqFSETable {
        let tableSize = 1 << accuracyLog
        let mask = tableSize - 1
        let step = (tableSize >> 1) + (tableSize >> 3) + 3

        var tableSymbols = [UInt8](repeating: 0, count: tableSize)
        var symbolNext = [Int](repeating: 0, count: counts.count)
        var highThreshold = tableSize - 1

        for s in 0..<counts.count {
            let c = Int(counts[s])
            if c == -1 {
                guard highThreshold >= 0 else { throw ZstdError.corrupt("FSE table overflow") }
                tableSymbols[highThreshold] = UInt8(s)
                highThreshold -= 1
                symbolNext[s] = 1
            } else {
                symbolNext[s] = c
            }
        }

        var pos = 0
        for s in 0..<counts.count {
            let c = Int(counts[s])
            if c <= 0 { continue }
            guard highThreshold >= 0 else {
                throw ZstdError.corrupt("FSE highThreshold underflow")
            }
            for _ in 0..<c {
                tableSymbols[pos] = UInt8(s)
                repeat {
                    pos = (pos + step) & mask
                } while pos > highThreshold
            }
        }
        guard pos == 0 else {
            throw ZstdError.corrupt("FSE symbol spread did not close cycle")
        }

        var entries = [SeqFSEEntry](
            repeating: SeqFSEEntry(baseValue: 0, baseline: 0, extraBits: 0, numBits: 0),
            count: tableSize
        )
        for u in 0..<tableSize {
            let s = Int(tableSymbols[u])
            let nextState = symbolNext[s]
            symbolNext[s] = nextState + 1
            let highBit = Int.bitWidth - 1 - nextState.leadingZeroBitCount
            let nbBits = accuracyLog - highBit
            let baseline = (nextState << nbBits) - tableSize
            entries[u] = makeSeqEntry(symbol: s, kind: kind, baseline: baseline, numBits: nbBits)
        }
        return SeqFSETable(accuracyLog: accuracyLog, entries: entries)
    }

    // MARK: - Little-Endian Helpers

    @inline(__always)
    private static func loadUInt16LE(_ base: UnsafePointer<UInt8>, _ offset: Int) -> UInt16 {
        UnsafeRawPointer(base + offset).loadUnaligned(as: UInt16.self).littleEndian
    }

    @inline(__always)
    private static func loadUInt32LE(_ base: UnsafePointer<UInt8>, _ offset: Int) -> UInt32 {
        UnsafeRawPointer(base + offset).loadUnaligned(as: UInt32.self).littleEndian
    }

    @inline(__always)
    private static func loadUInt64LE(_ base: UnsafePointer<UInt8>, _ offset: Int) -> UInt64 {
        UnsafeRawPointer(base + offset).loadUnaligned(as: UInt64.self).littleEndian
    }

    // MARK: - XXH64 (seed = 0) for Content Checksum Verification

    private static let xxhPrime1: UInt64 = 0x9E37_79B1_85EB_CA87
    private static let xxhPrime2: UInt64 = 0xC2B2_AE3D_27D4_EB4F
    private static let xxhPrime3: UInt64 = 0x1656_67B1_9E37_79F9
    private static let xxhPrime4: UInt64 = 0x85EB_CA77_C2B2_AE63
    private static let xxhPrime5: UInt64 = 0x27D4_EB2F_1656_67C5

    @inline(__always)
    private static func rotl64(_ x: UInt64, _ r: Int) -> UInt64 {
        (x &<< r) | (x &>> (64 - r))
    }

    @inline(__always)
    private static func xxhRound(_ acc: UInt64, _ input: UInt64) -> UInt64 {
        var a = acc &+ (input &* xxhPrime2)
        a = rotl64(a, 31)
        return a &* xxhPrime1
    }

    @inline(__always)
    private static func xxhMergeRound(_ acc: UInt64, _ val: UInt64) -> UInt64 {
        let v = xxhRound(0, val)
        let a = acc ^ v
        return (a &* xxhPrime1) &+ xxhPrime4
    }

    private static func xxh64(_ base: UnsafePointer<UInt8>, length: Int) -> UInt64 {
        var p = 0
        var h64: UInt64

        if length >= 32 {
            var v1: UInt64 = xxhPrime1 &+ xxhPrime2
            var v2: UInt64 = xxhPrime2
            var v3: UInt64 = 0
            var v4: UInt64 = 0 &- xxhPrime1

            let limit = length - 32
            while p <= limit {
                v1 = xxhRound(v1, loadUInt64LE(base, p))
                v2 = xxhRound(v2, loadUInt64LE(base, p + 8))
                v3 = xxhRound(v3, loadUInt64LE(base, p + 16))
                v4 = xxhRound(v4, loadUInt64LE(base, p + 24))
                p += 32
            }

            h64 = rotl64(v1, 1) &+ rotl64(v2, 7) &+ rotl64(v3, 12) &+ rotl64(v4, 18)
            h64 = xxhMergeRound(h64, v1)
            h64 = xxhMergeRound(h64, v2)
            h64 = xxhMergeRound(h64, v3)
            h64 = xxhMergeRound(h64, v4)
        } else {
            h64 = xxhPrime5
        }

        h64 &+= UInt64(length)

        while p + 8 <= length {
            let k1 = xxhRound(0, loadUInt64LE(base, p))
            h64 ^= k1
            h64 = (rotl64(h64, 27) &* xxhPrime1) &+ xxhPrime4
            p += 8
        }

        if p + 4 <= length {
            h64 ^= UInt64(loadUInt32LE(base, p)) &* xxhPrime1
            h64 = (rotl64(h64, 23) &* xxhPrime2) &+ xxhPrime3
            p += 4
        }

        while p < length {
            h64 ^= UInt64(base[p]) &* xxhPrime5
            h64 = rotl64(h64, 11) &* xxhPrime1
            p += 1
        }

        h64 ^= h64 >> 33
        h64 &*= xxhPrime2
        h64 ^= h64 >> 29
        h64 &*= xxhPrime3
        h64 ^= h64 >> 32
        return h64
    }
}
