import AppKit
import ServiceManagement

/// 菜单栏里的小螃蟹图标：支持中英双语切换、打开主窗口、演示、外观与停靠位置、AI 开关、退出。
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let store: SessionStore
    private let model: IslandModel
    private let settings = Settings.shared
    private let endOfTasks = NSMenuItem.separator()
    private var taskMenuTimer: Timer?
    var onToggleSystemFirst: (() -> Void)?
    var onDemoOuting: ((EscapeDirector.OutingTier) -> Void)?
    var systemTrusted: (() -> Bool)?

    init(store: SessionStore, model: IslandModel) {
        self.store = store
        self.model = model
        super.init()
        item.button?.image = StatusMenuController.crabIcon()
        item.button?.toolTip = "QuotaIsland"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    static func crabIcon() -> NSImage {
        let rows = Sprites.crab
        let px: CGFloat = 1.5
        let size = NSSize(width: CGFloat(rows[0].count) * px + 2, height: 18)
        let img = NSImage(size: size, flipped: true) { _ in
            let orange = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
            let y0 = (18 - CGFloat(rows.count) * px) / 2
            for (r, row) in rows.enumerated() {
                for (k, ch) in row.enumerated() where ch != "." {
                    (ch == "K" ? NSColor.black : orange).setFill()
                    NSRect(x: 1 + CGFloat(k) * px, y: y0 + CGFloat(r) * px, width: px, height: px).fill()
                }
            }
            return true
        }
        img.isTemplate = false
        return img
    }

    func menuWillOpen(_ menu: NSMenu) {
        taskMenuTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self, weak menu] _ in
            guard let self, let menu else { return }
            self.refreshTaskRows(in: menu)
        }
        taskMenuTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func menuDidClose(_ menu: NSMenu) {
        taskMenuTimer?.invalidate()
        taskMenuTimer = nil
    }

    private func refreshTaskRows(in menu: NSMenu) {
        guard let header = menu.items.first, let separator = menu.items.firstIndex(of: endOfTasks) else { return }
        let sessions = store.visibleSessions
        let n = sessions.count
        let title = n == 0 ? L("QuotaIsland · 当前没有任务在跑", "QuotaIsland · No active tasks")
            : L("QuotaIsland · \(n) 个任务在跑", "QuotaIsland · \(n) active")
        if header.title != title { header.title = title }
        let rowCount = separator - 1
        if rowCount > n {
            for index in stride(from: rowCount, to: n, by: -1) { menu.removeItem(at: index) }
        }
        for (index, session) in sessions.enumerated() {
            let row: NSMenuItem
            if index < rowCount {
                row = menu.items[index + 1]
            } else {
                row = NSMenuItem(title: "", action: #selector(jumpSession(_:)), keyEquivalent: "")
                row.target = self
                menu.insertItem(row, at: index + 1)
            }
            var label = "   ↗ \(session.agent.displayName)：\(session.title)"
            if let group = store.workerGroup(for: session) {
                label += L(" · 子任务 \(group.running)/\(group.workers.count) 运行中",
                           " · \(group.running)/\(group.workers.count) workers running")
            }
            if row.title != label { row.title = label }
            if row.representedObject as? String != session.key { row.representedObject = session.key }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let header = NSMenuItem()
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(endOfTasks)
        refreshTaskRows(in: menu)

        let prefs = NSMenuItem(title: L("偏好设置与桌面小组件…", "Settings & Widgets…"), action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)

        let refreshQ = NSMenuItem(title: L("立刻刷新三家额度", "Refresh Quotas Now"), action: #selector(refreshQuotas), keyEquivalent: "r")
        refreshQ.target = self
        menu.addItem(refreshQ)
        menu.addItem(.separator())

        let demo = NSMenu()
        let demos: [(String, String, AgentKind?)] = [
            (L("跨桌面 Grill 追问小窗", "Cross-Space Grill Popup"), "grill", .claude),
            (L("跨桌面权限确认小窗", "Permission Approval Popup"), "approval", .claude),
            (L("三个一起跑（测试大图标跳转）", "Run All 3 Agents"), "three", nil),
            (L("完成冲击波动画", "Completion Shockwave"), "done", .claude),
            (L("全部演示一遍（约 70 秒）", "Full Demo Tour (~70s)"), "all", nil),
            (L("打招呼", "Greeting"), "hello", nil),
            (L("Claude 开始干活", "Start Claude"), "start", .claude),
            (L("Codex 开始干活", "Start Codex"), "start", .codex),
            (L("Antigravity 开始干活", "Start Antigravity"), "start", .antigravity),
            (L("轮一遍干活动画", "Cycle Tool Animations"), "tools", .claude),
            (L("边干边玩", "Idle Play"), "play", .claude),
            (L("归档", "Archive"), "archive", .claude),
            (L("出错", "Error"), "error", .claude),
            (L("整理记忆", "Compacting"), "compact", .claude),
            (L("推代码", "Git Push"), "push", .claude),
            (L("全部收起", "Clear All"), "clear", nil),
            (L("彩蛋：生日", "Egg: Birthday"), "egg-birthday", nil),
            (L("彩蛋：双子座流星雨", "Egg: Geminids"), "egg-geminids", .antigravity),
            (L("彩蛋：日食", "Egg: Eclipse"), "egg-eclipse", .antigravity),
            (L("彩蛋：屏保撞角", "Egg: Screensaver Corner"), "egg-saver", .codex),
            (L("出岛：周边", "Outing: Nearby"), "outing-perimeter", nil),
            (L("出岛：满屏", "Outing: Full Screen"), "outing-fullscreen", nil),
        ]
        for (title, kind, agent) in demos {
            let it = NSMenuItem(title: title, action: #selector(runDemo(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = [kind, agent?.rawValue ?? ""]
            demo.addItem(it)
        }
        let demoItem = NSMenuItem(title: L("演示", "Demo"), action: nil, keyEquivalent: "")
        demoItem.submenu = demo
        menu.addItem(demoItem)

        let style = NSMenu()
        for p in IslandPlacement.allCases {
            let it = NSMenuItem(title: L("位置：", "Position: ") + p.label, action: #selector(setPlacement(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = p.rawValue
            it.state = settings.placement == p ? .on : .off
            style.addItem(it)
        }
        style.addItem(.separator())
        for s in StylePreference.allCases {
            let it = NSMenuItem(title: s.label, action: #selector(setStyle(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = s.rawValue
            it.state = settings.style == s ? .on : .off
            style.addItem(it)
        }
        style.addItem(.separator())
        for ap in IslandAppearance.allCases {
            let it = NSMenuItem(title: L("材质：", "Material: ") + ap.label, action: #selector(setAppearance(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = ap.rawValue
            it.state = settings.appearance == ap ? .on : .off
            style.addItem(it)
        }
        let styleItem = NSMenuItem(title: L("外观与形态", "Appearance & Position"), action: nil, keyEquivalent: "")
        styleItem.submenu = style
        menu.addItem(styleItem)

        if model.geo.style == .island && !settings.placement.isCorner {
            let sys = NSMenu()
            for m in CoexistenceMode.allCases {
                let it = NSMenuItem(title: m.label, action: #selector(setCoexistence(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = m.rawValue
                it.state = settings.coexistence == m ? .on : .off
                sys.addItem(it)
            }
            sys.addItem(.separator())
            if systemTrusted?() == true {
                let ok = NSMenuItem(title: L("辅助功能权限：已开", "Accessibility: Granted"), action: nil, keyEquivalent: "")
                ok.isEnabled = false
                sys.addItem(ok)
            } else {
                let ask = NSMenuItem(title: L("去打开辅助功能权限（避免与声音胶囊冲突）", "Grant Accessibility Permission…"), action: #selector(openAccessibility), keyEquivalent: "")
                ask.target = self
                sys.addItem(ask)
            }
            let sysItem = NSMenuItem(title: L("和系统灵动岛", "System Dynamic Island"), action: nil, keyEquivalent: "")
            sysItem.submenu = sys
            menu.addItem(sysItem)
        }

        let agents = NSMenu()
        for a in AgentKind.allCases {
            let it = NSMenuItem(title: a.displayName, action: #selector(toggleAgent(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = a.rawValue
            it.state = settings.isEnabled(a) ? .on : .off
            agents.addItem(it)
        }
        let agentsItem = NSMenuItem(title: L("灵动岛显示哪几家", "Island Agents"), action: nil, keyEquivalent: "")
        agentsItem.submenu = agents
        menu.addItem(agentsItem)

        let widgetAgents = NSMenu()
        for a in AgentKind.allCases {
            let it = NSMenuItem(title: a.displayName, action: #selector(toggleWidgetAgent(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = a.rawValue
            it.state = settings.isWidgetEnabled(a) ? .on : .off
            widgetAgents.addItem(it)
        }
        let widgetItem = NSMenuItem(title: L("桌面小组件显示哪几家", "Desktop Widget Agents"), action: nil, keyEquivalent: "")
        widgetItem.submenu = widgetAgents
        menu.addItem(widgetItem)

        let langMenu = NSMenu()
        for l in AppLanguage.allCases {
            let it = NSMenuItem(title: l.label, action: #selector(setLanguage(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = l.rawValue
            it.state = settings.language == l ? .on : .off
            langMenu.addItem(it)
        }
        let langItem = NSMenuItem(title: L("语言 / Language", "Language / 语言"), action: nil, keyEquivalent: "")
        langItem.submenu = langMenu
        menu.addItem(langItem)

        menu.addItem(.separator())
        menu.addItem(toggle(L("跟随当前桌面与屏幕", "Follow Active Display & Space"), settings.followPointerDisplay, #selector(toggleFollow)))
        menu.addItem(toggle(L("鼠标滑到岛上展开", "Expand on Hover"), settings.hoverPeek, #selector(toggleHover)))
        menu.addItem(toggle(L("跨桌面 Grill 快捷回复弹窗", "Cross-Space Quick Reply"), settings.autoQuickReply, #selector(toggleQuickReply)))
        menu.addItem(toggle(L("开机自动启动", "Launch at Login"), SMAppService.mainApp.status == .enabled, #selector(toggleLogin)))
        menu.addItem(.separator())
        let update = NSMenuItem(title: ReleaseUpdater.shared.menuTitle, action: #selector(checkForUpdates), keyEquivalent: "")
        update.target = self
        menu.addItem(update)
        ReleaseUpdater.shared.refreshMenuItem(update)
        let quit = NSMenuItem(title: L("退出 QuotaIsland", "Quit QuotaIsland"), action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func toggle(_ title: String, _ on: Bool, _ sel: Selector) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        it.target = self
        it.state = on ? .on : .off
        return it
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.show(store: store, model: model, systemTrusted: systemTrusted ?? { false })
    }
    @objc private func refreshQuotas() {
        MonitorModule.refreshNow()
        TokenAnalyticsStore.shared.refreshNow()
        WidgetSync.shared.syncNow(force: true)
    }
    @objc private func jumpSession(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let s = store.visibleSessions.first(where: { $0.key == key }) else { return }
        store.jump(to: s)
    }
    @objc private func runDemo(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String] else { return }
        if pair[0] == "outing-perimeter" {
            onDemoOuting?(.perimeter)
            return
        }
        if pair[0] == "outing-fullscreen" {
            onDemoOuting?(.fullScreen)
            return
        }
        store.demo(kind: pair[0], agent: AgentKind(loose: pair[1]))
    }
    @objc private func setPlacement(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let p = IslandPlacement(rawValue: raw) { settings.placement = p }
    }
    @objc private func setStyle(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let s = StylePreference(rawValue: raw) { settings.style = s }
    }
    @objc private func setAppearance(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let a = IslandAppearance(rawValue: raw) { settings.appearance = a }
    }
    @objc private func setCoexistence(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let c = CoexistenceMode(rawValue: raw) { settings.coexistence = c }
    }
    @objc private func setLanguage(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let l = AppLanguage(rawValue: raw) {
            settings.language = l
            WidgetSync.shared.syncNow(force: true)
        }
    }
    @objc private func toggleAgent(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let a = AgentKind(rawValue: raw) { settings.toggle(a) }
    }
    @objc private func toggleWidgetAgent(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let a = AgentKind(rawValue: raw) {
            settings.toggleWidget(a)
            WidgetSync.shared.syncNow(force: true)
        }
    }
    @objc private func toggleFollow() { settings.followPointerDisplay.toggle() }
    @objc private func toggleHover() { settings.hoverPeek.toggle() }
    @objc private func toggleQuickReply() { settings.autoQuickReply.toggle() }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert()
            a.messageText = L("没能改开机自启", "Could not update Launch at Login")
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }
    @objc private func openAccessibility() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(u)
        }
    }
    @MainActor @objc private func checkForUpdates() { ReleaseUpdater.shared.check() }
    @objc private func quit() { NSApp.terminate(nil) }
}
