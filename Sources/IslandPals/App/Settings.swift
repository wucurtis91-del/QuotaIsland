import Foundation
import Combine

enum IslandPlacement: String, CaseIterable {
    case topCenter, topLeft, topRight, bottomLeft, bottomRight
    var label: String {
        switch self {
        case .topCenter: return L("顶部灵动岛 / 刘海", "Top Dynamic Island / Notch")
        case .topLeft: return L("屏幕左上角", "Top-Left Corner")
        case .topRight: return L("屏幕右上角", "Top-Right Corner")
        case .bottomLeft: return L("屏幕左下角", "Bottom-Left Corner")
        case .bottomRight: return L("屏幕右下角", "Bottom-Right Corner")
        }
    }
    var isCorner: Bool { self != .topCenter }
    var isBottom: Bool { self == .bottomLeft || self == .bottomRight }
    var isRight: Bool { self == .topRight || self == .bottomRight }
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
}

enum StylePreference: String, CaseIterable {
    case auto, island, notch
    var label: String {
        switch self {
        case .auto: return L("自动（按屏幕）", "Auto (By Display)")
        case .island: return L("MacBook PROLED 灵动岛", "MacBook PROLED Island")
        case .notch: return L("老款 Mac 刘海", "Classic Mac Notch")
        }
    }
}

enum IslandAppearance: String, CaseIterable {
    case liquidGlass, classicSolid
    var label: String {
        switch self {
        case .liquidGlass: return L("液态玻璃", "Liquid Glass")
        case .classicSolid: return L("经典纯黑", "Classic Solid")
        }
    }
    var subtitle: String {
        switch self {
        case .liquidGlass: return L("半透明暗色玻璃、高光描边与柔和阴影", "Translucent dark glass, specular rim & soft shadow")
        case .classicSolid: return L("纯黑 OLED 质感，极低开销", "Pure OLED black surface, ultra-low overhead")
        }
    }
}

enum CoexistenceMode: String, CaseIterable {
    case palFirst, smartDodge
    var label: String {
        switch self {
        case .palFirst: return L("QuotaIsland 优先（推荐，自动隐藏系统声音胶囊）", "QuotaIsland First (Auto-hide system audio pill)")
        case .smartDodge: return L("并排避让（系统声音胶囊留中间，我们滑到左边）", "Side-by-Side Dodge (Dock beside system pill)")
        }
    }
    var subtitle: String {
        switch self {
        case .palFirst: return L("只尝试隐藏同屏的「播放中」，收起后再放回。其他系统提示保持可见。打字时暂停自动操作，可在岛上划一下切换优先级。", "Temporarily hides Now Playing on the same display. Other indicators stay visible. Automatic menu actions pause while typing. Swipe to switch priority.")
        case .smartDodge: return L("保留系统提示，QuotaIsland 在同一块屏幕上靠左并排显示。", "Keeps system activities visible and docks to their left only on the same display.")
        }
    }
}

enum StageEscapeMode: String, CaseIterable {
    case off, perimeter, fullScreen
    var label: String {
        switch self {
        case .off: return L("关", "Off")
        case .perimeter: return L("只在岛周围", "Around Island Only")
        case .fullScreen: return L("偶尔满屏跑", "Occasional Full-Screen")
        }
    }
    var shortLabel: String {
        switch self {
        case .off: return L("关", "Off")
        case .perimeter: return L("只在岛周围", "Around Island")
        case .fullScreen: return L("偶尔满屏跑", "Full-Screen")
        }
    }
}

enum IslandFocus: String, CaseIterable {
    case normal, quiet, presentation
    var label: String {
        switch self {
        case .normal: return L("正常提醒","Normal")
        case .quiet: return L("安静模式","Quiet")
        case .presentation: return L("演示隐私","Presentation")
        }
    }
}

/// 用户设置，存在 UserDefaults（com.keao.islandpals）。
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d: UserDefaults
    @Published private(set) var focus: IslandFocus
    @Published private(set) var focusUntil: Date?
    var privateDisplay: Bool { focus == .presentation }
    func setFocus(_ mode:IslandFocus,minutes:Int? = nil,now:Date = Date()) {
        let until = mode == .normal ? nil : minutes.map { now.addingTimeInterval(Double($0)*60) }
        d.set(mode.rawValue, forKey:"islandFocus")
        d.set(until,forKey:"islandFocusUntil")
        focusUntil = until
        focus = mode
    }
    func expireFocus(at now: Date) {
        if let end = focusUntil, now >= end { setFocus(.normal) }
    }

    @Published var language: AppLanguage { didSet { d.set(language.rawValue, forKey: "language") } }
    @Published var style: StylePreference { didSet { d.set(style.rawValue, forKey: "style") } }
    @Published var placement: IslandPlacement { didSet { d.set(placement.rawValue, forKey: "placement") } }
    @Published var appearance: IslandAppearance { didSet { d.set(appearance.rawValue, forKey: "appearance") } }
    /// 展开态液态玻璃的缓动黑渐变浓度控制（shade = 0.20 + glassOpacity * 0.30，默认 0.62 对应 0.386）。
    @Published var glassOpacity: Double { didSet { d.set(glassOpacity, forKey: "glassOpacity") } }
    @Published var coexistence: CoexistenceMode { didSet { d.set(coexistence.rawValue, forKey: "coexistence") } }
    /// 跟随鼠标所在屏幕与当前活跃桌面。
    @Published var followPointerDisplay: Bool { didSet { d.set(followPointerDisplay, forKey: "followPointerDisplay") } }
    @Published var hoverPeek: Bool { didSet { d.set(hoverPeek, forKey: "hoverPeek") } }
    @Published var showPeekQuotaBar: Bool { didSet { d.set(showPeekQuotaBar, forKey: "showPeekQuotaBar") } }
    /// 做完的会话留在列表里变成「已完成」一行，方便点击跳回或手动清除。
    @Published var keepFinishedCards: Bool { didSet { d.set(keepFinishedCards, forKey: "keepFinishedCards") } }
    /// 后台会话需要 grill / 选择 / 审批时，在当前桌面自动弹出快捷回复小窗。
    @Published var autoQuickReply: Bool { didSet { d.set(autoQuickReply, forKey: "autoQuickReply") } }
    @Published var sound: Bool { didSet { d.set(sound, forKey: "sound") } }
    @Published var showSnippets: Bool { didSet { d.set(showSnippets, forKey: "showSnippets") } }
    /// 跑得比这短的任务结束时不放庆祝动画（秒）。
    @Published var celebrateMinSeconds: Double { didSet { d.set(celebrateMinSeconds, forKey: "celebrateMin") } }
    /// 灵动岛胶囊的高度和上下微调（点）。
    @Published var pillHeight: Double { didSet { d.set(pillHeight, forKey: "pillHeight2") } }
    @Published var pillOffset: Double { didSet { d.set(pillOffset, forKey: "pillOffset2") } }
    /// 中间给系统灵动岛留的宽度（点）。
    /// 岛亮着时把挤到开孔旁边的菜单栏图标收进「«」。
    @Published var tidyMenuBar: Bool { didSet { d.set(tidyMenuBar, forKey: "tidyMenuBar") } }
    @Published var systemReserve: Double { didSet { d.set(systemReserve, forKey: "systemReserve") } }
    /// 灵动岛里不显示的 AI 列表。
    @Published var disabledAgents: Set<String> { didSet { d.set(Array(disabledAgents), forKey: "disabledAgents") } }
    /// 桌面小组件里不显示的 AI 列表（可与灵动岛分开自定义，比如只看 Claude 和反重力）。
    @Published var widgetDisabledAgents: Set<String> { didSet { d.set(Array(widgetDisabledAgents), forKey: "widgetDisabledAgents") } }
    /// 出岛动画档位（关 / 只在岛周围 / 偶尔满屏跑）。
    @Published var stageEscapeMode: StageEscapeMode { didSet { d.set(stageEscapeMode.rawValue, forKey: "stageEscapeMode") } }
    /// A zero interval or stay independently selects the original automatic timing.
    @Published var outingIntervalMinutes: Double { didSet { d.set(outingIntervalMinutes, forKey: "outingIntervalMinutes") } }
    /// 岛外停留时间（秒）：0 = 自动，`outingStayUnlimited`（-1）= 不限时，其余是 `outingStayStops` 里的一档。
    @Published var outingStaySeconds: Double { didSet { d.set(outingStaySeconds, forKey: "outingStaySeconds") } }
    /// 「不限时」：一直待在外面，直到你把它拎回岛上（全屏、共享屏幕等礼仪检查照样会叫它回去）。
    static let outingStayUnlimited: Double = -1
    /// 设置里能选的停留档位（秒），从短到长，最后一档是不限时。
    static let outingStayStops: [Double] = [0, 10, 20, 30, 45, 60, 90, 120, 180, 300,
                                           600, 900, 1200, 1800, 2700, 3600, 7200, outingStayUnlimited]
    /// 实际用的停留上限：nil = 自动；`.infinity` = 不限时。
    var outingStayLimit: Double? {
        if outingStaySeconds < 0 { return .infinity }
        return outingStaySeconds > 0 ? outingStaySeconds : nil
    }
    /// 存着的秒数最接近哪一档（旧版本存的 5 秒一格的值也能对上）。
    static func outingStayStopIndex(for seconds: Double) -> Int {
        if seconds < 0 { return outingStayStops.count - 1 }
        var best = 0
        for (i, v) in outingStayStops.enumerated() where v >= 0 && abs(v - seconds) < abs(outingStayStops[best] - seconds) {
            best = i
        }
        return best
    }
    /// 是否允许出岛舞台出现在系统截图与录屏里（默认关，对应 sharingType = .none）。
    @Published var stageAllowCapture: Bool { didSet { d.set(stageAllowCapture, forKey: "stageAllowCapture") } }
    /// 鼠标互动（岛内摸一摸 / 连点彩蛋，以及岛外拎起甩出）。
    @Published var mouseInteractionEnabled: Bool { didSet { d.set(mouseInteractionEnabled, forKey: "mouseInteractionEnabled") } }

    init(defaults: UserDefaults = .standard) {
        d = defaults
        focus = IslandFocus(rawValue:defaults.string(forKey:"islandFocus") ?? "") ?? .normal
        focusUntil = defaults.object(forKey:"islandFocusUntil") as? Date
        language = AppLanguage(rawValue: d.string(forKey: "language") ?? "") ?? .auto
        style = StylePreference(rawValue: d.string(forKey: "style") ?? "") ?? .auto
        placement = IslandPlacement(rawValue: d.string(forKey: "placement") ?? "") ?? .topCenter
        appearance = IslandAppearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .liquidGlass
        glassOpacity = d.object(forKey: "glassOpacity") as? Double ?? 0.62
        coexistence = CoexistenceMode(rawValue: d.string(forKey: "coexistence") ?? "") ?? .palFirst
        followPointerDisplay = d.object(forKey: "followPointerDisplay") as? Bool ?? true
        hoverPeek = d.object(forKey: "hoverPeek") as? Bool ?? true
        showPeekQuotaBar = d.object(forKey: "showPeekQuotaBar") as? Bool ?? true
        keepFinishedCards = d.object(forKey: "keepFinishedCards") as? Bool ?? true
        autoQuickReply = d.object(forKey: "autoQuickReply") as? Bool ?? true
        sound = d.object(forKey: "sound") as? Bool ?? false
        showSnippets = d.object(forKey: "showSnippets") as? Bool ?? true
        celebrateMinSeconds = d.object(forKey: "celebrateMin") as? Double ?? 8
        pillHeight = d.object(forKey: "pillHeight2") as? Double ?? 35
        pillOffset = d.object(forKey: "pillOffset2") as? Double ?? 0
        tidyMenuBar = d.object(forKey: "tidyMenuBar") as? Bool ?? true
        systemReserve = d.object(forKey: "systemReserve") as? Double ?? 140
        disabledAgents = Set(d.stringArray(forKey: "disabledAgents") ?? [])
        if let savedWidget = d.stringArray(forKey: "widgetDisabledAgents") {
            widgetDisabledAgents = Set(savedWidget)
        } else {
            widgetDisabledAgents = Set(d.stringArray(forKey: "disabledAgents") ?? [])
        }
        stageEscapeMode = StageEscapeMode(rawValue: d.string(forKey: "stageEscapeMode") ?? "") ?? .fullScreen
        outingIntervalMinutes = min(120, max(0, d.double(forKey: "outingIntervalMinutes").rounded()))
        let savedStay = d.double(forKey: "outingStaySeconds")
        outingStaySeconds = savedStay < 0 ? Self.outingStayUnlimited : min(7200, max(0, (savedStay / 5).rounded() * 5))
        stageAllowCapture = d.object(forKey: "stageAllowCapture") as? Bool ?? false
        mouseInteractionEnabled = d.object(forKey: "mouseInteractionEnabled") as? Bool ?? true
    }

    func isEnabled(_ a: AgentKind) -> Bool { !disabledAgents.contains(a.rawValue) }
    func toggle(_ a: AgentKind) {
        if disabledAgents.contains(a.rawValue) { disabledAgents.remove(a.rawValue) } else { disabledAgents.insert(a.rawValue) }
    }

    func isWidgetEnabled(_ a: AgentKind) -> Bool { !widgetDisabledAgents.contains(a.rawValue) }
    func toggleWidget(_ a: AgentKind) {
        if widgetDisabledAgents.contains(a.rawValue) {
            widgetDisabledAgents.remove(a.rawValue)
        } else {
            // 至少保留一家，避免小组件空白
            if widgetDisabledAgents.count < AgentKind.allCases.count - 1 {
                widgetDisabledAgents.insert(a.rawValue)
            }
        }
    }

    var enabledWidgetAgents: [AgentKind] {
        AgentKind.allCases.filter { isWidgetEnabled($0) }
    }
}
