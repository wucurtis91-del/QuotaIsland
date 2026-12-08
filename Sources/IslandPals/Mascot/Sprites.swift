import SwiftUI

typealias PixelGrid = [[Color?]]

func hex(_ v: UInt32, _ a: Double = 1) -> Color {
    Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
          blue: Double(v & 0xFF) / 255, opacity: a)
}

/// 三只官方风格像素吉祥物（代码绘制，零外部图片依赖）：
/// - Claude：官方暖橙像素小螃蟹
/// - Codex：官方像素小机器人
/// - 反重力 / Gemini：官方四角星像素风（蓝→紫→粉渐变）
/// 每只三帧：[0] 站立，[1] 迈步，[2] 眨眼。
enum Sprites {
    static let palette: [Character: Color] = [
        "H": hex(0xF09B7D),   // Claude 蟹壳高光
        "O": hex(0xD97757),   // Claude 官方暖橙
        "o": hex(0xB65B3E),   // 橙色阴影
        "K": hex(0x161618),   // 眼睛深黑
        "L": hex(0xFFFFFF),   // 机身顶光纯白
        "W": hex(0xECECE8),   // 机器人主体白
        "w": hex(0xC5C6C2),   // 白色阴影
        "V": hex(0x1E2026),   // 面罩深黑
        "C": hex(0x72F2D6),   // 机器人荧光眼
        "A": hex(0x19C37D),   // Codex 官方绿天线灯
        "G": hex(0x8E9096),   // 金属灰
    ]

    static func grid(_ rows: [String]) -> PixelGrid {
        rows.map { $0.map { $0 == "." ? nil : palette[$0] } }
    }

    // Claude：官方像素小螃蟹（11x8，带顶光与立体阴影）
    static let crab = [
        "..OHHHHHO..",
        "..OKOOOKO..",
        "..OKOOOKO..",
        "HOOOOOOOOOH",
        "..OOOOOOO..",
        "..oOOOOOo..",
        "..O.O.O.O..",
        "..o.O.O.o..",
    ]
    static let crabFrames: [PixelGrid] = [
        grid(crab),
        grid(Array(crab.prefix(7)) + ["..O...O...."]),
        grid([crab[0], "..OOOOOOO..", "..OKOOOKO.."] + Array(crab.dropFirst(3))),
    ]

    // Codex：官方像素小机器人（11x10，顶灯天线 + 深色面罩 + 青绿双瞳）
    static let robot = [
        ".....A.....",
        ".....G.....",
        ".WLLLLLLLW.",
        ".WVVVVVVVW.",
        ".WVCVVVCVW.",
        ".WVVVVVVVW.",
        ".wWWWWWWWw.",
        "...WWWWW...",
        "..GWwAwWG..",
        "...G...G...",
    ]
    static let robotFrames: [PixelGrid] = [
        grid(robot),
        grid(Array(robot.prefix(9)) + ["....G.G...."]),
        grid(Array(robot.prefix(4)) + [".WVVVVVVVW."] + Array(robot.dropFirst(5))),
    ]

    // 反重力 / Gemini：官方四角星像素风（13x13，更锐利的四角星芒 + 官方蓝紫粉渐变）
    static func star(blink: Bool) -> PixelGrid {
        let stops: [(Double, Double, Double)] = [(66, 133, 244), (155, 114, 203), (217, 101, 112)]
        func grad(_ t: Double, highlight: Bool) -> Color {
            let clamped = max(0, min(1, t))
            let s = clamped < 0.5 ? 0 : 1
            let k = clamped < 0.5 ? clamped * 2 : (clamped - 0.5) * 2
            let a = stops[s], b = stops[s + 1]
            let boost = highlight ? 28.0 : 0.0
            return Color(
                red: min(255, a.0 + (b.0 - a.0) * k + boost) / 255,
                green: min(255, a.1 + (b.1 - a.1) * k + boost) / 255,
                blue: min(255, a.2 + (b.2 - a.2) * k + boost) / 255
            )
        }
        var g: PixelGrid = []
        for y in 0..<13 {
            var row: [Color?] = []
            for x in 0..<13 {
                let dx = abs(Double(x) - 6.0) / 6.2
                let dy = abs(Double(y) - 6.0) / 6.2
                // 0.64 幂次让四角更接近官方 Gemini 锐利星形
                let val = pow(dx, 0.64) + pow(dy, 0.64)
                if val <= 1.0 {
                    let isCoreHighlight = (x == 6 && (y == 3 || y == 4)) || (y == 6 && x == 4)
                    row.append(grad(Double(x + y) / 24.0, highlight: isCoreHighlight))
                } else {
                    row.append(nil)
                }
            }
            g.append(row)
        }
        let eye = hex(0x161628)
        g[6][5] = eye; g[6][7] = eye
        if !blink { g[5][5] = eye; g[5][7] = eye }
        g[7][4] = hex(0xF6AEC0); g[7][8] = hex(0xF6AEC0)
        return g
    }
    static let starFrames: [PixelGrid] = [star(blink: false), star(blink: false), star(blink: true)]

    static func frames(_ a: AgentKind) -> [PixelGrid] {
        MascotPacks.loadOnce()
        if let packed = MascotPacks.standFrames(a) { return packed }
        switch a {
        case .claude: return crabFrames
        case .codex: return robotFrames
        case .antigravity: return starFrames
        }
    }

    static func size(_ a: AgentKind) -> (w: Int, h: Int) {
        let g = frames(a)[0]
        return (g[0].count, g.count)
    }
}
