import AppKit
import Combine
import CoreGraphics
import Foundation
import OSLog
import QuartzCore

/// 出岛为什么开始、为什么收场（`/usr/bin/log show --predicate 'subsystem == "IslandPals" AND category == "outing"'`）。
private let outingLog = Logger(subsystem: "IslandPals", category: "outing")

/// 岛向出走舞台报出的角色实测位置（AppKit 全局坐标，已对齐目标屏幕设备像素）。
/// （注：MascotRenderer.swift 已定义同名 2D 绘制盒 MascotBox，此处命名为 StageMascotBox 避免冲突。）
struct StageMascotBox: Equatable {
    var agent: AgentKind
    /// AppKit 全局坐标（左下原点），已对齐目标屏像素。
    var rect: CGRect
    /// 岛内一格的 pt 大小（通常为 2）。
    var cell: CGFloat
    var displayID: CGDirectDisplayID
}

/// 岛向出走导演暴露的最小宿主协议：所有坐标都由岛实测回报，不按版式常量猜测。
protocol IslandMascotHost: AnyObject {
    /// 岛隐藏、展开或做大动画时返回 nil → 本次不出走。
    func mascotBox(for agent: AgentKind) -> StageMascotBox?
    /// 按规则选出本次出走候选：正在干活的优先，都闲着随机；无可见角色返回 nil。
    func candidateEscapeAgent() -> AgentKind?
    /// 交接前后把岛里那只定在已知 stand 姿势；false = 解冻。
    func freezeMascot(_ agent: AgentKind, frozen: Bool)
    /// 下一次绘制起不画 / 重新画（通过 MascotDirector.setDetached）。
    func setMascotHidden(_ agent: AgentKind, hidden: Bool)
    /// 当前岛是否处于适合开始出走的状态（收起态、无展开 / burst / 回复窗）。
    var canStartEscape: Bool { get }
    /// 当前是否由用户主动点击了岛或设置窗口（用于识别「非用户触发的意外激活」）。
    var isUserInteractingWithApp: Bool { get }
}

/// 导演：管理周边 / 满屏两档出走的冷却、概率、礼仪检查、同帧交接、自由互动、焦点保护与紧急收场。
final class EscapeDirector {

    enum OutingTier {
        case perimeter
        case fullScreen
    }

    // 冷却与概率参数（与交接文档第 3 节一致）
    static let startupGraceSeconds: Double = 60.0
    static let perimeterCooldownSeconds: Double = 12.0 * 60.0        // 12 分钟
    static let eventPerimeterCooldownSeconds: Double = 6.0 * 60.0    // 周边冷却的一半：6 分钟
    static let fullScreenCooldownSeconds: Double = 60.0 * 60.0       // 60 分钟（硬上限：每小时 ≤ 1 次）
    static let perimeterProbabilityPerMinute: Double = 0.08          // 8% / 分钟
    static let fullScreenProbabilityPerMinute: Double = 0.03         // 3% / 分钟
    static let waitingTriggerThresholdSeconds: Double = 180.0        // 会话等你超过 3 分钟无人理

    private weak var host: IslandMascotHost?
    private weak var store: SessionStore?
    private let launchTime: Double = CACurrentMediaTime()

    private let etiquetteQueue = DispatchQueue(label: "islandpals.stage.etiquette", qos: .utility)
    private let scanQueue = DispatchQueue(label: "islandpals.stage.world-scan", qos: .userInitiated)

    // 冷却与硬上限记录
    private var lastPerimeterAt: Double = -Double.infinity
    private var lastFullScreenAt: Double = -Double.infinity
    private var evaluating = false
    private var abortGeneration: Int = 0

    // 事件触发跟踪
    private var lastQuotaSnapshot: [String: (remaining: Double, resetsAt: Date?)] = [:]
    private var triggeredWaitingKeys: [String: Date] = [:]
    private var pendingCelebration: (agent: AgentKind, expiresAt: Double)?

    // 出岛定时器仅在自动出岛开启时运行；快速检查仅在角色出岛期间运行。
    private var outingTimer: DispatchSourceTimer?
    private var quickCheckTimer: DispatchSourceTimer?

    private var bag = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var a11yObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    private var frontAppObserver: NSObjectProtocol?

    // 当前进行中的一次出走
    private var active: ActiveOuting?

    var isOut: Bool { active != nil }

    init(host: IslandMascotHost, store: SessionStore) {
        self.host = host
        self.store = store
        setupObservers()
        syncOutingTimer()
    }

    deinit {
        stopOutingTimer()
        stopQuickCheckTimer()
        teardownActive(restoreIsland: true)
        if let o = screenObserver { NotificationCenter.default.removeObserver(o) }
        if let o = spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        if let o = a11yObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        if let o = activeObserver { NotificationCenter.default.removeObserver(o) }
        if let o = frontAppObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
    }

    // MARK: - 公开控制

    /// 岛要展开、burst 开始或回复窗口弹出时由宿主调用。
    func abort(_ why: String) {
        abortGeneration &+= 1
        guard let cur = active else { return }
        outingLog.notice("abort \(cur.agent.rawValue, privacy: .public): \(why, privacy: .public)")
        // 若这次出走所在的屏幕已从 NSScreen.screens 消失，displayLink 不会再回调，跳过淡出直接收尾
        if StageSpace.screen(for: cur.space.displayID) == nil {
            teardownActive(restoreIsland: true)
            return
        }
        if case .aborting = cur.phase { return }
        stopQuickCheckTimer()
        detachActiveObserver()
        cur.hit.hide()
        cur.fx.removeAll()
        if case .live(var beh, _, _, _, _) = cur.phase {
            beh.play.cancel()
        }
        // 岛里那只立刻恢复，不演回家过场
        host?.freezeMascot(cur.agent, frozen: false)
        host?.setMascotHidden(cur.agent, hidden: false)
        let now = cur.stage.lastFrameTime
        let curOpacity = CGFloat(cur.actor.layer.opacity)
        cur.phase = .aborting(start: now, fromOpacity: max(0.01, curOpacity), lastFrame: cur.lastRenderedFrame)
        // 不依赖显示帧的一次性兜底：若屏幕休眠或 displayLink 停摆，0.3 秒后强制收尾
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak cur] in
            guard let self, let cur, self.active === cur else { return }
            self.teardownActive(restoreIsland: true)
        }
    }

    /// 演示入口：立刻触发一次对应档位的出走。跳过冷却、概率、启动保护期、出岛开关和所有礼仪检查，也不影响冷却记录。
    func demoOuting(tier: OutingTier) {
        guard !isOut, !evaluating else { return }
        guard !Etiquette.reduceMotion else { return }
        guard let host, host.canStartEscape,
              let agent = host.candidateEscapeAgent(),
              let box = host.mascotBox(for: agent),
              let screen = StageSpace.screen(for: box.displayID) else { return }

        let space = StageSpace(screen: screen)
        let gen = abortGeneration
        let expectedDisplayID = space.displayID
        evaluating = true

        scanQueue.async { [weak self] in
            let world = WorldBuilder.capture(space: space)
            DispatchQueue.main.async {
                guard let self else { return }
                self.evaluating = false
                guard self.abortGeneration == gen else { return }
                self.startOuting(
                    agent: agent,
                    tier: tier,
                    isEventTrigger: false,
                    world: world,
                    expectedDisplayID: expectedDisplayID,
                    generation: gen,
                    isDemo: true
                )
            }
        }
    }

    /// 任务完成庆祝事件：若岛正在播 burst，先记一个短窗口，回到收起态后尝试触发周边出走。
    func noteTaskCompleted(agent: AgentKind) {
        guard isFeatureAllowed else { return }
        let now = CACurrentMediaTime()
        pendingCelebration = (agent: agent, expiresAt: now + 8.0)
        tryConsumePendingCelebration()
    }

    /// 岛状态回到收起态时可由宿主通知，尝试消费未过期的事件触发。
    func islandBecameCompact() {
        tryConsumePendingCelebration()
    }

    /// 按用户选择的间隔出岛，或沿用自然模式的冷却、概率和等待事件。
    private func tick() {
        let now = CACurrentMediaTime()
        guard isFeatureAllowed else {
            syncOutingTimer()
            return
        }
        guard now - launchTime >= Self.startupGraceSeconds else { return }
        guard !isOut, !evaluating else { return }
        guard let host, host.canStartEscape else { return }

        if Settings.shared.outingIntervalMinutes > 0 {
            guard let agent = host.candidateEscapeAgent() else { return }
            // In mixed mode alternate ranges on successful departures.
            let full = Settings.shared.stageEscapeMode == .fullScreen && lastFullScreenAt <= lastPerimeterAt
            beginEvaluation(agent: agent, tier: full ? .fullScreen : .perimeter, isEventTrigger: false)
            return
        }

        // 1. 事件触发：有会话等你很久没人理（≥ 3 分钟），受 6 分钟周边冷却约束
        if let waitAgent = longWaitingAgent() {
            if now - lastPerimeterAt >= Self.eventPerimeterCooldownSeconds {
                let chosen = host.mascotBox(for: waitAgent) != nil ? waitAgent : host.candidateEscapeAgent()
                if let chosen {
                    beginEvaluation(agent: chosen, tier: .perimeter, isEventTrigger: true)
                    return
                }
            }
        }

        guard let agent = host.candidateEscapeAgent() else { return }

        // 自然出岛时，满屏巡游的最短间隔为一小时。
        let mode = Settings.shared.stageEscapeMode
        if mode == .fullScreen,
           (now - lastFullScreenAt) >= Self.fullScreenCooldownSeconds,
           Double.random(in: 0..<1) < Self.fullScreenProbabilityPerMinute {
            beginEvaluation(agent: agent, tier: .fullScreen, isEventTrigger: false)
            return
        }

        // 3. 周边档（过 12 分钟冷却后每分钟 8%）
        if (now - lastPerimeterAt) >= Self.perimeterCooldownSeconds,
           Double.random(in: 0..<1) < Self.perimeterProbabilityPerMinute {
            beginEvaluation(agent: agent, tier: .perimeter, isEventTrigger: false)
        }
    }

    // MARK: - 观察者与定时器管理

    private var isFeatureAllowed: Bool {
        Settings.shared.focus == .normal && Settings.shared.stageEscapeMode != .off && !Etiquette.reduceMotion
    }

    private func setupObservers() {
        Settings.shared.$focus.dropFirst().receive(on:DispatchQueue.main)
            .sink { [weak self] focus in
                if focus != .normal { self?.abort("focus mode") }
                self?.syncOutingTimer()
            }
            .store(in:&bag)
        Settings.shared.$stageEscapeMode
            .dropFirst()
            .sink { [weak self] mode in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.syncOutingTimer()
                    if mode == .off {
                        self.abort("setting off")
                    } else if mode == .perimeter, self.active?.tier == .fullScreen {
                        self.abort("setting perimeter only")
                    }
                }
            }
            .store(in: &bag)

        Settings.shared.$outingIntervalMinutes
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.syncOutingTimer() }
            }
            .store(in: &bag)

        Settings.shared.$mouseInteractionEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                DispatchQueue.main.async {
                    guard let self, !enabled, let cur = self.active else { return }
                    cur.hit.hide()
                    if case .live(var beh, let entered, let minS, let maxS, let stars) = cur.phase {
                        beh.play.cancel()
                        cur.phase = .live(behavior: beh, enteredAt: entered, minStay: minS, maxStay: maxS, starsOn: stars)
                    }
                }
            }
            .store(in: &bag)

        Settings.shared.$stageAllowCapture
            .dropFirst()
            .sink { [weak self] allow in
                DispatchQueue.main.async {
                    self?.active?.stage.panel?.sharingType = allow ? .readOnly : .none
                }
            }
            .store(in: &bag)

        // 监听额度重置（只读 MonitorHub.$quotas，不改 Monitor/）
        MonitorHub.shared.$quotas
            .sink { [weak self] quotas in
                DispatchQueue.main.async {
                    self?.handleQuotaUpdate(quotas)
                }
            }
            .store(in: &bag)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.abort("screen parameters changed")
        }

        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.abort("space changed")
        }

        a11yObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.syncOutingTimer()
            if Etiquette.reduceMotion {
                self.abort("reduce motion enabled")
            }
        }
    }

    private func syncOutingTimer() {
        stopOutingTimer()
        guard isFeatureAllowed else { return }
        let interval = Settings.shared.outingIntervalMinutes * 60
        let t = DispatchSource.makeTimerSource(queue: .main)
        // A blocked scheduled outing retries once the user is available. Its next
        // full interval starts on return, so missed outings never accumulate.
        t.schedule(deadline: .now() + (interval > 0 ? interval : 60),
                   repeating: interval > 0 ? 10 : 60, leeway: .seconds(1))
        t.setEventHandler { [weak self] in self?.tick() }
        outingTimer = t
        t.resume()
    }

    private func stopOutingTimer() {
        outingTimer?.cancel()
        outingTimer = nil
    }

    private func startQuickCheckTimer() {
        stopQuickCheckTimer()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in
            self?.runQuickCheck()
        }
        t.resume()
        quickCheckTimer = t
    }

    private func stopQuickCheckTimer() {
        quickCheckTimer?.cancel()
        quickCheckTimer = nil
    }

    private func attachActiveObserver() {
        detachActiveObserver()
        frontAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, let cur = self.active,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != getpid() else { return }
            cur.lastExternalFrontApp = app
        }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, let cur = self.active else { return }
            if self.host?.isUserInteractingWithApp == true { return }
            let prevAtActivation = cur.lastExternalFrontApp
            // 延后 0.25 秒再核对，避免点小组件 / 重新打开 App 时 didBecomeActive 先于 open URL / reopen 到达导致误判
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak cur] in
                guard let self else { return }
                guard NSApp.isActive, self.host?.isUserInteractingWithApp != true else { return }
                // 非用户点岛 / 设置导致的激活：即使出走在这 0.25 秒内已结束或中止，也要把焦点还给最近一个非自己的前台 App
                let prev = [cur?.lastExternalFrontApp, prevAtActivation]
                    .compactMap { $0 }
                    .first { !$0.isTerminated && $0.processIdentifier != getpid() }
                if let prev {
                    NSApp.yieldActivation(to: prev)
                    prev.activate()
                } else {
                    NSApp.deactivate()
                }
                if let cur, self.active === cur {
                    if case .aborting = cur.phase {
                        return
                    }
                    self.abort("unexpected activation")
                }
            }
        }
    }

    private func detachActiveObserver() {
        if let o = activeObserver {
            NotificationCenter.default.removeObserver(o)
            activeObserver = nil
        }
        if let o = frontAppObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            frontAppObserver = nil
        }
    }

    // MARK: - 事件触发判定

    private func handleQuotaUpdate(_ quotas: [AgentQuota]) {
        let now = CACurrentMediaTime()
        var resetAgent: AgentKind?
        for q in quotas where !q.isAwaitingRefresh {
            if let prev = lastQuotaSnapshot[q.id] {
                let jumpedUp = (prev.remaining < 80.0 && q.remainingPercent >= 95.0)
                let resetAdvanced: Bool = {
                    guard let pDate = prev.resetsAt, let nDate = q.resetsAt else { return false }
                    return nDate.timeIntervalSince(pDate) >= 600 && q.remainingPercent >= 90.0
                }()
                if jumpedUp || resetAdvanced {
                    resetAgent = q.agent
                }
            }
            lastQuotaSnapshot[q.id] = (q.remainingPercent, q.resetsAt)
        }
        if let agent = resetAgent, isFeatureAllowed, now - launchTime >= Self.startupGraceSeconds {
            triggerEventPerimeter(agent: agent)
        }
    }

    private func tryConsumePendingCelebration() {
        guard let pending = pendingCelebration else { return }
        let now = CACurrentMediaTime()
        if now > pending.expiresAt {
            pendingCelebration = nil
            return
        }
        guard let host, host.canStartEscape else { return }
        pendingCelebration = nil
        triggerEventPerimeter(agent: pending.agent)
    }

    private func triggerEventPerimeter(agent: AgentKind) {
        let now = CACurrentMediaTime()
        guard isFeatureAllowed, Settings.shared.outingIntervalMinutes == 0,
              now - launchTime >= Self.startupGraceSeconds,
              !isOut, !evaluating,
              (now - lastPerimeterAt) >= Self.eventPerimeterCooldownSeconds,
              let host, host.canStartEscape else { return }
        let chosen: AgentKind
        if host.mascotBox(for: agent) != nil {
            chosen = agent
        } else if let fallback = host.candidateEscapeAgent() {
            chosen = fallback
        } else {
            return
        }
        beginEvaluation(agent: chosen, tier: .perimeter, isEventTrigger: true)
    }

    private func longWaitingAgent() -> AgentKind? {
        guard let store else { return nil }
        let now = Date()
        let activeKeys = Set(store.visibleSessions.map(\.key))
        triggeredWaitingKeys = triggeredWaitingKeys.filter { activeKeys.contains($0.key) }
        for s in store.visibleSessions where !s.isDemo && s.waiting {
            if now.timeIntervalSince(s.activityAt) >= Self.waitingTriggerThresholdSeconds {
                if triggeredWaitingKeys[s.key] != s.activityAt {
                    triggeredWaitingKeys[s.key] = s.activityAt
                    return s.agent
                }
            }
        }
        return nil
    }

    // MARK: - 后台礼仪检查与启动

    private func beginEvaluation(agent: AgentKind, tier: OutingTier, isEventTrigger: Bool) {
        guard !isOut, !evaluating, let host, host.canStartEscape else { return }
        guard let box = host.mascotBox(for: agent),
              let screen = StageSpace.screen(for: box.displayID) else { return }

        // 主线程只读 presentation、mouseButtonsDown 和 reduceMotion
        let presentation = NSApp.currentSystemPresentationOptions
        let mouseDown = NSEvent.pressedMouseButtons != 0
        let reduceMotion = Etiquette.reduceMotion
        if reduceMotion || mouseDown { return }

        let space = StageSpace(screen: screen)
        let gen = abortGeneration
        let expectedDisplayID = space.displayID
        evaluating = true

        etiquetteQueue.async { [weak self] in
            let verdict = Etiquette.evaluate(
                displayID: space.displayID,
                displayBounds: space.cgFrame,
                safeTop: space.safeTop,
                policy: Etiquette.Policy(),
                presentation: presentation,
                mouseButtonsDown: mouseDown
            )
            let world = verdict.allowed ? WorldBuilder.capture(space: space) : nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.evaluating = false
                guard self.abortGeneration == gen, verdict.allowed, let world else { return }
                self.startOuting(
                    agent: agent,
                    tier: tier,
                    isEventTrigger: isEventTrigger,
                    world: world,
                    expectedDisplayID: expectedDisplayID,
                    generation: gen,
                    isDemo: false
                )
            }
        }
    }

    private func startOuting(agent: AgentKind, tier: OutingTier, isEventTrigger: Bool, world: World,
                             expectedDisplayID: CGDirectDisplayID, generation: Int, isDemo: Bool) {
        let now = CACurrentMediaTime()
        guard abortGeneration == generation, !isOut, let host, host.canStartEscape else { return }
        if isDemo {
            guard !Etiquette.reduceMotion else { return }
        } else {
            guard isFeatureAllowed else { return }
            if tier == .fullScreen {
                guard Settings.shared.stageEscapeMode == .fullScreen else { return }
                if Settings.shared.outingIntervalMinutes == 0,
                   now - lastFullScreenAt < Self.fullScreenCooldownSeconds { return }
            }
        }
        guard let preBox = host.mascotBox(for: agent), preBox.displayID == expectedDisplayID else { return }

        // 1. 先在岛上冻结姿势，等下一轮绘制周期让岛稳定在 stand 姿势再读精确矩形
        host.freezeMascot(agent, frozen: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
            guard let self else { return }
            let allowed = isDemo ? !Etiquette.reduceMotion : self.isFeatureAllowed
            guard self.abortGeneration == generation,
                  allowed, !self.isOut, let host = self.host, host.canStartEscape,
                  let box = host.mascotBox(for: agent),
                  box.displayID == expectedDisplayID,
                  let screen = StageSpace.screen(for: box.displayID) else {
                self.host?.freezeMascot(agent, frozen: false)
                return
            }

            let previewSpace = StageSpace(screen: screen)
            guard previewSpace.size == world.size else {
                host.freezeMascot(agent, frozen: false)
                return
            }

            // 记录冷却（不重试、不补演；演示出岛不消耗、不重置冷却）
            if !isDemo {
                let launchNow = CACurrentMediaTime()
                switch tier {
                case .perimeter:
                    self.lastPerimeterAt = launchNow
                case .fullScreen:
                    self.lastFullScreenAt = launchNow
                    if !isEventTrigger {
                        self.lastPerimeterAt = max(self.lastPerimeterAt, launchNow - Self.perimeterCooldownSeconds * 0.5)
                    }
                }
            }

            let frontNow = NSWorkspace.shared.frontmostApplication
            let lastExternalFront = (frontNow?.processIdentifier == getpid()) ? nil : frontNow
            var stageCfg = StageController.Config()
            stageCfg.sharingType = Settings.shared.stageAllowCapture ? .readOnly : .none

            let stage = StageController(screen: screen, config: stageCfg)
            let space = stage.space
            let stageRect = space.fromAppKit(box.rect)
            let islandFeet = CGPoint(x: stageRect.midX, y: stageRect.maxY)

            var opts = EscapeScript.Options()
            opts.islandCell = box.cell
            opts.stageCell = 3.0
            opts.staySeconds = Settings.shared.outingStayLimit ?? 0
            let timeline: Timeline = (tier == .perimeter)
                ? EscapeScript.perimeter(agent: agent, start: islandFeet, world: world, options: opts)
                : EscapeScript.fullScreen(agent: agent, start: islandFeet, world: world, options: opts)

            stage.open()
            guard let root = stage.root else {
                stage.close()
                host.freezeMascot(agent, frozen: false)
                return
            }

            let actor = PalActor()
            let fx = StageFX(root: root, space: space)
            root.addSublayer(actor.layer)

            let hit = HitWindowController(space: space)
            hit.keepOutTop = space.menuBarHeight
            hit.open(level: StageController.hitLevel, sharingType: .none)

            let initialFrame = PalFrame(
                pos: islandFeet,
                cell: box.cell,
                sx: 1, sy: 1,
                look: PalLook(agent: agent, content: .frozenStand, flipX: false, outlined: false),
                rotation: 0, pivotTop: false, opacity: 1, snapCell: false
            )

            let outing = ActiveOuting(
                agent: agent,
                tier: tier,
                isDemo: isDemo,
                stage: stage,
                space: space,
                actor: actor,
                fx: fx,
                hit: hit,
                world: world,
                phys: PhysicsWorld(world),
                islandFeet: islandFeet,
                islandCell: box.cell,
                lastExternalFrontApp: lastExternalFront,
                timeline: timeline,
                lastRenderedFrame: initialFrame
            )

            hit.onInput = { [weak self] input in
                self?.handleHitInput(input)
            }

            outingLog.notice("start \(agent.rawValue, privacy: .public) tier=\(tier == .perimeter ? "perimeter" : "fullScreen", privacy: .public) demo=\(isDemo) stay=\(Settings.shared.outingStaySeconds)")
            self.active = outing
            self.attachActiveObserver()
            self.startQuickCheckTimer()

            stage.onFrame = { [weak self] frameNow, dt in
                self?.stepFrame(now: frameNow, dt: dt)
            }
            stage.startClock()
        }
    }

    // MARK: - 出走中 0.5 秒快速检查

    private func runQuickCheck() {
        guard let cur = active else { stopQuickCheckTimer(); return }
        if case .aborting = cur.phase { return }
        let displayID = cur.space.displayID
        if cur.isDemo {
            // 演示出岛跳过普通礼仪检查，但仍检查会导致画面完全不刷新的三项，避免息屏/锁屏时舞台窗口一直挂着
            etiquetteQueue.async { [weak self] in
                var blockers: [String] = []
                if Etiquette.isAsleep(displayID) { blockers.append("display.asleep") }
                if Etiquette.screenLocked() { blockers.append("session.locked") }
                if Etiquette.screenSaverRunning() { blockers.append("session.screenSaver") }
                guard !blockers.isEmpty else { return }
                DispatchQueue.main.async {
                    guard let self, self.active === cur else { return }
                    self.abort("quickBlockers: " + blockers.joined(separator: ","))
                }
            }
            return
        }
        let presentation = NSApp.currentSystemPresentationOptions
        let redMotion = Etiquette.reduceMotion
        let pointer = cur.space.fromAppKit(NSEvent.mouseLocation)
        let actorRect = cur.actor.rect

        etiquetteQueue.async { [weak self] in
            let blockers = Etiquette.quickBlockers(displayID: displayID, presentation: presentation, reduceMotionFlag: redMotion)
            let sinceKey = Etiquette.secondsSinceInput(.keyDown)
            let typingNear: Bool = {
                guard sinceKey < 2.5, !actorRect.isNull else { return false }
                return PointerSense.distance(from: pointer, to: actorRect) < 200
            }()
            DispatchQueue.main.async {
                guard let self, self.active === cur else { return }
                if !blockers.isEmpty {
                    self.abort("quickBlockers: " + blockers.joined(separator: ","))
                } else if typingNear {
                    self.abort("typing near mascot")
                }
            }
        }
    }

    // MARK: - 每帧推进

    private func stepFrame(now: CFTimeInterval, dt: CFTimeInterval) {
        guard let cur = active else { return }
        let interactive = Settings.shared.mouseInteractionEnabled

        switch cur.phase {
        case .handoffOut(let stageFrame):
            // 第 1 帧：舞台在同一位置画同一张无描边 stand，与下方岛内角色完全重合（不取整 cell）
            // 第 2 帧：隐藏岛内那只、解冻并开始走时间线
            let frame = PalFrame(
                pos: cur.islandFeet,
                cell: cur.islandCell,
                sx: 1, sy: 1,
                look: PalLook(agent: cur.agent, content: .frozenStand, flipX: false, outlined: false),
                rotation: 0, pivotTop: false, opacity: 1, snapCell: false
            )
            cur.actor.apply(frame, space: cur.space)
            cur.lastRenderedFrame = frame
            if stageFrame == 0 {
                cur.phase = .handoffOut(stageFrame: 1)
            } else {
                host?.setMascotHidden(cur.agent, hidden: true)
                host?.freezeMascot(cur.agent, frozen: false)
                cur.phase = .script(start: now, lastT: 0, lookAtPointer: false)
            }

        case .script(let start, let lastT, var lookAtPointer):
            let t = now - start
            let sample = cur.timeline.sample(at: t)
            let ptr = PointerProbe.sample(space: cur.space, now: now)
            cur.scriptSense.feed(ptr, pal: cur.actor.rect)

            // 处理时间线上的提示事件
            for cue in cur.timeline.cues(after: lastT, upTo: t) {
                switch cue {
                case .dust:
                    cur.fx.emit(.dust, at: sample.pos, cell: sample.cell)
                case .heart:
                    cur.fx.emit(.heart, at: CGPoint(x: cur.actor.rect.midX, y: cur.actor.rect.minY), cell: sample.cell)
                case .sparkle:
                    cur.fx.emit(.sparkle, at: sample.pos, cell: sample.cell)
                case .lookAtPointer(let on):
                    lookAtPointer = on
                case .enterLive(let staySeconds):
                    enterLiveMode(cur: cur, at: sample.pos, cell: sample.cell, now: now, minStay: staySeconds)
                    return
                case .mark:
                    break
                }
            }

            let content: PalContent
            switch sample.motion {
            case .frozenStand:
                content = .frozenStand
            case .stand:
                if lookAtPointer && interactive {
                    let bodyH = PalFrame.bodySize(agent: cur.agent, cell: sample.cell).height
                    let eye = CGPoint(x: sample.pos.x, y: sample.pos.y - bodyH * 0.72)
                    let g = cur.scriptSense.gaze(from: eye)
                    content = .stand(eyeDX: g.dx, eyeDY: g.dy)
                } else {
                    content = .stand(eyeDX: 0, eyeDY: 0)
                }
            case .clip(let path):
                if let resolved = StageSpriteCache.clipContent(for: cur.agent, path: path, elapsed: sample.segmentElapsed) {
                    content = resolved.content
                } else {
                    content = .stand(eyeDX: 0, eyeDY: 0)
                }
            }

            let isHandoffHold = (sample.motion == .frozenStand && !sample.outlined)
            let frame = PalFrame(
                pos: sample.pos,
                cell: sample.cell,
                sx: sample.sx,
                sy: sample.sy,
                look: PalLook(agent: cur.agent, content: content, flipX: sample.flipX, outlined: sample.outlined),
                rotation: 0, pivotTop: false, opacity: sample.opacity, snapCell: !isHandoffHold
            )
            cur.actor.apply(frame, space: cur.space)
            cur.lastRenderedFrame = frame

            // 演到一半，脚下的窗口被拖动了：转成自由活动，之后跟着窗口走
            if ptr.leftDown, sample.outlined, windowUnderFeetMoved(cur: cur, feet: sample.pos) {
                enterLiveMode(cur: cur, at: sample.pos, cell: max(2.5, sample.cell), now: now, minStay: 4.5)
                return
            }

            // 出离岛后允许指针靠近时接管点击 / 拎起
            let allowHit = interactive && t >= 0.25 && sample.outlined
            let dist = PointerSense.distance(from: ptr.p, to: cur.actor.rect)
            cur.hit.apply(cur.gate.decide(now: now, pal: cur.actor.rect, pointerDistance: dist, held: false, interactive: allowHit))

            if t >= cur.timeline.duration {
                beginHoming(cur: cur, from: sample.pos, fromCell: sample.cell, now: now)
            } else {
                cur.phase = .script(start: start, lastT: t, lookAtPointer: lookAtPointer)
            }

        case .live(var behavior, let enteredAt, let minStay, let maxStay, var starsOn):
            if now >= cur.nextWorldScan {
                cur.nextWorldScan = now + 0.25
                rescanWorld(cur: cur)
            }
            let ptr = PointerProbe.sample(space: cur.space, now: now)
            // 脚下的窗口被拖动：人和平台一起平移（只读这一个窗口的位置）
            if let d = cur.ride.step(ledge: behavior.standingLedge, world: cur.world, now: now,
                                        mouseDown: ptr.leftDown, space: cur.space, pointer: ptr.p),
               cur.ride.windowID != nil {
                cur.world = cur.ride.align(cur.world)
                cur.phys = PhysicsWorld(cur.world)
                behavior.ride(by: d)
            }
            // 脚下的窗口是被系统挪走的（点桌面让窗口让开等）：不跟，马上重扫，从原地掉下去
            if cur.ride.consumeLeftBehind() { cur.nextWorldScan = 0 }
            let wasHeld = behavior.isHeld
            let (frame, events) = behavior.tick(now: now, dt: CGFloat(dt), pointer: ptr,
                                                world: cur.phys, island: cur.islandFeet, interactive: interactive)
            for e in events {
                switch e {
                case .fx(let kind, let at):
                    cur.fx.emit(kind, at: at, cell: behavior.cfg.cell)
                case .starsOn:
                    starsOn = true
                case .starsOff:
                    starsOn = false
                    cur.fx.setStars(above: nil)
                case .note:
                    break
                }
            }
            cur.actor.apply(frame, space: cur.space)
            cur.lastRenderedFrame = frame
            if starsOn { cur.fx.setStars(above: behavior.rect) }
            cur.hit.apply(cur.gate.decide(now: now, pal: behavior.rect, pointerDistance: behavior.sense.distance,
                                          held: behavior.isHeld, interactive: interactive))

            // 拎着它在岛跟前松手 = 送它回岛（「不限时」时这是叫它回去的办法）
            if wasHeld, !behavior.isHeld, Self.releasedAtIsland(ptr.p, islandFeet: cur.islandFeet) {
                cur.fx.setStars(above: nil)
                behavior.play.cancel()
                cur.hit.hide()
                beginHoming(cur: cur, from: behavior.body.pos, fromCell: behavior.cfg.cell, now: now)
                return
            }

            let elapsed = now - enteredAt
            let idleAfterInteract = now - behavior.lastInteractionTime
            let shouldReturn = (elapsed >= minStay && idleAfterInteract >= 3.5 && behavior.canGoHome)
                || (elapsed >= maxStay && !behavior.isHeld && (!behavior.isAirborne || elapsed >= maxStay + 5.0))
            if shouldReturn {
                cur.fx.setStars(above: nil)
                behavior.play.cancel()
                cur.hit.hide()
                beginHoming(cur: cur, from: behavior.body.pos, fromCell: behavior.cfg.cell, now: now)
            } else {
                cur.phase = .live(behavior: behavior, enteredAt: enteredAt, minStay: minStay, maxStay: maxStay, starsOn: starsOn)
            }

        case .homing(let motion, let start):
            if let frame = motion.frame(elapsed: now - start) {
                cur.actor.apply(frame, space: cur.space)
                cur.lastRenderedFrame = frame
            } else {
                // 回岛最后一帧：去掉岛外描边，沿用岛实测 cell，与岛内像素对齐，再让岛内那只现身
                let finalFrame = motion.finalFrame
                cur.actor.apply(finalFrame, space: cur.space)
                cur.lastRenderedFrame = finalFrame
                host?.freezeMascot(cur.agent, frozen: true)
                host?.setMascotHidden(cur.agent, hidden: false)
                cur.phase = .handoffIn(framesRemaining: 2, target: motion.target, targetCell: motion.targetCell)
            }

        case .handoffIn(let framesRemaining, let target, let targetCell):
            let frame = PalFrame(
                pos: target,
                cell: targetCell,
                sx: 1, sy: 1,
                look: PalLook(agent: cur.agent, content: .frozenStand, flipX: false, outlined: false),
                rotation: 0, pivotTop: false, opacity: 1, snapCell: false
            )
            cur.actor.apply(frame, space: cur.space)
            cur.lastRenderedFrame = frame
            if framesRemaining <= 0 {
                teardownActive(restoreIsland: true)
            } else {
                cur.phase = .handoffIn(framesRemaining: framesRemaining - 1, target: target, targetCell: targetCell)
            }

        case .aborting(let start, let fromOpacity, let lastFrame):
            let u = min(1.0, max(0.0, (now - start) / 0.15))
            var f = lastFrame
            f.opacity = fromOpacity * CGFloat(1.0 - u)
            cur.actor.apply(f, space: cur.space)
            if u >= 1.0 {
                teardownActive(restoreIsland: true)
            }
        }
    }

    /// 松手点是不是在岛跟前（舞台坐标，y 向下）：岛中心左右约 90pt、岛下沿往下约 40pt 以内。
    static func releasedAtIsland(_ p: CGPoint, islandFeet: CGPoint) -> Bool {
        abs(p.x - islandFeet.x) <= 90 && p.y <= islandFeet.y + 40
    }

    // MARK: - 互动接管 / 回家 / 扫窗口 / 销毁

    private func handleHitInput(_ input: PlayInput) {
        guard let cur = active, Settings.shared.mouseInteractionEnabled else { return }
        let t: Double
        switch input { case let .down(_, tt), let .move(_, tt), let .up(_, tt): t = tt }

        switch cur.phase {
        case .script:
            // 脚本进行中用户点了或拎了它：立刻切入自由互动状态并把事件喂进去
            let pos = cur.lastRenderedFrame.pos
            let cell = max(2.5, cur.lastRenderedFrame.cell)
            enterLiveMode(cur: cur, at: pos, cell: cell, now: t, minStay: 4.5)
            handleHitInput(input)

        case .live(var behavior, let enteredAt, let minStay, let maxStay, var starsOn):
            let events = behavior.input(input, now: t)
            for e in events {
                switch e {
                case .fx(let kind, let at):
                    cur.fx.emit(kind, at: at, cell: behavior.cfg.cell)
                case .starsOn:
                    starsOn = true
                case .starsOff:
                    starsOn = false
                    cur.fx.setStars(above: nil)
                case .note:
                    break
                }
            }
            cur.phase = .live(behavior: behavior, enteredAt: enteredAt, minStay: minStay, maxStay: maxStay, starsOn: starsOn)

        default:
            break
        }
    }

    private func enterLiveMode(cur: ActiveOuting, at pos: CGPoint, cell: CGFloat, now: Double, minStay: Double) {
        let cfg = PalBehavior.Config(agent: cur.agent, cell: cell)
        let nearest = cur.phys.ledges.first { abs($0.y - pos.y) <= 4 && pos.x >= $0.x0 - cfg.physics.halfWidth && pos.x <= $0.x1 + cfg.physics.halfWidth }
        let body: PalBody = nearest.map { PalBody.standing(on: $0, x: pos.x) }
            ?? PalBody(pos: pos, vel: .zero, grounded: false, ledge: nil, bounces: 0)
        let behavior = PalBehavior(body: body, now: now, config: cfg)
        let stay = Settings.shared.outingStayLimit ?? 0
        cur.phase = .live(behavior: behavior, enteredAt: now, minStay: stay > 0 ? stay : minStay,
                          maxStay: stay > 0 ? stay + 5 : 42, starsOn: false)
    }

    private func beginHoming(cur: ActiveOuting, from: CGPoint, fromCell: CGFloat, now: Double) {
        outingLog.notice("homing \(cur.agent.rawValue, privacy: .public)")
        cur.hit.hide()
        // 重新向岛读当前位置（岛可能已移动）
        guard let freshBox = host?.mascotBox(for: cur.agent),
              freshBox.displayID == cur.space.displayID else {
            abort("island moved or disappeared")
            return
        }
        let stageRect = cur.space.fromAppKit(freshBox.rect)
        let target = CGPoint(x: stageRect.midX, y: stageRect.maxY)
        let targetCell = freshBox.cell
        cur.islandFeet = target
        cur.islandCell = targetCell

        let motion = HomingMotion.plan(agent: cur.agent, from: from, fromCell: fromCell,
                                       target: target, targetCell: targetCell)
        cur.phase = .homing(motion, start: now)
    }

    /// 脚踩在某个窗口上沿、而这个窗口已经不在扫描时的位置了。只在按着鼠标时调（拖窗口一定按着），读一个窗口约 85 µs。
    private func windowUnderFeetMoved(cur: ActiveOuting, feet: CGPoint) -> Bool {
        guard let l = cur.world.windowLedges.first(where: { abs($0.y - feet.y) <= 2 && $0.contains(x: feet.x) }),
              case .windowTop(let id, _) = l.kind,
              let scanned = cur.world.windowFrames[id],
              let nowRect = WindowProbe.cgFrame(of: id).map({ cur.space.fromCG($0) }) else { return false }
        return abs(nowRect.minX - scanned.minX) > 0.5 || abs(nowRect.minY - scanned.minY) > 0.5
    }

    private func rescanWorld(cur: ActiveOuting) {
        guard !cur.scanningWorld else { return }
        cur.scanningWorld = true
        let sp = StageSpace.screen(for: cur.space.displayID).map { StageSpace(screen: $0) } ?? cur.space
        scanQueue.async { [weak self, weak cur] in
            let scanned = WorldBuilder.capture(space: sp)
            DispatchQueue.main.async {
                guard let self, let cur, self.active === cur else { return }
                cur.scanningWorld = false
                // 扫描可能是在拖窗口途中开始的：脚下那个窗口以每帧读到的最新位置为准
                let w = cur.ride.align(scanned)
                if w != cur.world {
                    cur.world = w
                    cur.phys = PhysicsWorld(w)
                    if case .live(var beh, let entered, let minS, let maxS, var stars) = cur.phase {
                        let events = beh.reconcile(world: cur.phys)
                        if events.contains(.starsOff) {
                            stars = false
                            cur.fx.setStars(above: nil)
                        }
                        cur.phase = .live(behavior: beh, enteredAt: entered, minStay: minS, maxStay: maxS, starsOn: stars)
                    }
                }
            }
        }
    }

    private func teardownActive(restoreIsland: Bool) {
        stopQuickCheckTimer()
        detachActiveObserver()
        guard let cur = active else { return }
        active = nil
        cur.stage.stopClock()
        cur.fx.removeAll()
        cur.hit.close()
        cur.stage.close()
        if !cur.isDemo, outingTimer != nil, Settings.shared.outingIntervalMinutes > 0 {
            syncOutingTimer()
        }
        if restoreIsland {
            host?.freezeMascot(cur.agent, frozen: false)
            host?.setMascotHidden(cur.agent, hidden: false)
        }
    }
}

// MARK: - 单次出走会话状态

private final class ActiveOuting {
    enum Phase {
        case handoffOut(stageFrame: Int)
        case script(start: Double, lastT: Double, lookAtPointer: Bool)
        case live(behavior: PalBehavior, enteredAt: Double, minStay: Double, maxStay: Double, starsOn: Bool)
        case homing(HomingMotion, start: Double)
        case handoffIn(framesRemaining: Int, target: CGPoint, targetCell: CGFloat)
        case aborting(start: Double, fromOpacity: CGFloat, lastFrame: PalFrame)
    }

    let agent: AgentKind
    let tier: EscapeDirector.OutingTier
    let isDemo: Bool
    let stage: StageController
    let space: StageSpace
    let actor: PalActor
    let fx: StageFX
    let hit: HitWindowController
    var gate = HitGate()
    var scriptSense = PointerSense()
    var world: World
    var phys: PhysicsWorld
    var islandFeet: CGPoint
    var islandCell: CGFloat
    weak var lastExternalFrontApp: NSRunningApplication?
    let timeline: Timeline
    var phase: Phase = .handoffOut(stageFrame: 0)
    var lastRenderedFrame: PalFrame
    var nextWorldScan: Double = 0
    var scanningWorld = false
    /// 站在别的 App 窗口上时跟着窗口走。
    var ride = WindowRide()

    init(agent: AgentKind, tier: EscapeDirector.OutingTier, isDemo: Bool, stage: StageController, space: StageSpace,
         actor: PalActor, fx: StageFX, hit: HitWindowController, world: World, phys: PhysicsWorld,
         islandFeet: CGPoint, islandCell: CGFloat, lastExternalFrontApp: NSRunningApplication?,
         timeline: Timeline, lastRenderedFrame: PalFrame) {
        self.agent = agent
        self.tier = tier
        self.isDemo = isDemo
        self.stage = stage
        self.space = space
        self.actor = actor
        self.fx = fx
        self.hit = hit
        self.world = world
        self.phys = phys
        self.islandFeet = islandFeet
        self.islandCell = islandCell
        self.lastExternalFrontApp = lastExternalFrontApp
        self.timeline = timeline
        self.lastRenderedFrame = lastRenderedFrame
    }
}
