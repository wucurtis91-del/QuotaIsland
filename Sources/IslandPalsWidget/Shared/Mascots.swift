import SwiftUI
import WidgetKit

// 三只小伙伴的姿势点阵、道具和头顶小符号（来自方案3 v3/Pals.swift，站姿和主 App 的
// Sources/IslandPals/Mascot/Sprites.swift 一致）。四角星用 11×11 的小号（四根星芒各收一格），三只一样宽。
// 换造型只改这里的点阵和 PalsTheme.standard；上线时应和主 App 的 Sprites.swift 共用一份。

enum PalArt {
    // MARK: 色板（每家自己的 + 道具 / 符号共用的）
    // 每种墨水的 mono = 非全彩模式（桌面淡化、色调 / 透明样式）下的深浅：白色 × mono。
    // 分三档拉开：亮面 1.0、身体 0.74–0.86、暗面 0.44–0.50；眼睛和屏幕是 0（镂空，透出深色玻璃 = 黑）。

    static let crabInk: [Character: PxInk] = [
        "H": PxInk(0xF09B7D, mono: 1.0), "O": PxInk(0xD97757, mono: 0.86), "o": PxInk(0xB65B3E, mono: 0.50),
        "K": PxInk(0x161618, mono: 0),
    ]
    static let robotInk: [Character: PxInk] = [
        "B": PxInk(0x38A8FF, mono: 0.74), "L": PxInk(0x8CCBFF, mono: 1.0), "b": PxInk(0x216EC0, mono: 0.44),
        "V": PxInk(0x0E1522, mono: 0), "C": PxInk(0xCFF3FF, mono: 1.0), "c": PxInk(0x4F6B86, mono: 0.5),
        "A": PxInk(0x6CC0FF, mono: 1.0), "G": PxInk(0x7C8796, mono: 0.5), "R": PxInk(0xE24B4A, mono: 1.0),
    ]
    static let propInk: [Character: PxInk] = [
        "D": PxInk(0x3A3B40, mono: 0.3), "d": PxInk(0x5D5E66, mono: 0.45), "M": PxInk(0x7FE3CF, mono: 1.0),
        "g": PxInk(0x9A9A96, mono: 0.6), "P": PxInk(0xF3EEE3, mono: 0.95), "I": PxInk(0x6B665C, mono: 0.35),
        "N": PxInk(0xB07A55, mono: 0.6), "Y": PxInk(0xF2C14E, mono: 0.9), "E": PxInk(0xE88E8E, mono: 0.75),
        "T": PxInk(0x333333, mono: 0.4), "B": PxInk(0x378ADD, mono: 0.8), "b": PxInk(0x8CC8FF, alpha: 0.32, mono: 0.25),
        "U": PxInk(0xFAC775, mono: 1.0), "A": PxInk(0x19C37D, mono: 0.9),
        "Z": PxInk(0xFFFFFF, alpha: 0.9, mono: 0.95), "z": PxInk(0xFFFFFF, alpha: 0.55, mono: 0.6),
        "S": PxInk(0x8FC8FF, mono: 0.9), "s": PxInk(0xC9E6FF, mono: 1.0),
        "q": PxInk(0xFFFFFF, alpha: 0.85, mono: 0.85),
    ]

    static func g(_ rows: [String], _ ink: [Character: PxInk]) -> PxGrid { PxGridMake.make(rows, ink) }

    // MARK: Claude 小螃蟹（11×8）

    static let claudeLook = PalLook(
        id: "claude", name: "Claude", accent: 0xD97757,
        poses: [
            .stand: g(["..OHHHHHO..", "..OKOOOKO..", "..OKOOOKO..", "HOOOOOOOOOH",
                       "..OOOOOOO..", "..oOOOOOo..", "..O.O.O.O..", "..o.O.O.o.."], crabInk),
            // 干活：右钳抬起来伸向道具
            .work: g(["..OHHHHHO.H", "..OKOOOKO.O", "..OKOOOKOO.", "HOOOOOOOO..",
                      "..OOOOOOO..", "..oOOOOOo..", "..O.O.O.O..", "..o.O.O.o.."], crabInk),
            // 打盹：趴低一格，腿收起来，眼睛眯成两道
            .nap: g(["..OHHHHHO..", "..OOOOOOO..", "..OKKOKKO..", "HOOOOOOOOOH",
                     "..oOOOOOo..", "..o.o.o.o.."], crabInk),
            // 累了：眼皮耷拉，钳子垂下来
            .tired: g(["..OHHHHHO..", "..OoOOOoO..", "..OKOOOKO..", "..OOOOOOO..",
                       ".OOOOOOOOO.", "H.oOOOOOo.H", "..O.O.O.O..", "..o.O.O.o.."], crabInk),
            // 用完了：整只摊平在地上
            .exhausted: g(["..OHHHHHO..", "..OKKOKKO..", "HOOOOOOOOOH", "o.o.ooo.o.o"], crabInk),
        ],
        hover: [:], zzzAt: (10, 3), sweatAt: (10, 2))

    // MARK: Codex 蓝色终端小机器人（11×10，强调色 #38A8FF）

    static let codexLook = PalLook(
        id: "codex", name: "Codex", accent: 0x38A8FF,
        poses: [
            .stand: g([".....A.....", ".....G.....", ".BLLLLLLLB.", ".BVVVVVVVB.", ".BVCVVVVVB.",
                       ".BVVCVVVVB.", ".BVCVCCCVB.", ".bBBBBBBBb.", "..BbBBBbB..", "...G...G..."], robotInk),
            .work: g([".....A.....", ".....G.....", ".BLLLLLLLB.", ".BVVVVVVVB.", ".BVCVVVVVB.",
                      ".BVVCVVVVB.", ".BVCVCCCVB.", ".bBBBBBBBb.", "..BbBBBbBG.", "...G...G..."], robotInk),
            .nap: g([".....c.....", ".....G.....", ".BLLLLLLLB.", ".BVVVVVVVB.", ".BVVVVVVVB.",
                     ".BVccVccVB.", ".BVVVVVVVB.", ".bBBBBBBBb.", "..BbBBBbB.."], robotInk),
            .tired: g([".....Gc....", ".....G.....", ".BLLLLLLLB.", ".BVVVVVVVB.", ".BVcVVVcVB.",
                       ".BVVVVVVVB.", ".bBBBBBBBb.", "..BbBBBbB..", "...G...G..."], robotInk),
            .exhausted: g([".....Gc....", ".BLLLLLLLB.", ".BVVVVVVVB.", ".BVRVVVVVB.", ".BVVVVVVVB.",
                           ".bBBBBBBBb.", "..GBBBBBG..", "..G.bcbG..."], robotInk),
        ],
        hover: [:], zzzAt: (10, 4), sweatAt: (10, 4))

    // MARK: Antigravity 四角星（11×11，程序生成，和主 App 同一个公式，四根星芒各收短一格）

    enum StarEyes { case open, right, half, closed }

    static func star(eyes: StarEyes = .open, dim: Double = 1) -> PxGrid {
        let rows = 13
        let stops: [(Double, Double, Double)] = [(66, 133, 244), (155, 114, 203), (217, 101, 112)]
        func grad(_ t: Double, hi: Bool) -> PxInk {
            let c = max(0, min(1, t))
            let s = c < 0.5 ? 0 : 1
            let k = c < 0.5 ? c * 2 : (c - 0.5) * 2
            let a = stops[s], b = stops[s + 1]
            let boost = hi ? 28.0 : 0.0
            return PxInk(r: min(255, a.0 + (b.0 - a.0) * k + boost) * dim,
                         g: min(255, a.1 + (b.1 - a.1) * k + boost) * dim,
                         b: min(255, a.2 + (b.2 - a.2) * k + boost) * dim,
                         // 黑白灰版：左上亮、右下暗的一道渐变（和彩色版的渐变同向），累了 / 用完了整体再暗一档。
                         mono: (hi ? 1.0 : 0.96 - 0.42 * c) * dim)
        }
        var g: PxGrid = []
        for y in 0..<rows {
            var row: [PxInk?] = []
            for x in 0..<13 {
                let dx = abs(Double(x) - 6.0) / 6.2
                let dy = abs(Double(y) - 6.0) / 6.2
                if pow(dx, 0.64) + pow(dy, 0.64) <= 1.0 {
                    let hi = (x == 6 && (y == 3 || y == 4)) || (y == 6 && x == 4)
                    row.append(grad((Double(x) + Double(y)) / 24.0, hi: hi))
                } else {
                    row.append(nil)
                }
            }
            g.append(row)
        }
        let eye = PxInk(0x161628, mono: 0)
        let cheek = PxInk(r: 246 * dim, g: 174 * dim, b: 192 * dim, mono: 0.62 * dim)
        let m = 6
        switch eyes {
        case .open:
            g[m - 1][5] = eye; g[m - 1][7] = eye; g[m][5] = eye; g[m][7] = eye
            g[m + 1][4] = cheek; g[m + 1][8] = cheek
        case .right:
            g[m - 1][6] = eye; g[m - 1][8] = eye; g[m][6] = eye; g[m][8] = eye
            g[m + 1][5] = cheek; g[m + 1][9] = cheek
        case .half:
            g[m][5] = eye; g[m][7] = eye
            g[m + 1][4] = cheek; g[m + 1][8] = cheek
        case .closed:
            g[m][4] = eye; g[m][5] = eye; g[m][7] = eye; g[m][8] = eye
        }
        // 收成 11×11
        return g[1..<12].map { Array($0[1..<12]) }
    }

    static let antigravityLook = PalLook(
        id: "antigravity", name: "Antigravity", accent: 0x9B72CB,
        poses: [
            .stand: star(),
            .work: star(eyes: .right),
            .nap: star(eyes: .closed),
            .tired: star(eyes: .half, dim: 0.86),
            // 用完了：不飘了，掉下来半截扎进地里，颜色也暗了
            .exhausted: Array(star(eyes: .closed, dim: 0.72).prefix(8)),
        ],
        hover: [.stand: 1, .work: 1], zzzAt: (11, 7), sweatAt: (9, 3))

    // MARK: 道具（站在地面上，画在小伙伴右边）

    static let props: [PalProp: PxGrid] = [
        .laptop: g([".DDDDDD.", ".DMMM.D.", ".DM.MMD.", ".DMM..D.", ".DDDDDD.", "gggggggg"], propInk),
        .book: g(["PPPPNPPPP", "PIIPNPIIP", "PPPPNPPPP", "PIIPNPIPP", "PPPPNPPPP"], propInk),
        // 「写文件」：竖长的一页纸，右上角折角，三行长短不一的字（每行只有一道，不成对，免得读成两只眼睛），
        // 一支铅笔斜靠在右边、笔尖落在纸上。只在没有人拿着笔时用（额度 / Token 小组件）；
        // 小伙伴手里已经举着笔时用 paperPlain（PalPersona），画面上不会出现两支笔。
        .paper: g(["PPPP....E", "PPPPg..Y.", "PIIPggY..", "PPPPPT...", "PIIIIP...", "PPPPPP...", "PIIIPP...", "PPPPPP..."], propInk),
        .magnifier: g([".ggg...", "gbbbg..", "gbbbg..", "gbbbg..", ".ggg...", "....N..", ".....N."], propInk),
        .browser: g(["ddddddddd", "DDDDDDDDD", "DgggggDDD", "DDDDDDDDD", "DggggDDDD", "DDDDDDDDD", "DBBBDDDDD", "DDDDDDDDD"], propInk),
        .clipboard: g(["..gg..", "NNNNNN", "NPPPPN", "NAPIIN", "NPPPPN", "NAPIIN", "NPPPPN", "NgPIIN", "NNNNNN"], propInk),
        .wrench: g(["U......", "..g.g..", "..ggg..", "...g...", "...g...", "...g...", "...g..."], propInk),
        .dots: g(["....qq", "....qq", "..q...", "q....."], propInk),
        // 「等你回话」：白色对话气泡（红色只留给告急）
        .bubble: g([".qqqqq.", "qq.q.qq", "qqqqqqq", ".qqqqq.", ".q....."], propInk),
    ]

    /// 不带笔的纸（6×8）：小伙伴手里已经举着笔时用。
    static let paperPlain = g(["PPPP..", "PPPPg.", "PIIPgg", "PPPPPP", "PIIIIP", "PPPPPP", "PIIIPP", "PPPPPP"], propInk)

    /// 打盹：右上一个 5×5 的大 Z，左下一个淡一点的 4×5 小 z；两个的斜笔都是连续 3 格，缩到 2pt 一格也读得出是 Z。
    static let zzz = g([".....ZZZZZ", "........Z.", ".......Z..", "......Z...", ".....ZZZZZ",
                        "zzzz......", "...z......", "..z.......", ".z........", "zzzz......"], propInk)
    /// 窄地方：只放一个 5×5 的大 Z。
    static let zzzCompact = g(["ZZZZZ", "...Z.", "..Z..", ".Z...", "ZZZZZ"], propInk)
    static let sweat = g([".s", "SS", "SS"], propInk)
    static let sparkle = g([".U....", "UUU...", ".U..U.", "...UUU", "....U."], propInk)
}

// MARK: - 道具（按此刻的动作）

enum PalProp: Hashable {
    case none, dots, laptop, book, paper, magnifier, browser, clipboard, wrench, minis, bubble

    init(activity: String?) {
        switch activity ?? "" {
        case "thinking": self = .dots
        case "typing": self = .laptop
        case "reading": self = .book
        case "writing": self = .paper
        case "searching": self = .magnifier
        case "browsing": self = .browser
        case "planning": self = .clipboard
        case "tinkering": self = .wrench
        case "subagent": self = .minis
        case "waiting": self = .bubble
        default: self = .none
        }
    }
}

// MARK: - 一只小伙伴此刻的样子（姿势 + 道具 + 头顶符号）

struct PalState: Hashable {
    var pose: PalPose
    var prop: PalProp = .none
    var zzz = false
    var sweat = false
    var sparkle = false
}
