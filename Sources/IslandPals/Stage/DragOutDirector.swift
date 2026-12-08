import AppKit
import Combine
import QuartzCore

/// 岛这边给「拖出来的吉祥物」用的口子。坐标都是 AppKit 全局坐标。
protocol DragOutHost: AnyObject {
    /// 回家的位置：面板开着就是任务行里那个小格，收起时是岛上它自己（没画出来就是岛上随便一只）的位置；
    /// 现在回不去（岛藏起来了、正在弹审批卡）返回 nil，过一会儿再问。
    func dragOutHome(for key: String, agent: AgentKind) -> StageMascotBox?
    /// 这个任务还在不在岛上。
    func dragOutSessionAlive(_ key: String) -> Bool
    /// 松手的位置在不在岛上或展开着的面板上（放回去 = 直接回家）。
    func dragOutDropsIntoPanel(_ p: CGPoint) -> Bool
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
    private var nextWorldScan: Double = 0
    private var scanning = false
    private let scanQueue = DispatchQueue(label: "islandpals.dragout.world-scan", qos: .userInitiated)
    private let checkQueue = DispatchQueue(label: "islandpals.dragout.check", qos: .utility)
    private var checkTimer: DispatchSourceTimer?
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var bag = Set<AnyCancellable>()

    var isActive: Bool { !pals.isEmpty }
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
            let cfg = PalBehavior.Config(agent: m.agent, cell: Self.stageCell)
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
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.abortAll("space changed")
        }
    }

    private func teardownAll() {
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

    // 锁屏、显示器睡了、屏保：画面不再刷新，全部收回去
    private func startChecks() {
        guard checkTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.runCheck() }
        t.resume()
        checkTimer = t
    }

    private func stopChecks() {
        checkTimer?.cancel()
        checkTimer = nil
    }

    private func runCheck() {
        guard let stage else { return stopChecks() }
        let displayID = stage.space.displayID
        checkQueue.async { [weak self] in
            let stop = Etiquette.isAsleep(displayID) || Etiquette.screenLocked() || Etiquette.screenSaverRunning()
            guard stop else { return }
            DispatchQueue.main.async {
                guard let self, self.stage === stage else { return }
                self.abortAll("display asleep / locked / screensaver")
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
        let ptr = PointerProbe.sample(space: space, now: now)
        let interactive = Settings.shared.mouseInteractionEnabled
        for pal in pals {
            step(pal, now: now, dt: dt, ptr: ptr, interactive: interactive, space: space)
        }
        let done = pals.filter(\.finished)
        if !done.isEmpty {
            pals.removeAll { $0.finished }
            for pal in done { closePal(pal) }
        }
        if pals.isEmpty { teardownAll() }
    }

    private func step(_ pal: FreePal, now: Double, dt: Double, ptr: PointerSample, interactive: Bool, space: StageSpace) {
        switch pal.phase {
        case .live(var beh):
            // 脚下的窗口被拖动：人和平台一起平移
            if let w = world,
               let d = pal.ride.step(ledge: beh.standingLedge, world: w, now: now, mouseDown: ptr.leftDown, space: space) {
                world = pal.ride.align(w)
                phys = PhysicsWorld(world!)
                beh.ride(by: d)
            }

            let wasHeld = beh.isHeld
            let island = islandPoint(for: pal, space: space)
            let (raw, events) = beh.tick(now: now, dt: CGFloat(dt), pointer: ptr, world: phys,
                                         island: island, interactive: interactive || wasHeld)
            for e in events {
                switch e {
                case .fx(let kind, let at): pal.fx.emit(kind, at: at, cell: beh.cfg.cell)
                case .starsOn: pal.starsOn = true
                case .starsOff:
                    pal.starsOn = false
                    pal.fx.setStars(above: nil)
                case .note: break
                }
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
                                          held: beh.isHeld, interactive: interactive && !carriedFromPanel))

            // 松手：落在岛上或展开着的面板上 = 放回去，直接顺滑地落回自己的位子
            if wasHeld, !beh.isHeld {
                if pal.releasedAt == nil { pal.releasedAt = now }
                if host?.dragOutDropsIntoPanel(NSEvent.mouseLocation) == true {
                    pal.phase = .live(beh)
                    goHome(pal, beh: beh, now: now, space: space, force: true, settle: true)
                    return
                }
            }
            pal.phase = .live(beh)

            guard pal.releasedAt != nil, !beh.isHeld else { return }
            let alive = host?.dragOutSessionAlive(pal.key) ?? false
            let tooLong = now - pal.bornAt >= Self.maxStaySeconds
            let idle = now - beh.lastInteractionTime
            guard !alive || tooLong || idle >= Self.idleReturnSeconds else { return }
            guard beh.canGoHome || (tooLong && !beh.isAirborne) else { return }
            if !alive {
                startFading(pal, now: now)
            } else {
                goHome(pal, beh: beh, now: now, space: space, force: false)
            }

        case .homing(let motion, let start, let replans):
            // 目标挪了（面板收起、岛换了位置）：从现在的位置重新算一段，最多重算 3 次
            if replans < 3, now - pal.lastHomeCheck >= 0.1 {
                pal.lastHomeCheck = now
                if let box = host?.dragOutHome(for: pal.key, agent: pal.agent), box.displayID == space.displayID {
                    let r = space.fromAppKit(box.rect)
                    let target = CGPoint(x: r.midX, y: r.maxY)
                    if hypot(target.x - motion.target.x, target.y - motion.target.y) > 3 {
                        let m2 = motion.kind == .settle
                            ? HomingMotion.settle(from: pal.lastFrame, target: target, targetCell: box.cell)
                            : HomingMotion.plan(agent: pal.agent, from: pal.lastFrame.pos, fromCell: pal.lastFrame.cell,
                                                target: target, targetCell: box.cell)
                        pal.phase = .homing(m2, start: now, replans: replans + 1)
                        return step(pal, now: now, dt: dt, ptr: ptr, interactive: interactive, space: space)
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
    /// `settle`：是用户亲手放回岛上的，从手里那一帧直接滑进位子（不爬不跳）。
    private func goHome(_ pal: FreePal, beh: PalBehavior, now: Double, space: StageSpace, force: Bool, settle: Bool = false) {
        if !force, now - pal.lastHomeCheck < 0.5 { return }
        pal.lastHomeCheck = now
        guard let box = host?.dragOutHome(for: pal.key, agent: pal.agent), box.displayID == space.displayID else {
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
            ? HomingMotion.settle(from: pal.lastFrame, target: target, targetCell: box.cell)
            : HomingMotion.plan(agent: pal.agent, from: b.body.pos, fromCell: b.cfg.cell,
                                target: target, targetCell: box.cell)
        pal.phase = .homing(motion, start: now, replans: 0)
    }

    private func startFading(_ pal: FreePal, now: Double) {
        pal.hit.hide()
        pal.fx.removeAll()
        pal.starsOn = false
        pal.phase = .fading(start: now, from: max(0.01, CGFloat(pal.actor.layer.opacity)))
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
        for e in beh.input(input, now: t) {
            switch e {
            case .fx(let kind, let at): pal.fx.emit(kind, at: at, cell: beh.cfg.cell)
            case .starsOn: pal.starsOn = true
            case .starsOff:
                pal.starsOn = false
                pal.fx.setStars(above: nil)
            case .note: break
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
    let bornAt: Double
    var releasedAt: Double?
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
