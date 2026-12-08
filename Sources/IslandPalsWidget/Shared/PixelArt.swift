import SwiftUI
import WidgetKit
import CoreGraphics

// 点阵 → 位图。吉祥物（连同道具和头顶符号）拼成一张点阵，再直接生成「一格 = 1 像素」的 CGImage，
// 用 Image(...).interpolation(.none) 按整数倍放大。不用 Canvas：只有 Image 能在强调模式下声明保留原色
// （macOS 15 起的 widgetAccentedRenderingMode(.fullColor)）。

enum PixelArtSupport {
    /// 非全彩模式下要不要把彩色位图原样交给系统。一律不要：
    /// macOS 27 桌面小组件淡化时（强调模式、玻璃底），即使位图声明了 widgetAccentedRenderingMode(.fullColor)，
    /// 系统也只按不透明度把它整块涂白，眼睛和明暗全部糊掉（2026-12-08 实测）。
    /// 所以非全彩模式统一画「黑白灰版」：白色 × 每种墨水自己的 mono 深浅，眼睛镂空。
    static var osKeepsColor: Bool { false }
}

private struct PixelArtKeepsColorKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    /// nil = 按系统版本决定（线上一律 nil）。渲染台用 false 模拟 macOS 14：强调模式下位图也被统一着色。
    var pixelArtKeepsColor: Bool? {
        get { self[PixelArtKeepsColorKey.self] }
        set { self[PixelArtKeepsColorKey.self] = newValue }
    }
}

enum PixelArt {
    /// 拼一张：精灵站在地面上（点阵底边 = 地面），右边放道具，头顶放 zzz / 汗滴 / 闪光。
    /// compact：窄地方用。zzz 只画一个 5×5 的大 Z，压住头顶右上角两格，比身体只多占 3 格宽
    /// （PalFigure.slotCols 按这个留槽位，名字列就能对齐）。
    static func compose(_ look: PalLook, _ st: PalState, prop showProp: Bool, compact: Bool = false) -> PxGrid {
        let s = look.grid(st.pose)
        guard let w0 = s.first?.count else { return [] }
        let h = s.count
        let hv = look.hover[st.pose] ?? 0
        // 以精灵左上角为原点（y 向下），地面在 y = h + hv。
        var items: [(PxGrid, Int, Int)] = [(s, 0, 0)]
        let ground = h + hv
        if st.zzz, compact {
            items.append((PalArt.zzzCompact, w0 - 2, min(look.zzzAt.y, h) - PalArt.zzzCompact.count - 3))
        } else if st.zzz {
            items.append((PalArt.zzz, look.zzzAt.x, look.zzzAt.y - PalArt.zzz.count))
        } else if st.sweat {
            items.append((PalArt.sweat, look.sweatAt.x, look.sweatAt.y - PalArt.sweat.count))
        }
        if st.sparkle {
            items.append((PalArt.sparkle, w0, 5 - PalArt.sparkle.count))
        }
        if showProp {
            let px = w0 + 1
            switch st.prop {
            case .none: break
            case .minis:
                let mini = downsample(look.grid(.stand))
                let mw = mini.first?.count ?? 0
                items.append((mini, px, ground - hv - mini.count))
                items.append((mini, px + mw + 1, ground - hv - mini.count - 1))
            default:
                if let p = PalArt.props[st.prop] {
                    var y = ground - hv - p.count
                    if st.prop == .dots || st.prop == .bubble { y = -1 }          // 浮在头的右上方
                    if st.prop == .magnifier || st.prop == .wrench { y -= 1 }
                    items.append((p, px, y))
                }
            }
        }
        let minY = min(0, items.map { $0.2 }.min() ?? 0)
        let maxX = items.map { $0.1 + ($0.0.first?.count ?? 0) }.max() ?? w0
        let rows = ground - minY
        var out = PxGrid(repeating: [PxInk?](repeating: nil, count: maxX), count: rows)
        for (g, x, y) in items {
            for (r, row) in g.enumerated() {
                for (c, ink) in row.enumerated() {
                    guard let ink else { continue }
                    let yy = y + r - minY, xx = x + c
                    if yy >= 0, yy < rows, xx >= 0, xx < maxX { out[yy][xx] = ink }
                }
            }
        }
        // 精灵自己最后再画一遍，保证不被道具盖住
        for (r, row) in s.enumerated() {
            for (c, ink) in row.enumerated() where ink != nil {
                out[r - minY][c] = ink
            }
        }
        return out
    }

    /// 隔一格取一格：子代理「小跟班」用。
    static func downsample(_ g: PxGrid) -> PxGrid {
        stride(from: 0, to: g.count, by: 2).map { r in
            stride(from: 0, to: g[r].count, by: 2).map { g[r][$0] }
        }
    }

    /// 一格 = 1 像素的位图。mono = true 时用每种墨水的「非全彩不透明度」画白色（眼睛等镂空）。
    static func image(_ g: PxGrid, mono: Bool) -> CGImage? {
        let h = g.count
        guard h > 0, let w = g.first?.count, w > 0 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for (y, row) in g.enumerated() {
            for (x, ink) in row.enumerated() {
                guard let ink else { continue }
                let a = mono ? ink.mono : ink.alpha
                guard a > 0.001 else { continue }
                let i = (y * w + x) * 4
                let (r, gg, b) = mono ? (1.0, 1.0, 1.0) : (ink.r, ink.g, ink.b)
                px[i] = UInt8((r * a * 255).rounded())
                px[i + 1] = UInt8((gg * a * 255).rounded())
                px[i + 2] = UInt8((b * a * 255).rounded())
                px[i + 3] = UInt8((a * 255).rounded())
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// 一只小伙伴（含道具和头顶符号）。视图的底边就是它脚下的地面。一格 = unit 点（2 或 3）。
struct PalFigure: View {
    let agent: String
    let state: PalState
    var unit: CGFloat = 3
    var showProp: Bool = true
    var compact: Bool = false
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.pixelArtKeepsColor) private var keepOverride
    @Environment(\.palsTheme) private var theme

    /// 精灵本身（不含道具、符号）的宽度，排版时给它留位置用。
    static func bodyWidth(_ look: PalLook, unit: CGFloat) -> CGFloat { CGFloat(look.cols) * unit }
    /// 不带道具的固定槽位宽（格）：三只里最宽的身体 + 头顶符号（compact 的 Z / 汗滴）多出来的 3 格。
    /// 几只上下排成一列时（额度小号三家）用它，吉祥物有没有 zzz、汗滴，右边的名字都从同一条竖线开始。
    static func slotCols(_ theme: PalsTheme, ids: [String]) -> Int {
        (ids.map { theme.look($0).cols }.max() ?? 11) + 3
    }

    var body: some View {
        let mono = mode != .fullColor
        // 仅在 .accented 且 macOS 15+ 时允许位图保色；.vibrant 与 macOS 14 一律画单色镂空剪影（眼睛透明）。
        let keep = (mode == .accented) && (keepOverride ?? PixelArtSupport.osKeepsColor)
        let flat = mono && !keep
        // 黑白灰版也画道具：道具的每种墨水都配了 mono 深浅（屏幕亮、外壳暗），读得出在干什么。
        let grid = PixelArt.compose(theme.look(agent), state, prop: showProp, compact: compact)
        let w = max(1, CGFloat(grid.first?.count ?? 0) * unit)
        let h = max(1, CGFloat(grid.count) * unit)
        Group {
            if let cg = PixelArt.image(grid, mono: flat) {
                let img = Image(decorative: cg, scale: 1).interpolation(.none).resizable()
                if keep, #available(macOS 15.0, *) {
                    img.widgetAccentedRenderingMode(.fullColor).widgetAccentable()
                } else {
                    img.widgetAccentable()
                }
            }
        }
        .frame(width: w, height: h)
        .accessibilityHidden(true)
    }
}
