import Foundation

let args = CommandLine.arguments
let fixtureDir = args.count > 1 ? args[1] : "build/zstdfix"
let fm = FileManager.default

func elapsedMs(since start: UInt64) -> Int {
    let end = DispatchTime.now().uptimeNanoseconds
    return Int((end &- start) / 1_000_000)
}

var failed = 0

let entries: [String]
do {
    entries = try fm.contentsOfDirectory(atPath: fixtureDir)
        .filter { $0.hasSuffix(".zst") }
        .sorted()
} catch {
    print("FAIL list-dir \(error)")
    print("FAILED 1")
    exit(1)
}

if entries.isEmpty {
    print("FAIL no-fixtures No .zst files found in \(fixtureDir)")
    print("FAILED 1")
    exit(1)
}

for file in entries {
    let name = String(file.dropLast(4))
    let zstPath = (fixtureDir as NSString).appendingPathComponent(file)
    let refPath = (fixtureDir as NSString).appendingPathComponent(name + ".ref")

    do {
        let compressed = try Data(contentsOf: URL(fileURLWithPath: zstPath))
        let expected = try Data(contentsOf: URL(fileURLWithPath: refPath))

        let t0 = DispatchTime.now().uptimeNanoseconds
        let actual = try ZstdDecoder.decompress(compressed)
        let ms = elapsedMs(since: t0)

        if actual == expected {
            print("ok \(name) \(actual.count) \(ms)")
        } else {
            failed += 1
            var firstDiff = -1
            let minLen = min(actual.count, expected.count)
            for i in 0..<minLen where actual[i] != expected[i] {
                firstDiff = i
                break
            }
            print("FAIL \(name) mismatch actual=\(actual.count) expected=\(expected.count) firstDiff=\(firstDiff)")
        }
    } catch {
        failed += 1
        print("FAIL \(name) \(error)")
    }
}

// Corrupt / malformed data tests
func runCorruptTest(
    label: String,
    input: Data,
    originalRef: Data? = nil,
    requireError: Bool = false,
    failed: inout Int
) {
    do {
        let out = try ZstdDecoder.decompress(input)
        if requireError {
            failed += 1
            print("FAIL \(label) expected error but succeeded with \(out.count) bytes")
        } else if let ref = originalRef, out == ref {
            failed += 1
            print("FAIL \(label) unexpectedly matched original ref")
        } else {
            print("ok \(label) (diverged \(out.count) bytes)")
        }
    } catch {
        print("ok \(label) (threw \(error))")
    }
}

let corruptTargets = ["code-l19", "synth-l3", "multi"]
for name in corruptTargets {
    let zstPath = (fixtureDir as NSString).appendingPathComponent(name + ".zst")
    let refPath = (fixtureDir as NSString).appendingPathComponent(name + ".ref")
    guard let compressed = try? Data(contentsOf: URL(fileURLWithPath: zstPath)),
          let ref = try? Data(contentsOf: URL(fileURLWithPath: refPath)) else {
        failed += 1
        print("FAIL corrupt-\(name) missing fixture")
        continue
    }

    // 1. Truncated to half
    let half = compressed.prefix(compressed.count / 2)
    runCorruptTest(label: "corrupt-\(name)-half", input: Data(half), originalRef: ref, requireError: true, failed: &failed)

    // 2. Flip several bytes in the middle
    var flipped = compressed
    let mid = flipped.count / 2
    for offset in [0, 7, 19, 63] {
        let idx = mid + offset
        if idx < flipped.count {
            flipped[idx] ^= 0xA5
        }
    }
    runCorruptTest(label: "corrupt-\(name)-flip", input: flipped, originalRef: ref, requireError: false, failed: &failed)

    // 3. Truncated near header (8 bytes)
    let tinyCut = compressed.prefix(min(8, max(1, compressed.count - 1)))
    runCorruptTest(label: "corrupt-\(name)-header-cut", input: Data(tinyCut), originalRef: ref, requireError: true, failed: &failed)
}

// Systematic mutation sweep across code-l19 (header, Huffman tree, FSE tables, sequences)
if let sample = try? Data(contentsOf: URL(fileURLWithPath: (fixtureDir as NSString).appendingPathComponent("code-l19.zst"))),
   let sampleRef = try? Data(contentsOf: URL(fileURLWithPath: (fixtureDir as NSString).appendingPathComponent("code-l19.ref"))) {
    var sweepErrors = 0
    var sweepDiverged = 0
    // Test every truncation length from 1 to 128
    for cutLen in 1...min(128, sample.count - 1) {
        do {
            let out = try ZstdDecoder.decompress(Data(sample.prefix(cutLen)))
            if out == sampleRef {
                failed += 1
                print("FAIL corrupt-sweep-trunc-\(cutLen) unexpectedly matched ref")
            } else {
                sweepDiverged += 1
            }
        } catch {
            sweepErrors += 1
        }
    }
    // Test single-byte flips at first 128 offsets + 64 strided offsets
    var flipOffsets = Array(0..<min(128, sample.count))
    let strideStep = max(1, sample.count / 64)
    for k in 0..<64 {
        let idx = k * strideStep
        if idx < sample.count { flipOffsets.append(idx) }
    }
    for idx in flipOffsets {
        var mutated = sample
        mutated[idx] ^= 0xFF
        do {
            let out = try ZstdDecoder.decompress(mutated)
            if out == sampleRef {
                failed += 1
                print("FAIL corrupt-sweep-flip-\(idx) unexpectedly matched ref")
            } else {
                sweepDiverged += 1
            }
        } catch {
            sweepErrors += 1
        }
    }
    print("ok corrupt-code-l19-sweep (errors=\(sweepErrors), diverged=\(sweepDiverged))")
}

// Synthetic edge-case malformed inputs
runCorruptTest(label: "corrupt-empty", input: Data(), requireError: true, failed: &failed)
runCorruptTest(label: "corrupt-bad-magic", input: Data([0x00, 0x01, 0x02, 0x03, 0x04]), requireError: true, failed: &failed)
runCorruptTest(label: "corrupt-truncated-skippable", input: Data([0x50, 0x2A, 0x4D, 0x18, 0x10, 0x00, 0x00, 0x00, 0xAA]), requireError: true, failed: &failed)

// Dictionary ID != 0 must throw .unsupported
do {
    // Magic + FHD (dictIDFlag=1, singleSegment=1, fcsFlag=0) + dictID=42 + fcs=0 + raw empty last block
    let dictFrame = Data([0x28, 0xB5, 0x2F, 0xFD, 0x21, 0x2A, 0x00, 0x01, 0x00, 0x00])
    _ = try ZstdDecoder.decompress(dictFrame)
    failed += 1
    print("FAIL corrupt-dict-id expected .unsupported")
} catch ZstdError.unsupported {
    print("ok corrupt-dict-id (threw unsupported)")
} catch {
    failed += 1
    print("FAIL corrupt-dict-id wrong error \(error)")
}

if failed == 0 {
    print("ALL PASS")
    exit(0)
} else {
    print("FAILED \(failed)")
    exit(1)
}
