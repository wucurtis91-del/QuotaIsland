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
            let label = "   ↗ \(session.agent.displayName)：\(session.title)"
            if row.title != label { row.title = label }
            if row.representedObject as? String != session.key { row.representedObject = session.key }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let header = NSMenuItem(title:"",action:#selector(openTaskList),keyEquivalent:"")
        header.target = self
        header.toolTip = L("打开任务和最近完成的会话","Show tasks and recent results")
        menu.addItem(header)
        menu.addItem(endOfTasks)
        refreshTaskRows(in: menu)

        let report = NSMenuItem(title:L("任务日报…","Daily Task Report…"),action:#selector(showDailyReport),keyEquivalent:"")
        report.target = self
        menu.addItem(report)
        let prefs = NSMenuItem(title: L("偏好设置与桌面小组件…", "Settings & Widgets…"), action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)

        let refreshQ = NSMenuItem(title: L("立刻刷新三家额度", "Refresh Quotas Now"), action: #selector(refreshQuotas), keyEquivalent: "r")
        refreshQ.target = self
        menu.addItem(refreshQ)
        menu.addItem(.separator())

        let focusMenu = NSMenu()
        for mode in IslandFocus.allCases {
            for minutes in (mode == .normal ? [0] : [0,30,60,120]) {
                let suffix = minutes == 0 ? "" : L(" · \(minutes) 分钟"," · \(minutes) min")
                let option = NSMenuItem(title:mode.label+suffix,action:#selector(changeFocus(_:)),keyEquivalent:"")
                option.target = self
                option.representedObject = [mode.rawValue,String(minutes)]
                option.state = settings.focus == mode && minutes == 0 && settings.focusUntil == nil ? .on : .off
                focusMenu.addItem(option)
            }
            if mode != .presentation { focusMenu.addItem(.separator()) }
        }
        let end = settings.focusUntil.map { " · " + $0.formatted(date:.omitted,time:.shortened) } ?? ""
        let focus = NSMenuItem(title:settings.focus.label+end,action:nil,keyEquivalent:"")
        focus.submenu = focusMenu
        menu.addItem(focus)

        let demo = NSMenu()
        func add(_ menu:NSMenu,_ title:String,_ name:String,_ agent:AgentKind? = nil) {
            let it = NSMenuItem(title:title,action:#selector(runDemo(_:)),keyEquivalent:"")
            it.target = self
            it.representedObject = [name,agent?.rawValue ?? ""]
            menu.addItem(it)
        }
        let scenes = [
            ("start",L("开始工作","Start")),("tools",L("工具动作","Tool actions")),("play",L("边干边玩","Idle play")),
            ("grill",L("提问与选择","Questions")),("approval",L("审批","Approval")),("wait",L("等待确认","Waiting")),
            ("compact",L("压缩上下文","Compact context")),("context",L("上下文余量","Context warning")),
            ("step",L("计划进度","Plan step")),("commit",L("提交代码","Commit")),("push",L("推送代码","Push")),
            ("archive",L("归档","Archive")),("restore",L("取消归档","Restore")),("delete",L("删除","Delete")),
            ("stop",L("手动停止","Stop")),("error",L("失败","Error")),("done",L("完成","Done")),
            ("quota",L("额度提醒","Quota warning"))
        ]
        for agent in AgentKind.allCases {
            let list = NSMenu()
            for (kind,title) in scenes { add(list,title,kind,agent) }
            if agent == .codex { add(list,L("安全模式彩蛋","Safe mode egg"),"egg-safe",agent) }
            let it = NSMenuItem(title:agent.displayName,action:nil,keyEquivalent:"")
            it.submenu = list
            demo.addItem(it)
        }
        demo.addItem(.separator())
        add(demo,L("离开简报","While away"),"briefing")
        add(demo,L("同时编辑同一文件","Concurrent edits"),"collision")
        add(demo,L("三家合演","Group finish"),"ensemble")
        add(demo,L("三家一起工作","All three at work"),"three")
        add(demo,L("打招呼","Greeting"),"hello")
        add(demo,L("动画巡演（约 70 秒）","Animation tour (~70s)"),"all")
        demo.addItem(.separator())
        add(demo,L("生日","Birthday"),"egg-birthday")
        add(demo,L("双子座流星雨","Geminids"),"egg-geminids",.antigravity)
        add(demo,L("日食","Eclipse"),"egg-eclipse",.antigravity)
        add(demo,L("屏保撞角","Screensaver"),"egg-saver",.codex)
        add(demo,L("出岛到周边","Outing nearby"),"outing-perimeter")
        add(demo,L("满屏出岛","Full-screen outing"),"outing-fullscreen")
        demo.addItem(.separator())
        add(demo,L("停止演示","Stop preview"),"clear")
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
        menu.addItem(toggle(L("自动下载新版，确认后安装","Download updates, ask before installing"),
                            ReleaseUpdater.shared.automaticDownloads, #selector(toggleAutomaticDownloads)))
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
    @objc private func openTaskList() { store.onShowTab?(.tasks) }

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
    @objc private func changeFocus(_ sender:NSMenuItem) {
        guard let args = sender.representedObject as? [String], args.count == 2,
              let focus = IslandFocus(rawValue:args[0]),let minutes = Int(args[1]) else { return }
        settings.setFocus(focus,minutes:minutes == 0 ? nil : minutes)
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
    @MainActor @objc private func showDailyReport() { DailyReportWindow.shared.open() }
    @MainActor @objc private func toggleAutomaticDownloads() { ReleaseUpdater.shared.automaticDownloads.toggle() }
    @MainActor @objc private func checkForUpdates() { ReleaseUpdater.shared.check() }
    @objc private func quit() { NSApp.terminate(nil) }
}
