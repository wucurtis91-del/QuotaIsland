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
    // 第二批
    /// S4 小火箭（和岛上同一个，放大到舞台）、金币、头顶一排今天捡的金币（最多 5 枚）。
    case rocket(flame: Bool)
    case coin
    case coinRow(Int)
    /// S18 一张纸：0 空白正面、1 翻过来、2 盖了章、3 折起来；章是谁家的样子。
    case paper(AgentKind, Int)
    /// S18 认领时亮出最近那份交付文件的类型。
    case fileIcon(OutputKind)
    /// S23 一摞纸（高度 1…4）、压好的小方块。
    case stack(Int)
    case cube(AgentKind)
    /// S14 脚边的潮水（宽几格、第几帧）、螃蟹垫脚的石头、四角星的倒影水纹。
    case water(Int, Int)
    case stone
    case ripple
    /// S16 小分身（第几帧）和它抱回来的东西。
    case clone(AgentKind, Int)
    case cargo(AgentKind)
    /// S3 纸条（翘起来 = 展开）。
    case note(AgentKind, open: Bool)
    /// S9 抛接的球；S25 递过去的一颗电。
    case ball(AgentKind)
    case spark(AgentKind)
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

        case .rocket(let flame):
            var rows = ["..R..", ".RRR.", ".WWW.", ".WBW.", ".WWW.", ".WWW.", "RWWWR", "R...R"]
            rows += flame ? [".YOY.", ".YOY.", "..Y.."] : [".YOY.", "..O..", "....."]
            return (rows, ["R": 0xE24B4A, "W": 0xF2F2F0, "B": 0x378ADD, "Y": 0xF2C14E, "O": 0xEF7A2F])

        case .coin:
            return ([".GGG.", "GYYYG", "GYWYG", "GYYYG", ".GGG."], ["G": 0xBA7517, "Y": 0xF2C14E, "W": 0xFFF1C2])

        case .coinRow(let n):
            let k = max(1, min(5, n))
            var r0 = "", r1 = "", r2 = "", r3 = ""
            for i in 0..<k {
                if i > 0 { r0 += "."; r1 += "."; r2 += "."; r3 += "." }
                r0 += ".GG."; r1 += "GYWG"; r2 += "GYYG"; r3 += ".GG."
            }
            return ([r0, r1, r2, r3], ["G": 0xBA7517, "Y": 0xF2C14E, "W": 0xFFF1C2])

        case .paper(let agent, let stage):
            let P: [Character: UInt32] = ["E": 0x9A9A96, "W": 0xF5F3EC, "w": 0xDAD7CC, "M": tones(agent).lit, "m": tones(agent).dim]
            switch stage {
            case 0: return (["EEEEEEE", "EWWWWWE", "EWWWWWE", "EWWWWWE", "EWWWWWE", "EWWWWWE", "EEEEEEE"], P)
            case 1: return (["EEEEEEE", "EwwwwwE", "EwwwwwE", "EwwwwwE", "EwwwwwE", "EwwwwwE", "EEEEEEE"], P)
            case 2:
                let mark: [String]
                switch agent {
                case .claude: mark = ["M.M", ".M.", "M.M"]        // 蟹钳印
                case .codex: mark = ["MMM", "MmM", "MMM"]         // 方章
                case .antigravity: mark = [".M.", "MmM", ".M."]   // 四角星水印
                }
                return (["EEEEEEE", "EWWWWWE", "EWWWWWE", "EW" + mark[0] + "E", "EW" + mark[1] + "E", "EW" + mark[2] + "E", "EEEEEEE"], P)
            default: return (["EEEEE", "EWWWE", "EWMWE", "EEEEE"], P)
            }

        case .fileIcon(let kind):
            switch kind {
            case .image:
                return (["EEEEEEE", "EBBBBYE", "EBBBBBE", "EBGBBBE", "EGGGBGE", "EGGGGGE", "EEEEEEE"],
                        ["E": 0x9A9A96, "B": 0x8FC8FF, "Y": 0xFAC775, "G": 0x5DCAA5])
            case .document:
                return (["EEEEE..", "EWWWWE.", "EWLLWWE", "EWWWWWE", "EWLLLWE", "EWWWWWE", "EEEEEEE"],
                        ["E": 0x9A9A96, "W": 0xF5F3EC, "L": 0x8A8880])
            case .code:
                return (["EEEEEEE", "EKKKKKE", "EKGKKKE", "EKKGKKE", "EKGKGGE", "EKKKKKE", "EEEEEEE"],
                        ["E": 0x9A9A96, "K": 0x1B1D24, "G": 0x5DCAA5])
            }

        case .stack(let h):
            let n = max(1, min(4, h))
            var rows: [String] = []
            for i in 0..<n { rows.append(i % 2 == 0 ? "WWWWWW" : ".wwwwW") }
            rows.append("EEEEEE")
            return (rows, ["W": 0xF5F3EC, "w": 0xDAD7CC, "E": 0x9A9A96])

        case .cube(let agent):
            let t = tones(agent)
            return (["LLL", "LDL", "DDD"], ["L": t.lit, "D": t.dim])

        case .water(let width, let frame):
            let w = max(3, width)
            var top = "", body = ""
            for i in 0..<w {
                top += (i + frame) % 4 == 0 ? "W" : ((i + frame) % 4 == 2 ? "." : "B")
                body += "b"
            }
            return ([top, body], ["W": 0xDCEBFF, "B": 0x8FC8FF, "b": 0x378ADD])

        case .stone:
            return ([".GGGG.", "GGGGGG", "dGGGGd"], ["G": 0x9A9A96, "d": 0x5D5E66])

        case .ripple:
            return (["L.LLL.L", ".LLLLL."], ["L": 0xB7A6F4])

        case .clone(let agent, let frame):
            switch agent {
            case .claude:    // 小螃蟹
                return (frame % 2 == 0 ? ["H...H", "OKOKO", ".o.o."] : ["H...H", "OKOKO", "o...o"],
                        ["H": 0xF09B7D, "O": 0xD97757, "K": 0x161618, "o": 0xB65B3E])
            case .codex:     // 小方块无人机
                return (frame % 2 == 0 ? ["T.T.T", ".BBB.", ".BLB."] : [".T.T.", ".BBB.", ".BLB."],
                        ["T": 0x93D6FF, "B": 0x38A8FF, "L": 0xFFFFFF])
            case .antigravity: // 小星芒
                return (frame % 2 == 0 ? [".Y.", "YWY", ".Y."] : ["Y.Y", ".W.", "Y.Y"], ["Y": 0xB7A6F4, "W": 0xFFFFFF])
            }

        case .cargo(let agent):
            switch agent {
            case .claude: return ([".pp.", "pPPp", "PPPP"], ["p": 0xED93B1, "P": 0xF3EEE3])          // 贝壳
            case .codex: return (["BBBB", "BLLB", "BBBB", "BDDB"], ["B": 0x1A6FD6, "L": 0xFFFFFF, "D": 0x0A1426]) // 磁盘
            case .antigravity: return (["..Y", ".YW", "YWY"], ["Y": 0xFAC775, "W": 0xFFFFFF])     // 一只角
            }

        case .note(let agent, let open):
            let t = tones(agent)
            if open {
                return (["EEEEEEE", "EWWWWWE", "EWWWWME", "EWMWMWE", "EWWMWWE", "EEEEEEE"],
                        ["E": 0x9A9A96, "W": 0xF5F3EC, "M": t.lit])
            }
            return (["EEEEE", "EWWWE", "EWMWE", "EEEEE"], ["E": 0x9A9A96, "W": 0xF5F3EC, "M": t.lit])

        case .ball(let agent):
            switch agent {
            case .claude: return (["GG.", "GGG"], ["G": 0x9A9A96])
            case .codex: return (["BBB", "BLB", "BDB"], ["B": 0x1A6FD6, "L": 0xFFFFFF, "D": 0x0A1426])
            case .antigravity: return ([".Y.", "YWY", ".Y."], ["Y": 0xFAC775, "W": 0xFFFFFF])
            }

        case .spark(let agent):
            switch agent {
            case .claude: return ([".O.", "OYO", ".O."], ["O": 0xEF7A2F, "Y": 0xFAC775])
            case .codex: return (["C.C.C"], ["C": 0x5CE1E6])
            case .antigravity: return (["..W..", ".WYW.", "WYYYW", ".WYW.", "..W.."], ["W": 0xFFFFFF, "Y": 0xB7A6F4])
            }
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
