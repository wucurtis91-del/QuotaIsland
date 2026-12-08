import AppKit
import SwiftUI

/// 设置窗口四个分区（方案 A 底部坞短名：用量 / 外观 / 交互 / AI）。
enum SettingsTab: String, CaseIterable, Identifiable {
    case usage, look, interact, agents

    var id: String { rawValue }

    var order: Int {
        switch self {
        case .usage: return 0
        case .look: return 1
        case .interact: return 2
        case .agents: return 3
        }
    }

    var dockTitle: String {
        switch self {
        case .usage: return L("用量", "Usage")
        case .look: return L("外观", "Look")
        case .interact: return L("交互", "Interact")
        case .agents: return L("AI", "AI")
        }
    }

    var glyph: [String] {
        switch self {
        case .usage: return NightGlyph.usage
        case .look: return NightGlyph.look
        case .interact: return NightGlyph.interact
        case .agents: return NightGlyph.ai
        }
    }
}

/// 主窗口 / 偏好设置控制器。
/// 重要：始终保持 App 为 .accessory（LSUIElement），绝不切 .regular，
/// 否则 macOS 会剥夺灵动岛面板在全屏和其他桌面 Space 的跨空间置顶跟随权限。
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private var navState: SettingsNavState?
    private var lastOrigin: NSPoint?

    /// 关窗后把 SwiftUI 视图树一起放掉。实测（第 32 版）：只隐藏不销毁时，窗口里的动画和可交互玻璃
    /// 还在后台一直重算，占 10–15% CPU；下次打开重新建一个窗口很便宜。
    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, w === window else { return }
        lastOrigin = w.frame.origin
        window = nil
        navState = nil
        DispatchQueue.main.async { w.contentView = nil }
    }

    /// 原有入口保持兼容：窗口已开则直接前置并保留当前页，未开则默认打开用量页（全部）。
    func show(store: SessionStore, model: IslandModel, systemTrusted: @escaping () -> Bool) {
        showWindow(store: store, model: model, systemTrusted: systemTrusted, tab: nil, agent: nil)
    }

    /// 扩展入口：仅切换分区，保留当前聚焦的 AI。
    func show(store: SessionStore, model: IslandModel, systemTrusted: @escaping () -> Bool,
              tab: SettingsTab) {
        showWindow(store: store, model: model, systemTrusted: systemTrusted, tab: tab, agent: nil)
    }

    /// 扩展入口：支持直接打开指定分区与聚焦某家 AI（供桌面小组件链接 islandpals://usage/<agent> 调用）。
    func show(store: SessionStore, model: IslandModel, systemTrusted: @escaping () -> Bool,
              tab: SettingsTab, agent: AgentKind?) {
        showWindow(store: store, model: model, systemTrusted: systemTrusted, tab: tab, agent: .some(agent))
    }

    private func showWindow(store: SessionStore, model: IslandModel, systemTrusted: @escaping () -> Bool,
                            tab: SettingsTab?, agent: AgentKind??) {
        let agent: AgentKind?? = agent.map { $0.flatMap { Settings.shared.isEnabled($0) ? $0 : nil } }
        if let w = window {
            if let tab { navState?.tab = tab }
            if let agent { navState?.focusAgent = agent }
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let nav = SettingsNavState(tab: tab ?? .usage, focusAgent: agent ?? nil)
        let root = SettingsRootView(store: store, model: model, nav: nav, systemTrusted: systemTrusted)
        let host = SettingsHostingView(rootView: root)
        host.sizingOptions = []
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Night.windowWidth, height: Night.windowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.title = L("QuotaIsland · 额度岛", "QuotaIsland")
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = false
        w.isReleasedWhenClosed = false
        w.delegate = self
        if let o = lastOrigin { w.setFrameOrigin(o) } else { w.center() }
        w.contentView = host
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.navState = nav
        self.window = w
    }
}

// MARK: - 窗口拖动与首击生效（按 FIX-window-drag.swift）

/// 设置窗口宿主视图：acceptsFirstMouse 返回 true，窗口不在最前时第一下点击控件即可生效。
final class SettingsHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 允许从没有控件占用的任意空白处拖动窗口；按钮、开关、滑块等内部控件优先响应。
struct PalWindowDrag: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
        } else {
            content
                .contentShape(Rectangle())
                .gesture(LegacyWindowDrag())
        }
    }
}

/// macOS 14 无 WindowDragGesture：转交给 AppKit 原生窗口拖动。
private struct LegacyWindowDrag: Gesture {
    final class Box { var started = false }
    let box = Box()

    var body: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { _ in
                guard !box.started, let e = NSApp.currentEvent, let w = e.window else { return }
                box.started = true
                w.performDrag(with: e)
            }
            .onEnded { _ in box.started = false }
    }
}

extension View {
    /// 施加于全尺寸内容（贴顶边）窗口的根视图上一次。
    func palWindowDraggable() -> some View { modifier(PalWindowDrag()) }
}
