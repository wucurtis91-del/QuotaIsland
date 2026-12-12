import AppKit
import SwiftUI

// MARK: - 导航状态（支持外部深链直接打开用量页并聚焦某家 AI）

final class SettingsNavState: ObservableObject {
    @Published var tab: SettingsTab
    @Published var focusAgent: AgentKind?

    init(tab: SettingsTab = .usage, focusAgent: AgentKind? = nil) {
        self.tab = tab
        self.focusAgent = focusAgent
    }
}

// MARK: - 页面滚动容器（仅在内容超过底边 68pt 安全线时启用滚动与 112pt→68pt 底部渐隐）

private struct SettingsPageHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct SettingsPageScrollContainer<Content: View>: View {
    let defaultScrollable: Bool
    @ViewBuilder let content: () -> Content

    @State private var measuredContentHeight: CGFloat = 0

    private var needsScrollFade: Bool {
        if measuredContentHeight <= 1 {
            return defaultScrollable
        }
        return (Night.contentTop + measuredContentHeight) > (Night.windowHeight - 68)
    }

    var body: some View {
        let bottomFade = needsScrollFade
        let scroll = ScrollView(.vertical, showsIndicators: false) {
            content()
                .frame(width: Night.windowWidth - 2 * Night.margin, alignment: .topLeading)
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: SettingsPageHeightKey.self, value: g.size.height)
                    }
                )
                .padding(.top, Night.contentTop)
                .padding(.horizontal, Night.margin)
                // 滚到底时最后一行完整停在距底边 112pt 的渐隐区之上
                .padding(.bottom, bottomFade ? 120 : (Night.dockBottom + Night.dockHeight + 12))
        }
        .scrollDisabled(!bottomFade)
        .frame(width: Night.windowWidth, height: Night.windowHeight)
        .onPreferenceChange(SettingsPageHeightKey.self) { h in
            if abs(measuredContentHeight - h) >= 1 {
                measuredContentHeight = h
            }
        }

        if bottomFade {
            scroll.mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: (Night.windowHeight - 112) / Night.windowHeight),
                        .init(color: .clear, location: (Night.windowHeight - 68) / Night.windowHeight),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        } else {
            scroll
        }
    }
}

// MARK: - 设置窗口主外壳（方案 A：岛 + 坞）

struct SettingsRootView: View {
    let store: SessionStore
    let model: IslandModel
    @ObservedObject var nav: SettingsNavState
    @ObservedObject var settings = Settings.shared
    @ObservedObject var monitor = MonitorHub.shared
    @ObservedObject var analytics = TokenAnalyticsStore.shared
    let systemTrusted: () -> Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shownTab: SettingsTab
    @State private var slideSign: CGFloat = 1

    init(store: SessionStore, model: IslandModel, nav: SettingsNavState, systemTrusted: @escaping () -> Bool) {
        self.store = store
        self.model = model
        self.nav = nav
        self.systemTrusted = systemTrusted
        self._shownTab = State(initialValue: nav.tab)
    }

    private var enabledAgents: [AgentKind] {
        AgentKind.allCases.filter { settings.isEnabled($0) }
    }

    private var effectiveFocus: AgentKind? {
        guard let f = nav.focusAgent, enabledAgents.contains(f) else { return nil }
        return f
    }

    private func tightestPercent(for agent: AgentKind) -> Int? {
        let readings = monitor.quotas.filter { $0.agent == agent }
        let pct = readings.isEmpty
            ? analytics.summary(for: agent).extraWindows.filter { ($0.resetsAt ?? .distantFuture) > Date() }.map(\.remainingPercent).min()
            : readings.filter { !$0.isAwaitingRefresh }.map(\.remainingPercent).min()
        return pct.map { max(0, min(100, Int($0.rounded()))) }
    }

    private var totalSessionCount: Int {
        if let f = effectiveFocus {
            return analytics.summary(for: f).sessionCount
        }
        return enabledAgents.reduce(0) { $0 + analytics.summary(for: $1).sessionCount }
    }

    private var pageTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity
                .combined(with: .offset(x: slideSign * 16))
                .animation(PalMotion.page),
            removal: .opacity
                .animation(.easeOut(duration: 0.10))
        )
    }

    var body: some View {
        let enabled = enabledAgents
        let focus = effectiveFocus

        ZStack(alignment: .topLeading) {
            NightBackground()

            ZStack(alignment: .topLeading) {
                switch shownTab {
                case .usage:
                    SettingsPageScrollContainer(defaultScrollable: false) {
                        UsagePageView(
                            enabledAgents: enabled,
                            focusAgent: Binding(
                                get: { effectiveFocus },
                                set: { nav.focusAgent = $0 }
                            ),
                            onOpenAgentsTab: { nav.tab = .agents }
                        )
                    }
                    .id(SettingsTab.usage)
                    .transition(pageTransition)

                case .look:
                    SettingsPageScrollContainer(defaultScrollable: false) {
                        LookTabView(store: store, model: model, enabledAgents: enabled)
                    }
                    .id(SettingsTab.look)
                    .transition(pageTransition)

                case .interact:
                    SettingsPageScrollContainer(defaultScrollable: true) {
                        InteractTabView(systemTrusted: systemTrusted)
                    }
                    .id(SettingsTab.interact)
                    .transition(pageTransition)

                case .agents:
                    SettingsPageScrollContainer(defaultScrollable: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            AgentsTabView()
                            WorkConsentSettings()
                            SessionEventHistory(store: store)
                        }
                    }
                    .id(SettingsTab.agents)
                    .transition(pageTransition)
                }
            }
            .frame(width: Night.windowWidth, height: Night.windowHeight, alignment: .topLeading)

            // 外观页底部的版本号（窗口其他位置不写产品名）
            if nav.tab == .look {
                Text("QuotaIsland 2.0")
                    .font(.system(size: 11))
                    .foregroundStyle(Night.ink4)
                    .frame(height: Night.dockHeight)
                    .offset(x: Night.margin + 4, y: Night.windowHeight - Night.dockBottom - Night.dockHeight)
                    .allowsHitTesting(false)
            }

            // 底部悬浮玻璃坞
            SettingsDock(selected: $nav.tab)
                .frame(width: Night.windowWidth)
                .offset(y: Night.windowHeight - Night.dockBottom - Night.dockHeight)
        }
        .frame(width: Night.windowWidth, height: Night.windowHeight)
        .palWindowDraggable()
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            SettingsTopIsland(
                enabledAgents: enabled,
                focusAgent: focus,
                tightestPercent: { tightestPercent(for: $0) },
                onSelectAgent: { agent in
                    let morph = reduceMotion ? Animation.easeOut(duration: 0.15) : PalMotion.morph
                    if nav.tab == .usage {
                        withAnimation(morph) {
                            nav.focusAgent = (nav.focusAgent == agent) ? nil : agent
                        }
                    } else {
                        withAnimation(morph) {
                            nav.focusAgent = agent
                        }
                        nav.tab = .usage
                    }
                },
                onSelectAll: {
                    let morph = reduceMotion ? Animation.easeOut(duration: 0.15) : PalMotion.morph
                    withAnimation(morph) {
                        nav.focusAgent = nil
                    }
                    if nav.tab != .usage {
                        nav.tab = .usage
                    }
                },
                onOpenAgents: {
                    nav.tab = .agents
                }
            )
            .ignoresSafeArea()
        }
        .overlay(alignment: .topTrailing) {
            if nav.tab == .usage {
                SettingsRefreshMeta(
                    enabledCount: enabled.count,
                    sessionCount: totalSessionCount,
                    lastUpdated: analytics.lastUpdated,
                    isScanning: analytics.isScanning,
                    onRefresh: {
                        MonitorModule.refreshNow()
                        analytics.refreshNow()
                        WidgetSync.shared.syncNow(force: true)
                    }
                )
                .padding(.trailing, Night.margin)
                .padding(.top, 6)
                .ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: nav.tab) { oldTab, newTab in
            guard newTab != shownTab else { return }
            slideSign = newTab.order >= oldTab.order ? 1 : -1
            let anim = reduceMotion ? Animation.easeOut(duration: 0.15) : PalMotion.page
            withAnimation(anim) {
                shownTab = newTab
            }
        }
        .onChange(of: settings.disabledAgents) { _, _ in
            if let f = nav.focusAgent, !settings.isEnabled(f) {
                nav.focusAgent = nil
            }
        }
    }
}

// MARK: - 顶部小岛（AI 切换器，置于 .palWindowDraggable() 之后的 .overlay(alignment: .top)）

private struct SettingsTopIsland: View {
    let enabledAgents: [AgentKind]
    let focusAgent: AgentKind?
    let tightestPercent: (AgentKind) -> Int?
    let onSelectAgent: (AgentKind) -> Void
    let onSelectAll: () -> Void
    let onOpenAgents: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var morphAnim: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : PalMotion.morph
    }

    var body: some View {
        let validFocus = focusAgent.flatMap { enabledAgents.contains($0) ? $0 : nil }
        let orderedAgents: [AgentKind] = {
            guard let f = validFocus else { return enabledAgents }
            return [f] + enabledAgents.filter { $0 != f }
        }()

        HStack(alignment: .bottom, spacing: 0) {
            if enabledAgents.isEmpty {
                Button(action: onOpenAgents) {
                    Text(L("开启 AI", "Enable AI"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Night.ink3)
                        .frame(minWidth: 48, minHeight: 32, alignment: .center)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                ForEach(Array(orderedAgents.enumerated()), id: \.element) { idx, agent in
                    let isFocused = (validFocus == agent)
                    let isDim = (validFocus != nil && !isFocused)

                    if idx > 0 {
                        Spacer().frame(width: validFocus != nil ? 8 : 10)
                    }

                    Button {
                        onSelectAgent(agent)
                    } label: {
                        HStack(alignment: .bottom, spacing: 10) {
                            if isDim {
                                PixelSprite(agent: agent, px: agent.nightIslandDimPx)
                                    .opacity(0.50)
                                    .padding(.bottom, 5)
                            } else {
                                islandMascotTile(agent: agent, on: true)
                            }

                            if isFocused {
                                let pct = tightestPercent(agent)
                                let pctText = pct.map { "\($0)%" } ?? "—"
                                let isLow = (pct ?? 100) < 20
                                HStack(alignment: .firstTextBaseline, spacing: 7) {
                                    Text(agent.displayName)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Night.ink)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                    NightMetricText(
                                        text: pctText,
                                        size: 14,
                                        unitSize: 10,
                                        weight: .semibold,
                                        color: isLow ? Night.red : Night.ink
                                    )
                                }
                                .padding(.bottom, 5)
                                .transition(
                                    .opacity.animation(
                                        (reduceMotion ? Animation.easeOut(duration: 0.12) : Animation.easeOut(duration: 0.18))
                                            .delay(reduceMotion ? 0 : 0.06)
                                    )
                                )
                            }
                        }
                        .frame(minWidth: 28, minHeight: 32, alignment: .bottom)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isFocused ? L("再次点击回到全部", "Click again to show all") : agent.displayName)
                }

                Spacer().frame(width: 10)
                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 1, height: validFocus != nil ? 16 : 14)
                    .padding(.bottom, 5)
                Spacer().frame(width: 4)

                Button(action: onSelectAll) {
                    Group {
                        if validFocus != nil {
                            PixelIcon(rows: NightGlyph.all, px: 2, color: Night.ink3)
                        } else {
                            Text(L("全部", "All"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Night.ink2)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .frame(minWidth: 28, minHeight: 32, alignment: .center)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("查看全部", "Show all"))
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 4)
        .frame(height: 40, alignment: .bottom)
        .background(NotchShape(radius: 14, fillet: 8).fill(Color.black))
        .animation(morphAnim, value: validFocus)
    }

    private func islandMascotTile(agent: AgentKind, on: Bool) -> some View {
        let w = CGFloat(Sprites.size(agent).w) * agent.nightIslandPx
        let barCount = max(4, Int((w / 2).rounded()))
        return VStack(spacing: 2) {
            PixelSprite(agent: agent, px: agent.nightIslandPx)
            NightPixBar(
                value: 1,
                color: agent.accent.opacity(on ? 0.55 : 0),
                cellW: 2,
                gap: 0,
                height: 2,
                count: barCount,
                off: .clear
            )
        }
    }
}

// MARK: - 右上状态摘要与刷新按钮

private struct SettingsRefreshMeta: View {
    let enabledCount: Int
    let sessionCount: Int
    let lastUpdated: Date?
    let isScanning: Bool
    let onRefresh: () -> Void

    private var summaryText: String {
        let countPart = L("\(enabledCount) 个 AI", "\(enabledCount) AI")
        let sessionPart = L("\(sessionCount) 个本地会话", "\(sessionCount) sessions")
        let timePart = isScanning ? L("扫描中…", "Scanning…") : PalUsageFormat.updatedText(lastUpdated)
        return "\(countPart) · \(sessionPart) · \(timePart)"
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(summaryText)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Night.ink3)
                .lineLimit(1)
                .allowsHitTesting(false)

            Button(action: onRefresh) {
                PixelIcon(rows: NightGlyph.refresh, px: 2, color: Night.ink2)
                    .frame(width: 28, height: 28)
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .modifier(PalControlGlass(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), selected: false))
            .help(L("刷新额度与 Token 统计", "Refresh quotas & token stats"))
        }
    }
}

// MARK: - 底部悬浮玻璃坞（单片镜片 + 双弹簧先伸后收 + 按压回弹）

private struct DockTabFramesKey: PreferenceKey {
    static var defaultValue: [SettingsTab: CGRect] = [:]
    static func reduce(value: inout [SettingsTab: CGRect], nextValue: () -> [SettingsTab: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct DockTabButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

private struct SettingsDock: View {
    @Binding var selected: SettingsTab

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tabFrames: [SettingsTab: CGRect] = [:]
    @State private var lead: CGFloat = 0
    @State private var trail: CGFloat = 0
    @State private var targetWidth: CGFloat = 60
    @State private var initialized = false

    private func snapLens(to frame: CGRect) {
        lead = frame.minX
        trail = frame.maxX
        targetWidth = frame.width
        initialized = true
    }

    private func framesSignificantlyChanged(_ a: [SettingsTab: CGRect], _ b: [SettingsTab: CGRect]) -> Bool {
        guard a.count == b.count else { return true }
        for (k, ra) in a {
            guard let rb = b[k] else { return true }
            if abs(ra.minX - rb.minX) > 0.5 || abs(ra.width - rb.width) > 0.5 {
                return true
            }
        }
        return false
    }

    var body: some View {
        let colorAnim: Animation = reduceMotion ? .easeInOut(duration: 0.15) : PalMotion.lensLead

        HStack(spacing: 0) {
            // 四个分区共享同一片底层玻璃镜片（放在文字下方的独立背景层，避免玻璃提到文字上面）
            HStack(spacing: 4) {
                ForEach(SettingsTab.allCases) { tab in
                    let isSelected = tab == selected
                    Button {
                        selected = tab
                    } label: {
                        HStack(spacing: 8) {
                            PixelIcon(rows: tab.glyph, px: 2, color: isSelected ? Night.ink : Night.ink3)
                            Text(tab.dockTitle)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(isSelected ? Night.ink : Night.ink2)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .animation(colorAnim, value: selected)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(DockTabButtonStyle())
                    .background(
                        GeometryReader { g in
                            Color.clear.preference(
                                key: DockTabFramesKey.self,
                                value: [tab: g.frame(in: .named("dockTabs"))]
                            )
                        }
                    )
                }
            }
            .coordinateSpace(name: "dockTabs")
            .background {
                GeometryReader { g in
                    let w = g.size.width
                    let targetW = max(1, targetWidth)
                    ZStack(alignment: .leading) {
                        if reduceMotion {
                            if let f = tabFrames[selected] {
                                Capsule()
                                    .modifier(PalControlGlass(shape: Capsule(), selected: true))
                                    .padding(.leading, f.minX)
                                    .padding(.trailing, max(0, w - f.maxX))
                                    .frame(height: 32)
                                    .id(selected)
                                    .transition(.opacity)
                            }
                        } else {
                            Capsule()
                                .modifier(PalControlGlass(shape: Capsule(), selected: true))
                                .visualEffect { content, proxy in
                                    let excess = max(0, (proxy.size.width - targetW) / targetW)
                                    let scaleY = max(0.90, 1.0 - (excess / 0.10) * 0.015)
                                    return content.scaleEffect(y: scaleY)
                                }
                                .padding(.leading, lead)
                                .padding(.trailing, max(0, w - trail))
                                .frame(height: 32)
                                .opacity(initialized ? 1 : 0)
                        }
                    }
                    .frame(width: w, height: g.size.height, alignment: .leading)
                    .animation(reduceMotion ? .easeInOut(duration: 0.15) : nil, value: selected)
                }
                .allowsHitTesting(false)
            }
            .onPreferenceChange(DockTabFramesKey.self) { frames in
                let changed = framesSignificantlyChanged(frames, tabFrames)
                tabFrames = frames
                guard let f = frames[selected] else { return }
                if !initialized {
                    snapLens(to: f)
                } else if changed {
                    // 语言切换等导致按钮宽变化时同步贴合，不误播滑动动画
                    snapLens(to: f)
                }
            }
            .onChange(of: selected) { oldTab, newTab in
                guard initialized, let f = tabFrames[newTab] else { return }
                let goingRight = newTab.order >= oldTab.order
                targetWidth = f.width
                if reduceMotion {
                    lead = f.minX
                    trail = f.maxX
                } else {
                    withAnimation(PalMotion.lensLead) {
                        if goingRight { trail = f.maxX } else { lead = f.minX }
                    }
                    withAnimation(PalMotion.lensTrail) {
                        if goingRight { lead = f.minX } else { trail = f.maxX }
                    }
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(width: 1, height: 20)
                .padding(.horizontal, 8)

            Button {
                NSApp.terminate(nil)
            } label: {
                PixelIcon(rows: NightGlyph.power, px: 2, color: Night.ink3)
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("退出", "Quit"))
        }
        .padding(.horizontal, 6)
        .frame(height: Night.dockHeight)
        .contentShape(Capsule())
        .background {
            ZStack {
                PalPanelSurface(shape: Capsule(), shade: 0.64)
                Capsule().fill(Night.dockFill.opacity(0.55))
            }
        }
        .overlay(
            Capsule()
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 18, y: 8)
    }
}
