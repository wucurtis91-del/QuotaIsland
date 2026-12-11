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

    enum Mode: Equatable {
        case idle
        case strolling(toX: CGFloat, start: Double)
        case waving(start: Double, until: Double)
        case flinching(start: Double, fromX: CGFloat, toX: CGFloat)
        case chasing(start: Double, until: Double)
        case pinching(start: Double, until: Double)
        case petted(start: Double, until: Double, variant: Int)
        case performing(path: String, start: Double, until: Double)
        case egg(start: Double)
        case held
        case airborne(thrown: Bool, start: Double)
        case landing(start: Double, until: Double, thenStun: Bool)
        case stunned(start: Double, until: Double)
        case gettingUp(start: Double, until: Double)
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
    private var lastRect: CGRect
    private var soloReach = SoloReach()
    private var visibleCue: MascotCue?
    private var pressedCue: MascotCue?
    private var worldWidth: CGFloat? = nil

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
        case .idle, .strolling, .waving, .chasing:
            return body.grounded
        default:
            return false
        }
    }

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
            case .thrown(let v):
                lastInteractionTime = now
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
                guard body.grounded else { break }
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
                guard body.grounded else { break }
                mode = .egg(start: now)
                eggBeat = -1
                ev.append(.note("combo"))
            }
        }
        return ev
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
            if cue == nil, allowSoloReach, pointer.buttons == 0 {
                cue = soloReach.frame(pointer: pointer, feet: body.pos, size: size, agent: cfg.agent)
            } else { soloReach = SoloReach() }
        } else { soloReach = SoloReach() }
        if let cue {
            visibleCue = cue
            mode = .idle
            lastInteractionTime = now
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
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "mouse.carried", elapsed: now - heldSince) {
                look.content = c.content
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
            let reaction = interactive ? policy.decide(sense: sense, now: now, palCenterX: body.pos.x, busy: false) : .none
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
                if cfg.strolls, now >= nextStroll, !interactive || sense.zone == .far {
                    let d = (random() < 0.5 ? -1.0 : 1.0) * (40 + random() * 110)
                    let target = clampToLedge(body.pos.x + CGFloat(d))
                    facingLeft = target < body.pos.x
                    mode = .strolling(toX: target, start: now)
                }
            }

        case .strolling(let toX, let start):
            let r = interactive ? policy.decide(sense: sense, now: now, palCenterX: body.pos.x, busy: false) : .none
            if r != .none {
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
                let step = cfg.walkSpeed * dt
                if abs(toX - body.pos.x) <= step {
                    body.pos.x = toX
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

        case .egg(let start):
            let u = now - start
            if let c = StageSpriteCache.clipContent(for: cfg.agent, path: "mouse.fiveClicks", elapsed: u) {
                look.content = c.content
            }
            let beat = min(2, Int(u / max(0.2, cfg.eggSeconds / 3)))
            if beat != eggBeat {
                eggBeat = beat
                ev.append(.fx(.sparkle, at: CGPoint(x: lastRect.midX, y: lastRect.midY)))
            }
            if u >= cfg.eggSeconds { mode = .idle; nextStroll = now + 2 }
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

        let frame = PalFrame(pos: CGPoint(x: body.pos.x, y: body.pos.y + hopY), cell: cfg.cell, sx: sx, sy: sy,
                             look: look, rotation: rotation, pivotTop: pivotTop)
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
        default:
            break
        }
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
