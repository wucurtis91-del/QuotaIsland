import CoreGraphics

// 岛外第一批的小道具和两个手势。道具都是小像素图：不写字、不写数字，也不接点击（分镜 v2 规矩 8）。

enum PropArt: Hashable {
    /// S2 头顶 5 格额度条，用它自己的颜色。
    case quotaBar(AgentKind, lit: Int)
    /// S15 头顶一排小砖：实心做完、空心没做，最多 6 块。
    case planRow(AgentKind, done: Int, total: Int)
    /// S15 脚前铺的那块砖。
    case brick(AgentKind)
    /// S17 螃蟹守着的沙漏；flipped = 刚翻过来，沙子在上面。
    case hourglass(flipped: Bool)
    /// S17 四角星分出来的暗淡小卫星。
    case satellite
    /// S19 风。
    case wind(Int)
    /// S22 口袋里掉出来的东西（第几件；用谁家的东西）。
    case pocket(AgentKind, Int)
    /// S2 累了擦的汗。
    case sweat
}

struct StageProp: Equatable {
    var art: PropArt
    /// 中心点，舞台坐标。
    var center: CGPoint
    var cell: CGFloat
    var opacity: CGFloat = 1
}

enum PropImages {
    private static var cache: [PropArt: CGImage] = [:]

    static func image(_ art: PropArt) -> CGImage? {
        if let c = cache[art] { return c }
        let (rows, palette) = draw(art)
        guard let img = PixelImage.make(rows, palette: palette) else { return nil }
        cache[art] = img
        return img
    }

    /// 每家的亮色 / 暗色（和吉祥物身上的颜色一致）。
    static func tones(_ agent: AgentKind) -> (lit: UInt32, dim: UInt32) {
        switch agent {
        case .claude: return (0xD97757, 0x5A3A30)
        case .codex: return (0x38A8FF, 0x143057)
        case .antigravity: return (0xB7A6F4, 0x46335B)
        }
    }

    static func pocketCount(_ agent: AgentKind) -> Int { 3 }

    private static func draw(_ art: PropArt) -> ([String], [Character: UInt32]) {
        switch art {
        case .quotaBar(let agent, let lit):
            let t = tones(agent)
            var mid = "K"
            for i in 0..<5 { mid += (i < lit ? "LL" : "UU") + "K" }
            let edge = String(repeating: "K", count: mid.count)
            return ([edge, mid, mid, edge], ["K": 0x0B0D12, "L": t.lit, "U": t.dim])

        case .planRow(let agent, let done, let total):
            let t = tones(agent)
            let n = min(6, max(1, total))
            let filled = total <= 6 ? done : Int((Double(done) / Double(max(1, total)) * 6).rounded(.down))
            var r0 = "", r1 = "", r2 = ""
            for i in 0..<n {
                if i > 0 { r0 += "."; r1 += "."; r2 += "." }
                if i < filled {
                    r0 += "LLLL"; r1 += "LLLL"; r2 += "DDDD"
                } else {
                    r0 += "UUUU"; r1 += "U..U"; r2 += "UUUU"
                }
            }
            return ([r0, r1, r2], ["L": t.lit, "D": t.dim, "U": t.lit])

        case .brick(let agent):
            switch agent {
            case .claude:      // 一块石板
                return (["WWWWWG", "GGGGGd"], ["W": 0xC9C7C0, "G": 0x9A9A96, "d": 0x5D5E66])
            case .codex:       // 打印出来的方砖
                return (["CCCCC", "DDDDD"], ["C": 0x93D6FF, "D": 0x38A8FF])
            case .antigravity: // 一小块发光浮石
                return ([".ooo.", "oAYAo"], ["o": 0xCFC4F8, "A": 0xB7A6F4, "Y": 0xFAC775])
            }

        case .hourglass(let flipped):
            let top = flipped ? ".YYY." : ".GGG."
            let bottom = flipped ? ".GGG." : ".YYY."
            return (["BBBBB", top, "..Y..", bottom, "BBBBB"],
                    ["B": 0xB07A55, "G": 0xDCEBFF, "Y": 0xFAC775])

        case .satellite:
            return ([".s.", "sSs", ".s."], ["s": 0x5763B3, "S": 0x8F81BE])

        case .wind(let phase):
            let lines = [
                ["WWW...WW.", ".........", "..WWWW...", ".........", "WW...WWW."],
                [".WWW...WW", ".........", "...WWWW..", ".........", ".WW...WWW"],
                ["..WWW...W", ".........", "W...WWWW.", ".........", "..WW...WW"],
            ]
            return (lines[phase % 3], ["W": 0xFFFFFF])

        case .pocket(let agent, let i):
            switch (agent, i % 3) {
            case (.claude, 0): return (["GG.", "GGG"], ["G": 0x9A9A96])                                  // 石子
            case (.claude, 1): return ([".pp.", "pPPp", "PPPP"], ["p": 0xED93B1, "P": 0xF3EEE3])         // 贝壳
            case (.claude, _): return (["H...H", "OKOKO", ".o.o."], ["H": 0xF09B7D, "O": 0xD97757,       // 小螃蟹
                                                                     "K": 0x161618, "o": 0xB65B3E])
            case (.codex, 0): return (["LLL", ".G.", ".G."], ["L": 0xDCEBFF, "G": 0x9A9A96])             // 螺丝
            case (.codex, 1): return (["GGG", "..G", "GGG", "G.."], ["G": 0x93D6FF])                     // 弹簧
            case (.codex, _): return (["BBBB", "BLLB", "BBBB", "BDDB"], ["B": 0x1A6FD6, "L": 0xFFFFFF,   // 磁盘
                                                                        "D": 0x0A1426])
            case (.antigravity, _): return ([".Y.", "YWY", ".Y."], ["Y": 0xFAC775, "W": 0xFFFFFF])       // 小星星
            }

        case .sweat:
            return ([".S", "SS", "SS"], ["S": 0x8FC8FF])
        }
    }
}

/// S19 扇风：指针在它头顶上方、就在旁边，左右快速来回。路过、拖窗口、选文字都不算（按着键不算）。
struct FanGesture: Equatable {
    var minSpeed: CGFloat = 350
    var window: Double = 1.2
    private(set) var reversals: [Double] = []
    private var lastDir: CGFloat = 0
    private var lastStrong = -Double.infinity
    private(set) var fanning = false
    /// 风往哪边吹（+1 向右）。
    private(set) var blowing: CGFloat = 1

    mutating func feed(pointer: PointerSample, velocity: CGVector, head: CGPoint, now: Double) {
        let inZone = pointer.buttons == 0
            && pointer.p.y >= head.y - 110 && pointer.p.y <= head.y + 12
            && abs(pointer.p.x - head.x) <= 90
        reversals.removeAll { now - $0 > window }
        if inZone, abs(velocity.dx) >= minSpeed {
            let dir: CGFloat = velocity.dx > 0 ? 1 : -1
            if lastDir != 0, dir != lastDir { reversals.append(now) }
            lastDir = dir
            lastStrong = now
            blowing = pointer.p.x < head.x ? 1 : -1
        }
        if !inZone { lastDir = 0 }
        if fanning {
            fanning = now - lastStrong < 0.5
        } else {
            fanning = reversals.count >= 2
        }
        if !fanning, now - lastStrong >= 0.5 { reversals.removeAll() }
    }
}

/// S22 拎着它上下晃：竖直方向快速来回。
struct ShakeGesture: Equatable {
    var minSpeed: CGFloat = 220
    var window: Double = 1.0
    private(set) var reversals: [Double] = []
    private var lastDir: CGFloat = 0

    /// 返回这一帧是不是刚晃够（来回三下）。晃够之后重新数。
    mutating func feed(velocity: CGVector, now: Double) -> Int? {
        reversals.removeAll { now - $0 > window }
        guard abs(velocity.dy) >= minSpeed, abs(velocity.dy) > abs(velocity.dx) * 0.8 else { return nil }
        let dir: CGFloat = velocity.dy > 0 ? 1 : -1
        if lastDir != 0, dir != lastDir { reversals.append(now) }
        lastDir = dir
        guard reversals.count >= 3 else { return nil }
        let strength = reversals.count
        reversals.removeAll()
        lastDir = 0
        return strength
    }

    mutating func reset() { self = ShakeGesture(minSpeed: minSpeed, window: window) }
}
