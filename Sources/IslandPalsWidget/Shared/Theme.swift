import SwiftUI
import WidgetKit

// 主题与配色表：所有颜色、每家吉祥物的点阵都只从这里来。
//
// 换造型 / 换强调色（比如 Codex 改成蓝色终端小机器人、强调色从绿改蓝）只需要改 `PalsTheme.standard`
// 里那一家的 PalLook：小组件里的进度条、表格色块、吉祥物、空状态全部跟着变，界面代码里没有写死任何一家的颜色。
// 界面代码只能通过 `PalsStyle`（按渲染模式算好的颜色）和 `PalsTheme.look(_:)` 取色。

// MARK: - 一种墨水：全彩时的颜色 + 非全彩（强调 / 单色）模式下的不透明度

struct PxInk: Hashable {
    let rgb: UInt32
    let alpha: Double
    /// 非全彩模式下的不透明度。0 = 镂空（比如眼睛），被系统统一着色后五官仍看得出来。
    let mono: Double

    init(_ rgb: UInt32, alpha: Double = 1, mono: Double) {
        self.rgb = rgb; self.alpha = alpha; self.mono = mono
    }
    init(r: Double, g: Double, b: Double, mono: Double) {
        func c(_ v: Double) -> UInt32 { UInt32(max(0, min(255, v.rounded()))) }
        rgb = (c(r) << 16) | (c(g) << 8) | c(b); alpha = 1; self.mono = mono
    }
    var r: Double { Double((rgb >> 16) & 0xFF) / 255 }
    var g: Double { Double((rgb >> 8) & 0xFF) / 255 }
    var b: Double { Double(rgb & 0xFF) / 255 }
    var color: Color { Color(red: r, green: g, blue: b, opacity: alpha) }
}

typealias PxGrid = [[PxInk?]]

enum PxGridMake {
    static func make(_ rows: [String], _ table: [Character: PxInk]) -> PxGrid {
        rows.map { $0.map { $0 == "." ? nil : table[$0] } }
    }
}

func palsRGB(_ v: UInt32, _ a: Double = 1) -> Color {
    Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
          blue: Double(v & 0xFF) / 255, opacity: a)
}

// MARK: - 一家的造型

enum PalPose: Hashable, CaseIterable { case stand, work, nap, tired, exhausted }

struct PalLook {
    let id: String                 // "claude" | "codex" | "antigravity"
    let name: String               // 界面上的名字（快照里的 displayName 是本地化过的，比如「反重力」，这里统一用英文名）
    let accent: UInt32             // 强调色：进度条、表格色块
    let poses: [PalPose: PxGrid]   // 每个姿势一张点阵（一格 = 1 像素，由界面按 2~3pt 一格放大）
    /// 离地高度（格）：四角星会飘（反重力）。
    let hover: [PalPose: Int]
    /// zzz / 汗滴左下角相对精灵左上角的位置（格）。
    let zzzAt: (x: Int, y: Int)
    let sweatAt: (x: Int, y: Int)

    func grid(_ p: PalPose) -> PxGrid { poses[p] ?? poses[.stand] ?? [] }
    var accentColor: Color { palsRGB(accent) }
    /// 站姿点阵的宽、高（格），排版用。
    var cols: Int { grid(.stand).first?.count ?? 11 }

    /// 同样的身形和姿势，颜色按亮度换成灰（眼睛等镂空不变）。
    func neutralized(id: String, accent: UInt32) -> PalLook {
        func gray(_ g: PxGrid) -> PxGrid {
            g.map { row in row.map { ink in
                guard let ink else { return nil }
                let y = 0.299 * ink.r + 0.587 * ink.g + 0.114 * ink.b
                let v = (0.35 + 0.65 * y) * 255
                return PxInk(r: v, g: v, b: v, mono: ink.mono)
            } }
        }
        var p: [PalPose: PxGrid] = [:]
        for (k, g) in poses { p[k] = gray(g) }
        return PalLook(id: id, name: name, accent: accent, poses: p, hover: hover, zzzAt: zzzAt, sweatAt: sweatAt)
    }
}

struct PalsTheme {
    var looks: [String: PalLook]
    /// 告急红（条和徽章）、告急文字红（深底上提亮一点）、刚重置的金、热力图色相。
    var red: UInt32 = 0xE24B4A
    var redText: UInt32 = 0xF2665F
    var gold: UInt32 = 0xFAC775
    var mint: UInt32 = 0x7CF6D9
    var heat: UInt32 = 0x7FE3CF

    /// 不认识的 agent（以后新增的）：借 Claude 的身形，但整只换成中性灰、强调色也是灰，
    /// 免得和真正的 Claude 撞脸；名字照快照写。
    var unknownAccent: UInt32 = 0xA3A7AE
    func look(_ id: String) -> PalLook {
        if let l = looks[id] { return l }
        return looks["claude"]!.neutralized(id: id, accent: unknownAccent)
    }

    static let standard = PalsTheme(looks: [
        "claude": PalArt.claudeLook,
        "codex": PalArt.codexLook,
        "antigravity": PalArt.antigravityLook,
    ])
}

private struct PalsThemeKey: EnvironmentKey {
    static let defaultValue = PalsTheme.standard
}

extension EnvironmentValues {
    /// 小组件里一律用 .standard；渲染台用它验证「换表就能全部跟着变」。
    var palsTheme: PalsTheme {
        get { self[PalsThemeKey.self] }
        set { self[PalsThemeKey.self] = newValue }
    }
}

// MARK: - 按渲染模式算好的颜色（界面代码只从这里取色）

/// 全彩：自家配色。强调 / 单色（系统拿掉背景、内容按不透明度统一着色）：全部变成白色的不同不透明度，
/// 层级靠深浅，不靠色相；告急另有形状（徽章、姿势），不只靠红色。
struct PalsStyle {
    let mono: Bool
    let theme: PalsTheme

    init(_ mode: WidgetRenderingMode, _ theme: PalsTheme) {
        mono = mode != .fullColor
        self.theme = theme
    }

    // 字：两级。标签 62% 白，数字纯白；名字 94%；更安静的说明 50%。非全彩模式下靠不透明度拉开层次（亮 1.0 / 次要 ~0.6 / 暗格 ~0.25）。
    var number: Color { .white }
    var name: Color { .white.opacity(0.94) }
    var sub: Color { .white.opacity(mono ? 0.65 : 0.62) }
    var faint: Color { .white.opacity(mono ? 0.55 : 0.50) }
    var hair: Color { .white.opacity(mono ? 0.25 : 0.11) }
    /// 进度条 / 柱图里「空」的格子。
    var off: Color { .white.opacity(mono ? 0.25 : 0.10) }

    func accent(_ agent: String) -> Color { mono ? .white : theme.look(agent).accentColor }
    /// 进度条颜色：告急时变红（非全彩模式下靠徽章和姿势区分）。
    func bar(_ agent: String, low: Bool) -> Color { mono ? .white : (low ? palsRGB(theme.red) : accent(agent)) }
    func numberColor(low: Bool) -> Color { (low && !mono) ? palsRGB(theme.redText) : number }
    var red: Color { mono ? .white : palsRGB(theme.red) }
    var gold: Color { mono ? .white : palsRGB(theme.gold) }
    var mint: Color { mono ? .white : palsRGB(theme.mint) }
    var heatHue: Color { mono ? .white : palsRGB(theme.heat) }
}
