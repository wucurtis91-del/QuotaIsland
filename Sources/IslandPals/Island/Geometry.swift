import AppKit
import SwiftUI

enum IslandStyle: Equatable { case notch, island }
enum PeekTab: String, CaseIterable, Equatable {
    case tasks, usage
    var label: String {
        switch self {
        case .tasks: return L("任务","Tasks")
        case .usage: return L("用量","Usage")
        }
    }
}

extension IslandMoment {
    var destination: PeekTab? {
        switch self {
        case .quota: return .usage
        case .briefing,.collision,.ensemble,.context: return .tasks
        case .safeMode: return nil
        }
    }
}

extension IslandPlacement {
    var swiftUIAlignment: Alignment {
        switch self {
        case .topCenter:   return .top
        case .topLeft:     return .topLeading
        case .topRight:    return .topTrailing
        case .bottomLeft:  return .bottomLeading
        case .bottomRight: return .bottomTrailing
        }
    }
}

/// 屏幕顶部开孔（刘海或灵动岛）的位置和大小。
struct ScreenGeometry: Equatable {
    var screenFrame: CGRect    // 全局坐标（左下为原点）
    var visibleFrame: CGRect   // 去除菜单栏与 Dock 的可用区域（左下为原点）
    var cutout: CGRect         // 屏幕内坐标，左上为原点
    var hasCutout: Bool
    var style: IslandStyle

    static func targetScreen(followPointer: Bool) -> NSScreen {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return NSScreen.main! }
        if followPointer {
            let mouse = NSEvent.mouseLocation
            if let underMouse = screens.first(where: { $0.frame.contains(mouse) }) {
                return underMouse
            }
        }
        return screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? screens[0]
    }

    static func detect(pref: StylePreference, followPointer: Bool = Settings.shared.followPointerDisplay) -> ScreenGeometry {
        let s = targetScreen(followPointer: followPointer)
        let f = s.frame
        var cut: CGRect
        var has = false
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            let x0 = l.maxX - f.minX, x1 = r.minX - f.minX
            cut = CGRect(x: x0, y: 0, width: max(0, x1 - x0), height: s.safeAreaInsets.top)
            has = cut.width > 0
        } else {
            let menuBar = f.maxY - s.visibleFrame.maxY
            cut = CGRect(x: f.width / 2, y: 0, width: 0, height: menuBar > 0 ? menuBar : 24)
        }
        let style: IslandStyle
        switch pref {
        case .island: style = .island
        case .notch: style = .notch
        case .auto: style = (has && cut.width >= 120) ? .notch : .island
        }
        return ScreenGeometry(screenFrame: f, visibleFrame: s.visibleFrame, cutout: cut, hasCutout: has, style: style)
    }

    /// 按停靠位置计算透明面板在屏幕上的绝对坐标（AppKit 左下原点）。
    func panelOrigin(placement: IslandPlacement, panelSize: CGSize) -> CGPoint {
        let edgeMargin: CGFloat = 14
        switch placement {
        case .topCenter:
            let x = screenFrame.minX + cutout.midX - panelSize.width / 2
            let y = screenFrame.maxY - panelSize.height
            return CGPoint(x: x, y: y)
        case .topLeft:
            let x = visibleFrame.minX + edgeMargin
            let y = visibleFrame.maxY - panelSize.height - 8
            return CGPoint(x: x, y: y)
        case .topRight:
            let x = visibleFrame.maxX - panelSize.width - edgeMargin
            let y = visibleFrame.maxY - panelSize.height - 8
            return CGPoint(x: x, y: y)
        case .bottomLeft:
            let x = visibleFrame.minX + edgeMargin
            let y = visibleFrame.minY + 10
            return CGPoint(x: x, y: y)
        case .bottomRight:
            let x = visibleFrame.maxX - panelSize.width - edgeMargin
            let y = visibleFrame.minY + 10
            return CGPoint(x: x, y: y)
        }
    }
}

enum IslandMode: Int, Equatable, Comparable {
    case hidden = 0
    case compact = 1
    case expanded = 2
    case peek = 3
    case reply = 4

    static func < (lhs: IslandMode, rhs: IslandMode) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// 某一刻岛的连续形变几何（参考 Coucou：居中/角落固定锚点，只动画化宽高与圆角，零 1px 抖动）。
struct IslandLayout: Equatable {
    static let windowSize = CGSize(width: 1120, height: 540)
    static let cornerPanelSize = CGSize(width: 480, height: 520)

    var mode: IslandMode
    var style: IslandStyle
    var placement: IslandPlacement
    /// 窗口内实际坐标（左上为原点），主要用于精确悬停/滚动命中测试。
    var rect: CGRect
    var radius: CGFloat
    /// 是否正被居中锚定（true 时用 SwiftUI `.frame(maxWidth: .infinity, alignment: .top)` 零抖动居中展开）。
    var usesAnchoredAlignment: Bool
    var topPadding: CGFloat
    var detachedBelowSystem: Bool
    var bubble: CGRect?
    var cut: CGRect
    var contentTop: CGFloat
    /// 收起态右侧计时离胶囊右边缘的距离。计时挪到开孔左边时，要跨过整个开孔。
    var trailingInset: CGFloat = 12

    var leftZone: ClosedRange<CGFloat> {
        let inset = style == .island ? rect.height * 0.30 : 10
        return inset...max(inset, cut.minX - rect.minX - 5)
    }
    var rightZone: ClosedRange<CGFloat> {
        let inset = style == .island ? rect.height * 0.30 : 10
        let lo = cut.maxX - rect.minX + 5
        return lo...max(lo, rect.width - inset)
    }

    static func panelSize(for placement: IslandPlacement) -> CGSize {
        placement.isCorner ? cornerPanelSize : windowSize
    }

    static func compute(geo: ScreenGeometry, settings: Settings, sessions: Int,
                        hasBurst: Bool, peek: Bool, peekHeight: CGFloat, peekWidth: CGFloat,
                        replyHeight: CGFloat? = nil, system: CGRect? = nil,
                        iconsMinX: CGFloat? = nil) -> IslandLayout {
        let placement = settings.placement
        let mode: IslandMode
        if replyHeight != nil {
            mode = .reply
        } else if hasBurst {
            mode = .expanded
        } else if peek {
            mode = .peek
        } else if sessions > 0 {
            mode = .compact
        } else {
            mode = .hidden
        }

        // MARK: 四角悬浮岛模式（彻底避开顶部系统声音胶囊，从角落向内丝滑展开！）
        if placement.isCorner {
            let ps = cornerPanelSize
            let pillH: CGFloat = 38
            let compactW: CGFloat = 176
            let w: CGFloat
            let h: CGFloat
            let rad: CGFloat
            switch mode {
            case .hidden:
                w = 48; h = pillH; rad = pillH / 2
            case .compact:
                w = compactW; h = pillH; rad = pillH / 2
            case .expanded:
                w = 432; h = 126; rad = 28
            case .peek:
                w = min(464, peekWidth); h = pillH + peekHeight; rad = Pal.panelRadius
            case .reply:
                w = 442; h = pillH + (replyHeight ?? 260); rad = Pal.panelRadius
            }
            let x: CGFloat = placement.isRight ? (ps.width - w) : 0
            let y: CGFloat = placement.isBottom ? (ps.height - h) : 0
            let r = CGRect(x: x, y: y, width: w, height: h)
            let split = CGRect(x: r.minX + 86, y: r.minY, width: 0, height: pillH)
            var bubble: CGRect? = nil
            if mode == .compact && sessions >= 2 {
                let bx = placement.isRight ? (r.minX - 8 - pillH) : (r.maxX + 8)
                bubble = CGRect(x: bx, y: r.minY, width: pillH, height: pillH)
            }
            let contentTop: CGFloat = (mode == .peek || mode == .reply) ? (sessions > 0 ? pillH + 2 : 6) : 0
            return IslandLayout(mode: mode, style: .island, placement: placement, rect: r, radius: rad,
                                usesAnchoredAlignment: true, topPadding: 0, detachedBelowSystem: false,
                                bubble: bubble, cut: split, contentTop: contentTop)
        }

        // MARK: 顶部居中（老款 Mac 刘海 / MacBook PROLED 灵动岛）
        let W = windowSize.width
        let cw = geo.cutout.width, ch = geo.cutout.height
        let cut = CGRect(x: W / 2 - cw / 2, y: 0, width: cw, height: ch)

        if geo.style == .notch {
            var r: CGRect, rad: CGFloat
            switch mode {
            case .hidden:
                r = CGRect(x: W / 2 - max(cw, 44) / 2, y: 0, width: max(cw, 44), height: ch); rad = 10
            case .compact:
                let ear = max(86, CGFloat(sessions) * 52 + 16)
                r = CGRect(x: W / 2 - cw / 2 - ear, y: 0, width: cw + 2 * ear, height: ch); rad = min(ch * 0.42, 14)
            case .expanded:
                let w = max(cw + 180, 444)
                r = CGRect(x: W / 2 - w / 2, y: 0, width: w, height: ch + 124); rad = 28
            case .peek:
                let w = max(cw + 180, peekWidth)
                r = CGRect(x: W / 2 - w / 2, y: 0, width: w, height: ch + 14 + peekHeight); rad = Pal.panelRadius
            case .reply:
                let w = max(cw + 200, 442)
                let h = replyHeight ?? 260
                r = CGRect(x: W / 2 - w / 2, y: 0, width: w, height: ch + 14 + h); rad = Pal.panelRadius
            }
            return IslandLayout(mode: mode, style: .notch, placement: placement, rect: r, radius: rad,
                                usesAnchoredAlignment: true, topPadding: 0, detachedBelowSystem: false,
                                bubble: nil, cut: cut, contentTop: ch + 6)
        }

        // PROLED 灵动岛
        let pillH = CGFloat(settings.pillHeight)
        let top = 6 + CGFloat(settings.pillOffset)
        let reserve = geo.hasCutout ? max(cw, CGFloat(settings.systemReserve)) : 24
        let mid = CGRect(x: W / 2 - reserve / 2, y: top, width: reserve, height: pillH)
        let side: CGFloat = 78
        var bubble: CGRect? = nil

        // 若系统音乐灵动岛确实还在中间：自动等高并排到左侧，展开态滑到下方，零重叠
        if let sys = system, mode != .hidden {
            let alignedH = (sys.height >= 26 && sys.height <= 42) ? sys.height : pillH
            let alignedY = (sys.minY >= 2 && sys.minY <= 16) ? sys.minY : top
            let dockRight = sys.minX - 8
            let dockPillW: CGFloat = 166
            let dockPillX = max(12, dockRight - dockPillW)
            let dockCenterX = dockPillX + dockPillW / 2
            switch mode {
            case .compact:
                let r = CGRect(x: dockPillX, y: alignedY, width: dockPillW, height: alignedH)
                if sessions >= 2 { bubble = CGRect(x: max(4, r.minX - 8 - alignedH), y: alignedY, width: alignedH, height: alignedH) }
                let split = CGRect(x: r.minX + 82, y: alignedY, width: 0, height: alignedH)
                return IslandLayout(mode: mode, style: .island, placement: placement, rect: r, radius: alignedH / 2,
                                    usesAnchoredAlignment: false, topPadding: alignedY, detachedBelowSystem: false,
                                    bubble: bubble, cut: split, contentTop: 10)
            case .expanded:
                let w: CGFloat = 436
                let x = min(W - w - 12, max(12, dockCenterX - w / 2 + 70))
                let r = CGRect(x: x, y: alignedY + alignedH + 8, width: w, height: 122)
                return IslandLayout(mode: mode, style: .island, placement: placement, rect: r, radius: 28,
                                    usesAnchoredAlignment: false, topPadding: r.minY, detachedBelowSystem: true,
                                    bubble: nil, cut: mid, contentTop: 0)
            case .peek:
                let w: CGFloat = peekWidth
                let x = min(W - w - 12, max(12, dockCenterX - w / 2 + 70))
                let r = CGRect(x: x, y: alignedY + alignedH + 8, width: w, height: peekHeight)
                return IslandLayout(mode: mode, style: .island, placement: placement, rect: r, radius: Pal.panelRadius,
                                    usesAnchoredAlignment: false, topPadding: r.minY, detachedBelowSystem: true,
                                    bubble: nil, cut: mid, contentTop: 0)
            case .reply:
                let w: CGFloat = 442
                let h = replyHeight ?? 260
                let r = CGRect(x: W / 2 - w / 2, y: alignedY + alignedH + 8, width: w, height: h)
                return IslandLayout(mode: mode, style: .island, placement: placement, rect: r, radius: Pal.panelRadius,
                                    usesAnchoredAlignment: false, topPadding: r.minY, detachedBelowSystem: true,
                                    bubble: nil, cut: mid, contentTop: 0)
            case .hidden:
                break
            }
        }

        // 无系统冲突：使用居中锚点（usesAnchoredAlignment = true），纯宽高弹簧形变，零抖动！
        // 没有开孔的屏幕：展开任务 / 回复面板时顶栏吉祥物还留在原位，给它留出身位，
        // 让面板内容的顶边正好落在吉祥物脚下（吉祥物站在分段开关的上沿，而不是叠在它上面）。
        let perchClearance = max(10, (pillH - max(3, (pillH - 26) / 2) - Pal.panelPad).rounded())
        let topClearance: CGFloat = geo.hasCutout ? (pillH + 6)
            : (((mode == .peek || mode == .reply) && sessions > 0) ? perchClearance : 10)
        var r: CGRect, rad: CGFloat
        var split = mid
        var trailingInset: CGFloat = 12
        switch mode {
        case .hidden:
            let w = max(cw, 74)
            r = CGRect(x: W / 2 - w / 2, y: top, width: w, height: pillH); rad = pillH / 2
        case .compact:
            r = CGRect(x: mid.minX - side, y: top, width: reserve + 2 * side, height: pillH); rad = pillH / 2
            // 菜单栏图标紧挨着开孔往左排。胶囊和小圆泡都不能越过最左边那个图标，放不下就往左长。
            let limit = iconsMinX.map { $0 - iconGap } ?? .infinity
            if r.maxX > limit {
                if !geo.hasCutout {
                    r.origin.x = limit - r.width
                    split = r.insetBy(dx: side, dy: 0)
                } else if limit - cut.maxX >= clockRoom {
                    r.size.width = limit - r.minX
                } else {
                    // 开孔右边只留一小段圆头，吉祥物和计时都排在开孔左边。
                    let right = max(cut.maxX + 8, limit)
                    let left = cut.minX - leftContentWidth
                    r = CGRect(x: left, y: top, width: right - left, height: pillH)
                    split = CGRect(x: left + 74, y: top, width: 0, height: pillH)
                    trailingInset = right - cut.minX + 6
                }
            }
            if sessions >= 2 {
                let onRight = r.maxX + 8 + pillH <= limit
                bubble = CGRect(x: onRight ? r.maxX + 8 : r.minX - 8 - pillH, y: top, width: pillH, height: pillH)
            }
        case .expanded:
            let w = max(reserve + 2 * side, 438)
            r = CGRect(x: W / 2 - w / 2, y: top, width: w, height: topClearance + 118); rad = 32
        case .peek:
            let w = max(reserve + 2 * side, peekWidth)
            r = CGRect(x: W / 2 - w / 2, y: top, width: w, height: topClearance + peekHeight); rad = 30
        case .reply:
            let w = max(reserve + 2 * side, 446)
            let h = replyHeight ?? 260
            r = CGRect(x: W / 2 - w / 2, y: top, width: w, height: topClearance + h); rad = 30
        }
        return IslandLayout(mode: mode, style: .island, placement: placement, rect: r, radius: rad,
                            usesAnchoredAlignment: true, topPadding: top, detachedBelowSystem: false,
                            bubble: bubble, cut: split, contentTop: topClearance, trailingInset: trailingInset)
    }

    /// 和最左边那个菜单栏图标之间留的空。
    static let iconGap: CGFloat = 6
    /// 开孔右边至少要有这么宽，才放得下律动条和「1:02:03」这样的计时。
    static let clockRoom: CGFloat = 86
    /// 计时挪到开孔左边时，开孔左侧要占的宽度（吉祥物舞台 + 律动条 + 计时）。
    static let leftContentWidth: CGFloat = 156

    /// 居中锚定时胶囊偏离面板中线多少。居中的形态恒为 0，展开和收起仍是同一个视图在形变。
    var anchorOffsetX: CGFloat {
        guard usesAnchoredAlignment, !placement.isCorner else { return 0 }
        return rect.midX - Self.windowSize.width / 2
    }
}

/// 窗口和视图共享的状态。
final class IslandModel: ObservableObject {
    @Published var geo: ScreenGeometry
    @Published var peek = false
    @Published var pinned = false
    @Published var peekTab: PeekTab = .tasks
    @Published var expandedDeliveryID: String?
    @Published var crossAITeams: [CrossAITeam] = []
    @Published var expandedTeamID: String?
    @Published var briefingExpanded = false
    @Published var presented = false
    @Published var systemActivity: CGRect?
    /// 最左边那个菜单栏图标的左边缘（面板内坐标）；没读到就是 nil，按居中排。
    @Published var iconsMinX: CGFloat?
    @Published var systemFirst = false
    @Published var systemVisible = false
    /// 实测到的岛面板「用量」页内容高度（不含顶栏与外边距）；首次量到前为 nil。
    @Published var usageContentHeight: CGFloat? = nil
    /// 任务页里按 ⌘ 点选中的吉祥物（会话 key）：拖其中一只，选中的一起出去。面板收起时清空。
    @Published var mascotSelection: Set<String> = []
    /// 已经被拖到屏幕上的吉祥物（会话 key）：面板里那一格只留一个淡影。
    @Published var mascotsOut: Set<String> = []
    /// 任务页每行吉祥物小格的位置（面板内坐标，左上原点），给拖出命中用；不触发重绘。
    var mascotTileRects: [String: CGRect] = [:]
    /// 任务卡片（可滚动的那块）的位置（面板内坐标）：滚出卡片的小格不算命中。
    var taskCardRect: CGRect = .null
    var systemFirstSince = Date.distantPast
    let settings = Settings.shared

    // 页脚栏缓存：只在 quotas / primaryQuota / disabledAgents 变化时重算，避免 30Hz 定时器重复排序与拆字符串。
    private var cachedFooterColumns: [QuotaFooterColumn] = []
    private var cachedFooterQuotas: [AgentQuota] = []
    private var cachedFooterPrimary: [AgentKind: AgentQuota] = [:]
    private var cachedFooterDisabled: Set<String> = []
    private var footerCacheValid = false

    func footerColumns(for monitor: MonitorHub) -> [QuotaFooterColumn] {
        let disabled = settings.disabledAgents
        if footerCacheValid,
           cachedFooterQuotas == monitor.quotas,
           cachedFooterPrimary == monitor.primaryQuota,
           cachedFooterDisabled == disabled {
            return cachedFooterColumns
        }
        let cols = monitor.footerColumns
        cachedFooterColumns = cols
        cachedFooterQuotas = monitor.quotas
        cachedFooterPrimary = monitor.primaryQuota
        cachedFooterDisabled = disabled
        footerCacheValid = true
        return cols
    }

    init() { geo = ScreenGeometry.detect(pref: Settings.shared.style, followPointer: Settings.shared.followPointerDisplay) }

    @discardableResult
    func refresh() -> Bool {
        let next = ScreenGeometry.detect(pref: settings.style, followPointer: settings.followPointerDisplay)
        if next != geo {
            geo = next
            return true
        }
        return false
    }

    /// 任务页卡片最多同时展示的行数（超出时在卡片内部滚动，防止 520/540pt 面板底部裁切）。
    static let maxVisibleTaskRows = 5
    /// 展开态「用量」页最大高度（不顶出 520/540pt 宿主窗口，超出时在内容区内部滚动）。
    static let maxUsagePeekHeight: CGFloat = 472

    static func taskCardHeight(rows: Int) -> CGFloat {
        if rows == 0 { return 60 }
        let visible = min(rows, maxVisibleTaskRows)
        return CGFloat(visible) * 60 + CGFloat(max(0, visible - 1)) * 0.5
    }

    static func peekSize(
        tab: PeekTab,
        taskRows: Int,
        showQuotaBar: Bool,
        footerColumns: [QuotaFooterColumn] = [],
        usageContentHeight: CGFloat? = nil
    ) -> (width: CGFloat, height: CGFloat) {
        switch tab {
        case .tasks:
            let cardH = taskCardHeight(rows: taskRows)
            let footerH: CGFloat = showQuotaBar ? MonitorHub.footerHeight(columns: footerColumns) : 0
            if footerH > 0 {
                // 10 top + 30 header + 10 gap + cardH + footerH（footerH 已含上下各 8pt 内边距）
                return (420, 50 + cardH + footerH)
            } else {
                // 10 top + 30 header + 10 gap + cardH + 10 bottom
                return (420, 60 + cardH)
            }
        case .usage:
            // 10 top + 30 header + 10 gap + usageContentHeight + 10 bottom；首次量到前用 430 兜底，上限不超宿主窗口。
            let total = usageContentHeight.map { ceil(60 + $0) } ?? 430
            return (460, min(maxUsagePeekHeight, max(260, total)))
        }
    }

    /// 回复面板此刻的宽度：直接用 layout 的 .reply 分支算（宽度不随高度变，高度给个占位就行），
    /// 免得这里再抄一遍各种摆放的宽度规则。批准卡片按这个宽度量文字折行。
    private func replyPanelWidth() -> CGFloat {
        IslandLayout.compute(
            geo: geo, settings: settings, sessions: 0, hasBurst: false,
            peek: false, peekHeight: 0, peekWidth: 0, replyHeight: 260,
            system: (!settings.placement.isCorner && geo.style == .island) ? systemRect() : nil
        ).rect.width
    }

    func replyHeight(for req: PendingRequest) -> CGFloat {
        if req.kind == .permission {
            // 卡片外边距 + 头像标题行 + 间距 + 批准正文（按面板真实宽度量）
            let contentW = ApprovalMetrics.contentWidth(panelWidth: replyPanelWidth())
            return min(440, Pal.panelPad * 2 + 36 + Pal.gap + ApprovalMetrics.bodyHeight(req, contentWidth: contentW))
        }
        // 提问卡片（QuickReplyView）：按面板真实宽度量题目折几行，其余按视图里的固定尺寸加起来。
        // 上下内边距 + 头像标题行 36 + 题目 + 选项卡片 + 输入行 28 + 页脚一行小字，中间各隔 Pal.gap；
        // 最后多留 6 避开面板底下的圆角。只有提问文字、没有 questions 的按一道题算（视图里也是这样拼的）。
        let contentW = ApprovalMetrics.contentWidth(panelWidth: replyPanelWidth())
        let titleNS = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let labelNS = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let microNS = NSFont.systemFont(ofSize: 10, weight: .regular)
        let titleLine = ApprovalMetrics.lineHeight(titleNS)
        let labelLine = ApprovalMetrics.lineHeight(labelNS)
        let microLine = ApprovalMetrics.lineHeight(microNS)
        let qs: [(text: String, options: [QuickReplyOption])] = req.questions.isEmpty
            ? [(req.prompt, req.options)]
            : req.questions.map { ($0.question, $0.options) }
        let tallest = qs.map { q -> CGFloat in
            let text = min(ApprovalMetrics.textHeight(q.text, titleNS, width: contentW - 4), 3 * titleLine)
            let opts = Array(q.options.prefix(4))
            var rows: CGFloat = 0
            for o in opts {
                rows += (o.detail?.isEmpty == false) ? labelLine + 2 + microLine + 15 : labelLine + 14
            }
            if opts.count > 1 { rows += CGFloat(opts.count - 1) }      // 行间细线
            return text + Pal.gap + rows        // 没有选项时选项卡片是空的，但前面的间距还在
        }.max() ?? titleLine
        let h = Pal.panelPad * 2 + 36 + Pal.gap + tallest + Pal.gap + 28 + Pal.gap + microLine + 6
        return min(440, max(180, ceil(h)))
    }

    func layout(store: SessionStore, monitor: MonitorHub) -> IslandLayout {
        let n = store.visibleSessions.count
        let taskRows = taskRowCount(store)
        let footerCols: [QuotaFooterColumn] = (presented && peekTab == .tasks && settings.showPeekQuotaBar)
            ? footerColumns(for: monitor)
            : []
        let replyH = store.pendingRequest.map { replyHeight(for: $0) }
        let ps = IslandModel.peekSize(
            tab: peekTab,
            taskRows: taskRows,
            showQuotaBar: settings.showPeekQuotaBar,
            footerColumns: footerCols,
            usageContentHeight: usageContentHeight
        )
        if !presented {
            return IslandLayout.compute(
                geo: geo, settings: settings, sessions: 0, hasBurst: false,
                peek: false, peekHeight: ps.height, peekWidth: ps.width,
                replyHeight: nil, system: nil
            )
        }
        return IslandLayout.compute(
            geo: geo,
            settings: settings,
            sessions: max(n,store.quietCompletions > 0 ? 1 : 0),
            hasBurst: store.displayedBurst != nil,
            peek: peek || pinned,
            peekHeight: ps.height,
            peekWidth: ps.width,
            replyHeight: replyH,
            system: (!settings.placement.isCorner && geo.style == .island) ? systemRect() : nil,
            iconsMinX: iconsMinX
        )
    }

    /// 面板要是展开会占哪块（只算，不改状态）。收起时拿着吉祥物靠近岛，用它判断「是不是要放回岛上」：
    /// 用户是照着展开后的样子（任务上方那只的位子、任务行）去放的，不是照着那条细药丸。
    func expandedLayout(store: SessionStore, monitor: MonitorHub) -> IslandLayout? {
        guard presented else { return nil }
        let footerCols: [QuotaFooterColumn] = (peekTab == .tasks && settings.showPeekQuotaBar)
            ? footerColumns(for: monitor)
            : []
        let ps = IslandModel.peekSize(
            tab: peekTab,
            taskRows: taskRowCount(store),
            showQuotaBar: settings.showPeekQuotaBar,
            footerColumns: footerCols,
            usageContentHeight: usageContentHeight
        )
        return IslandLayout.compute(
            geo: geo, settings: settings, sessions: store.visibleSessions.count, hasBurst: false,
            peek: true, peekHeight: ps.height, peekWidth: ps.width, replyHeight: nil,
            system: (!settings.placement.isCorner && geo.style == .island) ? systemRect() : nil
        )
    }

    private func systemRect() -> CGRect? {
        if let a = systemActivity { return a }
        guard geo.hasCutout, systemFirst,
              !systemVisible || Date().timeIntervalSince(systemFirstSince) < 2.5 else { return nil }
        let W = IslandLayout.windowSize.width
        let w = max(geo.cutout.width, CGFloat(settings.systemReserve))
        return CGRect(x: W / 2 - w / 2, y: 6, width: w, height: CGFloat(settings.pillHeight))
    }
}

/// 展开面板「任务」页底部的单家额度栏数据。
struct QuotaFooterColumn: Identifiable, Equatable {
    let agent: AgentKind
    let rows: [AgentQuota]       // 已按规则排序，最多 3 行；空表示「暂无数据」
    let primaryQuotaId: String?  // 决定这家心情的窗口（ringQuota(for: agent)?.id）
    var id: AgentKind { agent }
}

extension MonitorHub {
    var visibleQuotas: [AgentQuota] { quotas.filter { Settings.shared.isEnabled($0.agent) } }

    var compactAgentQuotas: [AgentQuota] {
        AgentKind.allCases.compactMap { a in
            guard Settings.shared.isEnabled(a) else { return nil }
            return ringQuota(for: a)
        }
    }

    /// 展开面板「任务」页底部的各家额度栏：
    /// 所有启用家都没有数据时返回空数组（不显示页脚）；只要有任意一家有数据，就列出全部启用家，缺失数据的家按「暂无数据」占一栏。
    var footerColumns: [QuotaFooterColumn] {
        let enabled = AgentKind.allCases.filter { Settings.shared.isEnabled($0) }
        guard !enabled.isEmpty, !visibleQuotas.isEmpty else { return [] }
        return enabled.map { agent in
            QuotaFooterColumn(
                agent: agent,
                rows: sortedFooterQuotas(for: agent),
                primaryQuotaId: ringQuota(for: agent)?.id
            )
        }
    }

    /// 按包 03b 规则排序某家的全部窗口，最多保留 3 行：
    /// 1) 含「小时」在前；2) 不带「 · 」限定词在前；3) 限定词与 ringQuota(for:) 相同在前；4) 其余保持原序。
    func sortedFooterQuotas(for agent: AgentKind) -> [AgentQuota] {
        let indexed = quotas.enumerated().filter { $0.element.agent == agent }
        let ringQual = ringQuota(for: agent).flatMap { Self.windowQualifier($0.window) }
        let sorted = indexed.sorted { lhs, rhs in
            let lk = Self.footerSortKey(lhs.element.window, index: lhs.offset, ringQualifier: ringQual)
            let rk = Self.footerSortKey(rhs.element.window, index: rhs.offset, ringQualifier: ringQual)
            return lk < rk
        }
        return Array(sorted.prefix(3).map(\.element))
    }

    /// 页脚高度公式（包 03b）：
    /// r = 各家行数的最大值（1...3，无数据的家按 1 行算）。
    /// n = 1：8 + r * 16 + (r - 1) * 2 + 8
    /// n >= 2：8 + 16 + 2 + r * 14 + (r - 1) * 2 + 8
    static func footerHeight(columns: [QuotaFooterColumn]) -> CGFloat {
        let n = columns.count
        guard n > 0 else { return 0 }
        let r = max(1, min(3, columns.map { max(1, $0.rows.count) }.max() ?? 1))
        if n == 1 {
            return 8 + CGFloat(r) * 16 + CGFloat(r - 1) * 2 + 8
        }
        return 8 + 16 + 2 + CGFloat(r) * 14 + CGFloat(r - 1) * 2 + 8
    }

    /// 两家 / 三家并排时的短标签规则（跟随语言设置）。
    static func shortFooterWindowLabel(_ raw: String) -> String {
        let w = raw.trimmingCharacters(in: .whitespaces)
        if w == "5 小时" || w == "5小时" { return "5h" }
        if w == "每周" { return L("每周", "Wk") }

        func shortenQualifier(_ q: String) -> String {
            q == "Claude/GPT" ? "C/GPT" : q
        }

        let parts = w.components(separatedBy: " · ")
        if parts.count == 2 {
            let lhs = parts[0].trimmingCharacters(in: .whitespaces)
            let rhs = parts[1].trimmingCharacters(in: .whitespaces)
            if lhs == "每周" {
                return shortenQualifier(rhs)
            }
            if rhs == "5 小时" || rhs == "5小时" {
                return "\(shortenQualifier(lhs)) 5h"
            }
            if rhs == "每周" {
                let q = shortenQualifier(lhs)
                return L("\(q) 周", "\(q) wk")
            }
        }
        return localizeWindow(raw)
    }

    private static func isWindowTerm(_ part: String) -> Bool {
        part.contains("小时") || part.contains("每周") || part.contains("每月") || part.contains("天")
    }

    private static func windowQualifier(_ window: String) -> String? {
        let parts = window.components(separatedBy: " · ")
        guard parts.count >= 2 else { return nil }
        let lhs = parts[0].trimmingCharacters(in: .whitespaces)
        let rhs = parts[1].trimmingCharacters(in: .whitespaces)
        if isWindowTerm(lhs) && !isWindowTerm(rhs) { return rhs }
        if isWindowTerm(rhs) && !isWindowTerm(lhs) { return lhs }
        return rhs
    }

    private static func footerSortKey(_ window: String, index: Int, ringQualifier: String?) -> (Int, Int, Int, Int) {
        let k1 = window.contains("小时") ? 0 : 1
        let hasQual = window.contains(" · ")
        let k2 = hasQual ? 1 : 0
        let k3: Int = {
            guard hasQual, let q = windowQualifier(window), let rq = ringQualifier else { return 1 }
            return q == rq ? 0 : 1
        }()
        return (k1, k2, k3, index)
    }
}
