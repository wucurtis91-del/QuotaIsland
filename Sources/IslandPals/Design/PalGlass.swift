import AppKit
import SwiftUI

// PalGlass：岛上小伙伴的液态玻璃设计系统。
// 三层：L0 面板底面（唯一的大玻璃）→ L1 内容卡（不是玻璃，是暗色凹槽）→ L2 控件（小玻璃，成组放进 GlassEffectContainer）。

// MARK: - 设计令牌

enum Pal {
    // 字：别处不直接写 .system(size:)。说明 11 / 标题 13 / 主数字 22（主窗口 26）/ 脚注 10。
    static func label(_ size: CGFloat = 11) -> Font { .system(size: size, weight: .medium) }
    static func hero(_ size: CGFloat = 22) -> Font {
        .system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
    }
    static func micro(_ size: CGFloat = 10) -> Font { .system(size: size, weight: .regular) }
    static func title(_ size: CGFloat = 13) -> Font { .system(size: size, weight: .semibold) }

    // 色：白只有四档，别的透明度一律不用。
    static let ink = Color.white
    static let ink2 = Color.white.opacity(0.64)
    static let ink3 = Color.white.opacity(0.50)
    static let line = Color.white.opacity(0.12)
    static let cellEmpty = Color.white.opacity(0.075)
    static let well = Color.black.opacity(0.26)
    static let alert = Color(red: 0.886, green: 0.294, blue: 0.290) // #E24B4A

    /// 「全部」筛选下的热力图与汇总强调色（薄荷绿 #7FE0C3）。
    static let allAccent = Color(red: 127.0 / 255.0, green: 224.0 / 255.0, blue: 195.0 / 255.0)

    /// 唯一强调色入口：单家读 Contracts.swift 里的 AgentKind.accent，「全部」取薄荷绿 #7FE0C3。
    static func accent(for agent: AgentKind?) -> Color {
        agent?.accent ?? allAccent
    }

    // 距与同心圆角
    static let panelPad: CGFloat = 10
    static let cardPad: CGFloat = 14
    static let gap: CGFloat = 10
    static let panelRadius: CGFloat = 30
    /// 同心圆角：卡片圆角 = 面板圆角 - 面板内边距 = 20。
    static var cardRadius: CGFloat { panelRadius - panelPad }
    static let windowCardRadius: CGFloat = 18

    /// 设置里的 glassOpacity（默认 0.62）映射到面板缓动黑渐变底部浓度（默认约 0.386）。
    static func shade(forGlassOpacity glassOpacity: Double) -> Double {
        max(0.15, min(0.80, 0.20 + glassOpacity * 0.30))
    }
}

// MARK: - 缓动遮罩（smootherstep，避免三段线性渐变那种「一条带子」）

enum PalShade {
    /// 角落摆放：整块面板从上到下 smootherstep 缓动。
    static func stops(top: Double, bottom: Double, steps: Int = 10) -> [Gradient.Stop] {
        (0...steps).map { i in
            let t = Double(i) / Double(steps)
            let e = t * t * t * (t * (6 * t - 15) + 10)
            return .init(color: Color.black.opacity(top + (bottom - top) * e), location: t)
        }
    }

    /// 贴刘海 / 开孔：顶上 solid 高度纯黑，再用 fade 长度缓动到 bottom，往下保持 bottom。
    static func notchStops(height: CGFloat, solid: CGFloat, fade: CGFloat, bottom: Double, steps: Int = 10) -> [Gradient.Stop] {
        guard height > 0 else { return [] }
        let a = Double(min(1, max(0, solid) / height))
        let b = Double(min(1, max(0, solid + fade) / height))
        var out: [Gradient.Stop] = [.init(color: .black, location: 0), .init(color: .black, location: a)]
        if b > a {
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                let e = t * t * t * (t * (6 * t - 15) + 10)
                out.append(.init(color: Color.black.opacity(1 + (bottom - 1) * e), location: a + (b - a) * t))
            }
        }
        if b < 1 {
            out.append(.init(color: Color.black.opacity(bottom), location: 1))
        }
        return out
    }
}

// MARK: - L0 面板底面

/// macOS 14 / 15 降级背景模糊（无原生 Liquid Glass 时使用）。
struct PalFallbackBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.state = .active
    }
}

struct PalPanelSurface<S: InsettableShape>: View {
    let shape: S
    var shade: Double = 0.38
    var topBlack: CGFloat = 0

    var body: some View {
        ZStack {
            if #available(macOS 26.0, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                PalFallbackBlur().clipShape(shape)
            }
            if topBlack > 0 {
                GeometryReader { g in
                    shape.fill(
                        LinearGradient(
                            stops: PalShade.notchStops(height: g.size.height, solid: topBlack, fade: 96, bottom: shade),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            } else {
                shape.fill(
                    LinearGradient(
                        stops: PalShade.stops(top: min(0.92, shade + 0.22), bottom: shade),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.30), Color.white.opacity(0.05), Color.white.opacity(0.12)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.5
            )
        }
        .allowsHitTesting(false)
    }
}

// MARK: - L1 内容卡（暗色凹槽，不是玻璃）

struct PalCard: ViewModifier {
    var radius: CGFloat = Pal.cardRadius
    var padding: CGFloat = Pal.cardPad

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .padding(padding)
            .background {
                ZStack {
                    shape.fill(Pal.well)
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.20), Color.white.opacity(0.03), Color.white.opacity(0.07)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.5
                    )
                }
            }
    }
}

extension View {
    func palCard(radius: CGFloat = Pal.cardRadius, padding: CGFloat = Pal.cardPad) -> some View {
        modifier(PalCard(radius: radius, padding: padding))
    }
}

/// 发丝线：永远正好 1 个物理像素宽。
struct PalHairline: View {
    enum Axis { case horizontal, vertical }
    var axis: Axis = .horizontal
    @Environment(\.displayScale) private var scale

    var body: some View {
        let w = 1 / max(1, scale)
        Rectangle()
            .fill(Pal.line)
            .frame(width: axis == .vertical ? w : nil, height: axis == .horizontal ? w : nil)
    }
}

// MARK: - L2 控件玻璃

/// 单个控件的玻璃底。macOS 26+ 用原生 glassEffect；macOS 14/15 降级成平涂。
/// 强调色只用于数据，控件背景统一只用亮度差区分选中与未选中。
struct PalControlGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var selected: Bool = false

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(glass, in: shape)
        } else {
            content.background {
                ZStack {
                    shape.fill(Color.white.opacity(selected ? 0.18 : 0.08))
                    shape.strokeBorder(Color.white.opacity(selected ? 0.30 : 0.12), lineWidth: 0.5)
                }
            }
        }
    }

    @available(macOS 26.0, *)
    private var glass: Glass {
        if selected {
            return .regular.tint(Color.white.opacity(0.34)).interactive()
        }
        return .clear.interactive()
    }
}

/// 一组控件玻璃共用一次采样：macOS 26+ 包进 GlassEffectContainer，老系统原样返回。
struct PalGlassGroup<Content: View>: View {
    var spacing: CGFloat = 6
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

/// 圆形玻璃按钮（刷新、图钉、设置、跳转、清理）。
struct PalRoundButton<Label: View>: View {
    var size: CGFloat = 26
    var selected: Bool = false
    var action: () -> Void = {}
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(PalControlGlass(shape: Circle(), selected: selected))
    }
}

/// 分段选择：暗色轨道 + 一片会滑动的玻璃镜片（同一个视图在动，不销毁重建）。
/// 不要把它放进 PalGlassGroup：GlassEffectContainer 会把镜片的玻璃提到标签文字上面，选中项的字会被盖住。
struct PalSegmented<Item: Hashable, Label: View>: View {
    let items: [Item]
    @Binding var selection: Item
    var hPad: CGFloat = 10
    var vPad: CGFloat = 5
    @ViewBuilder var label: (Item, Bool) -> Label
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                let on = item == selection
                label(item, on)
                    // 面板展开的过程中宽度还在变，文字不许被压成「…」
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, hPad)
                    .padding(.vertical, vPad)
                    .contentShape(Capsule())
                    .matchedGeometryEffect(id: item, in: ns, isSource: true)
                    .onTapGesture {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            selection = item
                        }
                    }
            }
        }
        .background {
            Color.clear
                .modifier(PalControlGlass(shape: Capsule(), selected: true))
                .matchedGeometryEffect(id: selection, in: ns, isSource: false)
                .keyframeAnimator(initialValue: CGFloat(1), trigger: selection) { view, s in
                    view.scaleEffect(x: s, y: 1 - (s - 1) * 0.5)
                } keyframes: { _ in
                    KeyframeTrack {
                        CubicKeyframe(1.12, duration: 0.10)
                        SpringKeyframe(1.0, duration: 0.36, spring: Spring(response: 0.30, dampingRatio: 0.62))
                    }
                }
        }
        .padding(3)
        .background {
            ZStack {
                Capsule().fill(Color.black.opacity(0.24))
                Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            }
        }
    }
}
