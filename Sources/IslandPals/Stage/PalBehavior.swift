import CoreGraphics
import Foundation

// 出走之后「自由活动」时的角色：站着看指针、溜达、对指针有反应、被摸、被拎起来晃、被甩出去、落地、晕一会儿、站起来。
// 三只吉祥物均按各自动作包的 mouse.* / stage.* 路径播放：
// - 螃蟹（.claude）：被拎乱蹬腿、落地弹性反弹并挤压、重摔晕眩
// - 机器人（.codex）：被拎屏幕报错、硬着陆不压扁、晕眩后起身
// - 四角星（.antigravity）：被拎变轻飘、松手慢慢飘落而不是摔

enum BehaviorEvent: Equatable {
    case fx(FXKind, at: CGPoint)
    case starsOn
    case starsOff
    case note(String)
    /// 这一趟的事办完了（S1 你处理掉了、S3 纸条收回去、S5 打完哈欠到点）：请导演送它回岛。
    case goHome
}

struct PalBehavior {

    struct Config {
        var agent: AgentKind = .claude
        var cell: CGFloat = 3
        var walkSpeed: CGFloat = 70
        var chaseSpeed: CGFloat = 170
        var chaseSeconds: Double = 2.6
        var flinchDistance: CGFloat = 40
        var flinchSeconds: Double = 0.24
        var hardLanding: CGFloat = 1100
        var stunSeconds: Double = 1.3
        var waveSeconds: Double = 0.9
        var pinchSeconds: Double = 0.7
        var petSeconds: Double = 0.8
        var eggSeconds: Double = 1.5
        var strollGap: ClosedRange<Double> = 2.5...5.5
        var strolls = true
        /// 机器人硬着陆不压扁，四角星轻飘不压扁；仅螃蟹带落地挤压。
        var allowSquash: Bool = true
        /// 四角星松手慢慢飘落，不会摔晕。
        var canStun: Bool = true
        /// 四角星被拎着和飘落时更轻飘。
        var floaty: Bool = false
        /// S5 你走开 5 分钟就睡：停留时间 10 分钟以上或不限时才睡（拖出来的一直可以）。
        var canNap: Bool = true
        var physics = PhysicsParams()

        init(agent: AgentKind = .claude, cell: CGFloat = 3) {
            self.agent = agent
            self.cell = cell
            let sz = PalFrame.bodySize(agent: agent, cell: cell)
            var p = PhysicsParams()
            p.halfWidth = sz.width / 2
            p.height = sz.height
            switch agent {
            case .claude:
                p.gravity = 2600
                p.restitution = 0.42
                p.maxBounces = 2
                self.allowSquash = true
                self.canStun = true
                self.floaty = false
            case .codex:
                // 机器人硬着陆（不压扁、不弹跳）
                p.gravity = 2900
                p.restitution = 0.16
                p.maxBounces = 0
                self.allowSquash = false
                self.canStun = true
                self.floaty = false
            case .antigravity:
                // 四角星轻飘飘，松手慢慢飘落
                p.gravity = 560
                p.airDrag = 1.6
                p.verticalAirDrag = 2.6
                p.maxFallSpeed = 210
                p.restitution = 0
                p.maxBounces = 0
                self.allowSquash = false
                self.canStun = false
                self.floaty = true
            }
            self.physics = p
            if let d = StageSpriteCache.clipDuration(for: agent, path: "mouse.pet") {
                self.petSeconds = max(0.45, d)
            }
            if let d = StageSpriteCache.clipDuration(for: agent, path: "mouse.fiveClicks") {
                self.eggSeconds = max(1.0, d)
            }
            if let d = StageSpriteCache.clipDuration(for: agent, path: "mouse.approach") {
                self.waveSeconds = max(0.6, d)
            }
        }
    }

    /// 状态名（不带参数），给日志用：岛外每换一个动作记一行，方便上屏核对演了什么。
    var modeName: String {
        if case .skit(let k, _, _, _) = mode { return "skit." + k.name }
        let d = String(describing: mode)
        return d.firstIndex(of: "(").map { String(d[..<$0]) } ?? d
    }

    enum Mode: Equatable {
        case idle
        case strolling(toX: CGFloat, start: Double)
        case waving(start: Double, until: Double)
        case flinching(start: Double, fromX: CGFloat, toX: CGFloat)
        /// 没主动时给指针让路：沿平台挪开一个身位。
        case yielding(start: Double, fromX: CGFloat, toX: CGFloat)
        case chasing(start: Double, until: Double)
        case pinching(start: Double, until: Double)
        case petted(start: Double, until: Double, variant: Int)
        case performing(path: String, start: Double, until: Double)
        case egg(start: Double, variant: Int)
        case held
        case airborne(thrown: Bool, start: Double)
        case landing(start: Double, until: Double, thenStun: Bool)
        case stunned(start: Double, until: Double)
        case gettingUp(start: Double, until: Double)
        // 岛外第一批（分镜 v2）
        /// S13 它那个会话在干活：就地演，和岛上同一套。
        case working(start: Double)
        /// S2 累了坐下擦汗（到 until 起来）；见底就近趴下（until = .infinity）。
        case resting(start: Double, until: Double)
        /// S2 刚重置：原地蹦两下冒两颗星；你刚跟它玩过才跑一小圈。
        case celebrating(start: Double, lap: Bool, fromX: CGFloat)
        /// S15 计划往前走了一步：脚前铺一块砖，踩上去，回头看看。
        case paving(start: Double, fromX: CGFloat, toX: CGFloat)
        /// S17 一轮停了、后台还在跑：守着。
        case nightShift(start: Double)
        /// S8 坐在窗口上沿真正的那一端晃腿。
        case edgeSitting(start: Double, until: Double)
        /// S24 跳到隔壁窗口。short = 差一点没够着，扒住边爬上去（螃蟹）。
        case hopping(start: Double, from: CGPoint, to: CGPoint, onto: Ledge, short: Bool)
        /// S19 你在它头顶扇风。
        case fanned(start: Double)
        // 岛外第二批
        /// 原地演一小段（S1 S4 S5 S14 S16 S18 S23）。fromX：开演时站的位置。
        case skit(Skit, start: Double, until: Double, fromX: CGFloat)
        /// S5 你走开了：睡着，你一动就醒。
        case sleeping(start: Double)
        /// S1 敲完门坐着等 / S3 放下纸条坐在旁边。
        case watching(start: Double, note: Bool)
    }

    var cfg: Config
    private(set) var mode: Mode = .idle
    private(set) var body: PalBody
    var sense = PointerSense()
    var policy = ReactionPolicy()
    var play = PointerPlay()
    private(set) var pendulum = Pendulum()
    private(set) var lastInteractionTime: Double
    private(set) var facingLeft: Bool = false

    private var squash: CGFloat = 0
    private var squashVel: CGFloat = 0
    private var spin: CGFloat = 0
    private var grabDX: CGFloat = 0
    private var heldSince: Double = 0
    private var bouncedThisFlight = false
    private var petVariant = 0
    private var nextEncore: Bool
    private var nextStroll: Double
    private var rng: UInt64
    private var eggBeat = -1
    /// 连击反应轮到第几种（mouse.fiveClicks 的几个变体轮着演，不连着重复）
    private var comboVariant = -1
    /// 演连击时又点满了一轮：这段演完直接接下一种
    private var comboQueued = false
    private var lastRect: CGRect
    private var soloReach = SoloReach()
    private var visibleCue: MascotCue?
    private var pressedCue: MascotCue?
    private var worldWidth: CGFloat? = nil

    // 「你不主动碰，它就不挡你」（Courtesy.swift）
    private var claim = HoverClaim()
    private var engagement = Engagement()
    private var yieldPolicy = YieldPolicy()
    /// 让不开（平台太短）时淡下去，指针走远再回来。0…1。
    private var dim: CGFloat = 0
    private var dimUntilFar = false
    /// 这一帧该不该放命中小窗：认领了、在主动期、正按着或拎着。其余时候点击全部落到下面的 App。
    private(set) var acceptsClicks = false
    private var acts = OutingActs()

    // 从展开面板里拖出来时「挂在指针旁边」的参数：领头那只正好挂在指针下，一起被拖出来的几只排在两边、略微拖尾。
    private var carryOffset: CGVector = .zero
    /// 挂点追指针的快慢（1/s）；0 = 硬跟。
    private var carryFollow: CGFloat = 0
    /// 刚拎起的这一小段时间里，挂点从岛上的位置追到指针（领头那只之后改硬跟）。
    private var carryCatchUpUntil: Double = 0
    private var carryPivot: CGPoint?
    /// 松手时速度乘多少、横向再加多少：几只一起松手时散开一点，不叠在同一个落点。
    private var throwScale: CGFloat = 1
    private var throwKick: CGFloat = 0

    init(body: PalBody, now: Double, config: Config = Config(), seed: UInt64 = .random(in: .min ... .max)) {
        self.cfg = config
        self.body = body
        self.mode = body.grounded ? .idle : .airborne(thrown: false, start: now)
        self.rng = seed
        self.nextEncore = seed.isMultiple(of: 2)
        self.nextStroll = now + 2.0
        self.lastInteractionTime = now
        let s = PalFrame.bodySize(agent: config.agent, cell: config.cell)
        self.lastRect = CGRect(x: body.pos.x - s.width / 2, y: body.pos.y - s.height, width: s.width, height: s.height)
    }

    var bodySize: CGSize { PalFrame.bodySize(agent: cfg.agent, cell: cfg.cell) }
    var rect: CGRect { lastRect }
    /// 脚下站着的平台（没站着时为 nil）。
    var standingLedge: Ledge? { body.grounded ? body.ledge : nil }
    var isHeld: Bool { mode == .held }
    func isEngaged(at now: Double) -> Bool { engagement.active(at: now) }
    /// 指针正停在它身上（认领了或正在等认领）：别走开、别回岛。
    var pointerOnIt: Bool { claim.claimed || claim.pending }
    /// 从脚本切进来时指针本来就在身上，而且是你自己移过去的。
    mutating func markPointerEntered() { claim.markEntered() }
    var isGrounded: Bool { body.grounded }
    var isAsleep: Bool { if case .sleeping = mode { return true }; return false }
    /// 指针停在它身上认领了（S25 搭档跟着亮额度条）。
    var isClaimed: Bool { claim.claimed }
    /// 有事要演（排着小戏、有没处理的时刻）：几只一起坐着的先放它去演。
    var hasNews: Bool { !acts.skits.isEmpty || !acts.pending.isEmpty }
    var isAirborne: Bool {
        if case .airborne = mode { return true }
        return false
    }
    var availableForPlay: Bool {
        guard body.grounded, !play.isPressed else { return false }
        switch mode {
        case .idle, .strolling, .waving, .chasing, .flinching, .pinching: return true
        default: return false
        }
    }
    var isBusy: Bool {
        if visibleCue != nil { return true }
        switch mode { case .idle, .strolling: return false; default: return true }
    }
    var canGoHome: Bool {
        if visibleCue != nil { return false }
        switch mode {
        case .idle, .strolling, .waving, .chasing, .working, .resting, .nightShift, .edgeSitting, .sleeping, .watching:
            return body.grounded
        default:
            return false
        }
    }
    /// 这一帧要画的小道具（额度条、砖、沙漏、风、口袋里的东西）。
    var props: [StageProp] { acts.props }
    var outingSignals: OutingSignals { acts.mind.signals }

    private mutating func random() -> Double {
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        return Double((rng >> 33) & 0xFFFFFF) / Double(0x1000000)
    }

    private func clampToLedge(_ x: CGFloat, margin: CGFloat = 18) -> CGFloat {
        guard let l = body.ledge else { return x }
        let hw = cfg.physics.halfWidth
        var lo = l.x0 + margin
        var hi = l.x1 - margin
        if let w = worldWidth, w > hw * 2 {
            lo = max(lo, hw)
            hi = min(hi, w - hw)
        }
        if lo <= hi {
            return min(max(x, lo), hi)
        }
        let mid = l.midX
        if let w = worldWidth, w > hw * 2 {
            return min(max(mid, hw), w - hw)
        }
        return mid
    }

    // MARK: 输入

    mutating func input(_ i: PlayInput, now: Double) -> [BehaviorEvent] {
        if case .down = i { pressedCue = visibleCue }
        if case .up = i, pressedCue != nil { leaveCue(now: now) }
        return apply(play.handle(i), now: now, pointer: Self.point(of: i))
    }

    private static func point(of i: PlayInput) -> CGPoint {
        switch i { case let .down(p, _), let .move(p, _), let .up(p, _): return p }
    }

    private mutating func apply(_ outs: [PlayOutput], now: Double, pointer: CGPoint) -> [BehaviorEvent] {
        var ev: [BehaviorEvent] = []
        let size = bodySize
        for o in outs {
            switch o {
            case .grabbed(let at):
                leaveCue(now: now)
                lastInteractionTime = now
                engagement.touch(now)
                if case .stunned = mode { ev.append(.starsOff) }
                mode = .held
                heldSince = now
                pendulum = makePendulum()
                resetCarry()
                grabDX = max(-size.width / 2, min(size.width / 2, at.x - lastRect.midX))
                body.grounded = false
                body.ledge = nil
                body.bounces = 0
                spin = 0
                ev.append(.note("grab"))
            case .dragged:
                lastInteractionTime = now
                engagement.touch(now)
            case .thrown(let v):
                lastInteractionTime = now
                engagement.touch(now)
                guard mode == .held else { break }
                // 拖尾的那几只用它们自己（落后一点）的挂点；硬跟的按松手那一刻的指针算，和以前一样
                let pivot = (carryFollow > 0 ? carryPivot : nil)
                    ?? CGPoint(x: pointer.x - grabDX + carryOffset.dx, y: pointer.y + carryOffset.dy)
                body.pos = CGPoint(x: pivot.x + size.height * sin(pendulum.angle), y: pivot.y + size.height * cos(pendulum.angle))
                let vt = CGVector(dx: v.dx * throwScale + throwKick, dy: v.dy * throwScale)
                resetCarry()
                if cfg.floaty {
                    // 四角星轻飘：衰减水平/向下甩速，但允许向上轻抛
                    body.vel = CGVector(dx: vt.dx * 0.45, dy: vt.dy > 0 ? min(vt.dy * 0.3, 180) : vt.dy * 0.65)
                } else {
                    body.vel = vt
                }
                body.grounded = false
                body.ledge = nil
                body.bounces = 0
                spin = pendulum.angle
                bouncedThisFlight = false
                mode = .airborne(thrown: true, start: now)
                ev.append(.note(String(format: "throw v=(%.0f,%.0f)", v.dx, v.dy)))
            case .petted(let n):
                lastInteractionTime = now
                engagement.touch(now)
                guard body.grounded else { break }
                // 正在演连击：再点不打断，冒个心就好
                if case .egg = mode {
                    ev.append(.fx(.heart, at: CGPoint(x: lastRect.midX, y: lastRect.minY)))
                    break
                }
                if case .stunned = mode { ev.append(.starsOff) }
                petVariant += 1
                let duration = StageSpriteCache.clipDuration(for: cfg.agent, path: "mouse.pet", rotate: petVariant) ?? cfg.petSeconds
                mode = .petted(start: now, until: now + duration, variant: petVariant)
                if cfg.allowSquash {
                    squash = 0.24
                    squashVel = 0
                }
                ev.append(.fx(.heart, at: CGPoint(x: lastRect.midX, y: lastRect.minY)))
                ev.append(.note("pet \(n)"))
            case .combo:
                lastInteractionTime = now
                engagement.touch(now)
                guard body.grounded else { break }
                if case .egg = mode {
                    comboQueued = true
                    break
                }
                startCombo(now: now)
                ev.append(.note("combo"))
            }
        }
        return ev
    }

    /// 连击反应换下一种（变体数从包里数；只有一种时就一直演那种）。
    private mutating func startCombo(now: Double) {
        let count = MascotPacks.pack(cfg.agent)?.variants(path: "mouse.fiveClicks")?.clips.count ?? 1
        comboVariant = (comboVariant + 1) % max(1, count)
        comboQueued = false
        eggBeat = -1
        mode = .egg(start: now, variant: comboVariant)
    }

    private func comboSeconds(_ variant: Int) -> Double {
        StageSpriteCache.clipDuration(for: cfg.agent, path: "mouse.fiveClicks", rotate: variant).map { max(1.0, $0) } ?? cfg.eggSeconds
    }

    @discardableResult
    mutating func reconcile(world: PhysicsWorld) -> [BehaviorEvent] {
        worldWidth = world.size.width
        guard body.grounded, let l = body.ledge else { return [] }
        let foot = cfg.physics.halfWidth * cfg.physics.overhang
        let same = world.ledges.filter { $0.kind == l.kind && body.pos.x >= $0.x0 - foot && body.pos.x <= $0.x1 + foot }
        if let n = same.min(by: { abs($0.y - l.y) < abs($1.y - l.y) }) {
            body.ledge = n
            body.pos.y = n.y
            return []
        } else {
            var ev: [BehaviorEvent] = []
            if case .stunned = mode { ev.append(.starsOff) }
            body.grounded = false
            body.ledge = nil
            body.bounces = 0
            mode = .airborne(thrown: false, start: lastInteractionTime)
            return ev
        }
    }

    /// Transfer the last drawn feet to physics when a partner or platform disappears.
    private mutating func leaveCue(now: Double) {
        pressedCue = nil
        guard let cue = visibleCue else { return }
        visibleCue = nil
        body.pos.x += cue.offset.dx
        body.pos.y += cue.offset.dy
        if cue.offset.dy < -0.5 {
            body.grounded = false
            body.ledge = nil
            body.vel = .zero
            body.bounces = 0
            bouncedThisFlight = false
            mode = .airborne(thrown: false, start: now)
        }
    }

    // MARK: 每帧

    mutating func tick(now: Double, dt: CGFloat, pointer: PointerSample, world: PhysicsWorld,
                       island: CGPoint, interactive: Bool = true, ensembleCue: MascotCue? = nil,
                       allowSoloReach: Bool = true) -> (frame: PalFrame, events: [BehaviorEvent]) {
        worldWidth = world.size.width
        var ev: [BehaviorEvent] = []
        let size = bodySize
        sense.feed(pointer, pal: lastRect)

        if interactive {
            if claim.feed(pointer, distance: sense.distance) {
                lastInteractionTime = now
                ev.append(.note("claim"))
            }
            // 刚让开，你又跟到它新的位置上停住：就是在找它，不用再等半秒（一路划过去不算）
            if !claim.claimed, now - yieldPolicy.lastYield < 1.2, sense.distance <= 1, sense.speed < 60, pointer.buttons == 0 {
                claim.claimNow()
                lastInteractionTime = now
                ev.append(.note("claim after yield"))
            }
            if claim.claimed { engagement.touch(now) }
        } else {
            claim.reset()
        }
        let engaged = interactive && engagement.active(at: now)
        if engaged || claim.pending { dimUntilFar = false }

        if interactive {
            ev += apply(play.tick(now: now), now: now, pointer: pointer.p)
            if play.isPressed {
                if !pointer.leftDown, now - heldSince > 0.06, mode == .held {
                    ev += apply(play.handle(.up(p: pointer.p, t: now)), now: now, pointer: pointer.p)
                } else {
                    ev += apply(play.handle(.move(p: pointer.p, t: now)), now: now, pointer: pointer.p)
                }
            }
        }

        var cue: MascotCue?
        if interactive, body.grounded, play.isPressed { cue = pressedCue }
        if interactive, availableForPlay {
            cue = ensembleCue
            if cue == nil, allowSoloReach, engaged, pointer.buttons == 0 {
                cue = soloReach.frame(pointer: pointer, feet: body.pos, size: size, agent: cfg.agent)
            } else { soloReach = SoloReach() }
        } else { soloReach = SoloReach() }
        acceptsClicks = interactive && (claim.claimed || engaged || play.isPressed || mode == .held)
        if let cue {
            visibleCue = cue
            mode = .idle
            if !cue.passive { lastInteractionTime = now }
            nextStroll = now + 2
            let duration = StageSpriteCache.clipDuration(for: cfg.agent, path: cue.path) ?? 1
            let look = StageSpriteCache.clipContent(for: cfg.agent, path: cue.path, elapsed: cue.beat * duration)
            let pos = CGPoint(x: body.pos.x + cue.offset.dx, y: body.pos.y + cue.offset.dy)
            let frame = PalFrame(pos: pos, cell: cfg.cell, look: PalLook(agent: cfg.agent,
                                 content: look?.content ?? .stand(eyeDX: 0, eyeDY: -1), flipX: cue.faceLeft))
            lastRect = frame.bodyRect(scale: 2)
            if let sprite = StageSpriteCache.sprite(for: frame.look) {
                lastRect = lastRect.union(frame.layerRect(sprite: sprite, scale: 2))
            }
            return (frame, ev)
        }
        leaveCue(now: now)
        var look = PalLook(agent: cfg.agent, content: .stand(eyeDX: 0, eyeDY: 0), flipX: facingLeft, outlined: true)
        var rotation: CGFloat = 0
        var pivotTop = false
        var hopY: CGFloat = 0
        var extraSX: CGFloat = 1, extraSY: CGFloat = 1
        stepOutingTriggers(now: now, pointer: pointer, engaged: engaged, interactive: interactive, ev: &ev)
        var gazeAllowed = false

        switch mode {
        case .held:
            pendulum.step(pivotAccelX: sense.accelX, dt: dt)
            let pivot = stepCarryPivot(pointer: pointer.p, now: now, dt: dt)
            let floatLift: CGFloat = cfg.floaty ? CGFloat(sin((now - heldSince) * 4.5)) * 4.0 : 0
            body.pos = CGPoint(x: pivot.x, y: pivot.y + size.height + floatLift)
            body.vel = sense.velocity
            rotation = pendulum.angle
            pivotTop = true
            let carried = acts.mind.signals.energy == .empty ? "mood.exhausted" : "mouse.carried"
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: carried, elapsed: now - heldSince)
                ?? StageSpriteCache.clipContent(for: cfg.agent, path: "mouse.carried", elapsed: now - heldSince) {
                look.content = c.content
            }
            if let strength = acts.shake.feed(velocity: sense.velocity, now: now),
               acts.pocket.map({ now - $0.start > 1.6 }) ?? true {
                startPocket(now: now, strength: strength)
            }

        case .airborne(let thrown, let start):
            var stepBody = body
            // 四角星飘落时带轻微左右摇摆
            if cfg.floaty && stepBody.vel.dy > 40 {
                stepBody.vel.dx += CGFloat(sin((now - start) * 5.0)) * 220 * dt
            }
            let r = PalPhysics.step(stepBody, dt: dt, world: world, params: cfg.physics)
            body = r.body
            for e in r.events {
                switch e {
                case .bounced(_, let s):
                    impact(s)
                    bouncedThisFlight = true
                    ev.append(.fx(.dust, at: body.pos))
                case .landed(_, let s):
                    impact(s)
                    spin = 0
                    if !cfg.floaty { ev.append(.fx(.dust, at: body.pos)) }
                    let willStun = cfg.canStun && (s >= cfg.hardLanding || bouncedThisFlight || (cfg.agent == .codex && s >= 650))
                    let landDur = StageSpriteCache.clipDuration(for: cfg.agent, path: "mouse.land")
                        ?? StageSpriteCache.clipDuration(for: cfg.agent, path: "stage.land")
                        ?? 0.25
                    mode = .landing(start: now, until: now + landDur, thenStun: willStun)
                    bouncedThisFlight = false
                case .hitWall(let left, let s):
                    if cfg.allowSquash {
                        squash = -min(0.3, s / 4000)
                        squashVel = 0
                    }
                    ev.append(.fx(.dust, at: CGPoint(x: left ? 3 : world.size.width - 3, y: body.pos.y - size.height / 2)))
                case .hitCeiling(let x, let s):
                    if cfg.allowSquash {
                        squash = min(0.22, s / 5000)
                        squashVel = 0
                    }
                    ev.append(.fx(.dust, at: CGPoint(x: x, y: 3)))
                case .exitedTop(_, let vx):
                    body = PalPhysics.dropFromIsland(island: island, vx: vx)
                    spin = 0
                    ev.append(.fx(.sparkle, at: island))
                    ev.append(.note("exitedTop → 从岛里掉回来"))
                case .walkedOff:
                    break
                }
            }
            if case .airborne = mode {
                if cfg.floaty {
                    rotation = CGFloat(sin((now - start) * 4.2)) * 0.16
                } else {
                    let rate = max(-9, min(9, body.vel.dx / 70))
                    spin += rate * dt
                    rotation = spin
                    if cfg.allowSquash {
                        let k = min(1, (body.vel.dx * body.vel.dx + body.vel.dy * body.vel.dy).squareRoot() / 1500)
                        extraSX = 1 - 0.14 * k
                        extraSY = 1 + 0.20 * k
                    }
                }
                let path = thrown ? "mouse.thrown" : "stage.fall"
                if let c = StageSpriteCache.clipContent(for: cfg.agent, path: path, elapsed: now - start)
                    ?? StageSpriteCache.clipContent(for: cfg.agent, path: "stage.fall", elapsed: now - start) {
                    look.content = c.content
                }
            }

        case .landing(let start, let until, let thenStun):
            let path = StageSpriteCache.stageClip(for: cfg.agent, path: "mouse.land") != nil ? "mouse.land" : "stage.land"
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: path, elapsed: now - start) {
                look.content = c.content
            }
            if now >= until {
                if thenStun {
                    mode = .stunned(start: now, until: now + cfg.stunSeconds)
                    ev.append(.starsOn)
                } else {
                    mode = .idle
                    nextStroll = now + 1.2
                }
            }

        case .stunned(let start, let until):
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "activity.dizzy", elapsed: now - start) {
                look.content = c.content
            }
            if now >= until {
                ev.append(.starsOff)
                if let getUpDur = StageSpriteCache.clipDuration(for: cfg.agent, path: "mouse.getUp") {
                    mode = .gettingUp(start: now, until: now + getUpDur)
                } else {
                    mode = .idle
                    nextStroll = now + 1.5
                }
            }

        case .gettingUp(let start, let until):
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "mouse.getUp", elapsed: now - start) {
                look.content = c.content
            }
            if now >= until {
                mode = .idle
                nextStroll = now + 1.5
            }

        case .idle:
            gazeAllowed = true
            let reaction = interactive ? policy.decide(sense: sense, now: now, palCenterX: body.pos.x, busy: false,
                                                       engaged: engaged) : .none
            switch reaction {
            case .wave:
                mode = .waving(start: now, until: now + cfg.waveSeconds)
            case .flinch(let away):
                mode = .flinching(start: now, fromX: body.pos.x, toX: clampToLedge(body.pos.x + away * cfg.flinchDistance))
                ev.append(.fx(.bang, at: CGPoint(x: lastRect.midX, y: lastRect.minY)))
            case .chase:
                mode = .chasing(start: now, until: now + cfg.chaseSeconds)
            case .pinch:
                mode = .pinching(start: now, until: now + cfg.pinchSeconds)
                if cfg.agent == .claude { ev.append(.fx(.pinch, at: pointer.p)) }
            case .none:
                if interactive, !engaged, tryYield(pointer: pointer, now: now) {
                    break
                }
                if enterOutingState(now: now) { break }
                if cfg.strolls, now >= nextStroll, !claim.pending, !interactive || sense.zone == .far {
                    let d = (random() < 0.5 ? -1.0 : 1.0) * (40 + random() * 110)
                    let target = strollTowardEdge(world: world) ?? clampToLedge(body.pos.x + CGFloat(d))
                    facingLeft = target < body.pos.x
                    mode = .strolling(toX: target, start: now)
                }
            }

        case .strolling(let toX, let start):
            let r = interactive ? policy.decide(sense: sense, now: now, palCenterX: body.pos.x, busy: false,
                                                engaged: engaged) : .none
            if interactive, r == .none, !engaged, tryYield(pointer: pointer, now: now) {
                // 让路接管这一帧
            } else if claim.pending {
                // 指针停在它身上等认领：先站住
                mode = .idle
                nextStroll = now + 2
            } else if r != .none {
                switch r {
                case .wave: mode = .waving(start: now, until: now + cfg.waveSeconds)
                case .flinch(let away):
                    mode = .flinching(start: now, fromX: body.pos.x, toX: clampToLedge(body.pos.x + away * cfg.flinchDistance))
                case .chase: mode = .chasing(start: now, until: now + cfg.chaseSeconds)
                case .pinch:
                    mode = .pinching(start: now, until: now + cfg.pinchSeconds)
                    if cfg.agent == .claude { ev.append(.fx(.pinch, at: pointer.p)) }
                case .none: break
                }
            } else {
                let step = cfg.walkSpeed * dt * (acts.mind.signals.energy == .tired ? 0.6 : 1)
                if abs(toX - body.pos.x) <= step {
                    body.pos.x = toX
                    if arrive(now: now, pointer: pointer, world: world) { break }
                    let path = nextEncore ? "stage.encore" : "stage.flourish"
                    if let duration = StageSpriteCache.clipDuration(for: cfg.agent, path: path) {
                        mode = .performing(path: path, start: now, until: now + duration)
                        nextEncore.toggle()
                    } else {
                        mode = .idle
                    }
                    nextStroll = now + cfg.strollGap.lowerBound + random() * (cfg.strollGap.upperBound - cfg.strollGap.lowerBound)
                } else {
                    facingLeft = toX < body.pos.x
                    body.pos.x += toX > body.pos.x ? step : -step
                }
                let walkPath = (cfg.agent == .antigravity && StageSpriteCache.stageClip(for: .antigravity, path: "stage.drift") != nil)
                    ? "stage.drift" : "stage.walk"
                if let c = StageSpriteCache.clipContent(for: cfg.agent, path: walkPath, elapsed: now - start) {
                    look.content = c.content
                }
            }

        case .waving(let start, let until):
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "mouse.approach", elapsed: now - start)
                ?? StageSpriteCache.clipContent(for: cfg.agent, path: "stage.lookAround", elapsed: now - start) {
                look.content = c.content
            }
            if now >= until { mode = .idle; nextStroll = now + 2 }

        case .flinching(let start, let fromX, let toX):
            let u = CGFloat(min(1, (now - start) / cfg.flinchSeconds))
            body.pos.x = fromX + (toX - fromX) * Ease.easeOut.apply(u)
            hopY = -sin(u * .pi) * 9
            if cfg.allowSquash { extraSX = 0.88; extraSY = 0.88 }
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "mouse.approach", elapsed: now - start) {
                look.content = c.content
            }
            if u >= 1 { mode = .idle; nextStroll = now + 2.5 }

        case .working(let start):
            if interactive, !engaged, tryYield(pointer: pointer, now: now) { break }
            guard let w = acts.mind.shownWork else { mode = .idle; nextStroll = now + 1.5; break }
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "activity.\(w.rawValue)", elapsed: now - start) {
                look.content = c.content
            }

        case .resting(let start, let until):
            if interactive, !engaged, tryYield(pointer: pointer, now: now) { break }
            let energy = acts.mind.signals.energy
            let path = until == .infinity ? "mood.exhausted" : "mood.tired"
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: path, elapsed: now - start) {
                look.content = c.content
            }
            if until != .infinity, now >= acts.nextSweat {
                acts.sweatAt = now
                acts.nextSweat = now + 1.8
            }
            if now >= until || (until == .infinity && energy != .empty) || enterOutingState(now: now, exceptRest: true) {
                if case .resting = mode { mode = .idle }
                nextStroll = now + 1.5
            }

        case .celebrating(let start, let lap, let fromX):
            let u = now - start
            if u < 2 {
                if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "mood.refreshed", elapsed: u) {
                    look.content = c.content
                }
            } else if lap, u < 6, let l = body.ledge {
                // 你刚跟它玩过：沿着脚下这条边跑一小圈（最多 110pt 出去再回来），4 秒内
                let room: CGFloat = (l.x1 - fromX) >= (fromX - l.x0) ? 1 : -1
                let farX = clampToLedge(fromX + room * 110)
                let leg = CGFloat((u - 2) / 2)
                if leg < 1 {
                    body.pos.x = fromX + (farX - fromX) * Ease.easeInOut.apply(leg)
                    facingLeft = farX < fromX
                } else {
                    body.pos.x = farX + (fromX - farX) * Ease.easeInOut.apply(leg - 1)
                    facingLeft = fromX < farX
                }
                if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "stage.run", elapsed: u - 2) {
                    look.content = c.content
                }
            } else {
                mode = .idle
                nextStroll = now + 2
            }

        case .paving(let start, let fromX, let toX):
            let u = now - start
            facingLeft = toX < fromX
            let lift = cfg.cell * 2
            if u < 0.45 {
                look.content = .stand(eyeDX: facingLeft ? -1 : 1, eyeDY: 1)
            } else if u < 0.85 {
                let k = CGFloat((u - 0.45) / 0.4)
                body.pos.x = fromX + (toX - fromX) * Ease.easeInOut.apply(k)
                hopY = -lift * min(1, k * 1.6)
                if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "stage.walk", elapsed: u - 0.45) {
                    look.content = c.content
                }
            } else if u < 1.75 {
                body.pos.x = toX
                hopY = -lift
                if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "stage.lookAround", elapsed: u - 0.85) {
                    look.content = c.content
                }
            } else {
                mode = .idle
                nextStroll = now + 2
            }

        case .nightShift(let start):
            if interactive, !engaged, tryYield(pointer: pointer, now: now) { break }
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "stage.nightShift", elapsed: now - start) {
                look.content = c.content
            }
            if !acts.mind.signals.background || acts.mind.shownWork != nil { mode = .idle; nextStroll = now + 1.5 }

        case .edgeSitting(let start, let until):
            if interactive, !engaged, tryYield(pointer: pointer, now: now) { break }
            // 指针靠近标题栏（离它 40pt 内，又不是来找它的）：腿收起来
            let tuck = interactive && !claim.claimed && !claim.pending && sense.distance < 40
            let path = tuck ? "stage.edgeTuck" : "stage.edgeSit"
            let t = (tuck || now < acts.legsPausedUntil) ? 0 : now - start
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: path, elapsed: t) {
                look.content = c.content
                hopY = tuck ? 0 : cfg.cell
            }
            if now >= until || enterOutingState(now: now) {
                if case .edgeSitting = mode { mode = .idle }
                nextStroll = now + 0.6
                acts.edgeCooldown = now + 20
            }

        case .hopping(let start, let from, let to, let onto, let short):
            stepHop(now: now, start: start, from: from, to: to, onto: onto, short: short,
                    look: &look, extraSX: &extraSX, extraSY: &extraSY, rotation: &rotation, ev: &ev)

        case .skit(let k, let start, let until, let fromX):
            // 没主动时指针朝它过来：照样让路（这一段就不演了）；敲门、松口气除外，那是来找你的
            if interactive, !engaged, k != .relieved, tryYield(pointer: pointer, now: now) { break }
            stepSkit(k, now: now, start: start, until: until, fromX: fromX, look: &look, hopY: &hopY, ev: &ev)

        case .sleeping(let start):
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "stage.sleep", elapsed: now - start) {
                look.content = c.content
            }
            if !acts.mind.isAway || acts.mind.shownWork != nil || acts.mind.signals.background { startSkit(.wake, now: now) }

        case .watching(let start, let note):
            // 守着纸条时不躲（指针多半是冲纸条来的）；敲完门在等时照样让路
            if interactive, !engaged, !note, tryYield(pointer: pointer, now: now) { break }
            if note {
                // 指针停在纸条上半秒：纸条翘起来、展开（点了也只是摸它，不跳会话）
                let c = noteCenter
                if interactive, pointer.buttons == 0, hypot(pointer.p.x - c.x, pointer.p.y - c.y) <= 12 {
                    if acts.noteHoverSince == nil { acts.noteHoverSince = now }
                } else {
                    acts.noteHoverSince = nil
                }
                let open = acts.noteHoverSince.map { now - $0 >= 0.5 } ?? false
                if open, !acts.noteOpen { lastInteractionTime = now; engagement.touch(now) }
                acts.noteOpen = open
            }
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "stage.note", elapsed: now - start) {
                look.content = c.content
            }
            if note {
                facingLeft = acts.noteSide < 0
                if now >= acts.noteUntil {
                    ev.append(.goHome)
                    mode = .idle
                    acts.noteUntil = 0
                }
            } else if !acts.mind.signals.waiting {
                // 你在岛上或窗口里处理掉了：松口气，回岛
                if acts.knockedAt != nil || acts.knockPlanned {
                    acts.knockedAt = nil
                    acts.knockPlanned = false
                    startSkit(.relieved, now: now)
                } else {
                    mode = .idle
                }
            } else if !acts.softKnocked, let knocked = acts.knockedAt, now - knocked >= 90 {
                acts.softKnocked = true
                startSkit(.knock(soft: true), now: now)
            }

        case .fanned(let start):
            let u = now - start
            let away = acts.fan.blowing
            if acts.fan.fanning {
                acts.glareUntil = 0
                if u < 0.4 {
                    rotation = away * 0.16 * CGFloat(u / 0.4)
                    look.content = .stand(eyeDX: away > 0 ? -1 : 1, eyeDY: 0)
                } else if u < 3.4 {
                    rotation = away * 0.1
                    let path = cfg.agent == .antigravity ? "eggs.pinwheel" : "stage.brace"
                    let dur = StageSpriteCache.clipDuration(for: cfg.agent, path: path) ?? 1
                    let e = cfg.agent == .antigravity ? (u - 0.4).truncatingRemainder(dividingBy: max(0.2, dur)) : u - 0.4
                    if let c = StageSpriteCache.clipContent(for: cfg.agent, path: path, elapsed: e)
                        ?? StageSpriteCache.clipContent(for: cfg.agent, path: "stage.brace", elapsed: u - 0.4) {
                        look.content = c.content
                    }
                } else {
                    // 一直扇到头：螃蟹、机器人被吹晕，四角星转成一颗光球
                    let path = cfg.agent == .antigravity ? "activity.ball" : "activity.dizzy"
                    if let c = StageSpriteCache.clipContent(for: cfg.agent, path: path, elapsed: u - 3.4) {
                        look.content = c.content
                    }
                }
            } else {
                // 风停了：回头瞪你一眼
                if acts.glareUntil == 0 { acts.glareUntil = now + 0.9 }
                let eye = CGPoint(x: body.pos.x, y: body.pos.y - size.height * 0.72)
                let g = sense.gaze(from: eye)
                look.content = .stand(eyeDX: g.dx, eyeDY: g.dy)
                if now >= acts.glareUntil {
                    acts.glareUntil = 0
                    mode = .idle
                    nextStroll = now + 2
                }
            }

        case .yielding(let start, let fromX, let toX):
            let u = CGFloat(min(1, (now - start) / 0.3))
            body.pos.x = fromX + (toX - fromX) * Ease.easeOut.apply(u)
            let walkPath = (cfg.agent == .antigravity && StageSpriteCache.stageClip(for: .antigravity, path: "stage.drift") != nil)
                ? "stage.drift" : "stage.walk"
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: walkPath, elapsed: (now - start) * 1.6) {
                look.content = c.content
            }
            if u >= 1 { mode = .idle; nextStroll = now + 2.5 }

        case .chasing(let start, let until):
            let target = clampToLedge(pointer.p.x)
            let step = cfg.chaseSpeed * dt
            if now >= until || abs(target - body.pos.x) < 22 || sense.zone >= .near {
                mode = .idle
                nextStroll = now + 2
            } else {
                facingLeft = target < body.pos.x
                body.pos.x += target > body.pos.x ? step : -step
                let runPath = (cfg.agent == .antigravity && StageSpriteCache.stageClip(for: .antigravity, path: "stage.comet") != nil)
                    ? "stage.comet" : "stage.run"
                if let c = StageSpriteCache.clipContent(for: cfg.agent, path: runPath, elapsed: now - start)
                    ?? StageSpriteCache.clipContent(for: cfg.agent, path: "stage.walk", elapsed: now - start) {
                    look.content = c.content
                }
            }

        case .pinching(let start, let until):
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "mouse.approach", elapsed: now - start) {
                look.content = c.content
            }
            if now >= until { mode = .idle; nextStroll = now + 2 }

        case .performing(let path, let start, let until):
            if let clip = StageSpriteCache.clipContent(for: cfg.agent, path: path, elapsed: now - start) {
                look.content = clip.content
            }
            if now >= until || (interactive && sense.zone != .far) { mode = .idle }

        case .petted(let start, let until, let variant):
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "mouse.pet", elapsed: now - start, rotate: variant) {
                look.content = c.content
            }
            if now >= until { mode = .idle; nextStroll = now + 2 }

        case .egg(let start, let variant):
            let u = now - start
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "mouse.fiveClicks", elapsed: u, rotate: variant) {
                look.content = c.content
            }
            let length = comboSeconds(variant)
            let beat = min(2, Int(u / max(0.2, length / 3)))
            if beat != eggBeat {
                eggBeat = beat
                ev.append(.fx(.sparkle, at: CGPoint(x: lastRect.midX, y: lastRect.midY)))
            }
            if u >= length {
                if comboQueued {
                    startCombo(now: now)
                } else {
                    mode = .idle
                    nextStroll = now + 2
                }
            }
        }

        // 站在平台上的时候，检查脚下还有没有平台（走出边缘就掉下去）
        if body.grounded {
            let r = PalPhysics.step(body, dt: dt, world: world, params: cfg.physics)
            if !r.body.grounded {
                if case .stunned = mode { ev.append(.starsOff) }
                body = r.body
                mode = .airborne(thrown: false, start: now)
                bouncedThisFlight = false
            }
        }

        // 压扁弹簧（仅允许压扁的角色）
        if cfg.allowSquash {
            var remaining = dt
            while remaining > 1e-6 {
                let h = min(remaining, 1.0 / 120.0)
                remaining -= h
                squashVel += (-900 * squash - 34 * squashVel) * h
                squash += squashVel * h
            }
        } else {
            squash = 0
            squashVel = 0
        }
        let sx = (1 + squash * 0.85) * extraSX
        let sy = (1 - squash) * extraSY

        // 眼睛跟着指针（仅在站立 idle 时，通过 mouse.eyes.* 切换）
        if gazeAllowed, interactive {
            let eye = CGPoint(x: body.pos.x, y: body.pos.y + hopY - size.height * 0.72)
            let g = sense.gaze(from: eye)
            look.content = .stand(eyeDX: g.dx, eyeDY: g.dy)
            look.flipX = false
        } else {
            look.flipX = facingLeft
        }

        finishOutingFrame(now: now, interactive: interactive, ev: &ev)
        if dimUntilFar, sense.distance > 60 { dimUntilFar = false }
        dim += ((dimUntilFar ? 1 : 0) - dim) * min(1, dt * 10)
        acceptsClicks = interactive && (claim.claimed || engaged || play.isPressed || mode == .held)
        let frame = PalFrame(pos: CGPoint(x: body.pos.x, y: body.pos.y + hopY), cell: cfg.cell, sx: sx, sy: sy,
                             look: look, rotation: rotation, pivotTop: pivotTop, opacity: 1 - 0.65 * dim)
        lastRect = CGRect(x: body.pos.x - size.width / 2, y: body.pos.y + hopY - size.height, width: size.width, height: size.height)
        return (frame, ev)
    }

    // MARK: 从面板里拖出来 / 跟着窗口走

    /// 一出现就已经被拎在手上（鼠标是在展开面板里按下的）。`from` 是挂点的起点（岛上那只头顶中点），
    /// `offset` 是挂在指针旁边的偏移，`follow` 是挂点追指针的快慢（0 = 硬跟）。
    mutating func beginCarry(pointer: CGPoint, now: Double, from start: CGPoint?, offset: CGVector = .zero,
                             follow: CGFloat = 0, throwScale: CGFloat = 1, throwKick: CGFloat = 0) {
        play.beginDrag(at: pointer, t: now)
        lastInteractionTime = now
        engagement.touch(now)
        mode = .held
        heldSince = now
        pendulum = makePendulum()
        grabDX = 0
        body.grounded = false
        body.ledge = nil
        body.bounces = 0
        body.vel = .zero
        spin = 0
        carryOffset = offset
        carryFollow = follow
        carryPivot = start
        carryCatchUpUntil = now + 0.16
        self.throwScale = throwScale
        self.throwKick = throwKick
    }

    /// 脚下的窗口挪了：人和脚下的平台一起平移（走路、躲开的目标点也一起挪）。
    mutating func ride(by d: CGVector) {
        guard body.grounded, mode != .held else { return }
        body.pos.x += d.dx
        body.pos.y += d.dy
        if var l = body.ledge {
            l.y += d.dy
            l.x0 += d.dx
            l.x1 += d.dx
            body.ledge = l
        }
        lastRect = lastRect.offsetBy(dx: d.dx, dy: d.dy)
        switch mode {
        case .strolling(let toX, let start):
            mode = .strolling(toX: toX + d.dx, start: start)
        case .flinching(let start, let fromX, let toX):
            mode = .flinching(start: start, fromX: fromX + d.dx, toX: toX + d.dx)
        case .yielding(let start, let fromX, let toX):
            mode = .yielding(start: start, fromX: fromX + d.dx, toX: toX + d.dx)
        case .paving(let start, let fromX, let toX):
            mode = .paving(start: start, fromX: fromX + d.dx, toX: toX + d.dx)
            if var b = acts.brick { b.x += d.dx; b.y += d.dy; acts.brick = b }
        case .celebrating(let start, let lap, let fromX):
            mode = .celebrating(start: start, lap: lap, fromX: fromX + d.dx)
        case .skit(let k, let start, let until, let fromX):
            mode = .skit(k, start: start, until: until, fromX: fromX + d.dx)
        default:
            break
        }
    }

    /// 没主动时指针朝它过来：沿平台往远离指针落点的一边挪一个身位；两边都没地方就淡下去。
    private mutating func tryYield(pointer: PointerSample, now: Double) -> Bool {
        guard body.grounded, !play.isPressed, !claim.pending, !claim.claimed else { return false }
        guard let dir = yieldPolicy.decide(pointer: pointer, velocity: sense.velocity, distance: sense.distance,
                                           body: lastRect, now: now) else { return false }
        let step = bodySize.width + 10
        for d in [dir, -dir] {
            let target = clampToLedge(body.pos.x + d * step, margin: 6)
            if abs(target - body.pos.x) >= step * 0.6 {
                facingLeft = target < body.pos.x
                mode = .yielding(start: now, fromX: body.pos.x, toX: target)
                return true
            }
        }
        dimUntilFar = true
        mode = .idle
        return true
    }

    private func makePendulum() -> Pendulum {
        var pend = Pendulum()
        if cfg.floaty {
            pend.damping = 7.5
            pend.maxAngle = 0.65
            pend.gravity = 1100
        }
        return pend
    }

    private mutating func resetCarry() {
        carryOffset = .zero
        carryFollow = 0
        carryCatchUpUntil = 0
        carryPivot = nil
        throwScale = 1
        throwKick = 0
    }

    private mutating func stepCarryPivot(pointer: CGPoint, now: Double, dt: CGFloat) -> CGPoint {
        let target = CGPoint(x: pointer.x - grabDX + carryOffset.dx, y: pointer.y + carryOffset.dy)
        let rate: CGFloat = now < carryCatchUpUntil ? max(carryFollow, 34) : carryFollow
        guard rate > 0, let prev = carryPivot else {
            carryPivot = target
            return target
        }
        let a = 1 - exp(-rate * dt)
        let p = CGPoint(x: prev.x + (target.x - prev.x) * a, y: prev.y + (target.y - prev.y) * a)
        carryPivot = p
        return p
    }

    private mutating func impact(_ speed: CGFloat) {
        guard cfg.allowSquash else { return }
        squash = max(squash, min(0.42, max(0.12, speed / 3600)))
        squashVel = 0
    }
}

// MARK: - 岛外第一批（分镜 v2：S2 S8 S13 S15 S17 S19 S22 S24）

/// 岛外那只身上和第一批镜头有关的小状态。
struct OutingActs {
    var mind = OutingMind()
    var pending: [OutingMoment] = []
    var props: [StageProp] = []
    var wasClaimed = false
    var legsPausedUntil = 0.0
    var edgeCooldown = 0.0
    var hopCooldown = 0.0
    var strollsSinceRest = 0
    var nextSweat = 0.0
    var sweatAt = -Double.infinity
    var twinkles: [Double] = []
    var nextTrail = 0.0
    var brick: (x: CGFloat, y: CGFloat, born: Double)?
    var fan = FanGesture()
    var glareUntil = 0.0
    var shake = ShakeGesture()
    var pocket: (start: Double, items: [(art: PropArt, angle: CGFloat, reach: CGFloat)])?
    var pocketShows = 0
    // 第二批
    /// 排着等演的小戏（正忙着就等一会儿，6 秒还没轮到就算了）。
    var skits: [(skit: Skit, expires: Double)] = []
    var lastCoinAt = -Double.infinity
    /// S18 最近盖章那份文件的类型（认领时亮给你看）。
    var stampKind: OutputKind?
    /// S1 这一趟是来敲门的；敲过的时刻；90 秒后轻敲过没有。
    var knockPlanned = false
    var knockedAt: Double?
    var softKnocked = false
    /// S3 纸条放到什么时候、放在哪一边（+1 右）、指针在纸条上停了多久、翘没翘起来。
    var noteUntil = 0.0
    var noteSide: CGFloat = 1
    var noteHoverSince: Double?
    var noteOpen = false
    /// S5 打完哈欠干什么。
    var afterYawn: AfterYawn = .nothing
    /// 小戏里已经放过的那几下（按开演后的秒数记）。
    var firedAt: Set<Double> = []
    /// S25 旁边那只被认领了：两只一起亮额度条（导演每帧设）。
    var peerBar = false

    enum AfterYawn: Equatable { case nothing, sleep, home }
}

/// 跨几趟出岛记着的小事（只在主线程用）。
enum OutingMemory {
    /// S14 每家已经涨过潮的额度周期。
    static var tideCycles: [AgentKind: Date?] = [:]
    /// S4 推送轮着放火箭和烟花。
    static var launches: [AgentKind: Int] = [:]
    /// S4 今天捡了几枚金币（最多亮 5 枚）。
    static var coins: [AgentKind: (day: Int, count: Int)] = [:]

    static func today(_ now: Date = Date()) -> Int {
        Calendar.current.ordinality(of: .day, in: .era, for: now) ?? 0
    }
    static func coinsToday(_ agent: AgentKind) -> Int {
        guard let c = coins[agent], c.day == today() else { return 0 }
        return c.count
    }
    static func addCoin(_ agent: AgentKind) {
        coins[agent] = (today(), coinsToday(agent) + 1)
    }
}

extension PalBehavior {
    /// 宿主每帧喂一份最新的数据（宿主每 0.25 秒重算一次）。
    mutating func feed(signals s: OutingSignals, now: Double) {
        acts.pending += acts.mind.update(s, now: now)
    }

    /// 从脚本巡逻切进自由活动时，把触发切换的那一下补上（计划走一步、刚重置）。
    mutating func queue(_ m: OutingMoment) { acts.pending.append(m) }

    /// 在原地演一段；正忙、在天上就不演。
    mutating func perform(_ path: String, now: Double) {
        guard body.grounded, isCalm, let d = StageSpriteCache.clipDuration(for: cfg.agent, path: path) else { return }
        mode = .performing(path: path, start: now, until: now + d)
    }

    /// S4 它那家推送了：原地放小火箭或者放烟花，轮着来。
    mutating func launch(now: Double) {
        let n = OutingMemory.launches[cfg.agent, default: 0]
        OutingMemory.launches[cfg.agent] = n + 1
        enqueue(.launch(fireworks: n % 2 == 1), now: now)
        startQueuedSkit(now: now)
    }

    /// S4 它那家提交了：脚边掉一枚金币，弹两下。接连几次提交 20 秒内只掉一枚。不改它正在演的。
    mutating func noteCommit(now: Double) -> [BehaviorEvent] {
        guard body.grounded, now - acts.lastCoinAt >= 20 else { return [] }
        acts.lastCoinAt = now
        OutingMemory.addCoin(cfg.agent)
        return [.fx(.coin, at: CGPoint(x: body.pos.x + (facingLeft ? -1 : 1) * (bodySize.width / 2 + 7), y: body.pos.y))]
    }

    /// S23 岛上那边要放「正在压缩」：改由它在外面演（和上下文到 85% 合成一次）。
    mutating func noteCompacting(now: Double) {
        guard acts.mind.noteCompacting(now: now) else { return }
        enqueue(.compact, now: now)
        startQueuedSkit(now: now)
    }

    /// S1 这一趟是去敲窗口的：一站稳就敲两下，之后坐着等。
    mutating func planKnock(now: Double) {
        // 路上就处理掉了：不敲，松口气回去
        guard acts.mind.signals.waiting else {
            enqueue(.relieved, now: now, front: true)
            startQueuedSkit(now: now)
            return
        }
        acts.knockPlanned = true
        enqueue(.knock(soft: false), now: now, front: true, ttl: 12)
        startQueuedSkit(now: now)
    }

    /// S3 叼着纸条出来：放在旁边，坐着守 15 秒（不跟停留时间走），然后叼回去。
    mutating func planNote(now: Double, seconds: Double = 15) {
        acts.noteUntil = now + seconds
        acts.noteSide = facingLeft ? -1 : 1
        if body.grounded, let l = body.ledge, !l.contains(x: body.pos.x + acts.noteSide * (bodySize.width / 2 + 10)) {
            acts.noteSide = -acts.noteSide
        }
        if body.grounded { mode = .watching(start: now, note: true) }
    }

    /// S5 停留时间短：快到点了，你又好一会儿没动，打个哈欠再回岛。
    mutating func yawnThenHome(now: Double) {
        guard acts.afterYawn == .nothing, body.grounded, isCalm else { return }
        acts.afterYawn = .home
        enqueue(.yawn, now: now, front: true)
        startQueuedSkit(now: now)
    }

    /// S25：旁边那只被认领了，跟着亮额度条。
    mutating func setPeerBar(_ on: Bool) { acts.peerBar = on }

    var skitName: String? {
        if case .skit(let k, _, _, _) = mode { return k.name }
        return nil
    }

    /// S3 纸条的中心（舞台坐标）。
    fileprivate var noteCenter: CGPoint {
        CGPoint(x: body.pos.x + acts.noteSide * (bodySize.width / 2 + 9), y: body.pos.y - (acts.noteOpen ? 7 : 4.5))
    }

    /// 小戏和纸条这一帧要画的道具。
    fileprivate func skitProps(now: Double, small: CGFloat) -> [StageProp] {
        var out: [StageProp] = []
        let hw = bodySize.width / 2
        func smooth(_ x: Double) -> CGFloat { CGFloat(Ease.easeInOut.apply(CGFloat(min(1, max(0, x))))) }
        switch mode {
        case .watching(_, let note) where note:
            // 最后 0.4 秒叼回去
            let k = smooth((0.4 - (acts.noteUntil - now)) / 0.4)
            let c = noteCenter
            out.append(StageProp(art: .note(cfg.agent, open: acts.noteOpen),
                                 center: CGPoint(x: c.x + (body.pos.x - c.x) * k, y: c.y - k * 10), cell: small,
                                 opacity: 1 - k * 0.7))

        case .skit(let kind, let start, _, let fromX):
            let u = now - start
            let dir: CGFloat = facingLeft ? -1 : 1
            switch kind {
            case .stamp:
                // 面前展开一张没字的纸，翻过来看看，盖章，折好收到身后
                let px = fromX + dir * (hw + 9)
                let py = body.pos.y - 7
                let stampAt: Double = cfg.agent == .claude ? 1.1 : (cfg.agent == .codex ? 1.35 : 1.25)
                if u < 1.8 {
                    let stage = u < 0.55 ? 0 : (u < 0.85 ? 1 : (u < stampAt ? 0 : 2))
                    let pop = smooth(u / 0.25)
                    out.append(StageProp(art: .paper(cfg.agent, stage), center: CGPoint(x: px, y: py + (1 - pop) * 4),
                                         cell: small, opacity: pop))
                } else {
                    let e = smooth((u - 1.8) / 0.6)
                    let bx = body.pos.x - dir * (hw - 2)
                    out.append(StageProp(art: .paper(cfg.agent, 3), center: CGPoint(x: px + (bx - px) * e, y: py + 2),
                                         cell: small, opacity: 1 - e * 0.9))
                }
            case .compact:
                // 脚边冒出一摞纸，压成一个小方块，收起来
                let sx = fromX + dir * (hw + 9)
                let squeeze: ClosedRange<Double> = cfg.agent == .claude ? 1.17...1.5 : (cfg.agent == .codex ? 1.0...1.6 : 1.0...1.7)
                if u < squeeze.upperBound {
                    var h = min(4, 1 + Int(u / 0.1))
                    if u >= squeeze.lowerBound {
                        h = max(1, 4 - Int(3 * (u - squeeze.lowerBound) / (squeeze.upperBound - squeeze.lowerBound)))
                    }
                    out.append(StageProp(art: .stack(h), center: CGPoint(x: sx, y: body.pos.y - CGFloat(h + 1) * small / 2),
                                         cell: small, opacity: smooth(u / 0.2)))
                } else {
                    let fade = 1 - smooth((u - 2.2) / 0.6)
                    let cx = cfg.agent == .claude && u < 1.8 ? sx : sx + (fromX - sx) * smooth((u - 2.2) / 0.6)
                    out.append(StageProp(art: .cube(cfg.agent), center: CGPoint(x: cx, y: body.pos.y - small * 1.5),
                                         cell: small, opacity: fade))
                }
            case .tide:
                // 一小截潮水漫到它左右各一个身位，3 秒后退
                let grow = smooth((u - 0.1) / 0.6) * (1 - smooth((u - 2.6) / 0.5))
                let full = Int((bodySize.width * 2) / small)
                let w = max(3, Int(CGFloat(full) * grow))
                if u < 3.1 {
                    out.append(StageProp(art: .water(w, Int(u * 6) % 4), center: CGPoint(x: fromX, y: body.pos.y - small),
                                         cell: small, opacity: 0.85 * min(1, CGFloat((3.1 - u) / 0.3))))
                }
                if cfg.agent == .claude, u >= 0.5, u < 2.95 {
                    let drop = (1 - smooth((u - 0.5) / 0.12)) * 10
                    out.append(StageProp(art: .stone, center: CGPoint(x: fromX, y: body.pos.y - small * 1.5 - drop), cell: small))
                }
                if cfg.agent == .antigravity, u >= 0.6, u < 2.9 {
                    out.append(StageProp(art: .ripple, center: CGPoint(x: fromX, y: body.pos.y - small * 0.5), cell: small,
                                         opacity: 0.6))
                }
            case .clonesOut(let n):
                // 身后冒出小分身排一队跟着，然后淡掉（出去干活了）；四角星的绕着它转
                for i in 0..<max(1, min(3, n)) {
                    let born = 0.2 + Double(i) * 0.25
                    guard u >= born else { continue }
                    let fade = u > 2.0 ? CGFloat(max(0, 1 - (u - 2.0) / 0.6)) : smooth((u - born) / 0.15)
                    let frame = Int((u + Double(i) * 0.1) * 6) % 2
                    let at: CGPoint
                    if cfg.agent == .antigravity {
                        let a = CGFloat((u - born) * 3.2) + CGFloat(i) * 2 * .pi / CGFloat(max(1, n))
                        at = CGPoint(x: lastRect.midX + cos(a) * (hw + 10), y: lastRect.midY + sin(a) * 8)
                    } else {
                        let bob = abs(sin(CGFloat(u + Double(i)) * 12)) * 2
                        at = CGPoint(x: body.pos.x - dir * (hw + 7 + CGFloat(i) * 11), y: body.pos.y - small * 1.5 - bob)
                    }
                    out.append(StageProp(art: .clone(cfg.agent, frame), center: at, cell: small, opacity: fade))
                }
            case .clonesBack:
                // 一只小分身抱着东西跑回来，钻回身体
                guard u < 0.95 else { break }
                let e = smooth(u / 0.9)
                let at: CGPoint
                if cfg.agent == .antigravity {
                    at = CGPoint(x: lastRect.midX - dir * 36 * (1 - e), y: lastRect.midY - 24 * (1 - e))
                } else {
                    let bob = abs(sin(CGFloat(u) * 14)) * 2
                    at = CGPoint(x: body.pos.x - dir * (48 - (48 - hw * 0.6) * e), y: body.pos.y - small * 1.5 - bob)
                }
                out.append(StageProp(art: .clone(cfg.agent, Int(u * 8) % 2), center: at, cell: small))
                out.append(StageProp(art: .cargo(cfg.agent), center: CGPoint(x: at.x, y: at.y - small * 3.2), cell: small))
            default:
                break
            }
        default:
            break
        }
        return out
    }

    /// 排一段小戏。front = 插到最前面。
    fileprivate mutating func enqueue(_ k: Skit, now: Double, front: Bool = false, ttl: Double = 6) {
        // 同一种排着的只留一个（几只分身同时回来合成一次）
        acts.skits.removeAll { $0.skit.name == k.name }
        if front { acts.skits.insert((k, now + ttl), at: 0) } else { acts.skits.append((k, now + ttl)) }
    }

    /// 闲下来了就演排着的下一段。
    fileprivate mutating func startQueuedSkit(now: Double) {
        acts.skits.removeAll { $0.expires < now }
        guard !acts.skits.isEmpty, body.grounded, !play.isPressed, !claim.pending else { return }
        switch mode {
        case .skit, .sleeping: return
        default: break
        }
        guard isCalm else { return }
        let next = acts.skits.removeFirst()
        startSkit(next.skit, now: now)
    }

    fileprivate mutating func startSkit(_ k: Skit, now: Double) {
        let d = k.seconds ?? StageSpriteCache.clipDuration(for: cfg.agent, path: k.clip) ?? 1.2
        mode = .skit(k, start: now, until: now + d, fromX: body.pos.x)
        acts.firedAt = []
        nextStroll = now + 2
        if case .knock(let soft) = k, !soft { acts.knockedAt = now; acts.softKnocked = false }
    }

    /// 小戏每帧：身体演哪段、要不要离地一点、什么时候放特效、演完接什么。
    fileprivate mutating func stepSkit(_ k: Skit, now: Double, start: Double, until: Double, fromX: CGFloat,
                                       look: inout PalLook, hopY: inout CGFloat, ev: inout [BehaviorEvent]) {
        let u = now - start
        let dir: CGFloat = facingLeft ? -1 : 1
        func clip(_ path: String, _ t: Double) {
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: path, elapsed: max(0, t)) { look.content = c.content }
        }
        func fired(_ t: Double) -> Bool { u >= t && !acts.firedAt.contains(t) }
        switch k {
        case .launch(let fireworks):
            clip(k.clip, u)
            if acts.firedAt.isEmpty {
                acts.firedAt.insert(0)
                let p = CGPoint(x: lastRect.midX + dir * (lastRect.width / 2 + 8), y: lastRect.minY + 6)
                ev.append(.fx(fireworks ? .fireworks(cfg.agent) : .rocket, at: p))
            }
            // 四角星跟着往上飘一小段再落回来
            if cfg.agent == .antigravity { hopY = -14 * CGFloat(sin(.pi * min(1, u / 1.7))) }
        case .stamp:
            // 先低头看那张纸（翻过来看看），再盖章
            if u < 0.9 { look.content = .stand(eyeDX: Int(dir), eyeDY: 1) } else { clip(k.clip, u - 0.9) }
        case .compact:
            let stackX = fromX + dir * (bodySize.width / 2 + 9)
            if u < 0.9 {
                look.content = .stand(eyeDX: Int(dir), eyeDY: u < 0.4 ? 0 : 1)
            } else {
                clip(k.clip, u - 0.9)
            }
            switch cfg.agent {
            case .claude:
                // 跳上去一屁股坐扁，再跳回来
                if u >= 1.0, u < 1.17 {
                    let e = CGFloat((u - 1.0) / 0.17)
                    body.pos.x = clampToLedge(fromX + (stackX - fromX) * e)
                    hopY = -16 * sin(e * .pi) - 6 * e
                } else if u >= 1.17, u < 1.8 {
                    body.pos.x = clampToLedge(stackX)
                    hopY = -CGFloat(max(1, 4 - Int((u - 1.17) / 0.11))) * max(1.5, cfg.cell * 0.67)
                } else if u >= 1.8, u < 2.1 {
                    let e = CGFloat((u - 1.8) / 0.3)
                    body.pos.x = clampToLedge(stackX + (fromX - stackX) * e)
                    hopY = -12 * sin(e * .pi)
                } else if u >= 2.1 {
                    body.pos.x = clampToLedge(fromX)
                }
            case .antigravity:
                // 绕着纸转半圈，把它卷成一颗亮核
                if u >= 0.9, u < 1.8 {
                    let a = CGFloat((u - 0.9) / 0.9) * .pi
                    body.pos.x = clampToLedge(stackX - dir * cos(a) * (bodySize.width / 2 + 9))
                    hopY = -sin(a) * 10
                } else if u >= 1.8 {
                    body.pos.x = clampToLedge(fromX)
                }
            case .codex:
                break
            }
            if fired(2.15) { acts.firedAt.insert(2.15); ev.append(.fx(.twinkle, at: CGPoint(x: stackX, y: body.pos.y - 8))) }
        case .tide:
            clip(k.clip, u)
            let up = CGFloat(min(1, max(0, (u - 0.6) / 0.25))) * CGFloat(min(1, max(0, (2.75 - u) / 0.3)))
            switch cfg.agent {
            case .claude: hopY = -up * 3 * max(1.5, cfg.cell * 0.67)   // 站到石头上
            case .antigravity: hopY = -up * 7
            case .codex: break
            }
        case .clonesOut, .clonesBack:
            clip(k.clip, k == .clonesBack ? u - 0.75 : u)
            if k == .clonesBack, fired(0.9) {
                acts.firedAt.insert(0.9)
                ev.append(.fx(.twinkle, at: CGPoint(x: lastRect.midX, y: lastRect.minY)))
            }
        case .knock, .relieved, .yawn, .wake:
            clip(k.clip, u)
        }
        guard now >= until else { return }
        acts.firedAt.removeAll()
        mode = .idle
        nextStroll = now + 2
        switch k {
        case .knock:
            if acts.mind.signals.waiting {
                mode = .watching(start: now, note: false)
            } else if acts.knockPlanned || acts.knockedAt != nil {
                acts.knockPlanned = false
                acts.knockedAt = nil
                startSkit(.relieved, now: now)
                return
            }
        case .relieved:
            ev.append(.goHome)
        case .yawn:
            let then = acts.afterYawn
            acts.afterYawn = .nothing
            if then == .home { ev.append(.goHome) }
            else if then == .sleep, acts.mind.isAway { mode = .sleeping(start: now) }
        default:
            break
        }
        startQueuedSkit(now: now)
    }

    /// 站着、走着、干活、歇着、守夜、坐窗边：数据来了可以接着演别的。
    private var isCalm: Bool {
        switch mode {
        case .idle, .strolling, .working, .resting, .nightShift, .edgeSitting, .watching: return true
        default: return false
        }
    }

    fileprivate mutating func stepOutingTriggers(now: Double, pointer: PointerSample, engaged: Bool, interactive: Bool,
                                                 ev: inout [BehaviorEvent]) {
        // 指针停到它身上那一下：晃着的腿先停一停
        if claim.claimed, !acts.wasClaimed { acts.legsPausedUntil = now + 0.6 }
        acts.wasClaimed = claim.claimed

        let moments = acts.pending
        acts.pending.removeAll()
        for m in moments {
            switch m {
            case .refreshed:
                guard body.grounded, isCalm else { continue }
                mode = .celebrating(start: now, lap: engaged, fromX: body.pos.x)
                acts.twinkles = [now + 0.25, now + 0.95]
            case .planStep:
                guard body.grounded, isCalm else { continue }
                startPaving(now: now)
            case .work(let w):
                if case .working = mode, w != nil { mode = .working(start: now) }
            case .backgroundOn, .backgroundOff:
                break
            case .clonesOut(let n):
                enqueue(.clonesOut(n), now: now)
            case .clonesBack:
                enqueue(.clonesBack, now: now)
            case .deliverable:
                acts.stampKind = acts.mind.signals.lastOutput
                enqueue(.stamp, now: now)
            case .compact:
                enqueue(.compact, now: now)
            case .tide(let cycle):
                // 一家一个额度周期最多一次（这一趟没演成也算，免得反复涨潮）
                guard OutingMemory.tideCycles[cfg.agent] != cycle || cycle == nil else { continue }
                OutingMemory.tideCycles[cfg.agent] = cycle
                enqueue(.tide, now: now)
            case .waitingResolved:
                guard acts.knockedAt != nil || acts.knockPlanned else { continue }
                acts.knockPlanned = false
                acts.knockedAt = nil
                acts.skits.removeAll { if case .knock = $0.skit { return true }; return false }
                enqueue(.relieved, now: now, front: true)
            case .away(let away):
                if away {
                    // 它那个会话还在干活、后台在跑：接着干，不睡
                    if cfg.canNap, acts.mind.shownWork == nil, !acts.mind.signals.background {
                        acts.afterYawn = .sleep
                        enqueue(.yawn, now: now)
                    }
                } else if case .sleeping = mode {
                    startSkit(.wake, now: now)
                }
            }
        }
        startQueuedSkit(now: now)

        // S19 扇风：只在你主动之后
        let head = CGPoint(x: lastRect.midX, y: lastRect.minY)
        acts.fan.feed(pointer: pointer, velocity: sense.velocity, head: head, now: now)
        if interactive, engaged, acts.fan.fanning, body.grounded, isCalm || {
            if case .petted = mode { return true }
            return false
        }() {
            mode = .fanned(start: now)
            lastInteractionTime = now
        }
        if case .fanned = mode { lastInteractionTime = now }
    }

    /// 站着没事时：在干活就演干活，后台在跑就守着，见底就趴下。`exceptRest`：已经在歇着时不再进歇着。
    fileprivate mutating func enterOutingState(now: Double, exceptRest: Bool = false) -> Bool {
        guard body.grounded else { return false }
        // 让完路回来接着等 / 接着守着纸条，不走开
        if acts.noteUntil > now {
            if case .watching = mode { return false }
            mode = .watching(start: now, note: true)
            return true
        }
        if acts.knockedAt != nil, acts.mind.signals.waiting {
            if case .watching = mode { return false }
            mode = .watching(start: now, note: false)
            return true
        }
        if acts.mind.isAway, cfg.canNap, acts.mind.shownWork == nil, !acts.mind.signals.background {
            if case .sleeping = mode { return false }
            mode = .sleeping(start: now)
            return true
        }
        if acts.mind.shownWork != nil {
            if case .working = mode { return false }
            mode = .working(start: now)
            return true
        }
        if acts.mind.signals.background {
            if case .nightShift = mode { return false }
            mode = .nightShift(start: now)
            return true
        }
        if !exceptRest, acts.mind.signals.energy == .empty {
            if case .resting = mode { return false }
            mode = .resting(start: now, until: .infinity)
            return true
        }
        return false
    }

    /// 闲逛时偶尔直接走到窗口上沿真正的一端（好坐窗边、跳隔壁）。
    fileprivate mutating func strollTowardEdge(world: PhysicsWorld) -> CGFloat? {
        guard let l = body.ledge, case .windowTop = l.kind, acts.mind.signals.energy == .normal else { return nil }
        let ends = world.trueEnds(of: l)
        let hw = cfg.physics.halfWidth
        var options: [CGFloat] = []
        if ends.left { options.append(l.x0 + hw * 0.9) }
        if ends.right { options.append(l.x1 - hw * 0.9) }
        options.removeAll { abs($0 - body.pos.x) > 240 || abs($0 - body.pos.x) < 4 }
        guard !options.isEmpty, random() < 0.35 else { return nil }
        return options[Int(random() * Double(options.count)) % options.count]
    }

    /// 走到了：累了走两段就坐下歇；在窗口真正的一端时坐边上晃腿，或者跳去隔壁窗口。返回 true = 接管了。
    fileprivate mutating func arrive(now: Double, pointer: PointerSample, world: PhysicsWorld) -> Bool {
        let energy = acts.mind.signals.energy
        if energy == .tired {
            acts.strollsSinceRest += 1
            if acts.strollsSinceRest >= 2 {
                acts.strollsSinceRest = 0
                mode = .resting(start: now, until: now + 3 + random() * 2)
            } else {
                mode = .idle
            }
            nextStroll = now + cfg.strollGap.lowerBound
            return true
        }
        guard energy == .normal, let l = body.ledge, case .windowTop = l.kind else { return false }
        let ends = world.trueEnds(of: l)
        let hw = cfg.physics.halfWidth
        let side: CGFloat
        if ends.left, body.pos.x - l.x0 <= hw + 6 { side = -1 }
        else if ends.right, l.x1 - body.pos.x <= hw + 6 { side = 1 }
        else { return false }
        if now >= acts.hopCooldown, tryHop(side: side, now: now, pointer: pointer, world: world) { return true }
        guard now >= acts.edgeCooldown, random() < 0.6 else { return false }
        body.pos.x = side < 0 ? l.x0 + hw * 0.9 : l.x1 - hw * 0.9
        mode = .edgeSitting(start: now, until: now + 6 + random() * 6)
        return true
    }

    /// S24：这一端外面 90pt 内有别的窗口上沿露着，就跳过去。落点离指针 150pt 内、贴着别人的红绿灯，就不跳。
    private mutating func tryHop(side: CGFloat, now: Double, pointer: PointerSample, world: PhysicsWorld) -> Bool {
        guard let l = body.ledge, case .windowTop(let myID, _) = l.kind else { return false }
        let hw = cfg.physics.halfWidth
        let edgeX = side > 0 ? l.x1 : l.x0
        var best: (Ledge, CGFloat)?
        for t in world.ledges {
            guard case .windowTop(let id, _) = t.kind, id != myID, t.width >= hw * 2 + 20 else { continue }
            let gap = side > 0 ? t.x0 - edgeX : edgeX - t.x1
            guard gap >= -4, gap <= 90, abs(t.y - l.y) <= 140 else { continue }
            let ends = world.trueEnds(of: t)
            // 落在靠我这一端：往右跳落在它左端（真左端要让开红绿灯），往左跳落在它右端
            let landX = side > 0 ? t.x0 + max(hw + 8, ends.left ? 84 : 0) : t.x1 - hw - 8
            guard t.contains(x: landX), hypot(pointer.p.x - landX, pointer.p.y - t.y) >= 150 else { continue }
            if best == nil || gap < (side > 0 ? best!.0.x0 - edgeX : edgeX - best!.0.x1) { best = (t, landX) }
        }
        guard let (target, landX) = best else { return false }
        acts.hopCooldown = now + 25
        let short = cfg.agent == .claude && random() < 0.3 && StageSpriteCache.stageClip(for: .claude, path: "stage.climb") != nil
        facingLeft = side < 0
        let from = body.pos
        body.grounded = false
        body.ledge = nil
        body.vel = .zero
        mode = .hopping(start: now, from: from, to: CGPoint(x: landX, y: target.y), onto: target, short: short)
        return true
    }

    fileprivate mutating func stepHop(now: Double, start: Double, from: CGPoint, to: CGPoint, onto: Ledge, short: Bool,
                                      look: inout PalLook, extraSX: inout CGFloat, extraSY: inout CGFloat,
                                      rotation: inout CGFloat, ev: inout [BehaviorEvent]) {
        let u = now - start
        func land() {
            body = PalBody.standing(on: onto, x: to.x)
            mode = .idle
            nextStroll = now + 2
        }
        func clip(_ path: String, _ t: Double) -> PalContent? {
            StageSpriteCache.clipContent(for: cfg.agent, path: path, elapsed: t)?.content
        }
        switch cfg.agent {
        case .codex:
            // 扫描 0.3 秒，瞬移过去
            let outDur = StageSpriteCache.clipDuration(for: .codex, path: "stage.teleportOut") ?? 0.3
            let inDur = StageSpriteCache.clipDuration(for: .codex, path: "stage.teleportIn") ?? 0.3
            if u < 0.3 {
                body.pos = from
                look.content = .stand(eyeDX: facingLeft ? -1 : 1, eyeDY: 0)
            } else if u < 0.3 + outDur {
                body.pos = from
                if let c = clip("stage.teleportOut", u - 0.3) { look.content = c }
            } else if u < 0.3 + outDur + inDur {
                body.pos = to
                if let c = clip("stage.teleportIn", u - 0.3 - outDur) { look.content = c }
            } else {
                land()
            }
        case .antigravity:
            // 沿弧线飘过去，拖几颗渐隐的星点
            let dur = 0.9
            let k = CGFloat(min(1, u / dur))
            let e = Ease.easeInOut.apply(k)
            let peak = min(from.y, to.y) - 34
            body.pos = CGPoint(x: from.x + (to.x - from.x) * e,
                               y: (1 - e) * (1 - e) * from.y + 2 * (1 - e) * e * peak + e * e * to.y)
            if let c = clip("stage.drift", u) ?? clip("stage.walk", u) { look.content = c }
            if now >= acts.nextTrail, k < 1 {
                acts.nextTrail = now + 0.14
                ev.append(.fx(.twinkle, at: CGPoint(x: body.pos.x, y: body.pos.y - 4)))
            }
            if k >= 1 { land() }
        case .claude:
            // 压扁蓄力一跳；差一点没够着就扒住边爬上去
            let crouch = 0.16
            let flight = 0.5
            let climbDur = StageSpriteCache.clipDuration(for: .claude, path: "stage.climb") ?? 0.5
            let size = bodySize
            let dir: CGFloat = to.x >= from.x ? 1 : -1
            let arcEnd = short ? CGPoint(x: to.x - dir * size.width * 0.55, y: to.y + size.height * 0.55) : to
            if u < crouch {
                body.pos = from
                extraSX = 1.16
                extraSY = 0.8
                look.content = .stand(eyeDX: Int(dir), eyeDY: 0)
            } else if u < crouch + flight {
                let k = CGFloat((u - crouch) / flight)
                let peak = min(from.y, arcEnd.y) - 40
                body.pos = CGPoint(x: from.x + (arcEnd.x - from.x) * k,
                                   y: (1 - k) * (1 - k) * from.y + 2 * (1 - k) * k * peak + k * k * arcEnd.y)
                rotation = dir * 0.25 * sin(k * .pi)
                if let c = clip("stage.fall", u - crouch) { look.content = c }
                if u + 1.0 / 60 >= crouch + flight, !short { ev.append(.fx(.dust, at: to)) }
            } else if short, u < crouch + flight + climbDur {
                let k = CGFloat((u - crouch - flight) / climbDur)
                body.pos = CGPoint(x: arcEnd.x + (to.x - arcEnd.x) * k, y: arcEnd.y + (to.y - arcEnd.y) * k)
                if let c = clip("stage.climb", u - crouch - flight) { look.content = c }
            } else {
                land()
            }
        }
    }

    /// S15：在脚前铺一块砖，往前挪一步（最多 12pt）踩上去。往有地方的那边铺。
    fileprivate mutating func startPaving(now: Double) {
        guard let l = body.ledge else { return }
        var dir: CGFloat = facingLeft ? -1 : 1
        if clampToLedge(body.pos.x + dir * 12) == body.pos.x { dir = -dir }
        let toX = clampToLedge(body.pos.x + dir * 12)
        guard abs(toX - body.pos.x) >= 4 else { return }
        acts.brick = (x: toX, y: l.y, born: now)
        mode = .paving(start: now, fromX: body.pos.x, toX: toX)
    }

    /// S22：拎着晃两下，身上掉出两三件小东西，飘一下又收回去。晃得越狠掉得越多；玩多了偶尔掉出别家的东西。
    fileprivate mutating func startPocket(now: Double, strength: Int) {
        let n = min(5, 2 + max(0, strength - 3))
        acts.pocketShows += 1
        var items: [(art: PropArt, angle: CGFloat, reach: CGFloat)] = []
        for i in 0..<n {
            let last = i == n - 1 && n >= 3
            var agent = cfg.agent
            if i == 0, acts.pocketShows >= 3, random() < 0.25 {
                let others = AgentKind.allCases.filter { $0 != cfg.agent }
                agent = others[Int(random() * Double(others.count)) % others.count]
            }
            // 螃蟹最后掉出来的是一只小螃蟹，掉得最远
            let index = (cfg.agent == .claude && last && agent == .claude) ? 2 : i % 2
            let angle = CGFloat.pi * (0.2 + 0.6 * CGFloat(i) / CGFloat(max(1, n - 1)))
            items.append((PropArt.pocket(agent, index), angle, last ? 38 : 24 + CGFloat(i % 2) * 6))
        }
        acts.pocket = (now, items)
        lastInteractionTime = now
    }

    /// 每帧收尾：排好的小星星、这一帧要画的道具。
    fileprivate mutating func finishOutingFrame(now: Double, interactive: Bool, ev: inout [BehaviorEvent]) {
        let head = CGPoint(x: lastRect.midX, y: lastRect.minY)
        while let t = acts.twinkles.first, now >= t {
            acts.twinkles.removeFirst()
            ev.append(.fx(.twinkle, at: head))
        }
        if mode != .held {
            acts.pocket = nil
            acts.shake.reset()
        }
        var props: [StageProp] = []
        let small = max(1.5, cfg.cell * 0.67)
        let s = acts.mind.signals

        // 停半秒认领它：头顶出额度条（S2），有计划再出一排小砖（S15），今天捡的金币（S4），刚盖章那份的类型（S18）。
        // 不写字、不写数字。S25：旁边那只被认领了，它也亮额度条
        let claimedNow = interactive && claim.claimed && mode != .held
        if claimedNow || (acts.peerBar && mode != .held) {
            var y = lastRect.minY - 6
            if claimedNow, let kind = acts.stampKind {
                props.append(StageProp(art: .fileIcon(kind), center: CGPoint(x: lastRect.midX, y: y - 4), cell: small))
                y -= 17
            }
            if claimedNow, OutingMemory.coinsToday(cfg.agent) > 0 {
                props.append(StageProp(art: .coinRow(OutingMemory.coinsToday(cfg.agent)), center: CGPoint(x: lastRect.midX, y: y),
                                       cell: small))
                y -= 9
            }
            if claimedNow, s.planTotal > 0 {
                props.append(StageProp(art: .planRow(cfg.agent, done: s.planDone, total: s.planTotal),
                                       center: CGPoint(x: lastRect.midX, y: y), cell: small))
                y -= 9
            }
            if let lit = s.quotaCells {
                props.append(StageProp(art: .quotaBar(cfg.agent, lit: lit), center: CGPoint(x: lastRect.midX, y: y), cell: small))
            }
            // S16 还在外面干活的分身淡淡显出来
            if claimedNow, s.subagents > 0 {
                for i in 0..<min(3, s.subagents) {
                    let side: CGFloat = i % 2 == 0 ? -1 : 1
                    let reach = lastRect.width / 2 + 8 + CGFloat(i / 2) * 11
                    props.append(StageProp(art: .clone(cfg.agent, 0), center: CGPoint(x: lastRect.midX + side * reach, y: body.pos.y - small * 1.5),
                                           cell: small, opacity: 0.35))
                }
            }
        }

        props += skitProps(now: now, small: small)

        // S15 铺的砖：落下来，踩完慢慢淡掉
        if let b = acts.brick {
            let age = now - b.born
            let fade = age < 1.75 ? 1 : max(0, 1 - (age - 1.75) / 2.5)
            if fade <= 0 {
                acts.brick = nil
            } else {
                let drop = CGFloat(max(0, 1 - age / 0.3)) * 14
                props.append(StageProp(art: .brick(cfg.agent), center: CGPoint(x: b.x, y: b.y - cfg.cell - drop),
                                       cell: cfg.cell, opacity: CGFloat(fade)))
            }
        }

        // S17 守夜：螃蟹身边一个沙漏（认领时举起来给你看），四角星绕一颗暗淡的小卫星
        if case .nightShift(let start) = mode {
            switch cfg.agent {
            case .claude:
                let flipped = Int((now - start) / 15.8) % 2 == 1
                let at = claim.claimed
                    ? CGPoint(x: lastRect.midX + 12, y: lastRect.minY - 8)
                    : CGPoint(x: lastRect.maxX + 6, y: body.pos.y - small * 2.5)
                props.append(StageProp(art: .hourglass(flipped: flipped), center: at, cell: small))
            case .antigravity:
                let a = CGFloat((now - start) / 4) * 2 * .pi
                props.append(StageProp(art: .satellite, center: CGPoint(x: lastRect.midX + cos(a) * 24,
                                                                        y: lastRect.midY + sin(a) * 8), cell: small, opacity: 0.8))
            case .codex:
                break
            }
        }

        // S19 风：从指针那边往它身上吹
        if case .fanned = mode, acts.fan.fanning {
            let away = acts.fan.blowing
            let phase = Int(now * 12) % 3
            let drift = CGFloat((now * 90).truncatingRemainder(dividingBy: 18))
            props.append(StageProp(art: .wind(phase), center: CGPoint(x: lastRect.midX - away * (lastRect.width * 0.75 - drift),
                                                                       y: lastRect.midY - 4), cell: small, opacity: 0.7))
        }

        // S22 口袋里掉出来的东西：弹出来、飘一下、收回去；机器人一次吸回来
        if let pocket = acts.pocket {
            let u = now - pocket.start
            let center = CGPoint(x: lastRect.midX, y: lastRect.midY)
            var alive = false
            for (i, it) in pocket.items.enumerated() {
                let late = it.reach > 30 ? 0.25 : 0
                let delay = cfg.agent == .codex ? 0 : Double(i) * 0.08
                let t = u - Double(i) * 0.08
                guard t > 0 else { alive = true; continue }
                let back = 0.95 + delay + late
                var k: CGFloat
                if t < 0.25 { k = Ease.easeOut.apply(CGFloat(t / 0.25)) }
                else if t < back { k = 1 }
                else { k = 1 - Ease.easeIn.apply(CGFloat(min(1, (t - back) / 0.3))) }
                if t >= back + 0.3 { continue }
                alive = true
                let bob = t >= 0.25 && t < back ? sin(CGFloat(t) * 9 + CGFloat(i)) * 2 : 0
                props.append(StageProp(art: it.art, center: CGPoint(x: center.x + cos(it.angle) * it.reach * k,
                                                                    y: center.y + sin(it.angle) * it.reach * k + bob),
                                       cell: cfg.cell * 0.8, opacity: t >= back ? CGFloat(0.4 + 0.6 * k) : 1))
            }
            if !alive { acts.pocket = nil }
        }

        // S2 累了：额头冒一滴汗往下掉
        let sweatAge = now - acts.sweatAt
        if sweatAge < 0.6 {
            props.append(StageProp(art: .sweat, center: CGPoint(x: lastRect.maxX - 4, y: lastRect.minY + 6 + CGFloat(sweatAge) * 16),
                                   cell: small, opacity: CGFloat(1 - sweatAge / 0.6)))
        }
        acts.props = props
    }
}
