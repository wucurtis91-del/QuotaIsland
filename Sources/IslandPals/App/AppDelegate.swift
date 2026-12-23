import AppKit
import PalsCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = SessionStore()
    let model = IslandModel()
    let server = EventServer()
    let watcher = ClaudeDesktopWatcher()
    let observation = ActivityObservation()
    let workConsent = WorkConsentWatcher()
    let codexTitles = CodexSidebarTitles(home: CodexSidebarTitles.home)
    let codexWork = CodexWorkWatcher(activeSignals: { launch, now in
        CodexActivityReader.activeWork(home:CodexSidebarTitles.home, launch:launch, now:now)
    })
    var island: IslandWindowController?
    var menu: StatusMenuController?
    private var isDuplicateLaunch = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 已经有一份在跑：唤醒已运行实例打开主窗口，再退出新进程（像正常桌面软件一样点开图标就能看到界面）。
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            let tok = PalsWire.readToken()
            if !tok.isEmpty {
                PalsWire.send(["v": 1, "token": tok, "event": "OpenMainWindow"])
            }
            isDuplicateLaunch = true
            NSApp.terminate(nil)
            return
        }

        // 设置应用图标（供主窗口、Dock 临时展示与关于面板使用）
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = img
        }

        store.titleLookup = { [weak self] agent, sid in
            switch agent {
            case .claude: return self?.watcher.title(forCLISession: sid)
            case .codex: return self?.codexTitles.titles[sid]
            case .antigravity: return nil
            }
        }
        SessionJumper.claudeLocalIdLookup = { [weak self] cli in
            self?.watcher.localId(forCLISession: cli)
        }
        store.onReport = { session, failed, ended, names in
            DailyReport.shared.record(session, failed:failed, ended:ended, names:names)
        }
        store.onSendReply = { [weak self] reqId, payload in
            self?.server.sendReply(requestId: reqId, payload: payload) ?? false
        }
        server.onExpire = { [weak self] reqId, hungUp in self?.store.requestExpired(reqId, hungUp: hungUp) }
        let forward: (AgentKind,LocalNotice) -> Void = { [weak self] agent,notice in
            guard Settings.shared.isEnabled(agent) else { return }
            self?.store.handle(notice.message(agent))
        }
        watcher.onEvent = { forward(.claude,$0) }
        observation.onEvent = forward
        observation.onFamilies = { [weak self] agent,map in self?.store.setFamilies(map,for:agent) }
        observation.start()
        codexWork.onNotice = { forward(.codex, LocalNotice(event:$0.event,session:$0.session,date:$0.date)) }
        watcher.start()
        codexTitles.start(store: store)
        codexWork.onUpdate = { [weak self] turns, completed in self?.store.updateWorkTurns(turns, completed: completed) }
        codexWork.start()
        workConsent.onChange = { [weak self] in self?.store.updateWorkConsent($0) }
        workConsent.start()

        server.onEvent = { [weak self] e in
            if (e["event"] as? String) == "OpenMainWindow" {
                self?.openMainWindow()
                return
            }
            self?.store.handle(e)
        }
        if !server.start() { NSLog("IslandPals: 没能打开事件通道") }

        MascotPacks.preload()
        let island = IslandWindowController(store: store, model: model)
        island.show()
        self.island = island
        let menu = StatusMenuController(store: store, model: model)
        menu.onToggleSystemFirst = { [weak island] in island?.toggleSystemFirst() }
        menu.onDemoOuting = { [weak island] tier in island?.demoOuting(tier: tier) }
        store.onDemoOuting = { [weak island] full in island?.demoOuting(tier: full ? .fullScreen : .perimeter) }
        menu.systemTrusted = { [weak island] in
            island?.system.recheckPermission()
            return island?.system.trusted ?? false
        }
        self.menu = menu

        ReleaseUpdater.shared.startBackgroundUpdates()
        connectResetCards()
        MonitorModule.start()
        // 已接入的 AI 如果钩子过时了（App 挪了位置、规格改了）就在后台悄悄更新；没接入过的不碰
        HookInstaller.shared.updateOnLaunch()
        TokenAnalyticsStore.shared.start()
        WidgetSync.shared.start(store: store)

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.model.refresh()
            self?.island?.reposition()
        }

        if !ProcessInfo.processInfo.arguments.contains("--quiet") {
            store.hello()
        }
    }

    private func connectResetCards() {
        let cards = ResetCardCenter.shared
        cards.isEnabled = { Settings.shared.isEnabled($0) }
        cards.openPage = { url, inFront in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = inFront
            NSWorkspace.shared.open(url, configuration: config)
        }
        cards.notify = { [weak store] agent, use in store?.resetCardUsed(agent, use) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        island?.noteUserActivation()
        openMainWindow()
        return true
    }

    func openMainWindow() {
        island?.noteUserActivation()
        SettingsWindowController.shared.show(store: store, model: model, systemTrusted: trustedCheck)
    }

    private var trustedCheck: () -> Bool {
        { [weak self] in
            self?.island?.system.recheckPermission()
            return self?.island?.system.trusted ?? false
        }
    }

    /// 链接入口（桌面小组件点一下跳进来）：
    /// islandpals://usage 打开用量页（全部）；islandpals://usage/<claude|codex|antigravity> 打开用量页并选中这一家；
    /// islandpals://settings/<usage|look|interact|agents> 打开对应分区；islandpals://open 只把 App 叫起来，不开窗口。
    func application(_ application: NSApplication, open urls: [URL]) {
        island?.noteUserActivation()
        for url in urls where url.scheme?.lowercased() == "islandpals" { handleLink(url) }
    }

    private func handleLink(_ url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }.map { $0.lowercased() }
        switch (url.host ?? "").lowercased() {
        case "usage":
            SettingsWindowController.shared.show(store: store, model: model, systemTrusted: trustedCheck,
                                                 tab: .usage, agent: parts.first.flatMap(AgentKind.init(rawValue:)))
        case "settings":
            SettingsWindowController.shared.show(store: store, model: model, systemTrusted: trustedCheck,
                                                 tab: parts.first.flatMap(SettingsTab.init(rawValue:)) ?? .usage)
        default:
            break
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !isDuplicateLaunch else { return }
        WidgetSync.shared.recordAppExit()
        server.stop()
    }
}
