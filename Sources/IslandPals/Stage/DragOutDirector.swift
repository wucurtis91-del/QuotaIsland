import AppKit
import Combine
import os
import QuartzCore

private let dragLog = Logger(subsystem: "IslandPals", category: "dragout")

/// 当前桌面（Space）的编号。「点按墙纸以显示桌面」这类操作也可能让系统发「换桌面」通知，桌面其实没换；
/// 收到通知时用它核对，真换了才把外面的吉祥物收回去。私有接口，取不到时返回 nil（按真换了处理）。
enum ActiveSpace {
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias SpaceFn = @convention(c) (Int32) -> UInt64
    private static let fns: (conn: ConnFn, space: SpaceFn)? = {
        guard let h = dlopen(nil, RTLD_NOW),
              let c = dlsym(h, "CGSMainConnectionID"),
              let s = dlsym(h, "CGSGetActiveSpace") else { return nil }
        return (unsafeBitCast(c, to: ConnFn.self), unsafeBitCast(s, to: SpaceFn.self))
    }()
    static func current() -> UInt64? { fns.map { $0.space($0.conn()) } }
}

/// 岛这边给「拖出来的吉祥物」用的口子。坐标都是 AppKit 全局坐标。
/// 岛外那只「知道」的事从哪来（OutingSignals.swift）。两个导演共用。
/// 点岛外那只不跳到会话（用户 12-15 明确不要），点它只是摸它。
protocol OutingSignalSource: AnyObject {
    func outingSignals(for agent: AgentKind, key: String?) -> OutingSignals
}

protocol DragOutHost: OutingSignalSource {
    /// 回家的位置：面板开着就是任务行里那个小格，收起时是岛上它自己（没画出来就是岛上随便一只）的位置；
    /// 现在回不去（岛藏起来了、正在弹审批卡）返回 nil，过一会儿再问。
    func dragOutHome(for key: String, agent: AgentKind) -> StageMascotBox?
    /// 这个任务还在不在岛上。
    func dragOutSessionAlive(_ key: String) -> Bool
    /// 松手的位置在不在岛上或展开着的面板上（放回去 = 直接回家）。
    func dragOutDropsIntoPanel(_ p: CGPoint) -> Bool
    /// 岛现在看得见的那一块（收起是胶囊，展开是面板），AppKit 全局坐标；岛藏起来时 nil。
    /// 往上甩只有飞进这一块才算甩回去，屏幕上沿别处是天花板，撞到弹回来。
    func dragOutIslandRect() -> CGRect?
    /// 岛上 / 面板里那只要不要画（出去了就不画，回来了再画）。
    func dragOutSetHidden(_ key: String, _ hidden: Bool)
    /// 交接的那两帧把岛上那只定在 stand 姿势。
    func dragOutSetFrozen(_ key: String, _ frozen: Bool)
}

/// 把任务的吉祥物拖到屏幕上：从展开面板的任务行里拖，或者直接从岛上（收起态 / 展开面板顶栏）那只拖。
/// 可以 ⌘ 点选几只一起拖；放下后在窗口顶、程序坞、屏幕底上玩，
/// 没人理约 40 秒就自己回岛（一直有人逗就一直玩，最多 5 分钟）。
///
/// 和自动出岛（EscapeDirector）分开管：那边一次只出去一只，自己按礼仪决定什么时候出去；
/// 这边是用户亲手拿出来的，几只同时在外面，共用一块舞台和一份窗口扫描。这边有吉祥物在外面时，自动出岛不启动。
final class DragOutDirector {

    struct Member {
        let key: String
        let agent: AgentKind
        /// 拎起来那一刻它在哪：任务行里那只小图所在的小格，或者岛上它站着的身体框（AppKit 全局坐标）。
        let tileRect: CGRect
        /// 拎起来那一刻的格子大小：任务行小图是 tileCell；岛上那只按岛的高度算，可能略小。
        var cell: CGFloat = DragOutDirector.tileCell
    }

    static let idleReturnSeconds: Double = 40
    /// 甩回岛上后，滑进位子的速度至少按这个算（pt/s）。
    static let flingMinSpeed: CGFloat = 700
    /// 往上飞的角色碰到岛四周这么宽也算飞进去了。
    static let islandHitPad: CGFloat = 6
    /// 点墙纸显示桌面时窗口滑走的动画大约这么长：这段时间里掉下来的角色不落在窗口上。
    /// 过了这段，窗口都停在屏幕边上了（扫描 0.25 秒一次），掉到底边那条露出来的窗口上也照常站住，
    /// 之后点一下它让窗口们回来，角色就踩着它一起回去。
    static let windowSettleSeconds: Double = 0.55
    static let maxStaySeconds: Double = 300
    static let maxOut = 6
    /// 面板里那只小图的格子大小（PixelSprite px 2）。
    static let tileCell: CGFloat = 2
    static let stageCell: CGFloat = 3

    private weak var host: DragOutHost?
    private var stage: StageController?
    private var world: World?
    private var phys = PhysicsWorld(size: .zero, ledges: [])
    private var pals: [FreePal] = []
    private var ensemble = MascotEnsemble()
    private var crew = MascotCrew()
    private var nextWorldScan: Double = 0
    private var scanning = false
    private let scanQueue = DispatchQueue(label: "islandpals.dragout.world-scan", qos: .userInitiated)
    private let checkQueue = DispatchQueue(label: "islandpals.dragout.check", qos: .utility)
    private var checkTimer: DispatchSourceTimer?
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    /// 舞台打开时所在的桌面编号（见 ActiveSpace）。
    private var spaceAtOpen: UInt64?
    /// 岛现在那一块（AppKit 全局坐标，见 DragOutHost.dragOutIslandRect），每 0.1 秒问一次。
    private var islandRect: CGRect?
    private var islandRectAt: Double = -.infinity
    /// 屏幕上沿的天花板，岛那一段留开口。
    private var ceiling: PhysicsWorld.Ceiling?
    private var bag = Set<AnyCancellable>()

    var isActive: Bool { !pals.isEmpty }
    func hasPal(agent: AgentKind) -> Bool { pals.contains { $0.agent == agent } }
    private var nextSignals: Double = 0

    /// 它在外面时它那家推送了（S4 原地放小火箭或烟花）、在压缩上下文（S23 压箱子）：不在岛上弹，由它在外面演。
    func perform(_ b: Burst) {
        guard b.kind == .push || b.kind == .compacting else { return }
        let pal = pals.first { $0.key == b.sourceSession?.key } ?? pals.first { $0.agent == b.agent }
        guard let pal, case .live(var beh) = pal.phase else { return }
        dragLog.notice("\(b.kind == .push ? "push" : "compacting", privacy: .public) outside \(pal.agent.rawValue, privacy: .public)")
        let now = CACurrentMediaTime()
        if b.kind == .push { beh.launch(now: now) } else { beh.noteCompacting(now: now) }
        pal.phase = .live(beh)
    }

    /// S4 它在外面时它那家提交了：脚边掉一枚金币。
    func noteCommit(agent: AgentKind, key: String?) {
        let pal = pals.first { $0.key == key } ?? pals.first { $0.agent == agent }
        guard let pal, case .live(var beh) = pal.phase else { return }
        for e in beh.noteCommit(now: CACurrentMediaTime()) {
            if case .fx(let kind, let at) = e { pal.fx.emit(kind, at: at, cell: beh.cfg.cell) }
        }
        pal.phase = .live(beh)
    }
    var outKeys: [String] { pals.map(\.key) }
    /// 有一只正被鼠标拎在手上（刚从岛上 / 任务行拎出来，或者在屏幕上又被抓起来）：岛这边据此在靠近时展开面板。
    var isCarrying: Bool {
        pals.contains { pal in
            if case .live(let b) = pal.phase { return b.isHeld }
            return false
        }
    }

    init(host: DragOutHost) {
        self.host = host
        Settings.shared.$stageAllowCapture
            .dropFirst()
            .sink { [weak self] allow in
                DispatchQueue.main.async { self?.stage?.panel?.sharingType = allow ? .readOnly : .none }
            }
            .store(in: &bag)
    }

    deinit {
        teardownAll()
    }

    // MARK: - 拖出来

    /// 鼠标已经在面板里按下并拖动：把这几只拎出来挂在指针上。第一只是用户抓的那只，正挂在指针下；其余排在两边。
    func begin(members: [Member], screen: NSScreen, pointer: CGPoint) {
        let fresh = members.filter { m in !pals.contains { $0.key == m.key } }
        guard !fresh.isEmpty else { return }
        let displayID = StageSpace(screen: screen).displayID
        if let st = stage, st.space.displayID != displayID {
            teardownAll()
        }
        if stage == nil {
            openStage(on: screen)
        }
        guard let stage, let root = stage.root else { return }
        let space = stage.space
        let now = CACurrentMediaTime()
        let p = space.fromAppKit(pointer)

        let room = max(0, Self.maxOut - pals.count)
        for (rank, m) in fresh.prefix(room).enumerated() {
            let tile = space.fromAppKit(m.tileRect)
            let tileBody = PalFrame.bodySize(agent: m.agent, cell: m.cell)
            let feet = CGPoint(x: tile.midX, y: tile.midY + tileBody.height / 2)
            var cfg = PalBehavior.Config(agent: m.agent, cell: Self.stageCell)
            // S5 停留时间 10 分钟以上或不限时，你走开了它才睡
            cfg.canNap = (Settings.shared.outingStayLimit ?? 0) >= 600
            let size = PalFrame.bodySize(agent: m.agent, cell: Self.stageCell)

            // 领头那只硬跟指针；其余左右交替排开、越往外越低、越往外拖尾越多，松手时略微散开
            let side: CGFloat = rank % 2 == 1 ? 1 : -1
            let step = CGFloat((rank + 1) / 2)
            let offset = rank == 0 ? CGVector.zero : CGVector(dx: side * step * (size.width + 8), dy: step * 5)
            let follow: CGFloat = rank == 0 ? 0 : max(7, 16 - CGFloat(rank) * 2.5)
            let throwScale: CGFloat = rank == 0 ? 1 : 0.8 + 0.07 * CGFloat(rank % 3)
            let throwKick: CGFloat = rank == 0 ? 0 : side * 60 * step

            var behavior = PalBehavior(body: PalBody(pos: feet), now: now, config: cfg,
                                       seed: 0x9E3779B97F4A7C15 &+ UInt64(rank + pals.count) &* 0x2545F4914F6CDD1D)
            behavior.beginCarry(pointer: p, now: now,
                                from: CGPoint(x: tile.midX, y: tile.midY - tileBody.height / 2),
                                offset: offset, follow: follow, throwScale: throwScale, throwKick: throwKick)

            let actor = PalActor()
            root.addSublayer(actor.layer)
            let fx = StageFX(root: root, space: space)
            let hit = HitWindowController(space: space)
            hit.keepOutTop = space.menuBarHeight
            hit.open(level: StageController.hitLevel, sharingType: .none)

            let first = PalFrame(pos: feet, cell: m.cell, look: PalLook(agent: m.agent, content: .frozenStand, flipX: false, outlined: false),
                                 snapCell: false)
            let pal = FreePal(key: m.key, agent: m.agent, actor: actor, fx: fx, hit: hit,
                              behavior: behavior, bornAt: now, firstFrame: first)
            pal.startCell = m.cell
            hit.onInput = { [weak self, weak pal] input in
                guard let self, let pal else { return }
                self.handleHitInput(input, pal: pal)
            }
            actor.apply(first, space: space)
            pals.append(pal)
            host?.dragOutSetHidden(m.key, true)
        }
        startChecks()
        stage.startClock()
        if !scanning { nextWorldScan = 0 }
    }

    /// 全部淡出、岛上那几只立刻回来（锁屏、切桌面、换屏幕时）。
    func abortAll(_ why: String) {
        _ = why
        guard let stage else { return }
        if StageSpace.screen(for: stage.space.displayID) == nil {
            teardownAll()
            return
        }
        let now = stage.lastFrameTime
        for pal in pals {
            switch pal.phase {
            case .fading, .handoffIn:
                continue
            default:
                startFading(pal, now: now)
            }
        }
        // 不依赖显示帧的兜底：屏幕休眠、显示时钟停了也能收掉
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.stage === stage else { return }
            self.teardownAll()
        }
    }

    // MARK: - 舞台

    private func openStage(on screen: NSScreen) {
        var cfg = StageController.Config()
        cfg.sharingType = Settings.shared.stageAllowCapture ? .readOnly : .none
        let st = StageController(screen: screen, config: cfg)
        st.open()
        guard st.root != nil else {
            st.close()
            return
        }
        stage = st
        world = World.bare(space: st.space)
        phys = PhysicsWorld(world!)
        nextWorldScan = 0
        st.onFrame = { [weak self] now, dt in
            self?.stepFrame(now: now, dt: dt)
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.abortAll("screen parameters changed")
        }
        spaceAtOpen = ActiveSpace.current()
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let now = ActiveSpace.current()
            if let now, let was = self.spaceAtOpen, now == was {
                dragLog.notice("space-change notice but same space \(now, privacy: .public): keep playing")
                return
            }
            dragLog.notice("space changed \(String(describing: self.spaceAtOpen), privacy: .public) → \(String(describing: now), privacy: .public): stay, drop off windows, rescan")
            self.spaceAtOpen = now
            self.dropEveryoneOffWindows()
        }
    }

    /// 换了桌面：舞台本来就在每个桌面上，吉祥物不收回去。原来脚下的窗口在别的桌面了，先当它们都没了
    /// （站在窗口上的都从原地掉下来），马上重扫这个桌面上的窗口，掉的途中碰到窗口就落在上面。
    private func dropEveryoneOffWindows() {
        guard let stage else { return }
        let bare = World.bare(space: stage.space)
        world = bare
        phys = PhysicsWorld(bare)
        for pal in pals {
            guard case .live(var beh) = pal.phase, !beh.isHeld else { continue }
            if beh.reconcile(world: phys).contains(.starsOff) {
                pal.fx.setStars(above: nil)
                pal.starsOn = false
            }
            pal.ride = WindowRide()
            pal.phase = .live(beh)
        }
        nextWorldScan = 0
    }

    private func teardownAll() {
        ensemble = MascotEnsemble()
        stopChecks()
        if let o = screenObserver { NotificationCenter.default.removeObserver(o) }
        if let o = spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        screenObserver = nil
        spaceObserver = nil
        let leaving = pals
        pals.removeAll()
        for pal in leaving {
            closePal(pal)
            host?.dragOutSetFrozen(pal.key, false)
            host?.dragOutSetHidden(pal.key, false)
        }
        stage?.close()
        stage = nil
        world = nil
        scanning = false
    }

    private func closePal(_ pal: FreePal) {
        pal.fx.removeAll()
        pal.hit.close()
        pal.actor.layer.removeFromSuperlayer()
    }

    // 锁屏、显示器睡了、屏保，以及和自动出岛同一套「先回岛」的情况（全屏、录屏、镜像、减弱动态效果）：全部收回去。
    // 摄像头、麦克风、低电量不算：这几只是你自己拖出来的，开着会也是你决定的。
    private func startChecks() {
        guard checkTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.runCheck() }
        t.resume()
        checkTimer = t
    }

    /// 分镜 v2 规矩 7：拖出来的也守全部礼仪（全屏、共享屏幕、开会、减弱动态效果、锁屏、旁边打字）。
    /// 只有低电量不算：那只是省电，不会挡到你。
    static let userChoiceBlockers: Set<String> = ["power.lowPower"]

    private func stopChecks() {
        checkTimer?.cancel()
        checkTimer = nil
    }

    private func runCheck() {
        guard let stage else { return stopChecks() }
        let displayID = stage.space.displayID
        let presentation = NSApp.currentSystemPresentationOptions
        let reduceMotion = Etiquette.reduceMotion
        let pointer = stage.space.fromAppKit(NSEvent.mouseLocation)
        let rects = pals.map { ($0.key, $0.actor.rect) }
        checkQueue.async { [weak self] in
            let blockers = Etiquette.quickBlockers(displayID: displayID, presentation: presentation, reduceMotionFlag: reduceMotion)
                .filter { !Self.userChoiceBlockers.contains($0) }
            // 在它旁边打字：那一只回岛（和自动出岛同一条线：2.5 秒内按过键、指针离它 200pt 内）
            let typing = Etiquette.secondsSinceInput(.keyDown) < 2.5
            let near = typing ? rects.filter { !$0.1.isNull && PointerSense.distance(from: pointer, to: $0.1) < 200 }.map(\.0) : []
            guard !blockers.isEmpty || !near.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self, self.stage === stage else { return }
                if !blockers.isEmpty { return self.abortAll(blockers.joined(separator: ",")) }
                let now = CACurrentMediaTime()
                for pal in self.pals where near.contains(pal.key) {
                    guard case .live(let beh) = pal.phase, !beh.isHeld, beh.canGoHome else { continue }
                    dragLog.notice("typing near \(pal.agent.rawValue, privacy: .public): go home")
                    self.goHome(pal, beh: beh, now: now, space: stage.space, force: true)
                }
            }
        }
    }

    private func rescanWorld() {
        guard !scanning, let stage else { return }
        scanning = true
        let sp = StageSpace.screen(for: stage.space.displayID).map { StageSpace(screen: $0) } ?? stage.space
        scanQueue.async { [weak self] in
            let scanned = WorldBuilder.capture(space: sp)
            DispatchQueue.main.async {
                guard let self, self.stage === stage else { return }
                self.scanning = false
                // 扫描可能是在拖窗口途中开始的：各自脚下的窗口以每帧读到的最新位置为准
                var w = scanned
                for pal in self.pals { w = pal.ride.align(w) }
                guard w != self.world else { return }
                self.world = w
                self.phys = PhysicsWorld(w)
                for pal in self.pals {
                    guard case .live(var beh) = pal.phase else { continue }
                    if beh.reconcile(world: self.phys).contains(.starsOff) {
                        pal.fx.setStars(above: nil)
                        pal.starsOn = false
                    }
                    pal.phase = .live(beh)
                }
            }
        }
    }

    // MARK: - 每帧

    private func stepFrame(now: CFTimeInterval, dt: CFTimeInterval) {
        guard let stage else { return }
        if now >= nextWorldScan {
            nextWorldScan = now + 0.25
            rescanWorld()
        }
        let space = stage.space
        if now - islandRectAt >= 0.1 {
            islandRectAt = now
            islandRect = host?.dragOutIslandRect()
            var gap: ClosedRange<CGFloat>?
            if let ir = islandRect {
                let r = space.fromAppKit(ir)
                if r.minY <= 4 { gap = (r.minX - Self.islandHitPad)...(r.maxX + Self.islandHitPad) }
            }
            ceiling = PhysicsWorld.Ceiling(y: 0, gap: gap)
        }
        let ptr = PointerProbe.sample(space: space, now: now)
        let interactive = Settings.shared.mouseInteractionEnabled
        if now >= nextSignals {
            nextSignals = now + 0.25
            for pal in pals { pal.signals = host?.outingSignals(for: pal.agent, key: pal.key) ?? OutingSignals() }
        }
        let members = pals.compactMap { pal -> MascotEnsemble.Member? in
            guard pal.releasedAt != nil, case .live(let b) = pal.phase, b.availableForPlay,
                  let ledge = b.standingLedge else { return nil }
            return .init(key: pal.key, agent: pal.agent, feet: b.body.pos, size: b.bodySize, ledge: ledge)
        }
        // 指针划过一排挥手、停在一排上面叠罗汉：要你最近跟其中一只玩过
        let anyEngaged = pals.contains { pal in
            if case .live(let b) = pal.phase { return b.isEngaged(at: now) }
            return false
        }
        let cues = ensemble.update(members, pointer: ptr, enabled: interactive, pointerGestures: anyEngaged)
        // S9 抛接、S10 一起坐、S25 分电、S21 学影子：几只自己凑在一起演
        let crewMembers = pals.compactMap { pal -> MascotCrew.Member? in
            guard pal.releasedAt != nil, case .live(let b) = pal.phase, b.availableForPlay,
                  let ledge = b.standingLedge else { return nil }
            return .init(key: pal.key, agent: pal.agent, feet: b.body.pos, size: b.bodySize, ledge: ledge,
                         quota: pal.signals.quota, engaged: b.isEngaged(at: now), claimed: b.isClaimed,
                         busy: pal.signals.work != nil || pal.signals.background || b.hasNews || b.isAsleep)
        }
        let held = pals.lazy.compactMap { pal -> MascotCrew.Held? in
            guard case .live(let b) = pal.phase, b.isHeld else { return nil }
            return .init(key: pal.key, agent: pal.agent, rect: b.rect)
        }.first
        let crewOut = crew.update(crewMembers, held: held, pointer: ptr, now: now,
                                  frontPid: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                  reserved: Set(cues.keys), enabled: interactive && pals.count >= 2)
        if let started = crewOut.started { dragLog.notice("crew \(started, privacy: .public)") }
        for pal in pals {
            pal.crewProps = crewOut.props[pal.key] ?? []
            pal.peerBar = crewOut.peerBars.contains(pal.key)
            step(pal, cue: cues[pal.key] ?? crewOut.cues[pal.key], now: now, dt: dt, ptr: ptr, interactive: interactive, space: space)
        }
        let done = pals.filter(\.finished)
        if !done.isEmpty {
            pals.removeAll { $0.finished }
            for pal in done { closePal(pal) }
        }
        if pals.isEmpty { teardownAll() }
    }

    private func step(_ pal: FreePal, cue: MascotCue?, now: Double, dt: Double, ptr: PointerSample, interactive: Bool, space: StageSpace) {
        if case .live = pal.phase {} else { pal.fx.sync([]) }
        switch pal.phase {
        case .live(var beh):
            // 脚下的窗口被拖动：人和平台一起平移
            if let w = world,
               let d = pal.ride.step(ledge: beh.standingLedge, world: w, now: now, mouseDown: ptr.leftDown, space: space,
                                     pointer: ptr.p) {
                world = pal.ride.align(w)
                phys = PhysicsWorld(world!)
                beh.ride(by: d)
            }
            // 脚下的窗口是被系统挪走的（点桌面空白处让所有窗口让开等）：不跟，这一帧就从原地掉下去。
            // 接下来一小会儿不落在窗口上（别的窗口也正在往屏幕边滑，落上去又会卡一下），只落到屏幕底 / 程序坞
            if pal.ride.consumeLeftBehind() {
                pal.ignoreWindowsUntil = now + Self.windowSettleSeconds
                let free = PhysicsWorld(size: phys.size, ledges: phys.ledges.filter { !$0.isWindowTop }, ceiling: ceiling)
                if beh.reconcile(world: free).contains(.starsOff) {
                    pal.fx.setStars(above: nil)
                    pal.starsOn = false
                }
                pal.ride.reset()
                nextWorldScan = 0
                dragLog.notice("window under the pal moved by the system: drop in place")
            }

            let wasHeld = beh.isHeld
            let island = islandPoint(for: pal, space: space)
            phys.ceiling = ceiling
            let stepWorld = now < pal.ignoreWindowsUntil
                ? PhysicsWorld(size: phys.size, ledges: phys.ledges.filter { !$0.isWindowTop }, ceiling: ceiling)
                : phys
            let modeBefore = beh.modeName
            beh.feed(signals: pal.signals, now: now)
            beh.setPeerBar(pal.peerBar)
            let (raw, events) = beh.tick(now: now, dt: CGFloat(dt), pointer: ptr, world: stepWorld,
                                         island: island, interactive: interactive || wasHeld, ensembleCue: cue,
                                         allowSoloReach: !ensemble.groupGestureMembers.contains(pal.key))
            pal.fx.sync(beh.props + pal.crewProps)
            if beh.modeName != modeBefore {
                dragLog.info("act \(pal.agent.rawValue, privacy: .public) \(modeBefore, privacy: .public) → \(beh.modeName, privacy: .public) energy=\(String(describing: pal.signals.energy), privacy: .public) work=\(String(describing: pal.signals.work), privacy: .public)")
            }
            var exitedTop = false
            for e in events {
                switch e {
                case .fx(let kind, let at): pal.fx.emit(kind, at: at, cell: beh.cfg.cell)
                case .starsOn: pal.starsOn = true
                case .starsOff:
                    pal.starsOn = false
                    pal.fx.setStars(above: nil)
                case .note(let s): if s.hasPrefix("exitedTop") { exitedTop = true }
                case .goHome: break
                }
            }
            if wasHeld {
                pal.trail.append((now, ptr.p))
                pal.trail.removeAll { now - $0.t > 0.2 }
                if !pal.carryArmed, host?.dragOutDropsIntoPanel(NSEvent.mouseLocation) != true { pal.carryArmed = true }
            }

            // 刚拎出来的一小段：从小格（或岛上）的大小长到舞台大小，最开始几帧不描边（和原来那只对得上）
            var frame = raw
            let age = now - pal.bornAt
            if age < 0.18 {
                let e = Ease.easeOut.apply(CGFloat(max(0, age) / 0.18))
                frame.cell = pal.startCell + (Self.stageCell - pal.startCell) * e
                frame.snapCell = false
                if age < 0.06 { frame.look.outlined = false }
            }
            pal.actor.apply(frame, space: space)
            pal.lastFrame = frame
            if pal.starsOn { pal.fx.setStars(above: beh.rect) }
            // 从面板里拎着走的这一段，鼠标一直归面板，不放命中小窗
            let carriedFromPanel = beh.isHeld && pal.releasedAt == nil
            pal.hit.apply(pal.gate.decide(now: now, pal: beh.rect, pointerDistance: beh.sense.distance,
                                          held: beh.isHeld, interactive: interactive && !carriedFromPanel && beh.acceptsClicks))

            // 松手：落在岛上或展开着的面板上 = 放回去，直接顺滑地落回自己的位子
            if beh.isHeld { pal.releasePending = false }
            if wasHeld || pal.releasePending, !beh.isHeld {
                pal.releasePending = false
                let firstCarry = pal.releasedAt == nil
                if firstCarry { pal.releasedAt = now }
                let at = NSEvent.mouseLocation
                pal.trail.append((now, ptr.p))
                let v = PalPhysics.releaseVelocity(samples: pal.trail, window: 0.08)
                pal.trail = []
                let speed = hypot(v.dx, v.dy)
                let armed = !firstCarry || pal.carryArmed
                let onSpot = droppedOnOwnSpot(pal, at: at)
                let inZone = host?.dragOutDropsIntoPanel(at) == true
                let onIsland = onSpot || (armed && inZone)
                dragLog.notice("""
                    release at (\(Int(at.x)), \(Int(at.y))) hand v=(\(Int(v.dx)), \(Int(v.dy))) speed=\(Int(speed)) \
                    first=\(firstCarry) armed=\(armed) onSpot=\(onSpot) inZone=\(inZone)
                    """)
                if onIsland {
                    pal.phase = .live(beh)
                    goHome(pal, beh: beh, now: now, space: space, force: true, settle: true)
                    return
                }
                pal.thrownAt = now
            }
            pal.phase = .live(beh)

            // 甩出去往上飞，真的飞进了岛那一块（或者从岛那一段飞出了上沿）= 甩回去了。
            // 屏幕上沿别的地方是天花板（见 ceiling），撞到就弹回来，不算。
            if let t0 = pal.thrownAt, !beh.isHeld {
                if now - t0 > 2.5 || beh.body.grounded {
                    pal.thrownAt = nil
                } else if let ir = islandRect, exitedTop || beh.body.vel.dy < 0 {
                    let palRect = space.toAppKit(beh.rect)
                    if exitedTop || palRect.intersects(ir.insetBy(dx: -Self.islandHitPad, dy: -Self.islandHitPad)) {
                        dragLog.notice("thrown pal flew into the island (exitedTop=\(exitedTop)): go home")
                        pal.thrownAt = nil
                        goHome(pal, beh: beh, now: now, space: space, force: true, settle: true,
                               speed: max(Self.flingMinSpeed, hypot(beh.body.vel.dx, beh.body.vel.dy)))
                        return
                    }
                }
            }

            guard pal.releasedAt != nil, !beh.isHeld else { return }
            let alive = host?.dragOutSessionAlive(pal.key) ?? false
            let idle = now - beh.lastInteractionTime
            let customStay = Settings.shared.outingStayLimit ?? 0
            let idleLimit = customStay > 0 ? customStay : Self.idleReturnSeconds
            let tooLong = customStay > 0 ? idle >= customStay + 5 : now - pal.bornAt >= Self.maxStaySeconds
            guard !alive || tooLong || (idle >= idleLimit && !beh.pointerOnIt) else { return }
            guard beh.canGoHome || (tooLong && !beh.isAirborne) else { return }
            if !alive {
                startFading(pal, now: now)
            } else {
                goHome(pal, beh: beh, now: now, space: space, force: false)
            }

        case .homing(let motion, let start, let replans):
            // 目标挪了（面板收起、岛换了位置）：从现在的位置重新算一段，最多重算 3 次。
            // 放回岛上的那一下（settle）每帧都看，换目标时位置、速度都接着走，最多换 8 次
            let settling = motion.kind == .settle
            if replans < (settling ? 8 : 3), settling || now - pal.lastHomeCheck >= 0.1 {
                pal.lastHomeCheck = now
                if let box = host?.dragOutHome(for: pal.key, agent: pal.agent), box.displayID == space.displayID {
                    let r = space.fromAppKit(box.rect)
                    let target = CGPoint(x: r.midX, y: r.maxY)
                    if hypot(target.x - motion.target.x, target.y - motion.target.y) > (settling ? 0.5 : 3)
                        || (settling && abs(box.cell - motion.targetCell) > 0.01) {
                        let m2 = settling
                            ? motion.retargeted(elapsed: now - start, target: target, targetCell: box.cell)
                            : HomingMotion.plan(agent: pal.agent, from: pal.lastFrame.pos, fromCell: pal.lastFrame.cell,
                                                target: target, targetCell: box.cell)
                        dragLog.notice("""
                            home moved \(Int(motion.target.x)),\(Int(motion.target.y)) → \(Int(target.x)),\(Int(target.y)) \
                            at +\(Int((now - start) * 1000))ms: \(settling ? "retarget" : "replan")
                            """)
                        pal.phase = .homing(m2, start: now, replans: replans + 1)
                        return step(pal, cue: nil, now: now, dt: dt, ptr: ptr, interactive: interactive, space: space)
                    }
                }
            }
            if let frame = motion.frame(elapsed: now - start) {
                pal.actor.apply(frame, space: space)
                pal.lastFrame = frame
            } else {
                let final = motion.finalFrame
                pal.actor.apply(final, space: space)
                pal.lastFrame = final
                host?.dragOutSetFrozen(pal.key, true)
                host?.dragOutSetHidden(pal.key, false)
                pal.phase = .handoffIn(framesRemaining: 2)
            }

        case .handoffIn(let n):
            pal.actor.apply(pal.lastFrame, space: space)
            if n <= 0 {
                host?.dragOutSetFrozen(pal.key, false)
                pal.finished = true
            } else {
                pal.phase = .handoffIn(framesRemaining: n - 1)
            }

        case .fading(let start, let from):
            let u = min(1.0, max(0.0, (now - start) / 0.2))
            var f = pal.lastFrame
            f.opacity = from * CGFloat(1.0 - u)
            pal.actor.apply(f, space: space)
            if u >= 1.0 {
                host?.dragOutSetHidden(pal.key, false)
                pal.finished = true
            }
        }
    }

    /// 回家：问岛要位置；暂时回不去就等（最多等 20 秒，之后原地淡出）。`force`：放回面板时立刻回，不等空闲。
    /// `settle`：是用户亲手放回岛上的，从手里那一帧直接滑进位子（不爬不跳）；`speed` 给了就是甩回去的，按甩的速度飞。
    private func goHome(_ pal: FreePal, beh: PalBehavior, now: Double, space: StageSpace, force: Bool,
                        settle: Bool = false, speed: CGFloat? = nil) {
        if !force, now - pal.lastHomeCheck < 0.5 { return }
        pal.lastHomeCheck = now
        guard let box = host?.dragOutHome(for: pal.key, agent: pal.agent), box.displayID == space.displayID else {
            if settle {
                // 用户放回岛上了，但岛上这会儿没它的位子（正弹审批卡、在放庆祝动画……）：不让它掉下去留在外面，
                // 原地淡出，岛上那只直接出现
                dragLog.notice("dropped back but no home right now: fade into the island")
                startFading(pal, now: now)
                return
            }
            if pal.waitingHomeSince == nil { pal.waitingHomeSince = now }
            if let since = pal.waitingHomeSince, now - since > 20 { startFading(pal, now: now) }
            return
        }
        var b = beh
        b.play.cancel()
        pal.hit.hide()
        pal.fx.setStars(above: nil)
        pal.starsOn = false
        let r = space.fromAppKit(box.rect)
        let target = CGPoint(x: r.midX, y: r.maxY)
        let motion = settle
            ? HomingMotion.settle(from: pal.lastFrame, target: target, targetCell: box.cell, speed: speed)
            : HomingMotion.plan(agent: pal.agent, from: b.body.pos, fromCell: b.cfg.cell,
                                target: target, targetCell: box.cell)
        if settle {
            dragLog.notice("""
                settle from \(Int(pal.lastFrame.pos.x)),\(Int(pal.lastFrame.pos.y)) to \(Int(target.x)),\(Int(target.y)) \
                omega=\(Int(motion.omega)) \(Int(motion.duration * 1000))ms
                """)
        }
        pal.phase = .homing(motion, start: now, replans: 0)
    }

    private func startFading(_ pal: FreePal, now: Double) {
        pal.hit.hide()
        pal.fx.removeAll()
        pal.starsOn = false
        pal.phase = .fading(start: now, from: max(0.01, CGFloat(pal.actor.layer.opacity)))
    }

    /// 正好放在它自己的位子上（岛上那只 / 面板里那一格，四周放宽一点）：第一趟没拖远也算放回去。
    private func droppedOnOwnSpot(_ pal: FreePal, at: CGPoint) -> Bool {
        guard let box = host?.dragOutHome(for: pal.key, agent: pal.agent) else { return false }
        return box.rect.insetBy(dx: -24, dy: -24).contains(at)
    }

    /// 被甩出屏幕上沿后从哪里掉回来：岛上它的位置，没有就开孔正下方。
    private func islandPoint(for pal: FreePal, space: StageSpace) -> CGPoint {
        if let box = host?.dragOutHome(for: pal.key, agent: pal.agent), box.displayID == space.displayID {
            let r = space.fromAppKit(box.rect)
            return CGPoint(x: r.midX, y: r.maxY)
        }
        return CGPoint(x: space.cutout.midX, y: space.menuBarHeight + 12)
    }

    private func handleHitInput(_ input: PlayInput, pal: FreePal) {
        guard Settings.shared.mouseInteractionEnabled, case .live(var beh) = pal.phase else { return }
        let t: Double
        switch input { case let .down(_, tt), let .move(_, tt), let .up(_, tt): t = tt }
        let wasHeld = beh.isHeld
        defer {
            // 在命中小窗上松的手：这里只记一笔，下一帧在 step 里和面板那条路一样判断「放回岛上 / 甩回去」
            if wasHeld, case .live(let b) = pal.phase, !b.isHeld { pal.releasePending = true }
        }
        for e in beh.input(input, now: t) {
            switch e {
            case .fx(let kind, let at): pal.fx.emit(kind, at: at, cell: beh.cfg.cell)
            case .starsOn: pal.starsOn = true
            case .starsOff:
                pal.starsOn = false
                pal.fx.setStars(above: nil)
            case .note, .goHome: break
            }
        }
        pal.phase = .live(beh)
    }
}

// MARK: - 外面的一只

private final class FreePal {
    enum Phase {
        case live(PalBehavior)
        case homing(HomingMotion, start: Double, replans: Int)
        case handoffIn(framesRemaining: Int)
        case fading(start: Double, from: CGFloat)
    }

    let key: String
    let agent: AgentKind
    let actor: PalActor
    let fx: StageFX
    let hit: HitWindowController
    var gate = HitGate()
    var phase: Phase
    var ride = WindowRide()
    var starsOn = false
    var signals = OutingSignals()
    /// 和别的几只一起演时，挂在它身上画的道具（飞着的球、递过去的电）；搭档被认领时它也亮额度条。
    var crewProps: [StageProp] = []
    var peerBar = false
    let bornAt: Double
    var releasedAt: Double?
    /// 拎着走时指针的轨迹（舞台坐标），松手时用它算手甩出去的速度（行为里的速度已经过缩放和一步物理）。
    var trail: [(t: Double, p: CGPoint)] = []
    /// 刚从岛上 / 面板里拎出来的第一趟，指针离开过「放回岛上」的范围没有。没离开过就松手不算放回去
    /// （在展开的面板里往下拖一点就松手，是想拖出来，不是放回去），除非正好放在它自己的位子上。
    var carryArmed = false
    /// 最近一次被甩出去的时间：之后一小会儿里往上飞进岛的范围，也算甩回去了。
    var thrownAt: Double?
    /// 在命中小窗上松了手（松手不经过每帧的 tick），下一帧补做松手判断。
    var releasePending = false
    /// 脚下窗口被系统挪走后，到这个时刻之前不落在任何窗口上（见 windowSettleSeconds）。
    var ignoreWindowsUntil: Double = -.infinity
    var lastFrame: PalFrame
    /// 拎起来那一刻的格子大小（见 Member.cell），头 0.18 秒从它长到舞台大小。
    var startCell: CGFloat = DragOutDirector.tileCell
    var lastHomeCheck: Double = -.infinity
    var waitingHomeSince: Double?
    var finished = false

    init(key: String, agent: AgentKind, actor: PalActor, fx: StageFX, hit: HitWindowController,
         behavior: PalBehavior, bornAt: Double, firstFrame: PalFrame) {
        self.key = key
        self.agent = agent
        self.actor = actor
        self.fx = fx
        self.hit = hit
        self.phase = .live(behavior)
        self.bornAt = bornAt
        self.lastFrame = firstFrame
    }
}

private extension Ledge {
    var isWindowTop: Bool {
        if case .windowTop = kind { return true }
        return false
    }
}
