import AppKit
import SwiftUI
import QuartzCore

// MARK: - 真·原生 macOS 26/27 液态玻璃 (Liquid Glass) 表面组件（PalGlass L0 底面）

/// 持久化单一材质底面（绝不 if/else 销毁重建！从纯黑胶囊平滑融化进原生 macOS 26/27 Liquid Glass）。
/// 不染色的 .regular 玻璃 + 单独一层 smootherstep 缓动黑渐变（shade = 0.20 + glassOpacity * 0.30）+ 0.5pt 内描边。
struct PersistentIslandSurface<S: InsettableShape>: View {
    let shape: S
    let isExpanded: Bool
    let appearance: IslandAppearance
    let glassDarkness: Double
    let topBlackHeight: CGFloat
    let rimAccent: Color?

    var body: some View {
        let useGlass = appearance == .liquidGlass
        let shade = Pal.shade(forGlassOpacity: glassDarkness)
        ZStack {
            // 1. 底层：始终存在的原生 Liquid Glass（不染色）+ 独立缓动黑渐变，展开时 0 -> 1 丝滑显现
            if useGlass {
                ZStack {
                    if #available(macOS 26.0, *) {
                        Color.clear.glassEffect(.regular, in: shape)
                    } else {
                        PalFallbackBlur(material: .hudWindow).clipShape(shape)
                    }

                    if topBlackHeight > 0 {
                        // 贴刘海 / 开孔：顶上 contentTop 纯黑接住开孔，再用 96pt smootherstep 缓动到面板暗度。
                        GeometryReader { g in
                            shape.fill(
                                LinearGradient(
                                    stops: PalShade.notchStops(height: g.size.height, solid: topBlackHeight, fade: 96, bottom: shade),
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        }
                    } else {
                        // 角落摆放或脱离系统岛：整块面板上深下浅 smootherstep 缓动。
                        shape.fill(
                            LinearGradient(
                                stops: PalShade.stops(top: min(0.92, shade + 0.22), bottom: shade),
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
                .opacity(isExpanded ? 1 : 0)
            }

            // 2. 纯黑 OLED 胶囊层：收起时 100% 纯黑融入开孔；展开且开液态玻璃时淡出
            shape
                .fill(Color.black)
                .opacity((isExpanded && useGlass) ? 0 : 1)

            // 3. 0.5pt 内描边高光：渐变层 + 描边蒙版（避免形变期间每帧在 CPU 光栅化渐变描边）
            let accentOn = rimAccent != nil && isExpanded
            let accent = rimAccent ?? .white
            LinearGradient(
                colors: accentOn
                    ? [accent.opacity(0.85), Color.white.opacity(0.28), accent.opacity(0.55)]
                    : [
                        Color.white.opacity(isExpanded ? (useGlass ? 0.30 : 0.18) : 0.22),
                        Color.white.opacity(isExpanded ? (useGlass ? 0.05 : 0.05) : 0.05),
                        Color.white.opacity(isExpanded ? (useGlass ? 0.12 : 0.08) : 0.06)
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .mask(shape.strokeBorder(lineWidth: accentOn ? 1.0 : 0.5))
        }
        .allowsHitTesting(false)
        .clipShape(shape)
        .shadow(
            color: (rimAccent ?? Color.black).opacity(isExpanded ? (rimAccent != nil ? 0.28 : 0.42) : 0.18),
            radius: isExpanded ? 22 : 6,
            x: 0,
            y: isExpanded ? 12 : 2
        )
    }
}

/// 液态玻璃独立卡片底面（供设置页预览使用）。
struct LiquidGlassSurface<S: InsettableShape>: View {
    let shape: S
    let appearance: IslandAppearance
    let glassDarkness: Double
    let topBlackHeight: CGFloat
    var rimAccent: Color? = nil

    var body: some View {
        PersistentIslandSurface(
            shape: shape,
            isExpanded: true,
            appearance: appearance,
            glassDarkness: glassDarkness,
            topBlackHeight: topBlackHeight,
            rimAccent: rimAccent
        )
    }
}

/// 老款 Mac 刘海形状：贴着屏幕顶边，上面两个角往外翻；实现 InsettableShape 以支持 0.5pt 内描边。
struct NotchShape: InsettableShape {
    var radius: CGFloat
    var fillet: CGFloat = 7
    var insetAmount: CGFloat = 0

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func inset(by amount: CGFloat) -> NotchShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let ins = insetAmount
        let r = CGRect(
            x: rect.minX + ins,
            y: rect.minY + ins,
            width: max(0, rect.width - 2 * ins),
            height: max(0, rect.height - 2 * ins)
        )
        var p = Path()
        let f = fillet
        let rr = max(0, min(radius - ins, r.height / 2, r.width / 2))
        p.move(to: CGPoint(x: r.minX - f, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + f), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - rr))
        p.addQuadCurve(to: CGPoint(x: r.minX + rr, y: r.maxY), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - rr, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY - rr), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + f))
        p.addQuadCurve(to: CGPoint(x: r.maxX + f, y: r.minY), control: CGPoint(x: r.maxX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - 主岛视图（单一容器连续弹性形变，丝滑过渡）

struct IslandView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var model: IslandModel
    @ObservedObject var monitor = MonitorHub.shared
    @ObservedObject var settings = Settings.shared
    @State private var prevMode: IslandMode = .hidden

    /// Coucou 同款非对称动画曲线：打开用弹性呼吸弹簧，收回用利落贝塞尔曲线（零回弹、强衔接）
    static let openSpring = Animation.spring(response: 0.48, dampingFraction: 0.74)
    static let closeEase  = Animation.timingCurve(0.45, 0, 0.2, 1, duration: 0.32)

    var body: some View {
        let L = model.layout(store: store, monitor: monitor)
        let panelSize = IslandLayout.panelSize(for: L.placement)
        let isHidden = L.mode == .hidden
        let isExpanded = L.mode == .peek || L.mode == .expanded || L.mode == .reply
        let rim = activeRimAccent(L)
        let shrinking = L.mode < prevMode
        let morphAnim = shrinking ? Self.closeEase : Self.openSpring

        let mainContainer = ZStack(alignment: .top) {
            islandSurface(L, isExpanded: isExpanded, rim: rim)
                .frame(width: L.rect.width, height: L.rect.height)

            islandBody(L)
                .frame(width: L.rect.width, height: L.rect.height, alignment: .top)
                .modifier(IslandClip(style: L.style, radius: L.radius))
        }
        .frame(width: L.rect.width, height: L.rect.height, alignment: .top)
        .opacity(isHidden ? 0 : 1)
        .allowsHitTesting(!isHidden)

        ZStack(alignment: .topLeading) {
            if L.usesAnchoredAlignment {
                // Coucou 同款固定锚点：仅动画化宽高与圆角，绝无左右 1px 抖动！
                mainContainer
                    .padding(.top, L.placement.isBottom ? 0 : L.topPadding)
                    .frame(width: panelSize.width, height: panelSize.height, alignment: L.placement.swiftUIAlignment)
                    .offset(x: L.anchorOffsetX)
            } else {
                mainContainer
                    .offset(x: L.rect.minX, y: L.rect.minY)
            }

            if let b = L.bubble, L.mode == .compact {
                bubble(size: b.size)
                    .frame(width: b.width, height: b.height)
                    .offset(x: b.minX, y: b.minY)
                    .transition(.scale(scale: 0.25, anchor: b.midX < L.rect.midX ? .trailing : .leading).combined(with: .opacity))
            }

            if let notice = store.jumpNotice, model.presented {
                jumpNoticeOverlay(notice, layout: L, panelSize: panelSize)
                    .transition(.opacity.combined(with: .move(edge: L.placement.isBottom ? .bottom : .top)))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: panelSize.width, height: panelSize.height, alignment: .topLeading)
        .animation(morphAnim, value: L)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.peekTab)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: store.jumpNotice)
        .onChange(of: L.mode) { _, newVal in prevMode = newVal }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func jumpNoticeOverlay(_ notice: JumpNotice, layout L: IslandLayout, panelSize: CGSize) -> some View {
        let pill = HStack(spacing: 6) {
            PixelIcon(
                rows: notice.isFailure ? PixelGlyph.bang : PixelGlyph.jump,
                px: 1.2,
                color: notice.isFailure ? Pal.alert : Pal.ink
            )
            Text(notice.text)
                .font(Pal.label())
                .foregroundStyle(Pal.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.84))
                .overlay(
                    Capsule()
                        .strokeBorder(
                            notice.isFailure ? Pal.alert.opacity(0.55) : Color.white.opacity(0.18),
                            lineWidth: 0.5
                        )
                )
        )
        .shadow(color: Color.black.opacity(0.32), radius: 10, x: 0, y: 4)

        if L.usesAnchoredAlignment {
            if L.placement.isBottom {
                let bottomGap = (L.mode == .hidden ? 10 : (panelSize.height - L.rect.minY) + 8)
                pill
                    .padding(.bottom, bottomGap)
                    .frame(width: panelSize.width, height: panelSize.height, alignment: L.placement.swiftUIAlignment)
            } else {
                let topGap = (L.mode == .hidden ? max(L.topPadding + 4, L.rect.maxY + 8) : L.rect.maxY + 8)
                pill
                    .padding(.top, topGap)
                    .frame(width: panelSize.width, height: panelSize.height, alignment: L.placement.swiftUIAlignment)
            }
        } else {
            let cx = min(max(130, L.rect.midX), panelSize.width - 130)
            let cy = min(panelSize.height - 20, L.rect.maxY + 20)
            pill.position(x: cx, y: cy)
        }
    }

    @ViewBuilder
    private func islandSurface(_ L: IslandLayout, isExpanded: Bool, rim: Color?) -> some View {
        if L.style == .notch && !L.placement.isCorner {
            PersistentIslandSurface(
                shape: NotchShape(radius: L.radius),
                isExpanded: isExpanded,
                appearance: settings.appearance,
                glassDarkness: settings.glassOpacity,
                topBlackHeight: L.contentTop,
                rimAccent: rim
            )
        } else {
            let blackTop: CGFloat = {
                if L.placement.isCorner || L.detachedBelowSystem { return 0 }
                return model.geo.hasCutout ? CGFloat(settings.pillHeight) : 0
            }()
            PersistentIslandSurface(
                shape: RoundedRectangle(cornerRadius: L.radius, style: .continuous),
                isExpanded: isExpanded,
                appearance: settings.appearance,
                glassDarkness: settings.glassOpacity,
                topBlackHeight: blackTop,
                rimAccent: rim
            )
        }
    }

    private struct IslandClip: ViewModifier {
        let style: IslandStyle
        let radius: CGFloat
        func body(content: Content) -> some View {
            if style == .notch {
                content.clipShape(NotchShape(radius: radius))
            } else {
                content.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private func islandBody(_ L: IslandLayout) -> some View {
        let hasSessions = !store.visibleSessions.isEmpty
        let keepTopPillBar = hasSessions && !L.detachedBelowSystem && (L.mode == .peek || L.mode == .reply)
            && (L.placement.isCorner || L.style == .island)

        ZStack(alignment: .top) {
            // 持久化顶部活体吉祥物条：从收起态展开到偷看/回复态时，同一只像素小动物稳稳留在顶部不闪断！
            if L.mode == .compact || keepTopPillBar {
                let barH: CGFloat = L.placement.isCorner ? 38 : CGFloat(settings.pillHeight)
                // 展开任务 / 用量面板时：吉祥物落到分段开关的上沿，并且画在面板内容之上，
                // 选中镜片的玻璃从它脚下滑过，不再把它盖住。
                let perch: CGFloat? = L.mode == .peek ? L.contentTop + Pal.panelPad + 0.5 : nil
                CompactHeaderBar(store: store, monitor: monitor, layout: L, isExpanded: L.mode != .compact,
                                 barH: barH, perchY: perch)
                    .frame(width: L.rect.width, height: barH, alignment: .top)
                    .transition(.identity)
                    .zIndex(2)
            }

            switch L.mode {
            case .hidden, .compact:
                EmptyView()
            case .expanded:
                if let b = store.displayedBurst {
                    BurstView(burst: b, mood: monitor.mood(for: b.agent)) {
                        store.jumpToBurst(b)
                    }
                    .frame(width: max(360, L.rect.width), alignment: .topLeading)
                    .padding(.top, L.contentTop)
                    .id(b.id)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.95, anchor: .top)),
                        removal: .identity
                    ))
                }
            case .peek:
                PeekContainerView(store: store, monitor: monitor, model: model)
                    .frame(width: max(380, L.rect.width), alignment: .topLeading)
                    .padding(.top, L.contentTop)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                        removal: .identity
                    ))
            case .reply:
                if let req = store.pendingRequest {
                    QuickReplyView(request: req, store: store, mood: monitor.mood(for: req.agent))
                        .frame(width: max(380, L.rect.width), alignment: .topLeading)
                        .padding(.top, L.contentTop)
                        .id(req.id)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.95, anchor: .top)),
                            removal: .identity
                        ))
                }
            }
        }
    }

    private func activeRimAccent(_ L: IslandLayout) -> Color? {
        if L.mode == .reply { return MascotRenderer.red }
        if L.mode == .expanded, let b = store.displayedBurst {
            switch b.kind {
            case .waiting, .error: return MascotRenderer.red
            case .done, .archived, .restored, .deleted, .stopped, .compacting, .push: return b.agent.accent
            default: return nil
            }
        }
        return nil
    }

    private func bubble(size: CGSize) -> some View {
        let list = store.visibleSessions
        return ZStack {
            Circle().fill(Color.black)
            LinearGradient(
                colors: [Color.white.opacity(0.24), Color.white.opacity(0.05)],
                startPoint: .top,
                endPoint: .bottom
            )
            .mask(Circle().stroke(lineWidth: 0.65))
            if list.count >= 2 {
                let s = list[1]
                PixelStage(label: "bubble") { P, sz, now in
                    StageScenes.bubble(P, size: sz, now: now, session: s, mood: monitor.mood(for: s.agent))
                }
                .clipShape(Circle())
                if list.count > 2 {
                    Text("+\(list.count - 2)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 3.5)
                        .background(Capsule().fill(Color(white: 0.25)))
                        .offset(x: size.width * 0.34, y: size.height * 0.34)
                }
            }
        }
    }
}

// MARK: - 持久化顶部活体吉祥物条（收起态与展开态无缝衔接，绝不销毁重建）

struct CompactHeaderBar: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var monitor: MonitorHub
    @ObservedObject var settings = Settings.shared
    let layout: IslandLayout
    let isExpanded: Bool
    /// 药丸的高度。舞台视图比它高一截，吉祥物才能落到面板里。
    let barH: CGFloat
    /// 面板展开时吉祥物的脚线（顶栏坐标，点）：分段开关的上沿。nil = 站在药丸里。
    var perchY: CGFloat? = nil
    @State private var perchEase = PerchEase()

    var body: some View {
        let sessions = store.visibleSessions
        let single = layout.style == .island || layout.placement.isCorner
        let barH = barH
        let perchY = perchY
        let ease = perchEase
        let tight = layout.tight && !isExpanded
        HStack(alignment: .top, spacing: 0) {
            // 左耳：实时像素吉祥物舞台（60fps PixelStage，不触发 SwiftUI 整树排版）
            PixelStage(label: "stage", active: !sessions.isEmpty) { P, size, now, rects in
                let y = ease.step(to: perchY ?? StageScenes.restBaseY(barH: barH), now: now)
                rects = StageScenes.compact(P, size: size, now: now, store: store, monitor: monitor, single: single,
                                            barH: barH, baseY: y)
            }
            .frame(width: isExpanded ? 110 : tight ? layout.cut.minX - layout.rect.minX + 5 : max(68, layout.leftZone.upperBound - layout.leftZone.lowerBound + 12),
                   height: barH + 24, alignment: .top)

            Spacer(minLength: tight ? 0 : 8)

            // 右耳：主题色迷你律动条（等你确认时切珊瑚红脉动感叹号）+ 实时计时
            if tight {
                tightEar(sessions.first)
                    .frame(width: layout.rect.maxX - layout.cut.maxX, height: barH)
            } else if let first = sessions.first {
                HStack(spacing: 6) {
                    if store.quietCompletions > 0 {
                        Circle().fill(Pal.allAccent).frame(width:5,height:5)
                    }
                    ActivityPulseIndicator(color: first.agent.accent, waiting: first.waiting)
                    if layout.style == .notch && !layout.placement.isCorner && sessions.count > 1 {
                        Text("\(sessions.count)").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundColor(.white.opacity(0.72))
                    }
                    if first.waiting {
                        Text(L("等你", "Wait"))
                            .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundColor(Color(red: 1, green: 0.52, blue: 0.48))
                            .lineLimit(1)
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { tl in
                            Text(clockText(tl.date.timeIntervalSince(first.startedAt)))
                                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundColor(.white.opacity(0.92))
                                .lineLimit(1)
                        }
                    }
                }
                .frame(height: barH)
                .padding(.trailing, isExpanded ? 14 : 12)
            } else if store.quietCompletions > 0 {
                HStack(spacing:5) {
                    Circle().fill(Pal.allAccent).frame(width:6,height:6)
                    Text(L("\(store.quietCompletions) 件完成","\(store.quietCompletions) done"))
                        .font(Pal.label(11.5)).foregroundStyle(Pal.ink2)
                }.frame(height:barH).padding(.trailing,12)
            }
        }
        // 坐在分段开关上时往右挪一点，避开胶囊左端的圆角
        // 窄胶囊里舞台自带的 10pt 留白太多，往回收 5pt，吉祥物正好站在圆角和开孔之间
        .padding(.leading, isExpanded ? (perchY != nil ? 18 : 8) : (tight ? -5 : 4))
        .frame(height: barH, alignment: .top)
        .allowsHitTesting(false)
    }

    /// 窄胶囊的右耳：等你确认时是红色感叹号，平时是短计时。有没看过的完成时，上方多一个小圆点。
    @ViewBuilder
    private func tightEar(_ first: PalSession?) -> some View {
        let font = Font.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit()
        if let first, first.waiting {
            ActivityPulseIndicator(color: first.agent.accent, waiting: true)
        } else if let first {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                Text(shortClockText(tl.date.timeIntervalSince(first.startedAt)))
                    .font(font)
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .overlay(alignment: .top) {
                if store.quietCompletions > 0 {
                    Circle().fill(Pal.allAccent).frame(width: 4, height: 4).offset(y: -6)
                }
            }
        } else if store.quietCompletions > 0 {
            HStack(spacing: 3) {
                Circle().fill(Pal.allAccent).frame(width: 5, height: 5)
                Text("\(store.quietCompletions)").font(font).foregroundStyle(Pal.ink2)
            }
        }
    }
}

/// Apple 灵动岛风格 3 根极细主题色律动条（纯 CoreAnimation 渲染服务器动画，App 进程每帧零开销；等你确认时切换为珊瑚红脉动徽章）。
struct ActivityPulseIndicator: View {
    let color: Color
    let waiting: Bool

    var body: some View {
        PulseBarsCA(color: waiting ? MascotRenderer.red : color, waiting: waiting)
            .frame(width: waiting ? 14 : 11, height: waiting ? 14 : 11)
    }
}

/// 纯 CoreAnimation 律动条：动画交给渲染服务器（WindowServer）跑，避免 SwiftUI repeatForever 触发整树重排。
struct PulseBarsCA: NSViewRepresentable {
    let color: Color
    let waiting: Bool

    final class V: NSView {
        private var bars: [CALayer] = []
        private var halo = CALayer()
        private var dot = CALayer()
        private var mark = CATextLayer()
        private var color: Color = .white
        private var waiting = false

        func update(color newColor: Color, waiting newWaiting: Bool) {
            guard newColor != color || newWaiting != waiting else { return }
            color = newColor
            waiting = newWaiting
            rebuild()
        }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
            rebuild()
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            place()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
                bars.removeAll()
            } else {
                rebuild()
            }
        }

        private func rebuild() {
            guard let root = layer, window != nil else { return }
            root.sublayers?.forEach { $0.removeFromSuperlayer() }
            bars.removeAll()
            let cgColor = PixelColors.cg(color)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if waiting {
                halo = CALayer()
                halo.backgroundColor = cgColor
                halo.opacity = 0.10
                dot = CALayer()
                dot.backgroundColor = cgColor
                mark = CATextLayer()
                mark.string = "!"
                let base = NSFont.systemFont(ofSize: 7.5, weight: .heavy)
                mark.font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 7.5) } ?? base
                mark.fontSize = 7.5
                mark.alignmentMode = .center
                mark.foregroundColor = NSColor.white.cgColor
                mark.contentsScale = window?.backingScaleFactor ?? 2
                root.addSublayer(halo)
                root.addSublayer(dot)
                root.addSublayer(mark)
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 0.10
                a.toValue = 0.35
                a.duration = 0.65
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                a.isRemovedOnCompletion = false
                halo.add(a, forKey: "pulse")
            } else {
                let specs: [(CGFloat, CGFloat, Double, Double)] = [
                    (0.34, 0.92, 0.52, 0.0),
                    (0.45, 1.00, 0.64, 0.14),
                    (0.30, 0.84, 0.58, 0.28)
                ]
                for sp in specs {
                    let b = CALayer()
                    b.backgroundColor = cgColor
                    b.cornerRadius = 1.1
                    root.addSublayer(b)
                    bars.append(b)
                    let a = CABasicAnimation(keyPath: "transform.scale.y")
                    a.fromValue = sp.0
                    a.toValue = sp.1
                    a.duration = sp.2
                    a.autoreverses = true
                    a.repeatCount = .infinity
                    a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    a.beginTime = b.convertTime(CACurrentMediaTime(), from: nil) + sp.3
                    a.fillMode = .backwards
                    a.isRemovedOnCompletion = false
                    b.add(a, forKey: "pulse")
                }
            }
            place()
            CATransaction.commit()
        }

        private func place() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let h = bounds.height, w = bounds.width
            if waiting {
                halo.frame = CGRect(x: (w - 14) / 2, y: (h - 14) / 2, width: 14, height: 14)
                halo.cornerRadius = 7
                dot.frame = CGRect(x: (w - 11) / 2, y: (h - 11) / 2, width: 11, height: 11)
                dot.cornerRadius = 5.5
                mark.frame = CGRect(x: (w - 11) / 2, y: (h - 10) / 2, width: 11, height: 10)
            } else {
                for (i, b) in bars.enumerated() {
                    b.bounds = CGRect(x: 0, y: 0, width: 2.2, height: 11)
                    b.position = CGPoint(x: 1.1 + CGFloat(i) * 4.2 + (w - 10.6) / 2, y: h / 2)
                }
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> V {
        let v = V(frame: .zero)
        v.update(color: color, waiting: waiting)
        return v
    }

    func updateNSView(_ v: V, context: Context) {
        v.update(color: color, waiting: waiting)
    }
}

struct QuotaRing: View {
    var percent: Double
    var color: Color
    var lineWidth: CGFloat = 2.0
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.16), lineWidth: lineWidth)
            Circle().trim(from: 0, to: max(0.02, min(1, percent / 100)))
                .stroke(percent < 20 ? MascotRenderer.red : color,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

// MARK: - 完成态 / 事件展开动画（修复布局裁切与双涟漪冲击波）

struct BurstView: View {
    let burst: Burst
    let mood: PalMood
    let onTap: () -> Void
    @ObservedObject var settings = Settings.shared
    @State private var isHovered = false

    private var canJump: Bool { burst.canJump }

    var body: some View {
        Button(action: { if canJump { onTap() } }) {
            HStack(alignment: .center, spacing: 14) {
                PixelStage(label: "burst") { P, size, now in
                    StageScenes.burst(P, burst: burst, size: size, now: now, mood: mood)
                }
                .frame(width: burst.kind == .hello ? 152 : 134, height: 88)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if [.archived, .restored, .deleted, .stopped, .compacting, .push].contains(burst.kind) {
                            let symbol: String = [.archived:"archivebox.fill", .restored:"tray.and.arrow.up.fill",
                                .deleted:"trash.fill", .stopped:"stop.circle.fill", .compacting:"arrow.down.right.and.arrow.up.left",
                                .push:"arrow.up.circle.fill"][burst.kind] ?? "circle"
                            Image(systemName: symbol)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(burst.agent.accent)
                        } else if burst.kind == .done {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundColor(MascotRenderer.green)
                        } else if burst.kind == .error || burst.kind == .waiting {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(MascotRenderer.red)
                        }
                        Text(burst.title)
                            .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                    }
                    Text(burst.subtitle)
                        .font(.system(size: 12.5))
                        .foregroundColor(.white.opacity(0.72))
                        .lineLimit(2)
                    if canJump {
                        HStack(spacing: 8) {
                            if !burst.optionsPreview.isEmpty {
                                Text(burst.optionsPreview.joined(separator: " · "))
                                    .font(Pal.micro(10))
                                    .foregroundStyle(Pal.ink3)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 4)
                            }
                            HStack(spacing: 3) {
                                Text(burst.jumpLabel ?? L("点卡片跳回原会话", "Click to jump to session"))
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .font(Pal.label(10.5))
                            .foregroundStyle(isHovered ? Pal.ink : burst.agent.accent.opacity(0.9))
                            .fixedSize()
                        }
                        .padding(.top, 1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color.white.opacity(canJump && isHovered ? 0.06 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in isHovered = over }
        // 用 overlay + CAAnimation 承载中心扩散冲击波，不撑大布局也不占用 SwiftUI 主线程动画循环。
        .overlay {
            if burst.kind == .done {
                BurstShockwaveCA(burstID: burst.id, accent: burst.agent.accent)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// 完成态双涟漪 + 径向柔光冲击波（纯 CoreAnimation，播放完保持透明不再重绘）。
private struct BurstShockwaveCA: NSViewRepresentable {
    let burstID: UUID
    let accent: Color

    final class V: NSView {
        var burstID: UUID = UUID() { didSet { if burstID != oldValue { animatedID = nil; startIfReady() } } }
        var accent: Color = .white
        private var animatedID: UUID?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            startIfReady()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            } else {
                startIfReady()
            }
        }

        private func startIfReady() {
            guard let root = layer, window != nil,
                  bounds.width > 1, bounds.height > 1,
                  animatedID != burstID else { return }
            animatedID = burstID
            root.sublayers?.forEach { $0.removeFromSuperlayer() }

            let d = max(bounds.width, bounds.height)
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let ringD = d * 0.55
            let easeOut = CAMediaTimingFunction(name: .easeOut)

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            // 第一圈：渐变描边涟漪（0.20 -> 2.2，opacity 0.72 -> 0，1.05s）
            let g1 = CAGradientLayer()
            g1.colors = [
                PixelColors.cg(accent.opacity(0.85)),
                PixelColors.cg(Color.white.opacity(0.65)),
                PixelColors.cg(MascotRenderer.green.opacity(0.65))
            ]
            g1.startPoint = CGPoint(x: 0, y: 0)
            g1.endPoint = CGPoint(x: 1, y: 1)
            let pad1: CGFloat = 2.2
            g1.bounds = CGRect(x: 0, y: 0, width: ringD + pad1 * 2, height: ringD + pad1 * 2)
            g1.position = center
            let mask1 = CAShapeLayer()
            mask1.frame = g1.bounds
            mask1.path = CGPath(ellipseIn: CGRect(x: pad1, y: pad1, width: ringD, height: ringD), transform: nil)
            mask1.fillColor = nil
            mask1.strokeColor = CGColor(gray: 1, alpha: 1)
            mask1.lineWidth = 2.2
            g1.mask = mask1
            g1.opacity = 0
            g1.transform = CATransform3DMakeScale(2.2, 2.2, 1)
            root.addSublayer(g1)

            // 第二圈：强调色细环（0.15 -> 2.4，opacity 0.50 -> 0，1.35s，延迟 0.14s）
            let w2 = CAShapeLayer()
            let pad2: CGFloat = 1.4
            w2.bounds = CGRect(x: 0, y: 0, width: ringD + pad2 * 2, height: ringD + pad2 * 2)
            w2.position = center
            w2.path = CGPath(ellipseIn: CGRect(x: pad2, y: pad2, width: ringD, height: ringD), transform: nil)
            w2.fillColor = nil
            w2.strokeColor = PixelColors.cg(accent.opacity(0.55))
            w2.lineWidth = 1.4
            w2.opacity = 0
            w2.transform = CATransform3DMakeScale(2.4, 2.4, 1)
            root.addSublayer(w2)

            // 中心径向柔光（0.20*1.15 -> 2.2*1.15，opacity 0.72 -> 0，1.05s）
            let glow = CAGradientLayer()
            glow.type = .radial
            glow.colors = [PixelColors.cg(accent.opacity(0.24)), PixelColors.cg(accent.opacity(0.0))]
            glow.startPoint = CGPoint(x: 0.5, y: 0.5)
            glow.endPoint = CGPoint(x: 1.0, y: 1.0)
            let glowD = d * 0.90
            glow.bounds = CGRect(x: 0, y: 0, width: glowD, height: glowD)
            glow.position = center
            glow.opacity = 0
            glow.transform = CATransform3DMakeScale(2.2 * 1.15, 2.2 * 1.15, 1)
            root.addSublayer(glow)

            let anim1 = Self.waveGroup(scaleFrom: 0.20, scaleTo: 2.2, opacityFrom: 0.72, duration: 1.05, delay: 0, layer: g1, timing: easeOut)
            g1.add(anim1, forKey: "wave1")

            let anim2 = Self.waveGroup(scaleFrom: 0.15, scaleTo: 2.4, opacityFrom: 0.50, duration: 1.35, delay: 0.14, layer: w2, timing: easeOut)
            w2.add(anim2, forKey: "wave2")

            let animGlow = Self.waveGroup(scaleFrom: 0.20 * 1.15, scaleTo: 2.2 * 1.15, opacityFrom: 0.72, duration: 1.05, delay: 0, layer: glow, timing: easeOut)
            glow.add(animGlow, forKey: "glow")

            CATransaction.commit()
        }

        private static func waveGroup(scaleFrom: CGFloat, scaleTo: CGFloat, opacityFrom: Float,
                                      duration: CFTimeInterval, delay: CFTimeInterval,
                                      layer: CALayer, timing: CAMediaTimingFunction) -> CAAnimationGroup {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = scaleFrom
            scale.toValue = scaleTo
            let op = CABasicAnimation(keyPath: "opacity")
            op.fromValue = opacityFrom
            op.toValue = Float(0)
            let group = CAAnimationGroup()
            group.animations = [scale, op]
            group.duration = duration
            group.timingFunction = timing
            if delay > 0 {
                group.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
                group.fillMode = .backwards
            }
            return group
        }
    }

    func makeNSView(context: Context) -> V {
        let v = V(frame: .zero)
        v.accent = accent
        v.burstID = burstID
        return v
    }

    func updateNSView(_ v: V, context: Context) {
        v.accent = accent
        v.burstID = burstID
    }
}

// MARK: - 鼠标滑过展开态：PalGlass 顶部「任务 | 用量」分段选择 + 控件组

struct PeekContainerView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var monitor: MonitorHub
    @ObservedObject var model: IslandModel
    @ObservedObject var settings = Settings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var leavingKeys: Set<String> = []
    @State private var clearingRecords: Set<FinishedRecordID> = []
    private var clearingAll: Bool { !clearingRecords.isEmpty }
    @State private var clearAllTrashOpen = false
    @State private var clearAllWorkItems: [DispatchWorkItem] = []
    /// 齿轮每点一次转 90°（像素图标转 90° 后仍然对齐像素格），一次性动作。
    @State private var gearTurn: Double = 0

    private var morphAnim: Animation {
        reduceMotion ? .easeOut(duration: 0.18) : IslandView.openSpring
    }

    var body: some View {
        let finishedCount = model.peekTab == .tasks ? store.clearableFinished.count : 0
        let showsClearAll = finishedCount > 0
        // 齿轮左边的「活动槽位」（任务页放全部清除，用量页放刷新）：出现时从齿轮左缘长出来，消失时收回齿轮。
        // 这一排是右对齐的，所以槽位里的按钮怎么进出，齿轮和图钉的位置都不动，不会点错。
        let slotTransition: AnyTransition = reduceMotion
            ? .opacity
            : .scale(scale: 0.35, anchor: .trailing).combined(with: .opacity)
        let footerCols = (model.peekTab == .tasks && settings.showPeekQuotaBar) ? model.footerColumns(for: monitor) : []
        let hasTasksFooter = !footerCols.isEmpty
        VStack(alignment: .leading, spacing: Pal.gap) {
            // 顶部控件行：分段开关不进 GlassEffectContainer（容器会把选中镜片的玻璃提到文字上面，把字盖住）；
            // 只有右边的全部清除/刷新/齿轮/图钉共用一个容器。
            Group {
                HStack(spacing: 6) {
                    PalSegmented(items: PeekTab.allCases, selection: $model.peekTab) { t, on in
                        HStack(spacing: 5) {
                            Text(t.label)
                                .font(Pal.label(11.5))
                                .foregroundStyle(on ? Pal.ink : Pal.ink2)
                            if t == .tasks && !settings.privateDisplay &&
                                (!store.visibleBriefing.isEmpty || !store.collisions.isEmpty || model.visibleTeams(store).contains(where: { $0.needsAttention })) {
                                Circle().fill(Pal.allAccent).frame(width:5,height:5)
                            }
                            if t == .tasks && !store.visibleSessions.isEmpty {
                                Text("\(store.visibleSessions.count)")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(on ? Pal.ink : Pal.ink2)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    PalGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        if showsClearAll {
                            Button(action: startClearAllFinished) {
                                HStack(spacing: 4) {
                                    PixelIcon(
                                        rows: clearAllTrashOpen ? PixelGlyph.trashOpen : PixelGlyph.trash,
                                        px: 1.4,
                                        color: Pal.ink2
                                    )
                                    Text("\(finishedCount)")
                                        .font(Pal.label(11).monospacedDigit())
                                        .foregroundStyle(Pal.ink2)
                                        .contentTransition(reduceMotion ? .identity : .numericText())
                                }
                                .padding(.horizontal, 9)
                                .frame(height: 28)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(clearingAll)
                            .modifier(PalControlGlass(shape: Capsule(), selected: false))
                            .accessibilityLabel(L("清除全部已完成记录", "Clear all finished records"))
                            .help(L("清除全部已完成记录，包括离开简报中的完成项", "Clear all finished records, including away completions"))
                            .transition(slotTransition)
                        }

                        if model.peekTab == .usage {
                            PalRoundButton(size: 28) {
                                MonitorModule.refreshNow()
                                TokenAnalyticsStore.shared.refreshNow()
                            } label: {
                                PixelIcon(rows: PixelGlyph.refresh, px: 1.5, color: Pal.ink2)
                            }
                            .help(L("刷新额度与 Token 统计", "Refresh quotas & token stats"))
                            .transition(slotTransition)
                        }

                        // 齿轮：一键打开偏好设置窗口（两个标签页都显示，排在图钉左边）
                        PalRoundButton(size: 28) {
                            if reduceMotion {
                                gearTurn += 90
                            } else {
                                withAnimation(PalMotion.morph) { gearTurn += 90 }
                            }
                            (NSApp.delegate as? AppDelegate)?.openMainWindow()
                        } label: {
                            PixelIcon(rows: PixelGlyph.gear, px: 1.5, color: Pal.ink2)
                                .rotationEffect(.degrees(gearTurn))
                        }
                        .help(L("偏好设置", "Settings"))

                        PalRoundButton(size: 28, selected: model.pinned) {
                            model.pinned.toggle()
                            if !model.pinned { model.peek = false }
                        } label: {
                            PixelIcon(rows: PixelGlyph.pin, px: 1.5, color: model.pinned ? Pal.ink : Pal.ink2)
                        }
                        .help(model.pinned ? L("取消固定", "Unpin") : L("固定展开", "Pin open"))
                    }
                    // 槽位进出、切标签页、已完成数量变化（胶囊变宽）都用同一条曲线，和面板自身的伸缩同步
                    .animation(morphAnim, value: showsClearAll)
                    .animation(morphAnim, value: model.peekTab)
                    .animation(morphAnim, value: finishedCount)
                    }
                }
            }

            if model.peekTab == .tasks {
                PeekTasksView(store: store, monitor: monitor, model: model, leavingKeys: leavingKeys)
                    .task(id:settings.privateDisplay) {
                        // No background watcher, extra hook or timer while the task pane is closed.
                        guard !settings.privateDisplay else {
                            model.crossAITeams = []
                            model.expandedTeamID = nil
                            return
                        }
                        while !Task.isCancelled {
                            let rows = await Task.detached(priority:.utility) { CrossAITeamReader.load() }.value
                            guard !Task.isCancelled, !settings.privateDisplay else { return }
                            if model.crossAITeams != rows {
                                model.crossAITeams = rows
                                if !rows.contains(where:{ $0.id == model.expandedTeamID }) { model.expandedTeamID = nil }
                            }
                            try? await Task.sleep(for:.seconds(rows.isEmpty ? 5 : 2))
                        }
                    }
                    .onDisappear {
                        if !model.crossAITeams.isEmpty { model.crossAITeams = [] }
                    }
                    .transition(.opacity.combined(with: .move(edge: .leading)))
            } else {
                IslandUsageView(monitor: monitor, model: model)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .padding(.top, Pal.panelPad)
        .padding(.horizontal, Pal.panelPad)
        .padding(.bottom, hasTasksFooter ? 0 : Pal.panelPad)
        .onAppear { store.markQuietRead() }
        .onChange(of: model.peek) { _, isPeek in
            if !isPeek && !model.pinned { finishClearAllImmediately() }
        }
        .onChange(of: model.pinned) { _, isPinned in
            if !isPinned && !model.peek { finishClearAllImmediately() }
        }
        .onChange(of: model.peekTab) { _, tab in
            if tab != .tasks { finishClearAllImmediately() }
        }
        .onDisappear {
            finishClearAllImmediately()
        }
    }

    /// 两段式「全部清除」：第一段错峰原地淡出右滑（高度不动），第二段一次 morphAnim 缩到位。
    private func startClearAllFinished() {
        guard !clearingAll else { return }
        let records = store.clearableFinished
        guard !records.isEmpty else { return }
        // 一次完成可能对应两行。按钮按完成次数计数，动画按实际行播放。
        let keys = model.taskList(store).compactMap { item -> String? in
            switch item {
            case .finished: return item.id
            case .result(let entry) where entry.result == .done: return item.id
            case .briefing(let items) where items.allSatisfy({ $0.result == .done }): return item.id
            default: return nil
            }
        }
        clearingRecords = records
        clearAllTrashOpen = true
        clearAllWorkItems.forEach { $0.cancel() }
        clearAllWorkItems.removeAll()

        let lidClose = DispatchWorkItem {
            clearAllTrashOpen = false
        }
        clearAllWorkItems.append(lidClose)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: lidClose)

        // 第一段：已完成的各行依次淡出并右滑 14pt，每行 0.16s，错开 40ms（第 7 行起与第 6 行同时走）
        for (idx, key) in keys.enumerated() {
            let slot = min(idx, 5)
            let delay = Double(slot) * 0.04
            let item = DispatchWorkItem {
                withAnimation(.easeIn(duration: 0.16)) {
                    _ = leavingKeys.insert(key)
                }
            }
            clearAllWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }

        // 第二段：最后一行淡完后，一次清空数据，面板高度和顶栏按钮同步用 morphAnim 收拢
        let maxSlot = min(max(0, keys.count - 1), 5)
        let phase2Delay = Double(maxSlot) * 0.04 + 0.16
        let finishItem = DispatchWorkItem {
            let anim = morphAnim
            withAnimation(anim) {
                store.clearFinished(records)
                leavingKeys.removeAll()
                clearingRecords.removeAll()
                clearAllTrashOpen = false
                clearAllWorkItems.removeAll()
            }
        }
        clearAllWorkItems.append(finishItem)
        DispatchQueue.main.asyncAfter(deadline: .now() + phase2Delay, execute: finishItem)
    }

    private func finishClearAllImmediately() {
        guard clearingAll else { return }
        clearAllWorkItems.forEach { $0.cancel() }
        clearAllWorkItems.removeAll()
        leavingKeys.removeAll()
        store.clearFinished(clearingRecords)
        clearingRecords.removeAll()
        clearAllTrashOpen = false
    }
}

// MARK: - 任务标签页（单张暗色凹槽卡 + 统一 ForEach + 左缩进 64pt 发丝线 + 底部全窗口像素额度页脚）

private func finishedElapsedText(_ t: TimeInterval) -> String {
    let s = max(1, Int(t))
    if s < 60 { return L("\(s) 秒", "\(s)s") }
    if s < 3600 { return L("\(s / 60) 分钟", "\(s / 60)m") }
    let h = s / 3600
    let m = (s % 3600) / 60
    if m > 0 { return L("\(h) 小时 \(m) 分", "\(h)h \(m)m") }
    return L("\(h) 小时", "\(h)h")
}

private func relativeAgoText(from date: Date, now: Date) -> String {
    let s = max(0, Int(now.timeIntervalSince(date)))
    if s < 60 { return L("刚刚", "just now") }
    if s < 3600 { return L("\(s / 60) 分钟前", "\(s / 60)m ago") }
    return L("\(s / 3600) 小时前", "\(s / 3600)h ago")
}

struct PeekTasksView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var monitor: MonitorHub
    @ObservedObject var model: IslandModel
    @ObservedObject var settings = Settings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var leavingKeys: Set<String> = []

    @State private var hoveredKey: String?
    @State private var openingTrashKey: String?
    @State private var pendingRemove: (key: String, record: FinishedRecordID?, work: DispatchWorkItem)?

    private var morphAnim: Animation {
        reduceMotion ? .easeOut(duration: 0.18) : IslandView.openSpring
    }

    private var rowTransition: AnyTransition {
        if reduceMotion {
            return .asymmetric(
                insertion: .opacity,
                removal: .opacity.animation(.easeIn(duration: 0.16))
            )
        }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: -6)),
            removal: .opacity.combined(with: .offset(x: 14)).animation(.easeIn(duration: 0.16))
        )
    }

    var body: some View {
        let items = model.taskList(store)
        let orderSignature = items.map { "\($0.id):\($0.isFinished ? 1 : 0)" }
        let cardH = IslandModel.taskCardHeight(rows: items.count)
        let canScrollTasks = items.count > IslandModel.maxVisibleTaskRows
        let footerColumns = settings.showPeekQuotaBar ? model.footerColumns(for: monitor) : []

        VStack(alignment: .leading, spacing: 0) {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                ZStack(alignment: .topLeading) {
                    if items.isEmpty {
                        HStack(spacing: 12) {
                            ZStack {
                                let tile = RoundedRectangle(cornerRadius: 10, style: .continuous)
                                tile.fill(Color.black.opacity(0.30))
                                tile.strokeBorder(Pal.line, lineWidth: 0.5)
                                Text("∅")
                                    .font(Pal.title(15))
                                    .foregroundStyle(Pal.ink3)
                            }
                            .frame(width: 40, height: 40)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(L("当前没有任务在跑", "No active tasks"))
                                    .font(Pal.title())
                                    .foregroundStyle(Pal.ink)
                                Text(L("点上方「用量」可查看 Token 统计与额度", "Switch to Usage above for token stats & quotas"))
                                    .font(Pal.label())
                                    .foregroundStyle(Pal.ink2)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                        .transition(
                            .asymmetric(
                                insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.12)),
                                removal: .opacity.animation(.easeIn(duration: 0.10))
                            )
                        )
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(spacing: 0) {
                                    ForEach(items) { item in
                                        let isFirstOverall = item.id == items.first?.id
                                        let isLeaving = leavingKeys.contains(item.id)
                                        let isHovered = hoveredKey == item.id && !isLeaving
                                        let isTrashOpen = openingTrashKey == item.id

                                        VStack(spacing: 0) {
                                            if !isFirstOverall {
                                                PalHairline().padding(.leading, 64)
                                            }
                                            rowView(
                                                for: item,
                                                now: tl.date,
                                                isHovered: isHovered,
                                                isTrashOpen: isTrashOpen
                                            )
                                        }
                                        .opacity(isLeaving ? 0 : 1)
                                        .offset(x: (isLeaving && !reduceMotion) ? 14 : 0)
                                        .allowsHitTesting(!isLeaving)
                                        .transition(rowTransition)
                                        .onHover { over in
                                            if over && !isLeaving {
                                                hoveredKey = item.id
                                            } else if !over && hoveredKey == item.id {
                                                hoveredKey = nil
                                            }
                                        }
                                    }
                                }
                            }
                            .scrollDisabled(!canScrollTasks)
                            .animation(morphAnim, value: orderSignature)
                            .onChange(of:model.expandedTeamID) { _,id in
                                if let id { DispatchQueue.main.async { proxy.scrollTo("team-" + id,anchor:.top) } }
                            }
                            .onChange(of:model.expandedDeliveryID) { _,id in
                                if let id { DispatchQueue.main.async { proxy.scrollTo(id,anchor:.top) } }
                            }
                            .onChange(of:model.briefingExpanded) { _,open in
                                if open { DispatchQueue.main.async { proxy.scrollTo("away-summary",anchor:.top) } }
                            }
                        }
                    }
                }
                .frame(height: cardH, alignment: .top)
                .background {
                    // 记下卡片在面板里的位置：滚出卡片的吉祥物小格不接拖拽
                    GeometryReader { g in
                        let f = g.frame(in: .global)
                        Color.clear
                            .onAppear { model.taskCardRect = f }
                            .onChange(of: f) { _, nf in model.taskCardRect = nf }
                            .onDisappear { model.taskCardRect = .null }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Pal.cardRadius, style: .continuous))
                .palCard(padding: 0)
                .animation(morphAnim, value: cardH)
                .animation(morphAnim, value: items.isEmpty)
            }

            // 底部全窗口额度页脚：直接放在面板玻璃上，不加卡片底和横线，左右内边距 14（panelPad 10 + 4）、上下 8。
            if settings.showPeekQuotaBar && !footerColumns.isEmpty {
                TasksQuotaFooterView(columns: footerColumns)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 8)
            }
        }
        .onChange(of: leavingKeys) { _, keys in
            if let h = hoveredKey, keys.contains(h) { hoveredKey = nil }
        }
        .onChange(of: store.briefing.isEmpty) { _, empty in
            if empty { model.briefingExpanded = false }
        }
        .onChange(of:store.visibleFinished.map(\.id)) { _,ids in
            if let id = model.expandedDeliveryID, !ids.contains(id) { model.expandedDeliveryID = nil }
        }
        .onDisappear {
            flushPendingSingleRemove()
            model.expandedDeliveryID = nil
            model.briefingExpanded = false
        }
    }

    @ViewBuilder
    private func rowView(for item: TaskListItem, now: Date, isHovered: Bool, isTrashOpen: Bool) -> some View {
        switch item {
        case .active(let s, let activeIndex):
            SessionJumpRow(
                kind: .active(
                    session: s,
                    activityLabel: (s.waiting && !(s.turnAsk ?? "").isEmpty)
                        ? L("等你决定", "Your call")
                        : (s.statusNote ?? store.currentActivity(s, now: now, index: activeIndex).label),
                    elapsedText: clockText(now.timeIntervalSince(s.startedAt)),
                    isFirstActive: activeIndex == 0
                ),
                isHovered: isHovered,
                isTrashOpen: isTrashOpen,
                onJump: {
                    model.peek = false
                    model.pinned = false
                    store.jump(to: s)
                },
                onRemove: {
                    triggerSingleRemove(key: s.key)
                },
                isSelected: model.mascotSelection.contains(s.key),
                isOut: model.mascotsOut.contains(s.key),
                onTileFrame: { [model] f in
                    if let f { model.mascotTileRects[s.key] = f } else { model.mascotTileRects[s.key] = nil }
                }
            )
        case .finished(let card):
            let ago = relativeAgoText(from: card.finishedAt, now: now)
            let subtitle: String = card.failed
                ? L("出错停下了 · \(ago)", "Stopped with error · \(ago)")
                : L("已完成 · 用时 \(finishedElapsedText(card.elapsed)) · \(ago)", "Done · \(finishedElapsedText(card.elapsed)) · \(ago)")
            SessionJumpRow(
                kind: .finished(card: card, subtitle: subtitle),
                isHovered: isHovered,
                isTrashOpen: isTrashOpen,
                onJump: {
                    model.peek = false
                    model.pinned = false
                    store.jump(toFinished: card)
                },
                onRemove: {
                    triggerSingleRemove(key: card.id, record: card.recordID)
                },
                onFiles: {
                    model.expandedDeliveryID = model.expandedDeliveryID == card.id ? nil : card.id
                },
                filesOpen:model.expandedDeliveryID == card.id
            )
        case .team(let team):
            TeamSummaryRow(team:team,settings:settings,model:model)
        case .assignment(let run,let task,let stale):
            TeamAssignmentRow(run:run,stale:stale,task:task,settings:settings)
        case .briefing,.result,.conflict,.file:
            TaskDetailRow(item:item,store:store,model:model)
        }
    }

    /// 清掉单行：点击瞬间垃圾桶开盖 120ms，随后清悬停并和整行右滑淡出 + 面板缩高在同一事务里完成。
    private func triggerSingleRemove(key: String, record: FinishedRecordID? = nil) {
        if let prev = pendingRemove, prev.key != key {
            flushPendingSingleRemove()
        } else if pendingRemove?.key == key {
            return
        }

        openingTrashKey = key
        let anim = morphAnim
        let work = DispatchWorkItem {
            openingTrashKey = nil
            if hoveredKey == key { hoveredKey = nil }
            pendingRemove = nil
            withAnimation(anim) {
                if let record {
                    store.clearFinished([record])
                } else {
                    store.archiveCard(key)
                }
            }
        }
        pendingRemove = (key, record, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func flushPendingSingleRemove() {
        guard let pending = pendingRemove else { return }
        pending.work.cancel()
        pendingRemove = nil
        openingTrashKey = nil
        if hoveredKey == pending.key { hoveredKey = nil }
        if let record = pending.record {
            store.clearFinished([record])
        } else {
            store.archiveCard(pending.key)
        }
    }
}

/// 展开面板「任务」页底部的多窗口额度页脚（n = 1 独占整行，n = 2 两栏，n = 3 三栏）。
/// 不使用任何常驻动画或 TimelineView；百分比变动时进度条一次性 0.25 秒过渡。
private struct TasksQuotaFooterView: View {
    let columns: [QuotaFooterColumn]

    private static let zhTooltipFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    private static let enTooltipFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, HH:mm"
        return f
    }()

    var body: some View {
        let n = columns.count
        if n == 1, let col = columns.first {
            singleAgentLayout(col)
        } else if n == 2 {
            multiAgentLayout(colSpacing: 16, headerFontSize: 11, labelWidth: 56, labelFontSize: 10, pctWidth: 30, pctFontSize: 10.5, rowSpacing: 5, progressCell: 4, progressGap: 1.5)
        } else if n >= 3 {
            multiAgentLayout(colSpacing: 10, headerFontSize: 10, labelWidth: 50, labelFontSize: 9.5, pctWidth: 26, pctFontSize: 10, rowSpacing: 4, progressCell: 3, progressGap: 1)
        }
    }

    private func singleAgentLayout(_ col: QuotaFooterColumn) -> some View {
        HStack(alignment: .top, spacing: 8) {
            HStack(spacing: 5) {
                PixelSprite(agent: col.agent, px: 1)
                Text(col.agent.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Pal.ink2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 76, height: 16, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                if col.rows.isEmpty {
                    Text(L("暂无数据", "No data"))
                        .font(Pal.micro(10))
                        .foregroundStyle(Pal.ink3)
                        .frame(height: 16, alignment: .leading)
                } else {
                    ForEach(col.rows) { q in
                        let rem = max(0, min(100, Int(q.remainingPercent.rounded())))
                        let isPrimary = (col.primaryQuotaId == q.id)
                        HStack(spacing: 6) {
                            Text(localizeWindow(q.window))
                                .font(Pal.micro(10))
                                .foregroundStyle(Pal.ink3)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(width: 92, alignment: .leading)

                            PixelProgress(
                                value: q.isAwaitingRefresh ? 0 : Double(rem) / 100.0,
                                color: q.isAwaitingRefresh ? Pal.ink3 : rem < 20 ? Pal.alert : col.agent.accent,
                                cell: 4,
                                gap: 1.5,
                                height: 5
                            )
                            .animation(.easeInOut(duration: 0.25), value: q.remainingPercent)

                            Text(q.isAwaitingRefresh ? "—" : "\(rem)%")
                                .font(.system(size: 11, weight: isPrimary ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(q.isAwaitingRefresh ? Pal.ink3 : rem < 20 ? Pal.alert : (isPrimary ? Pal.ink : Pal.ink2))
                                .lineLimit(1)
                                .frame(width: 34, alignment: .trailing)

                            Text(q.isAwaitingRefresh ? L("待刷新","Pending") : Self.countdownText(q.resetsAt))
                                .font(Pal.micro(10).monospacedDigit())
                                .foregroundStyle(Pal.ink3)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(width: 56, alignment: .trailing)
                        }
                        .frame(height: 16)
                        .modifier(OptionalHelp(text: q.isAwaitingRefresh ? L("待刷新","Pending") : Self.tooltipText(q.resetsAt)))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func multiAgentLayout(
        colSpacing: CGFloat,
        headerFontSize: CGFloat,
        labelWidth: CGFloat,
        labelFontSize: CGFloat,
        pctWidth: CGFloat,
        pctFontSize: CGFloat,
        rowSpacing: CGFloat,
        progressCell: CGFloat,
        progressGap: CGFloat
    ) -> some View {
        HStack(alignment: .top, spacing: colSpacing) {
            ForEach(columns) { col in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: rowSpacing) {
                        PixelSprite(agent: col.agent, px: 1)
                        Text(col.agent.displayName)
                            .font(.system(size: headerFontSize, weight: .medium))
                            .foregroundStyle(Pal.ink2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(height: 16, alignment: .leading)

                    if col.rows.isEmpty {
                        Text(L("暂无数据", "No data"))
                            .font(Pal.micro(10))
                            .foregroundStyle(Pal.ink3)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(height: 14, alignment: .leading)
                    } else {
                        ForEach(col.rows) { q in
                            let rem = max(0, min(100, Int(q.remainingPercent.rounded())))
                            let isPrimary = (col.primaryQuotaId == q.id)
                            HStack(spacing: rowSpacing) {
                                Text(MonitorHub.shortFooterWindowLabel(q.window))
                                    .font(Pal.micro(labelFontSize))
                                    .foregroundStyle(Pal.ink3)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(width: labelWidth, alignment: .leading)

                                PixelProgress(
                                    value: q.isAwaitingRefresh ? 0 : Double(rem) / 100.0,
                                    color: q.isAwaitingRefresh ? Pal.ink3 : rem < 20 ? Pal.alert : col.agent.accent,
                                    cell: progressCell,
                                    gap: progressGap,
                                    height: 5
                                )
                                .animation(.easeInOut(duration: 0.25), value: q.remainingPercent)

                                Text(q.isAwaitingRefresh ? "—" : "\(rem)%")
                                    .font(.system(size: pctFontSize, weight: isPrimary ? .semibold : .regular).monospacedDigit())
                                    .foregroundStyle(q.isAwaitingRefresh ? Pal.ink3 : rem < 20 ? Pal.alert : (isPrimary ? Pal.ink : Pal.ink2))
                                    .lineLimit(1)
                                    .frame(width: pctWidth, alignment: .trailing)
                            }
                            .frame(height: 14)
                            .modifier(OptionalHelp(text: q.isAwaitingRefresh ? L("待刷新","Pending") : Self.tooltipText(q.resetsAt)))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private static func tooltipText(_ resetsAt: Date?) -> String? {
        guard let resetsAt else { return nil }
        if Settings.shared.language.isEnglish {
            return "Resets \(enTooltipFormatter.string(from: resetsAt))"
        }
        return "重置于 \(zhTooltipFormatter.string(from: resetsAt))"
    }

    private static func countdownText(_ resetsAt: Date?) -> String {
        guard let resetsAt else { return "" }
        let s = Int(resetsAt.timeIntervalSinceNow)
        if s <= 0 { return L("重置中", "Resetting") }
        let d = s / 86400
        if d >= 1 { return L("\(d) 天后", "in \(d)d") }
        let h = s / 3600
        if h >= 1 { return L("\(h) 小时后", "in \(h)h") }
        return L("不到 1 小时", "< 1h")
    }
}

private struct OptionalHelp: ViewModifier {
    let text: String?
    @ViewBuilder
    func body(content: Content) -> some View {
        if let text {
            content.help(text)
        } else {
            content
        }
    }
}

// MARK: - 用量统计标签页（PalGlass 两张暗色凹槽卡 + 13 周热力图 + 像素成本柱）

private struct UsageContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct IslandUsageCacheKey: Equatable {
    var lastUpdated: Date?
    var selectedAgent: AgentKind?
    var chartMode: UsageChartMode
    var disabledAgents: Set<String>
    var language: AppLanguage
}

private struct TokenActivitySnapshot {
    var heatValues: [Double]
    var lastWeekday: Int
    var last30Costs: [Double]
    var heatDetails: [HoverDetail?]
    var barDetails: [HoverDetail?]
    var barToHeatIndex: [Int]
    var heatToBarIndex: [Int?]

    private static let zhWeekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    private static let enWeekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let enMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func build(
        from daily: [DailyPoint],
        perAgentSeries: [(agent: AgentKind, series: [DailyPoint])],
        isAllScope: Bool,
        mode: UsageChartMode,
        weeks: Int,
        isEnglish: Bool
    ) -> TokenActivitySnapshot {
        let heat = PixelHeatmap.build(from: daily, mode: mode, weeks: weeks)
        let count = heat.values.count
        let lastW = heat.lastWeekday

        let rawPoints = Array(daily.suffix(count))
        let leadingPad = max(0, count - rawPoints.count)

        let last30Points = Array(daily.suffix(30))
        let last30Costs = last30Points.map(\.costUSD)
        let barOffsetInRaw = max(0, rawPoints.count - last30Points.count)
        let barToHeatIndex = (0..<last30Points.count).map { leadingPad + barOffsetInRaw + $0 }

        var heatToBarIndex: [Int?] = Array(repeating: nil, count: count)
        for (barIdx, heatIdx) in barToHeatIndex.enumerated() where heatIdx >= 0 && heatIdx < count {
            heatToBarIndex[heatIdx] = barIdx
        }

        // 按天索引各家 Token（仅在看「全部」时用于按 AI 拆分）
        var byAgentDay: [AgentKind: [String: Int64]] = [:]
        if isAllScope {
            for item in perAgentSeries {
                var map: [String: Int64] = [:]
                for p in item.series where p.tokens > 0 {
                    map[p.day] = p.tokens
                }
                byAgentDay[item.agent] = map
            }
        }
        let orderedAgents = perAgentSeries.map(\.agent)

        func dayAgentTokens(_ dayKey: String) -> [(agent: AgentKind, tokens: Int64)] {
            guard isAllScope else { return [] }
            return orderedAgents.compactMap { a in
                guard let t = byAgentDay[a]?[dayKey], t > 0 else { return nil }
                return (a, t)
            }
        }

        let cal = Calendar.current
        let parsedDates: [Date?] = rawPoints.map { PixelHeatmap.parseDay($0.day) }

        func buildDailyDetail(point p: DailyPoint, date: Date) -> HoverDetail {
            HoverDetailBuilder.build(
                title: dailyDateWithWeekday(date, calendar: cal, isEnglish: isEnglish),
                scope: nil,
                totalTokens: p.tokens,
                costUSD: p.costUSD,
                note: nil,
                isAllScope: isAllScope,
                agentTokens: dayAgentTokens(p.day),
                models: p.models,
                input: p.input,
                output: p.output,
                cacheRead: p.cacheRead,
                cacheWrite: p.cacheWrite,
                includeBreakdown: true,
                isEnglish: isEnglish
            )
        }

        var barDetails: [HoverDetail?] = Array(repeating: nil, count: last30Points.count)
        for j in 0..<last30Points.count {
            let p = last30Points[j]
            if let date = PixelHeatmap.parseDay(p.day) {
                barDetails[j] = buildDailyDetail(point: p, date: date)
            }
        }

        var heatDetails: [HoverDetail?] = Array(repeating: nil, count: count)

        switch mode {
        case .daily:
            for idx in leadingPad..<count {
                let rawIdx = idx - leadingPad
                let p = rawPoints[rawIdx]
                guard let date = parsedDates[rawIdx] else { continue }
                heatDetails[idx] = buildDailyDetail(point: p, date: date)
            }

        case .weekly:
            let cols = PixelHeatmap.columns(for: count, lastWeekday: lastW)
            let total = cols * 7
            let pad = total - count - (6 - lastW)
            let weekScope = isEnglish ? "Week total" : "本周合计"
            for col in 0..<cols {
                var colIndices: [Int] = []
                for row in 0..<7 {
                    if col == cols - 1 && row > lastW { continue }
                    let idx = col * 7 + row - pad
                    if idx >= leadingPad && idx < count {
                        colIndices.append(idx)
                    }
                }
                guard let firstIdx = colIndices.first, let lastIdx = colIndices.last else { continue }
                guard let startDate = parsedDates[firstIdx - leadingPad],
                      let endDate = parsedDates[lastIdx - leadingPad] else { continue }

                var weekTokens: Int64 = 0
                var weekCost: Double = 0
                var weekIn: Int64 = 0
                var weekOut: Int64 = 0
                var weekCacheR: Int64 = 0
                var weekCacheW: Int64 = 0
                var perAgent: [AgentKind: Int64] = [:]
                var modelMap: [String: (tokens: Int64, cost: Double)] = [:]

                for idx in colIndices {
                    let p = rawPoints[idx - leadingPad]
                    weekTokens += p.tokens
                    weekCost += p.costUSD
                    weekIn += p.input
                    weekOut += p.output
                    weekCacheR += p.cacheRead
                    weekCacheW += p.cacheWrite
                    if isAllScope {
                        for a in orderedAgents {
                            if let t = byAgentDay[a]?[p.day], t > 0 {
                                perAgent[a, default: 0] += t
                            }
                        }
                    }
                    for m in p.models where m.tokens > 0 {
                        var cur = modelMap[m.model] ?? (0, 0)
                        cur.tokens += m.tokens
                        cur.cost += m.costUSD
                        modelMap[m.model] = cur
                    }
                }

                let weekAgents: [(agent: AgentKind, tokens: Int64)] = orderedAgents.compactMap { a in
                    guard let t = perAgent[a], t > 0 else { return nil }
                    return (a, t)
                }
                let weekModels = modelMap
                    .map { ModelStat(model: $0.key, tokens: $0.value.tokens, costUSD: $0.value.cost) }
                let detail = HoverDetailBuilder.build(
                    title: dateRange(startDate, endDate, calendar: cal, isEnglish: isEnglish),
                    scope: weekScope,
                    totalTokens: weekTokens,
                    costUSD: weekCost,
                    note: HoverDetailBuilder.weeklyAverageNote(totalTokens: weekTokens, days: colIndices.count, isEnglish: isEnglish),
                    isAllScope: isAllScope,
                    agentTokens: weekAgents,
                    models: weekModels,
                    input: weekIn,
                    output: weekOut,
                    cacheRead: weekCacheR,
                    cacheWrite: weekCacheW,
                    includeBreakdown: true,
                    isEnglish: isEnglish
                )
                for idx in colIndices {
                    heatDetails[idx] = detail
                }
            }

        case .cumulative:
            var runningTokens: Int64 = 0
            var runningCost: Double = 0
            var runningByAgent: [AgentKind: Int64] = [:]
            let cumScope = isEnglish ? "\(weeks)w total" : "\(weeks) 周累计"
            for idx in leadingPad..<count {
                let rawIdx = idx - leadingPad
                let p = rawPoints[rawIdx]
                runningTokens += p.tokens
                runningCost += p.costUSD
                if isAllScope {
                    for a in orderedAgents {
                        if let t = byAgentDay[a]?[p.day], t > 0 {
                            runningByAgent[a, default: 0] += t
                        }
                    }
                }
                guard let date = parsedDates[rawIdx] else { continue }
                let sd = shortDate(date, calendar: cal, isEnglish: isEnglish)
                let cumTitle = isEnglish ? "Through \(sd)" : "截至 \(sd)"
                let cumAgents: [(agent: AgentKind, tokens: Int64)] = orderedAgents.compactMap { a in
                    guard let t = runningByAgent[a], t > 0 else { return nil }
                    return (a, t)
                }
                heatDetails[idx] = HoverDetailBuilder.build(
                    title: cumTitle,
                    scope: cumScope,
                    totalTokens: runningTokens,
                    costUSD: runningCost,
                    note: HoverDetailBuilder.cumulativeDayNote(dayTokens: p.tokens, dayCost: p.costUSD, isEnglish: isEnglish),
                    isAllScope: isAllScope,
                    agentTokens: cumAgents,
                    models: nil,
                    input: 0,
                    output: 0,
                    cacheRead: 0,
                    cacheWrite: 0,
                    includeBreakdown: false,
                    isEnglish: isEnglish
                )
            }
        }

        return TokenActivitySnapshot(
            heatValues: heat.values,
            lastWeekday: lastW,
            last30Costs: last30Costs,
            heatDetails: heatDetails,
            barDetails: barDetails,
            barToHeatIndex: barToHeatIndex,
            heatToBarIndex: heatToBarIndex
        )
    }

    private static func shortDate(_ date: Date, calendar: Calendar, isEnglish: Bool) -> String {
        let m = calendar.component(.month, from: date)
        let d = calendar.component(.day, from: date)
        if isEnglish {
            let mon = enMonths[max(0, min(11, m - 1))]
            return "\(mon) \(d)"
        }
        return "\(m)月\(d)日"
    }

    private static func dailyDateWithWeekday(_ date: Date, calendar: Calendar, isEnglish: Bool) -> String {
        let wd = max(0, min(6, calendar.component(.weekday, from: date) - 1))
        let base = shortDate(date, calendar: calendar, isEnglish: isEnglish)
        let dayName = isEnglish ? enWeekdays[wd] : zhWeekdays[wd]
        return "\(base) \(dayName)"
    }

    private static func dateRange(_ start: Date, _ end: Date, calendar: Calendar, isEnglish: Bool) -> String {
        let m1 = calendar.component(.month, from: start)
        let d1 = calendar.component(.day, from: start)
        let m2 = calendar.component(.month, from: end)
        let d2 = calendar.component(.day, from: end)
        if m1 == m2 && d1 == d2 {
            return shortDate(start, calendar: calendar, isEnglish: isEnglish)
        }
        if m1 == m2 {
            if isEnglish {
                let mon = enMonths[max(0, min(11, m1 - 1))]
                return "\(mon) \(d1)–\(d2)"
            }
            return "\(m1)月\(d1)日–\(d2)日"
        }
        return "\(shortDate(start, calendar: calendar, isEnglish: isEnglish))–\(shortDate(end, calendar: calendar, isEnglish: isEnglish))"
    }
}

private struct IslandUsageSnapshot {
    var summary: AgentUsageSummary
    var activity: TokenActivitySnapshot
}

/// 独立的 Token 活动卡片：悬停状态局部在此视图内，指针移动只重绘两张图和悬停详情牌，不触及整个用量页重排。
private struct TokenActivityCard: View {
    let activity: TokenActivitySnapshot
    let dataAccent: Color
    let latestDayCost: Double
    let thirtyDayCost: Double
    let selectedAgent: AgentKind?
    let isPanelActive: Bool
    @Binding var chartMode: UsageChartMode

    @Environment(\.displayScale) private var displayScale
    @State private var hoveredHeatIndex: Int? = nil
    @State private var hoveredBarIndex: Int? = nil
    @State private var hoverSource: HoverSource? = nil
    @State private var hoveredCellRect: CGRect? = nil

    private enum HoverSource { case heatmap, bars }

    private static let heatCell: CGFloat = 9
    private static let heatGap: CGFloat = 2.5
    private static let barGap: CGFloat = 2

    private var activeHeatDetail: HoverDetail? {
        guard hoverSource == .heatmap,
              let idx = hoveredHeatIndex, idx >= 0, idx < activity.heatDetails.count else { return nil }
        return activity.heatDetails[idx]
    }

    private var activeBarDetail: HoverDetail? {
        guard hoverSource == .bars,
              let barIdx = hoveredBarIndex, barIdx >= 0, barIdx < activity.barDetails.count else { return nil }
        return activity.barDetails[barIdx]
    }

    var body: some View {
        let highlightedHeat: Int? = {
            if let idx = hoveredHeatIndex, idx >= 0, idx < activity.heatDetails.count, activity.heatDetails[idx] != nil {
                return idx
            }
            return nil
        }()
        let highlightedBar: Int? = {
            if let barIdx = hoveredBarIndex, barIdx >= 0, barIdx < activity.barDetails.count, activity.barDetails[barIdx] != nil {
                return barIdx
            }
            if let hi = highlightedHeat, hi >= 0, hi < activity.heatToBarIndex.count {
                return activity.heatToBarIndex[hi]
            }
            return nil
        }()

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(L("Token 活动", "Token Activity"))
                    .font(Pal.label())
                    .foregroundStyle(Pal.ink2)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)

                Spacer(minLength: 4)

                PalSegmented(items: UsageChartMode.allCases, selection: $chartMode, hPad: 8, vPad: 3) { m, on in
                    Text(m.label)
                        .font(Pal.micro(10.5))
                        .foregroundStyle(on ? Pal.ink : Pal.ink2)
                }
                .fixedSize()
                .layoutPriority(2)
            }

            HStack(alignment: .top, spacing: Pal.cardPad) {
                PixelHeatmap(
                    values: activity.heatValues,
                    color: dataAccent,
                    cell: Self.heatCell,
                    gap: Self.heatGap,
                    lastWeekday: activity.lastWeekday,
                    highlightedIndex: highlightedHeat
                )
                .overlay {
                    HoverTracker { point, _ in
                        handleHeatmapHover(at: point)
                    }
                }
                .reportHoverDetailPlate(activeHeatDetail, cellRect: hoverSource == .heatmap ? hoveredCellRect : nil)

                PalHairline(axis: .vertical)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(L("成本估算", "Est. Cost"))
                            .font(Pal.label())
                            .foregroundStyle(Pal.ink2)
                            .lineLimit(1)
                            .fixedSize()
                            .layoutPriority(1)
                        Spacer(minLength: 4)
                        Text(L("最近一天 \(PalUsageFormat.exactUSD(latestDayCost))", "Today \(PalUsageFormat.exactUSD(latestDayCost))"))
                            .font(Pal.micro().monospacedDigit())
                            .foregroundStyle(Pal.ink3)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(0)
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(PalUsageFormat.exactUSD(thirtyDayCost))
                            .font(Pal.hero())
                            .foregroundStyle(Pal.ink)
                            .tracking(-0.2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(L("30 天", "30d"))
                            .font(Pal.label())
                            .foregroundStyle(Pal.ink2)
                    }

                    PixelBars(
                        values: activity.last30Costs,
                        accent: dataAccent,
                        gap: Self.barGap,
                        highlightedIndex: highlightedBar
                    )
                    .frame(height: 27)
                    .overlay {
                        HoverTracker { point, size in
                            handleBarsHover(at: point, size: size)
                        }
                    }
                    .reportHoverDetailPlate(activeBarDetail, cellRect: hoverSource == .bars ? hoveredCellRect : nil)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .palCard()
        .onChange(of: chartMode) { _, _ in clearHover() }
        .onChange(of: selectedAgent) { _, _ in clearHover() }
        .onChange(of: isPanelActive) { _, active in
            if !active { clearHover() }
        }
        .onDisappear { clearHover() }
    }

    private func clearHover() {
        if hoveredHeatIndex != nil { hoveredHeatIndex = nil }
        if hoveredBarIndex != nil { hoveredBarIndex = nil }
        if hoverSource != nil { hoverSource = nil }
        if hoveredCellRect != nil { hoveredCellRect = nil }
    }

    private func handleHeatmapHover(at point: CGPoint?) {
        guard let point else {
            if hoverSource == .heatmap {
                clearHover()
            }
            return
        }
        let layout = PixelHeatmap.Layout(
            count: activity.heatValues.count,
            lastWeekday: activity.lastWeekday,
            cell: Self.heatCell,
            gap: Self.heatGap,
            scale: displayScale
        )
        let nextIdx: Int?
        let nextRect: CGRect?
        if let idx = layout.hitIndex(at: point),
           idx >= 0, idx < activity.heatDetails.count,
           activity.heatDetails[idx] != nil,
           let r = layout.cellRect(forValueIndex: idx) {
            nextIdx = idx
            nextRect = r
        } else {
            nextIdx = nil
            nextRect = nil
        }
        let nextSource: HoverSource? = nextIdx != nil ? .heatmap : nil
        if hoveredHeatIndex != nextIdx || hoverSource != nextSource || hoveredCellRect != nextRect || hoveredBarIndex != nil {
            hoveredHeatIndex = nextIdx
            hoveredBarIndex = nil
            hoverSource = nextSource
            hoveredCellRect = nextRect
        }
    }

    private func handleBarsHover(at point: CGPoint?, size: CGSize) {
        guard let point else {
            if hoverSource == .bars {
                clearHover()
            }
            return
        }
        let layout = PixelBars.Layout(
            count: activity.last30Costs.count,
            size: size,
            gap: Self.barGap,
            scale: displayScale
        )
        let nextBarIdx: Int?
        let nextHeatIdx: Int?
        let nextRect: CGRect?
        if let barIdx = layout.hitIndex(at: point),
           barIdx >= 0, barIdx < activity.barDetails.count,
           activity.barDetails[barIdx] != nil,
           let span = layout.barSpan(at: barIdx) {
            nextBarIdx = barIdx
            nextHeatIdx = barIdx < activity.barToHeatIndex.count ? activity.barToHeatIndex[barIdx] : nil
            nextRect = CGRect(x: span.x0, y: 0, width: span.width, height: size.height)
        } else {
            nextBarIdx = nil
            nextHeatIdx = nil
            nextRect = nil
        }
        let nextSource: HoverSource? = nextBarIdx != nil ? .bars : nil
        if hoveredBarIndex != nextBarIdx || hoveredHeatIndex != nextHeatIdx || hoverSource != nextSource || hoveredCellRect != nextRect {
            hoveredBarIndex = nextBarIdx
            hoveredHeatIndex = nextHeatIdx
            hoverSource = nextSource
            hoveredCellRect = nextRect
        }
    }
}

struct IslandUsageView: View {
    @ObservedObject var monitor: MonitorHub
    let model: IslandModel
    @ObservedObject var analytics = TokenAnalyticsStore.shared
    @ObservedObject var settings = Settings.shared
    @State private var selectedAgent: AgentKind? = nil
    @State private var chartMode: UsageChartMode = .daily
    @State private var cachedKey: IslandUsageCacheKey? = nil
    @State private var cachedSnapshot: IslandUsageSnapshot? = nil
    @State private var measuredHeight: CGFloat = 0

    private var enabledAgents: [AgentKind] {
        AgentKind.allCases.filter { settings.isEnabled($0) }
    }

    private var cacheKey: IslandUsageCacheKey {
        IslandUsageCacheKey(
            lastUpdated: analytics.lastUpdated,
            selectedAgent: selectedAgent,
            chartMode: chartMode,
            disabledAgents: settings.disabledAgents,
            language: settings.language
        )
    }

    private func computeSnapshot() -> IslandUsageSnapshot {
        let activeAgents: [AgentKind] = selectedAgent.map { [$0] } ?? enabledAgents
        let summary: AgentUsageSummary = selectedAgent.map { analytics.summary(for: $0) }
            ?? analytics.combinedSummary(for: enabledAgents)
        let perAgentSeries = activeAgents.map { ($0, analytics.summary(for: $0).dailySeries) }
        let activity = TokenActivitySnapshot.build(
            from: summary.dailySeries,
            perAgentSeries: perAgentSeries,
            isAllScope: selectedAgent == nil,
            mode: chartMode,
            weeks: 13,
            isEnglish: settings.language.isEnglish
        )
        return IslandUsageSnapshot(
            summary: summary,
            activity: activity
        )
    }

    private func refreshCacheIfNeeded() {
        let key = cacheKey
        guard cachedKey != key else { return }
        cachedSnapshot = computeSnapshot()
        cachedKey = key
    }

    private var dataAccent: Color {
        Pal.accent(for: selectedAgent)
    }

    private var displayedQuotas: [AgentQuota] {
        let agents: [AgentKind] = selectedAgent.map { [$0] } ?? enabledAgents
        var rows: [AgentQuota] = []
        for a in agents {
            let local = monitor.visibleQuotas.filter { $0.agent == a }
            let extra = analytics.summary(for: a).extraWindows
            if !extra.isEmpty && local.isEmpty {
                for w in extra {
                    rows.append(AgentQuota(agent: a, window: w.title, remainingPercent: w.remainingPercent,
                                           resetsAt: w.resetsAt, source: "codexbar", fetchedAt: analytics.lastUpdated ?? .distantPast,
                                           isAwaitingRefresh: (w.resetsAt ?? .distantFuture) <= Date()))
                }
            } else {
                rows += local
            }
        }
        return rows
    }

    var body: some View {
        let key = cacheKey
        let snap = (cachedKey == key ? cachedSnapshot : nil) ?? computeSnapshot()
        let summary = snap.summary
        let quotas = displayedQuotas
        let latestDayCost = summary.todayCostUSD
        let maxContentH = IslandModel.maxUsagePeekHeight - 60
        let canScroll = measuredHeight > maxContentH + 1

        let content = VStack(alignment: .leading, spacing: Pal.gap) {
            // 服务商筛选胶囊：「全部」（无小图）+ 各家（带吉祥物小图），整排在一个 GlassEffectContainer 里
            PalProviderSwitch(agents: enabledAgents, selection: $selectedAgent)

            // 卡一：额度 + 三栏 Token 读数，卡内只用 1px 发丝线分栏，不套盒子
            VStack(spacing: 0) {
                quotaSection(quotas: quotas)
                PalHairline()
                HStack(spacing: 0) {
                    PalStatBlock(label: L("今日 Tokens", "Today Tokens"), value: formatTokens(summary.todayTokens))
                        .padding(.horizontal, Pal.cardPad)
                        .padding(.vertical, 11)
                    PalHairline(axis: .vertical)
                    PalStatBlock(label: L("30 天 Tokens", "30d Tokens"), value: formatTokens(summary.thirtyDayTokens))
                        .padding(.horizontal, Pal.cardPad)
                        .padding(.vertical, 11)
                    PalHairline(axis: .vertical)
                    PalStatBlock(label: L("累计 Tokens", "Total Tokens"), value: formatTokens(summary.lifetimeTokens))
                        .padding(.horizontal, Pal.cardPad)
                        .padding(.vertical, 11)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .palCard(padding: 0)

            if let agent = selectedAgent, ResetCardRoute.of(agent) != nil {
                ResetCardView(agent: agent, quotas: quotas).id(agent)
            }

            QuotaInsightsView(quotas: quotas)

            // 卡二：左 13 周热力图（完整 13 列），右 30 天成本估算与像素柱（悬停指读局限在子视图内）
            TokenActivityCard(
                activity: snap.activity,
                dataAccent: dataAccent,
                latestDayCost: latestDayCost,
                thirtyDayCost: summary.thirtyDayCostUSD,
                selectedAgent: selectedAgent,
                isPanelActive: model.presented && (model.peek || model.pinned) && model.peekTab == .usage,
                chartMode: $chartMode
            )

            // 脚注行：直接放在玻璃上
            HStack {
                Text(PalUsageFormat.updatedText(analytics.lastUpdated))
                    .font(Pal.micro().monospacedDigit())
                    .foregroundStyle(Pal.ink3)
                Spacer()
                Text(L("估算值 · 非账单", "Est. · Not billed"))
                    .font(Pal.micro())
                    .foregroundStyle(Pal.ink3)
            }
            .padding(.horizontal, 6)
        }
        .background(
            GeometryReader { g in
                Color.clear.preference(key: UsageContentHeightKey.self, value: g.size.height)
            }
        )

        ScrollView(.vertical, showsIndicators: false) {
            content
        }
        .scrollDisabled(!canScroll)
        .frame(maxHeight: maxContentH)
        .overlayHoverDetailPlate()
        .onPreferenceChange(UsageContentHeightKey.self) { h in
            guard h > 100 else { return }
            if abs(measuredHeight - h) >= 1 {
                measuredHeight = h
            }
            let current = model.usageContentHeight ?? 0
            if model.usageContentHeight == nil || abs(current - h) >= 1 {
                DispatchQueue.main.async {
                    model.usageContentHeight = h
                }
            }
        }
        .onAppear { refreshCacheIfNeeded() }
        .onChange(of: key) { _, _ in refreshCacheIfNeeded() }
    }

    @ViewBuilder
    private func forecast(_ quota:AgentQuota,narrow:Bool) -> some View {
        if let risk = QuotaRisk(quota,at:Date()) {
            HStack(spacing:5) {
                Image(systemName:"clock.badge.exclamationmark").font(.system(size:10))
                Text(risk.summary).lineLimit(narrow ? 2 : 1).fixedSize(horizontal:false,vertical:true)
                if !narrow {
                    Spacer(minLength:3)
                    Text(L("近 \(risk.observedMinutes) 分钟均速","\(risk.observedMinutes) min avg"))
                        .foregroundStyle(Pal.ink3)
                }
            }.font(Pal.micro().monospacedDigit()).foregroundStyle(.orange)
            .help(risk.detail)
        }
    }

    private func quotaRow(_ quota:AgentQuota,sprite:Bool) -> some View {
        VStack(alignment:.leading,spacing:2) {
            PalCompactQuotaRow(quota:quota,showAgentSprite:sprite,labelWidth:sprite ? PalCompactQuotaRow.providerWidth : 124)
            forecast(quota,narrow:false)
        }
    }

    @ViewBuilder
    private func quotaSection(quotas: [AgentQuota]) -> some View {
        if quotas.isEmpty {
            HStack {
                Text(L("暂无官方额度数据", "No quota data yet"))
                    .font(Pal.label())
                    .foregroundStyle(Pal.ink3)
                Spacer()
            }
            .padding(Pal.cardPad)
        } else if let agent = selectedAgent {
            // 单家：前两个窗口用两栏大数字 + 像素块进度条；超出两个则在下方补紧凑行
            let primary = Array(quotas.prefix(2))
            let extra = Array(quotas.dropFirst(2))
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(primary.enumerated()), id: \.element.id) { idx, q in
                        if idx > 0 { PalHairline(axis: .vertical) }
                        VStack(alignment:.leading,spacing:5) {
                            PalQuotaColumn(quota:q,accent:agent.accent)
                            forecast(q,narrow:true)
                        }.padding(Pal.cardPad).frame(maxHeight:.infinity,alignment:.top)
                    }
                }
                if !extra.isEmpty {
                    PalHairline()
                    VStack(spacing: 4) {
                        ForEach(extra) { q in
                            quotaRow(q,sprite:false)
                        }
                    }
                    .padding(.horizontal, Pal.cardPad)
                    .padding(.vertical, 8)
                }
            }
        } else {
            // 「全部」：紧凑行列出各家全部额度窗口，每条进度条用各自服务商的强调色
            VStack(spacing: 6) {
                ForEach(quotas) { q in
                    quotaRow(q,sprite:true)
                }
            }
            .padding(Pal.cardPad)
        }
    }
}

/// 单条任务行：统一承载「正在干活」与「已完成」两种状态，同一会话 key 从在干活变已完成时原地平滑换样式并滑到下方。
struct SessionJumpRow: View {
    enum Kind {
        case active(session: PalSession, activityLabel: String, elapsedText: String, isFirstActive: Bool)
        case finished(card: FinishedCard, subtitle: String)
    }

    let kind: Kind
    let isHovered: Bool
    let isTrashOpen: Bool
    let onJump: () -> Void
    let onRemove: () -> Void
    var onFiles: (() -> Void)? = nil
    var filesOpen = false
    /// 按 ⌘ 点选中了（拖其中一只，选中的一起出去）。
    var isSelected: Bool = false
    /// 已经被拖到屏幕上：小格里只留淡影。
    var isOut: Bool = false
    /// 吉祥物小格在面板里的位置（面板内坐标）；消失时传 nil。只有进行中的任务行给，已完成的不能拖。
    var onTileFrame: ((CGRect?) -> Void)? = nil
    /// 各会话的输出速度（tok/s）。
    @ObservedObject var speeds = OutputSpeedTracker.shared

    private var agent: AgentKind {
        switch kind {
        case .active(let s, _, _, _): return s.agent
        case .finished(let c, _): return c.session.agent
        }
    }

    private var isFinished: Bool {
        if case .finished = kind { return true }
        return false
    }

    private var showAlertBadge: Bool {
        switch kind {
        case .active(let s, _, _, _): return s.waiting
        case .finished(let c, _): return c.failed
        }
    }

    private func taskMetadata(_ session:PalSession) -> String {
        var pieces = [String]()
        if session.rootKey != session.key { pieces.append(L("↳ 子任务","↳ Subtask")) }
        if let branch = session.branch, !branch.isEmpty {
            if let path = session.projectPath { pieces.append((path as NSString).lastPathComponent) }
            pieces.append(branch)
        }
        let n = max(session.subagents,session.subtaskNames.count)
        if n > 0 {
            pieces.append(L("\(n) 个子任务","\(n) subtasks"))
            pieces += session.subtaskNames.values.sorted()
        }
        return pieces.joined(separator:" · ")
    }

    private var showJumpButton: Bool {
        switch kind {
        case .active(_, _, _, let isFirst): return isFirst || isHovered || isTrashOpen
        case .finished: return isHovered || isTrashOpen
        }
    }

    private var showTrashButton: Bool {
        isHovered || isTrashOpen
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onJump) {
                HStack(spacing: 12) {
                    ZStack(alignment: .bottomTrailing) {
                        let tile = RoundedRectangle(cornerRadius: 10, style: .continuous)
                        tile.fill(isSelected ? agent.accent.opacity(0.22) : Color.black.opacity(0.30))
                        tile.strokeBorder(
                            isSelected ? agent.accent
                                : (isFinished ? Color.white.opacity(0.10) : agent.accent.opacity(0.55)),
                            lineWidth: isSelected ? 1.5 : 0.5
                        )
                        PixelSprite(agent: agent, px: 2)
                            .opacity(isFinished ? 0.45 : (isOut ? 0.14 : 1.0))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if showAlertBadge {
                            PixelIcon(rows: PixelGlyph.bang, px: 1, color: .white)
                                .frame(width: 11, height: 11)
                                .background(RoundedRectangle(cornerRadius: 2.5).fill(Pal.alert))
                                .offset(x: 3, y: 3)
                        }
                    }
                    .frame(width: 40, height: 40)
                    .background {
                        if let onTileFrame {
                            GeometryReader { g in
                                let f = g.frame(in: .global)
                                Color.clear
                                    .onAppear { onTileFrame(f) }
                                    .onChange(of: f) { _, nf in onTileFrame(nf) }
                                    .onDisappear { onTileFrame(nil) }
                            }
                        }
                    }
                    .animation(.easeOut(duration: 0.14), value: isSelected)
                    .animation(.easeOut(duration: 0.2), value: isOut)
                    .help(onTileFrame == nil ? "" : (isOut
                        ? L("在屏幕上玩，一会儿自己回来", "Out on the screen; it comes back by itself")
                        : L("拖到屏幕上；按住 ⌘ 点可以选几只一起拖", "Drag onto the screen; ⌘-click to pick several")))

                    switch kind {
                    case .active(let session, let activityLabel, let elapsedText, _):
                        let detail = taskMetadata(session)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(session.title)
                                .font(Pal.title())
                                .foregroundStyle(Pal.ink)
                                .lineLimit(detail.isEmpty ? 2 : 1)
                                .help(session.title)
                            if session.waiting, let ask = session.turnAsk, !ask.isEmpty {
                                HStack(spacing: 5) {
                                    Text(activityLabel)
                                        .foregroundStyle(Pal.alert.opacity(0.95))
                                        .fixedSize()
                                    Text("·").foregroundStyle(Pal.ink3)
                                    Text(ask)
                                        .foregroundStyle(Pal.ink2)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                .font(Pal.label())
                                .lineLimit(1)
                            } else {
                                HStack(spacing: 5) {
                                    Text(session.agent.displayName)
                                    Text("·").foregroundStyle(Pal.ink3)
                                    if session.planInTask, let plan = session.plan, plan.total > 0 {
                                        Text("\(plan.doneCount)/\(plan.total)").monospacedDigit()
                                    }
                                    Text(session.waiting ? activityLabel : session.stepTitle ?? activityLabel)
                                        .foregroundStyle(session.waiting ? Pal.alert.opacity(0.95) : Pal.ink2)
                                }
                                .font(Pal.label())
                                .foregroundStyle(Pal.ink2)
                                .lineLimit(1)
                            }
                            if !detail.isEmpty {
                                Text(detail).font(Pal.micro()).foregroundStyle(Pal.ink3)
                                    .lineLimit(1).truncationMode(.middle).help(detail)
                            }
                        }

                        Spacer(minLength: 5)

                        let speed = speeds.summaries[session.key]
                        VStack(alignment:.trailing,spacing:speed != nil && session.contextFraction != nil ? 2 : 4) {
                            Text(elapsedText)
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .foregroundStyle(Pal.ink2)
                            if let speed {
                                OutputSpeedLabel(summary: speed)
                            }
                            if let fraction = session.contextFraction {
                                Text(L("上下文 \(Int(fraction*100))%","Ctx \(Int(fraction*100))%"))
                                    .font(Pal.micro().monospacedDigit()).fixedSize()
                                    .foregroundStyle(fraction >= 0.9 ? Color.orange : Pal.ink2)
                                    .help(L("已使用 \(session.contextUsed ?? 0) / \(session.contextLimit ?? 0) tokens","Used \(session.contextUsed ?? 0) / \(session.contextLimit ?? 0) tokens"))
                            }
                        }

                    case .finished(let card, let subtitle):
                        VStack(alignment: .leading, spacing: 3) {
                            Text(card.title)
                                .font(Pal.title())
                                .foregroundStyle(Pal.ink2)
                                .lineLimit(2)
                                .help(card.title)
                            Text(subtitle)
                                .font(Pal.label())
                                .foregroundStyle(Pal.ink3)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 6)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if case .finished(let card, _) = kind, !card.failed, !card.session.outputs.isEmpty, let onFiles {
                Button(action:onFiles) {
                    HStack(spacing:4) {
                        Image(systemName:filesOpen ? "chevron.up" : "tray.full.fill")
                        Text(String(card.session.outputs.count))
                    }.font(Pal.label()).foregroundStyle(Pal.allAccent)
                    .padding(.horizontal,8).frame(height:26).contentShape(Capsule())
                }.buttonStyle(.plain).modifier(PalControlGlass(shape:Capsule(),selected:false))
                .help(L("本轮交付文件","Files from this turn"))
            }
            if showJumpButton {
                PalGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        PalRoundButton(size: 26, action: onJump) {
                            PixelIcon(rows: PixelGlyph.jump, px: 1.5, color: Pal.ink)
                        }
                        .help(L("跳回原会话", "Jump to session"))

                        if showTrashButton {
                            PalRoundButton(size: 26, action: onRemove) {
                                PixelIcon(
                                    rows: isTrashOpen ? PixelGlyph.trashOpen : PixelGlyph.trash,
                                    px: 1.5,
                                    color: Pal.ink2
                                )
                            }
                            .help(isFinished
                                  ? L("移除这条已完成记录", "Remove finished session")
                                  : L("从岛上移除这张卡片（原对话保留）", "Remove card from island (keeps session)"))
                            .transition(.scale(scale: 0.75).combined(with: .opacity))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(height: 60)
        .background(Color.white.opacity(isHovered ? 0.06 : 0))
        .animation(.easeOut(duration: 0.14), value: isHovered)
    }
}

struct MiniMascot: View {
    let agent: AgentKind
    let mood: PalMood
    let seed: Int
    var body: some View {
        PixelStage(label: "mini") { P, size, now in
            StageScenes.mini(P, size: size, now: now, agent: agent, mood: mood, seed: seed)
        }
    }
}

// MARK: - 跨桌面 Grill / 多题多选 / 审批 快捷回复小窗（对齐 Coucou AskQuestion 协议）

struct QuickReplyView: View {
    let request: PendingRequest
    @ObservedObject var store: SessionStore
    let mood: PalMood
    @ObservedObject var settings = Settings.shared

    @State private var currentIndex = 0
    @State private var selections: [Int: [String]] = [:]
    @State private var customText = ""
    @State private var hoveredOptionId: String?
    @ObservedObject private var hotkeys = ApprovalHotkeys.shared
    @State private var panelIsKey = false
    @State private var appearedAt: TimeInterval = 0
    /// 翻到这道题的时刻：刚翻过来不到 0.3 秒的快捷键不算，免得连按两下把还没看的下一题也答掉。
    @State private var stepAt: TimeInterval = 0

    private var questions: [AskQuestionItem] {
        if !request.questions.isEmpty { return request.questions }
        if request.kind == .permission { return [] }
        return [AskQuestionItem(id: "single", header: "", question: request.prompt, options: request.options, multiSelect: false)]
    }

    private var activeQuestion: AskQuestionItem? {
        guard !questions.isEmpty else { return nil }
        return questions[min(currentIndex, questions.count - 1)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Pal.gap) {
            HStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    let tile = RoundedRectangle(cornerRadius: 10, style: .continuous)
                    tile.fill(Color.black.opacity(0.30))
                    tile.strokeBorder(request.agent.accent.opacity(0.55), lineWidth: 0.5)
                    PixelSprite(agent: request.agent, px: 2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    PixelIcon(rows: PixelGlyph.bang, px: 1, color: .white)
                        .frame(width: 11, height: 11)
                        .background(RoundedRectangle(cornerRadius: 2.5).fill(Pal.alert))
                        .offset(x: 3, y: 3)
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(request.title)
                            .font(Pal.title())
                            .foregroundStyle(Pal.ink)
                        if questions.count > 1 {
                            Text("\(currentIndex + 1)/\(questions.count)")
                                .font(Pal.micro().monospacedDigit())
                                .foregroundStyle(Pal.ink2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                        }
                    }
                    if let q = activeQuestion, !q.header.isEmpty {
                        Text(q.header + (q.multiSelect ? L(" · 可多选", " · Multi-select") : ""))
                            .font(Pal.label())
                            .foregroundStyle(Pal.ink2)
                    } else if request.kind == .permission {
                        let project = request.approval?.cwd.map { ($0 as NSString).lastPathComponent }
                        let parts = [project, request.toolName].compactMap { $0 }.filter { !$0.isEmpty }
                        if !parts.isEmpty {
                            Text(parts.joined(separator: " · "))
                                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                                .foregroundStyle(Pal.ink2)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                PalGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        PalRoundButton(size: 26) {
                            store.jumpToPendingRequest()
                        } label: {
                            PixelIcon(rows: PixelGlyph.jump, px: 1.5, color: Pal.ink)
                        }
                        .help(L("跳回原会话", "Open Session"))

                        PalRoundButton(size: 26) {
                            store.dismissPendingRequest(passthrough: true)
                        } label: {
                            PixelIcon(rows: PixelGlyph.close, px: 1.5, color: Pal.ink2)
                        }
                        .help(L("关闭", "Dismiss"))
                    }
                }
            }

            if request.kind == .permission {
                ApprovalCardBody(request: request, store: store)
                    .id(request.id)
            } else if let q = activeQuestion {
                Text(q.question)
                    .font(Pal.title())
                    .foregroundStyle(Pal.ink)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)

                let picked = selections[currentIndex] ?? []
                let defaultId = defaultOption(in: q)?.id
                VStack(spacing: 0) {
                    ForEach(Array(q.options.prefix(4).enumerated()), id: \.element.id) { idx, opt in
                        if idx > 0 { PalHairline() }
                        let hovered = hoveredOptionId == opt.id || opt.id == defaultId
                        let isSelected = picked.contains(opt.label)
                        let key = ApprovalHotkeys.Action.options[idx]
                        Button(action: { handleOptionTap(opt, in: q) }) {
                            HStack(alignment: .center, spacing: 8) {
                                if q.multiSelect {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            .strokeBorder(isSelected ? Pal.ink : Pal.ink3, lineWidth: 0.8)
                                            .frame(width: 13, height: 13)
                                        if isSelected {
                                            PixelIcon(rows: PixelGlyph.check, px: 1.1, color: Pal.ink)
                                        }
                                    }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(opt.displayLabel)
                                        .font(Pal.title(12))
                                        .foregroundStyle(Pal.ink)
                                        .lineLimit(1)
                                    if let detail = opt.detail, !detail.isEmpty {
                                        Text(detail)
                                            .font(Pal.micro())
                                            .foregroundStyle(Pal.ink2)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                                if opt.recommended && opt.displayLabel != opt.label && !isSelected {
                                    Text(L("推荐", "Rec."))
                                        .font(Pal.micro())
                                        .foregroundStyle(Pal.ink2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.white.opacity(0.10)))
                                }
                                shortcutLabel("⌥⌘\(idx + 1)", live: live(key))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, (opt.detail?.isEmpty == false) ? 7.5 : 7)
                            .background(Color.white.opacity(isSelected ? 0.12 : (hovered ? 0.06 : 0)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help([opt.label,opt.detail].compactMap { $0 }.joined(separator:" · "))
                        .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: [.command, .option])
                        .onHover { over in hoveredOptionId = over ? opt.id : (hoveredOptionId == opt.id ? nil : hoveredOptionId) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .palCard(radius: 14, padding: 0)

                // 底部：自定义输入 + 多题翻页 / 多选提交
                PalGlassGroup(spacing: 7) {
                    HStack(spacing: 7) {
                        if questions.count > 1 && currentIndex > 0 {
                            PalRoundButton(size: 28) {
                                withAnimation(.easeOut(duration: 0.18)) { currentIndex -= 1 }
                            } label: {
                                PixelIcon(rows: PixelGlyph.chevronLeft, px: 1.5, color: Pal.ink2)
                            }
                        }

                        TextField(L("或输入自定义回复…", "Or type a custom reply…"), text: $customText)
                            .textFieldStyle(.plain)
                            .font(Pal.label(11.5))
                            .foregroundStyle(Pal.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(Pal.well)
                                    .overlay(Capsule().strokeBorder(Pal.line, lineWidth: 0.5))
                            )
                            .onSubmit {
                                // 空着按回车不算：和「发送」按钮一样，打了字或勾了多选才交
                                let typed = !customText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                if typed || (q.multiSelect && !picked.isEmpty) { submitCustomOrNext(in: q) }
                            }

                        let canSubmit = !customText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || (q.multiSelect && !picked.isEmpty) || defaultId != nil
                        let isLast = currentIndex >= questions.count - 1
                        Button(action: { submitOrDefault(in: q) }) {
                            HStack(spacing: 5) {
                                Text(isLast ? L("发送", "Send") : L("下一题", "Next"))
                                    .font(Pal.label(11.5))
                                shortcutLabel("⌥⌘↩", live: live(.allow))
                            }
                            .foregroundStyle(canSubmit ? Pal.ink : Pal.ink3)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .modifier(PalControlGlass(shape: Capsule(), selected: canSubmit))
                        .disabled(!canSubmit)
                        .keyboardShortcut(.return, modifiers: [.command, .option])
                    }
                }

                questionFooter
            }
        }
        .padding(Pal.panelPad)
        .onAppear {
            appearedAt = ProcessInfo.processInfo.systemUptime
            stepAt = appearedAt
            panelIsKey = NSApp.keyWindow is IslandPanel
            // 批准卡片由 ApprovalCardBody 自己挂快捷键
            if request.kind != .permission {
                ApprovalHotkeys.shared.attach(id: request.id, allowEnabled: true, denyEnabled: request.canSkip,
                                              options: activeQuestion?.options.count ?? 0)
            }
        }
        .onDisappear {
            if request.kind != .permission { ApprovalHotkeys.shared.detach(id: request.id) }
        }
        .onChange(of: currentIndex) { _, _ in
            stepAt = ProcessInfo.processInfo.systemUptime
            ApprovalHotkeys.shared.setOptions(activeQuestion?.options.count ?? 0, for: request.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: ApprovalHotkeys.fired)) { n in
            guard request.kind != .permission,
                  let id = n.userInfo?["id"] as? String, id == request.id,
                  let raw = n.userInfo?["action"] as? UInt32, let action = ApprovalHotkeys.Action(rawValue: raw) else { return }
            handleHotkey(action)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { n in
            if n.object is IslandPanel { panelIsKey = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { n in
            if n.object is IslandPanel { panelIsKey = false }
        }
    }

    // MARK: 快捷键

    /// 什么都没选、没打字时 ⌥⌘↩ / 「发送」用哪一项：单选题的第一项（和 Claude 自己提问框里默认停在第一项一样），行上先亮着。
    /// 多选题不替你选。
    private func defaultOption(in q: AskQuestionItem) -> QuickReplyOption? {
        guard !q.multiSelect, (selections[currentIndex] ?? []).isEmpty,
              customText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return q.options.first
    }

    /// 「发送 / 下一题」和 ⌥⌘↩：打了字或勾了选项就交；什么都没有时单选题用默认那一项，多选题什么也不做（按钮这时是灰的）。
    private func submitOrDefault(in q: AskQuestionItem) {
        if let d = defaultOption(in: q) {
            handleOptionTap(d, in: q)
            return
        }
        let typed = !customText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let picked = !(selections[currentIndex] ?? []).isEmpty
        guard typed || (q.multiSelect && picked) else { return }
        submitCustomOrNext(in: q)
    }

    /// 全局快捷键按下。和批准卡片一样，卡片刚出来的按键不算：选项和提交要满 0.8 秒（排队换上来、你还没看过的要满 2 秒），
    /// 跳过要满 0.4 秒；翻到下一题后不到 0.3 秒的也不算。按住不放的连发在 ApprovalHotkeys 里已经滤掉了。
    private func handleHotkey(_ action: ApprovalHotkeys.Action) {
        guard let q = activeQuestion else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let ready = now - appearedAt >= (store.arrivedUnseen(request.id) ? 2.0 : 0.8) && now - stepAt >= 0.3
        if let i = action.optionIndex {
            guard ready, i < min(q.options.count, 4) else { return }
            handleOptionTap(q.options[i], in: q)
        } else if action == .allow {
            guard ready else { return }
            submitOrDefault(in: q)
        } else if action == .deny {
            guard request.canSkip, now - appearedAt >= 0.4 else { return }
            store.skipQuestion(id: request.id)
        }
    }

    /// 现在按这个键能不能到这张卡：全局快捷键在接，或者面板正拿着键盘（鼠标在卡片上）。
    private func live(_ a: ApprovalHotkeys.Action) -> Bool { panelIsKey || hotkeys.live.contains(a) }

    /// 按钮、选项上标的快捷键：按得到就亮一些，按不到（前台是 VS Code、Xcode 这类自己用这些键的应用）就暗一些。
    private func shortcutLabel(_ text: String, live: Bool) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .regular))
            .foregroundStyle(Pal.ink2)
            .opacity(live ? 0.85 : 0.40)
            .animation(.easeOut(duration: 0.15), value: live)
            .lineLimit(1)
            .fixedSize()
    }

    /// 页脚：能跳过的问题放「跳过 ⌥⌘−」；有快捷键按不到时提示把鼠标移过来；后面还有排队的卡片时说一声。
    @ViewBuilder
    private var questionFooter: some View {
        let optionCount = min(activeQuestion?.options.count ?? 0, 4)
        let missing = !live(.allow) || (request.canSkip && !live(.deny)) || (optionCount > 0 && !live(.option1))
        if request.canSkip || missing || store.queuedRequestCount > 0 {
            HStack(spacing: 8) {
                if request.canSkip {
                    Button(action: { store.skipQuestion(id: request.id) }) {
                        HStack(spacing: 5) {
                            Text(L("跳过", "Skip"))
                            Text("⌥⌘−").opacity(live(.deny) ? 0.85 : 0.40)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(KeyboardShortcut("-", modifiers: [.command, .option]))
                    .help(L("不选，让它自己判断着继续", "Don't choose; let it decide and continue"))
                }
                Spacer(minLength: 4)
                if missing {
                    Text(L("鼠标移到卡片上就能用快捷键", "Hover the card to use shortcuts"))
                        .lineLimit(1)
                        .fixedSize()
                }
                if store.queuedRequestCount > 0 {
                    Text(L("还有 \(store.queuedRequestCount) 个在等", "\(store.queuedRequestCount) more waiting"))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .font(Pal.micro())
            .foregroundStyle(Pal.ink2)
            .padding(.horizontal, 6)
        }
    }

    private func handleOptionTap(_ opt: QuickReplyOption, in q: AskQuestionItem) {
        if q.multiSelect {
            var cur = selections[currentIndex] ?? []
            if let i = cur.firstIndex(of: opt.label) { cur.remove(at: i) } else { cur.append(opt.label) }
            selections[currentIndex] = cur
        } else {
            selections[currentIndex] = [opt.label]
            advanceOrSubmit()
        }
    }

    private func submitCustomOrNext(in q: AskQuestionItem) {
        let trimmed = customText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            var cur = q.multiSelect ? (selections[currentIndex] ?? []) : []
            cur.append(trimmed)
            selections[currentIndex] = cur
            customText = ""
        }
        advanceOrSubmit()
    }

    private func advanceOrSubmit() {
        if currentIndex + 1 < questions.count {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                currentIndex += 1
            }
            return
        }
        var answersMap: [String: Any] = [:]
        var parts: [String] = []
        for (i, q) in questions.enumerated() {
            let vals = selections[i] ?? []
            guard !vals.isEmpty else { continue }
            if q.multiSelect {
                answersMap[q.question] = vals
                parts.append(vals.joined(separator: "、"))
            } else {
                answersMap[q.question] = vals[0]
                parts.append(vals[0])
            }
        }
        let summary = parts.joined(separator: " / ")
        store.submitQuickReply(answer: summary, allow: true, answersMap: answersMap, id: request.id)
    }
}
