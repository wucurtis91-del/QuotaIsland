import Foundation
import CoreGraphics

enum MascotCharacter: String, CaseIterable {
    case crab, robot, star

    init(_ a: AgentKind) {
        switch a {
        case .claude: self = .crab
        case .codex: self = .robot
        case .antigravity: self = .star
        }
    }

    var agent: AgentKind {
        switch self {
        case .crab: return .claude
        case .robot: return .codex
        case .star: return .antigravity
        }
    }
}

enum RoomClass: UInt8, Hashable {
    case collapsed, any, solo, expanded, stage

    init?(json: String) {
        switch json {
        case "collapsed": self = .collapsed
        case "any": self = .any
        case "solo": self = .solo
        case "expanded": self = .expanded
        case "stage": self = .stage
        default: return nil
        }
    }

    /// 类别比较三档：{collapsed, any} < solo < {expanded, stage}
    var tier: UInt8 {
        switch self {
        case .collapsed, .any: return 0
        case .solo: return 1
        case .expanded, .stage: return 2
        }
    }
}

struct CPose {
    let w: Int
    let h: Int
    let ax: Int
    let ay: Int
    /// 行优先，0 = 透明，否则调色板下标 + 1
    let cells: [UInt8]
    let minOpaqueCol: Int
    let maxOpaqueCol: Int
}

struct CLayer {
    let pose: Int32
    let dx: Int16
    let dy: Int16
    let flipX: Bool
    let alpha: Float
    let isBody: Bool
}

struct CFrame {
    let ticks: Int32
    let firstLayer: Int32
    let layerCount: Int8
}

struct CClip {
    let id: String
    let loop: Bool
    let room: RoomClass
    let extent: (min: Int, max: Int)
    let frames: [CFrame]
    let layers: [CLayer]
    let totalTicks: Int
}

struct Variants {
    /// 窄 → 宽
    let clips: [Int32]
}

enum PackCompileError: Error, CustomStringConvertible {
    case invalidSchema(Int)
    case invalidCharacter(String)
    case agentMismatch(String, String)
    case invalidAccent(String)
    case invalidPalette(String)
    case invalidPose(String)
    case invalidStand(String)
    case invalidClip(String)
    case extentMismatch(clip: String, expected: (Int, Int), actual: (Int, Int))
    case missingBinding(String)
    case invalidBinding(String)

    var description: String {
        switch self {
        case .invalidSchema(let s): return "unsupported schema \(s)"
        case .invalidCharacter(let c): return "invalid character '\(c)'"
        case .agentMismatch(let a, let exp): return "agent '\(a)' does not match expected '\(exp)'"
        case .invalidAccent(let h): return "invalid accentHex '\(h)'"
        case .invalidPalette(let m): return "invalid palette: \(m)"
        case .invalidPose(let m): return "invalid pose: \(m)"
        case .invalidStand(let m): return "invalid stand: \(m)"
        case .invalidClip(let m): return "invalid clip: \(m)"
        case .extentMismatch(let c, let exp, let act):
            return "clip '\(c)' extent mismatch: file=[\(exp.0),\(exp.1)] computed=[\(act.0),\(act.1)]"
        case .missingBinding(let m): return "missing binding: \(m)"
        case .invalidBinding(let m): return "invalid binding: \(m)"
        }
    }
}

final class CompiledPack {
    let character: MascotCharacter
    let accentHex: String
    /// 0xRRGGBBAA；`#RRGGBB` → AA = 0xFF，`#RRGGBBAA` 原样
    let palette: [UInt32]
    let poses: [CPose]
    let clips: [CClip]
    let stand: Int32
    /// stand 姿势去掉底部空白行之后的有效高度（用于紧凑舞台缩放，避免底部空行把整数格子压成小数）。
    let standVisibleH: Int
    let activity: [String: Variants]
    let burst: [String: Variants]
    let moodIdle: [String: Variants]
    let moodTempo: [String: Float]
    let fidgets: [(clip: Variants, weight: Double, moods: Set<String>)]
    let eggs: [(id: String, clip: Variants)]
    /// front / left / right / up / down (+ 可选对角)
    let eyes: [String: Int32]
    let mouse: [String: Variants]
    let stage: [String: Variants]

    private let eggMap: [String: Variants]
    private let clipIndexById: [String: Int32]

    private init(
        character: MascotCharacter,
        accentHex: String,
        palette: [UInt32],
        poses: [CPose],
        clips: [CClip],
        stand: Int32,
        activity: [String: Variants],
        burst: [String: Variants],
        moodIdle: [String: Variants],
        moodTempo: [String: Float],
        fidgets: [(clip: Variants, weight: Double, moods: Set<String>)],
        eggs: [(id: String, clip: Variants)],
        eyes: [String: Int32],
        mouse: [String: Variants],
        stage: [String: Variants],
        clipIndexById: [String: Int32]
    ) {
        self.character = character
        self.accentHex = accentHex
        self.palette = palette
        self.poses = poses
        self.clips = clips
        self.stand = stand
        let sp = poses[Int(stand)]
        var lastOpaqueRow = sp.h - 1
        while lastOpaqueRow >= 0 {
            let base = lastOpaqueRow * sp.w
            var hasOpaque = false
            for c in 0..<sp.w {
                if sp.cells[base + c] != 0 {
                    hasOpaque = true
                    break
                }
            }
            if hasOpaque { break }
            lastOpaqueRow -= 1
        }
        self.standVisibleH = lastOpaqueRow >= 0 ? (lastOpaqueRow + 1) : sp.h
        self.activity = activity
        self.burst = burst
        self.moodIdle = moodIdle
        self.moodTempo = moodTempo
        self.fidgets = fidgets
        self.eggs = eggs
        self.eyes = eyes
        self.mouse = mouse
        self.stage = stage
        var em: [String: Variants] = [:]
        for e in eggs { em[e.id] = e.clip }
        self.eggMap = em
        self.clipIndexById = clipIndexById
    }

    func clipIndex(id: String) -> Int32? {
        clipIndexById[id]
    }

    /// 路径查询：支持 "activity.typing"、"burst.done"、"mood.normal" / "mood.normal.idle"、
    /// "mouse.pet"、"stage.walk"、"eggs.<id>"、"fidgets.<idx>"。
    func variants(path: String) -> Variants? {
        let parts = path.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        let group = parts[0]
        let key = String(parts[1])
        switch group {
        case "activity": return activity[key]
        case "burst": return burst[key]
        case "mood": return moodIdle[key]
        case "mouse": return mouse[key]
        case "stage": return stage[key]
        case "eggs": return eggMap[key]
        case "fidgets":
            if let idx = Int(key), idx >= 0, idx < fidgets.count { return fidgets[idx].clip }
            return nil
        default:
            return nil
        }
    }

    static func compile(_ data: Data) throws -> CompiledPack {
        let raw = try JSONDecoder().decode(RawPack.self, from: data)
        guard raw.schema == 1 else {
            throw PackCompileError.invalidSchema(raw.schema)
        }
        guard let character = MascotCharacter(rawValue: raw.character) else {
            throw PackCompileError.invalidCharacter(raw.character)
        }
        if let agentStr = raw.agent, agentStr != character.agent.rawValue {
            throw PackCompileError.agentMismatch(agentStr, character.agent.rawValue)
        }
        guard parseHexColor(raw.accentHex) != nil else {
            throw PackCompileError.invalidAccent(raw.accentHex)
        }

        // 1. 调色板
        guard !raw.palette.isEmpty, raw.palette.count <= 90 else {
            throw PackCompileError.invalidPalette("count \(raw.palette.count) out of 1...90")
        }
        var palette: [UInt32] = []
        palette.reserveCapacity(raw.palette.count)
        var keyToIdx = [UInt8](repeating: 0, count: 128)
        for key in raw.palette.keys.sorted() {
            guard key.utf8.count == 1, let byte = key.utf8.first else {
                throw PackCompileError.invalidPalette("key '\(key)' is not single ASCII char")
            }
            guard byte >= 33 && byte <= 126 && byte != 0x2E && byte != 0x22 && byte != 0x5C else {
                throw PackCompileError.invalidPalette("key '\(key)' byte \(byte) forbidden")
            }
            guard let hexStr = raw.palette[key], let rgba = parseHexColor(hexStr) else {
                throw PackCompileError.invalidPalette("key '\(key)' has invalid color '\(raw.palette[key] ?? "")'")
            }
            palette.append(rgba)
            keyToIdx[Int(byte)] = UInt8(palette.count) // index + 1
        }

        // 2. 姿势
        var poses: [CPose] = []
        poses.reserveCapacity(raw.poses.count)
        var poseIndexByName: [String: Int32] = [:]
        poseIndexByName.reserveCapacity(raw.poses.count)
        for name in raw.poses.keys.sorted() {
            let rp = raw.poses[name]!
            guard rp.w > 0, rp.h > 0 else {
                throw PackCompileError.invalidPose("'\(name)' has non-positive size \(rp.w)x\(rp.h)")
            }
            guard rp.rows.count == rp.h else {
                throw PackCompileError.invalidPose("'\(name)' rows.count \(rp.rows.count) != h \(rp.h)")
            }
            let ax = rp.ax ?? (rp.w / 2)
            let ay = rp.ay ?? 0
            var cells = [UInt8](repeating: 0, count: rp.w * rp.h)
            var minCol = rp.w
            var maxCol = -1
            for r in 0..<rp.h {
                let rowStr = rp.rows[r]
                guard rowStr.utf8.count == rp.w else {
                    throw PackCompileError.invalidPose("'\(name)' row \(r) byte length \(rowStr.utf8.count) != w \(rp.w)")
                }
                let rowBase = r * rp.w
                var c = 0
                for byte in rowStr.utf8 {
                    if byte == 0x2E { // '.'
                        // transparent = 0
                    } else if byte < 128 && keyToIdx[Int(byte)] != 0 {
                        cells[rowBase + c] = keyToIdx[Int(byte)]
                        if c < minCol { minCol = c }
                        if c > maxCol { maxCol = c }
                    } else {
                        throw PackCompileError.invalidPose("'\(name)' row \(r) col \(c) unknown palette byte \(byte)")
                    }
                    c += 1
                }
            }
            let idx = Int32(poses.count)
            poseIndexByName[name] = idx
            poses.append(CPose(w: rp.w, h: rp.h, ax: ax, ay: ay, cells: cells, minOpaqueCol: minCol, maxOpaqueCol: maxCol))
        }

        // stand 检查
        guard let standIdx = poseIndexByName[raw.stand.pose] else {
            throw PackCompileError.invalidStand("missing stand pose '\(raw.stand.pose)'")
        }
        let standPose = poses[Int(standIdx)]
        guard standPose.w == raw.stand.w && standPose.h == raw.stand.h else {
            throw PackCompileError.invalidStand("stand size \(raw.stand.w)x\(raw.stand.h) != pose size \(standPose.w)x\(standPose.h)")
        }

        // 3. 片段
        var clips: [CClip] = []
        clips.reserveCapacity(raw.clips.count)
        var clipIndexById: [String: Int32] = [:]
        clipIndexById.reserveCapacity(raw.clips.count)

        for clipId in raw.clips.keys.sorted() {
            let rc = raw.clips[clipId]!
            guard let room = RoomClass(json: rc.where) else {
                throw PackCompileError.invalidClip("'\(clipId)' unknown where '\(rc.where)'")
            }
            guard !rc.frames.isEmpty else {
                throw PackCompileError.invalidClip("'\(clipId)' has no frames")
            }
            guard let rawExtent = rc.extent, rawExtent.count == 2 else {
                throw PackCompileError.invalidClip("'\(clipId)' missing extent")
            }

            var cFrames: [CFrame] = []
            cFrames.reserveCapacity(rc.frames.count)
            var cLayers: [CLayer] = []
            cLayers.reserveCapacity(rc.frames.count * 2)
            var totalTicks = 0

            for (fi, rf) in rc.frames.enumerated() {
                guard validMsLadder.contains(rf.ms) else {
                    throw PackCompileError.invalidClip("'\(clipId)' frame \(fi) ms \(rf.ms) not on ladder")
                }
                let ticks = PackMath.ticks(ms: rf.ms)
                guard ticks > 0 else {
                    throw PackCompileError.invalidClip("'\(clipId)' frame \(fi) ticks <= 0")
                }
                guard rf.layers.count >= 1 && rf.layers.count <= 4 else {
                    throw PackCompileError.invalidClip("'\(clipId)' frame \(fi) layer count \(rf.layers.count) out of 1...4")
                }
                let firstLayer = Int32(cLayers.count)
                var bodyCount = 0
                for (li, rl) in rf.layers.enumerated() {
                    guard let pIdx = poseIndexByName[rl.pose] else {
                        throw PackCompileError.invalidClip("'\(clipId)' frame \(fi) layer \(li) unknown pose '\(rl.pose)'")
                    }
                    let isBody: Bool
                    if let role = rl.role {
                        guard role == "body" else {
                            throw PackCompileError.invalidClip("'\(clipId)' frame \(fi) layer \(li) unknown role '\(role)'")
                        }
                        isBody = true
                        bodyCount += 1
                    } else {
                        isBody = false
                    }
                    let alpha = rl.alpha ?? 1.0
                    guard isValidAlpha(alpha) else {
                        throw PackCompileError.invalidClip("'\(clipId)' frame \(fi) layer \(li) invalid alpha \(alpha)")
                    }
                    let dx = rl.dx ?? 0
                    let dy = rl.dy ?? 0
                    guard dx >= Int(Int16.min) && dx <= Int(Int16.max) && dy >= Int(Int16.min) && dy <= Int(Int16.max) else {
                        throw PackCompileError.invalidClip("'\(clipId)' frame \(fi) layer \(li) dx/dy overflow")
                    }
                    cLayers.append(CLayer(pose: pIdx, dx: Int16(dx), dy: Int16(dy), flipX: rl.flipX ?? false, alpha: Float(alpha), isBody: isBody))
                }
                guard bodyCount == 1 else {
                    throw PackCompileError.invalidClip("'\(clipId)' frame \(fi) has \(bodyCount) body layers (must be 1)")
                }
                cFrames.append(CFrame(ticks: Int32(ticks), firstLayer: firstLayer, layerCount: Int8(rf.layers.count)))
                totalTicks += ticks
            }

            guard totalTicks > 0 else {
                throw PackCompileError.invalidClip("'\(clipId)' totalTicks <= 0")
            }

            let computed = PackMath.computeExtent(poses: poses, frames: cFrames, layers: cLayers)
            let fileExtent = (rawExtent[0], rawExtent[1])
            guard computed.min == fileExtent.0 && computed.max == fileExtent.1 else {
                throw PackCompileError.extentMismatch(clip: clipId, expected: fileExtent, actual: computed)
            }

            let idx = Int32(clips.count)
            clipIndexById[clipId] = idx
            clips.append(CClip(id: clipId, loop: rc.loop, room: room, extent: computed, frames: cFrames, layers: cLayers, totalTicks: totalTicks))
        }

        // 4. 绑定
        func resolveVariants(_ ref: ClipRefValue, context: String) throws -> Variants {
            let ids = ref.ids
            guard !ids.isEmpty else {
                throw PackCompileError.invalidBinding("\(context) is empty")
            }
            var out: [Int32] = []
            out.reserveCapacity(ids.count)
            for id in ids {
                guard let ci = clipIndexById[id] else {
                    throw PackCompileError.invalidBinding("\(context) references unknown clip '\(id)'")
                }
                out.append(ci)
            }
            return Variants(clips: out)
        }

        let rb = raw.bindings

        var activity: [String: Variants] = [:]
        for key in requiredActivityKeys {
            guard let ref = rb.activity[key] else {
                throw PackCompileError.missingBinding("activity.\(key)")
            }
            activity[key] = try resolveVariants(ref, context: "activity.\(key)")
        }
        for (key, ref) in rb.activity where activity[key] == nil {
            activity[key] = try resolveVariants(ref, context: "activity.\(key)")
        }

        var burst: [String: Variants] = [:]
        for key in requiredBurstKeys {
            guard let ref = rb.burst[key] else {
                throw PackCompileError.missingBinding("burst.\(key)")
            }
            burst[key] = try resolveVariants(ref, context: "burst.\(key)")
        }
        for (key, ref) in rb.burst where burst[key] == nil {
            burst[key] = try resolveVariants(ref, context: "burst.\(key)")
        }

        var moodIdle: [String: Variants] = [:]
        var moodTempo: [String: Float] = [:]
        for key in requiredMoodKeys {
            guard let rm = rb.mood[key] else {
                throw PackCompileError.missingBinding("mood.\(key)")
            }
            guard rm.tempo >= 0.25 && rm.tempo <= 4.0 else {
                throw PackCompileError.invalidBinding("mood.\(key).tempo \(rm.tempo) out of 0.25...4.0")
            }
            moodIdle[key] = try resolveVariants(rm.idle, context: "mood.\(key).idle")
            moodTempo[key] = Float(rm.tempo)
        }

        var fidgets: [(clip: Variants, weight: Double, moods: Set<String>)] = []
        fidgets.reserveCapacity(rb.fidgets.count)
        for (fi, rf) in rb.fidgets.enumerated() {
            guard rf.weight > 0 else {
                throw PackCompileError.invalidBinding("fidgets[\(fi)] weight <= 0")
            }
            let v = try resolveVariants(rf.clip, context: "fidgets[\(fi)]")
            fidgets.append((clip: v, weight: rf.weight, moods: Set(rf.moods ?? [])))
        }

        var eggs: [(id: String, clip: Variants)] = []
        eggs.reserveCapacity(rb.eggs.count)
        var seenEggs: Set<String> = []
        for (ei, re) in rb.eggs.enumerated() {
            guard !re.id.isEmpty, !seenEggs.contains(re.id) else {
                throw PackCompileError.invalidBinding("eggs[\(ei)] invalid or duplicate id '\(re.id)'")
            }
            seenEggs.insert(re.id)
            let v = try resolveVariants(re.clip, context: "eggs.\(re.id)")
            eggs.append((id: re.id, clip: v))
        }

        var eyes: [String: Int32] = [:]
        for key in requiredEyeKeys {
            guard let poseName = rb.mouse.eyes[key] else {
                throw PackCompileError.missingBinding("mouse.eyes.\(key)")
            }
            guard let pi = poseIndexByName[poseName] else {
                throw PackCompileError.invalidBinding("mouse.eyes.\(key) unknown pose '\(poseName)'")
            }
            eyes[key] = pi
        }
        for (key, poseName) in rb.mouse.eyes where eyes[key] == nil {
            guard let pi = poseIndexByName[poseName] else {
                throw PackCompileError.invalidBinding("mouse.eyes.\(key) unknown pose '\(poseName)'")
            }
            eyes[key] = pi
        }

        let mousePairs: [(String, ClipRefValue?)] = [
            ("approach", rb.mouse.approach),
            ("pet", rb.mouse.pet),
            ("fiveClicks", rb.mouse.fiveClicks),
            ("carried", rb.mouse.carried),
            ("thrown", rb.mouse.thrown),
            ("land", rb.mouse.land),
            ("getUp", rb.mouse.getUp),
        ]
        var mouse: [String: Variants] = [:]
        for (key, ref) in mousePairs {
            guard let ref else {
                throw PackCompileError.missingBinding("mouse.\(key)")
            }
            mouse[key] = try resolveVariants(ref, context: "mouse.\(key)")
        }

        var stage: [String: Variants] = [:]
        for key in requiredStageKeys {
            guard let ref = rb.stage[key] else {
                throw PackCompileError.missingBinding("stage.\(key)")
            }
            stage[key] = try resolveVariants(ref, context: "stage.\(key)")
        }
        for (key, ref) in rb.stage where stage[key] == nil {
            stage[key] = try resolveVariants(ref, context: "stage.\(key)")
        }

        return CompiledPack(
            character: character,
            accentHex: raw.accentHex,
            palette: palette,
            poses: poses,
            clips: clips,
            stand: standIdx,
            activity: activity,
            burst: burst,
            moodIdle: moodIdle,
            moodTempo: moodTempo,
            fidgets: fidgets,
            eggs: eggs,
            eyes: eyes,
            mouse: mouse,
            stage: stage,
            clipIndexById: clipIndexById
        )
    }

    // MARK: - 校验常量与辅助

    private static let validMsLadder: Set<Int> = [50, 67, 83, 100, 117, 133, 150, 167, 200, 250, 333, 500]

    private static let requiredActivityKeys = [
        "thinking", "typing", "reading", "writing", "searching", "browsing", "planning", "tinkering", "subagent",
        "walk", "ball", "dance", "signature", "waiting", "dizzy", "squish",
    ]
    private static let requiredBurstKeys = [
        "hello", "done", "archived", "restored", "deleted", "stopped", "waiting", "error", "compacting", "push",
    ]
    private static let requiredMoodKeys = [
        "normal", "tired", "exhausted", "refreshed",
    ]
    private static let requiredEyeKeys = [
        "front", "left", "right", "up", "down",
    ]
    private static let requiredStageKeys = [
        "walk", "run", "fall", "land", "lookAround",
    ]

    private static func isValidAlpha(_ a: Double) -> Bool {
        abs(a - 0.25) < 1e-4 || abs(a - 0.5) < 1e-4 || abs(a - 0.75) < 1e-4 || abs(a - 1.0) < 1e-4
    }

    private static func parseHexColor(_ s: String) -> UInt32? {
        let bytes = Array(s.utf8)
        guard bytes.count == 7 || bytes.count == 9, bytes[0] == 0x23 else { return nil } // '#'
        var val: UInt32 = 0
        for i in 1..<bytes.count {
            let b = bytes[i]
            let digit: UInt32
            if b >= 0x30 && b <= 0x39 { digit = UInt32(b - 0x30) }
            else if b >= 0x41 && b <= 0x46 { digit = UInt32(b - 0x41 + 10) }
            else if b >= 0x61 && b <= 0x66 { digit = UInt32(b - 0x61 + 10) }
            else { return nil }
            val = (val << 4) | digit
        }
        if bytes.count == 7 {
            return (val << 8) | 0xFF
        }
        return val
    }
}

enum PackMath {
    @inline(__always)
    static func ticks(ms: Int) -> Int {
        Int((Double(ms) * 60.0 / 1000.0).rounded())
    }

    static func computeExtent(_ p: CompiledPack, clip: Int) -> (min: Int, max: Int) {
        let c = p.clips[clip]
        return computeExtent(poses: p.poses, frames: c.frames, layers: c.layers)
    }

    static func computeExtent(poses: [CPose], frames: [CFrame], layers: [CLayer]) -> (min: Int, max: Int) {
        var minX = Int.max
        var maxX = Int.min
        for f in frames {
            let start = Int(f.firstLayer)
            let end = start + Int(f.layerCount)
            for li in start..<end {
                let layer = layers[li]
                let pose = poses[Int(layer.pose)]
                guard pose.minOpaqueCol <= pose.maxOpaqueCol else { continue }
                let dx = Int(layer.dx)
                let lo: Int
                let hi: Int
                if layer.flipX {
                    lo = (pose.ax - pose.maxOpaqueCol) + dx
                    hi = (pose.ax - pose.minOpaqueCol) + dx
                } else {
                    lo = (pose.minOpaqueCol - pose.ax) + dx
                    hi = (pose.maxOpaqueCol - pose.ax) + dx
                }
                if lo < minX { minX = lo }
                if hi > maxX { maxX = hi }
            }
        }
        if minX > maxX { return (0, 0) }
        return (minX, maxX)
    }

    @inline(__always)
    static func totalTicks(_ c: CClip, tempo: Float = 1) -> Int {
        if tempo == 1 { return c.totalTicks }
        var total = 0
        let t = Double(tempo)
        for i in 0..<c.frames.count {
            total += max(1, Int((Double(c.frames[i].ticks) * t).rounded()))
        }
        return total
    }

    /// 零分配计算当前帧下标及是否结束。
    static func frameIndex(_ c: CClip, tick: Int, tempo: Float) -> (index: Int, finished: Bool) {
        let count = c.frames.count
        guard count > 0 else { return (0, true) }
        let isUnit = (tempo == 1)
        let total = isUnit ? c.totalTicks : totalTicks(c, tempo: tempo)
        guard total > 0 else { return (0, true) }

        let clamped = max(0, tick)
        if !c.loop && clamped >= total {
            return (count - 1, true)
        }
        let pos = c.loop ? (clamped % total) : clamped
        var acc = 0
        let td = Double(tempo)
        for i in 0..<count {
            let d = isUnit ? Int(c.frames[i].ticks) : max(1, Int((Double(c.frames[i].ticks) * td).rounded()))
            acc += d
            if pos < acc {
                return (i, false)
            }
        }
        return (count - 1, !c.loop)
    }

    /// 从窄到宽的变体里按房间和允许类别挑选，同档内按 rotate 轮换，零分配。
    static func pick(_ v: Variants, in p: CompiledPack, roomL: Int, roomR: Int,
                     allowed: Set<RoomClass>, rotate: Int) -> Int32 {
        let count = v.clips.count
        guard count > 1 else { return v.clips[0] }

        var chosenTier: UInt8 = 255
        for i in stride(from: count - 1, through: 0, by: -1) {
            let cid = v.clips[i]
            let c = p.clips[Int(cid)]
            if allowed.contains(c.room) && c.extent.min >= -roomL && c.extent.max <= roomR {
                chosenTier = c.room.tier
                break
            }
        }
        guard chosenTier != 255 else {
            return v.clips[0]
        }

        var matchCount = 0
        for i in 0..<count {
            let c = p.clips[Int(v.clips[i])]
            if c.room.tier == chosenTier && allowed.contains(c.room) && c.extent.min >= -roomL && c.extent.max <= roomR {
                matchCount += 1
            }
        }
        guard matchCount > 0 else { return v.clips[0] }

        let target = ((rotate % matchCount) + matchCount) % matchCount
        var seen = 0
        for i in 0..<count {
            let cid = v.clips[i]
            let c = p.clips[Int(cid)]
            if c.room.tier == chosenTier && allowed.contains(c.room) && c.extent.min >= -roomL && c.extent.max <= roomR {
                if seen == target { return cid }
                seen += 1
            }
        }
        return v.clips[0]
    }
}

// MARK: - JSON 原始解码结构（仅在加载时使用）

private struct RawPack: Decodable {
    let schema: Int
    let character: String
    let agent: String?
    let accentHex: String
    let palette: [String: String]
    let stand: RawStand
    let poses: [String: RawPose]
    let clips: [String: RawClip]
    let bindings: RawBindings
}

private struct RawStand: Decodable {
    let pose: String
    let w: Int
    let h: Int
}

private struct RawPose: Decodable {
    let w: Int
    let h: Int
    let rows: [String]
    let ax: Int?
    let ay: Int?
}

private struct RawClip: Decodable {
    let loop: Bool
    let `where`: String
    let extent: [Int]?
    let frames: [RawFrame]
}

private struct RawFrame: Decodable {
    let ms: Int
    let layers: [RawLayer]
}

private struct RawLayer: Decodable {
    let pose: String
    let dx: Int?
    let dy: Int?
    let flipX: Bool?
    let alpha: Double?
    let role: String?
}

private struct ClipRefValue: Decodable {
    let ids: [String]
    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let s = try? single.decode(String.self) {
            self.ids = [s]
        } else {
            self.ids = try single.decode([String].self)
        }
    }
}

private struct RawMood: Decodable {
    let idle: ClipRefValue
    let tempo: Double
}

private struct RawFidget: Decodable {
    let clip: ClipRefValue
    let weight: Double
    let moods: [String]?
}

private struct RawEgg: Decodable {
    let id: String
    let clip: ClipRefValue
}

private struct RawMouse: Decodable {
    let eyes: [String: String]
    let approach: ClipRefValue?
    let pet: ClipRefValue?
    let fiveClicks: ClipRefValue?
    let carried: ClipRefValue?
    let thrown: ClipRefValue?
    let land: ClipRefValue?
    let getUp: ClipRefValue?
}

private struct RawBindings: Decodable {
    let activity: [String: ClipRefValue]
    let burst: [String: ClipRefValue]
    let mood: [String: RawMood]
    let fidgets: [RawFidget]
    let eggs: [RawEgg]
    let mouse: RawMouse
    let stage: [String: ClipRefValue]
}
