import CoreGraphics

// 「出走」的时间线：关键帧 + 缓动 + 抛物线。
// 支持「周边出走」（不离开岛周围约 120pt）和「满屏出走」（菜单栏下沿 / 窗口顶 / 屏幕底巡游）。
// 动作全部按动作包的绑定路径取（stage.* / mouse.*），不写死片段名。

public enum Ease: Equatable {
    case linear, easeIn, easeOut, easeInOut, outBack
    case jump

    public func apply(_ t: CGFloat) -> CGFloat {
        let x = max(0, min(1, t))
        switch self {
        case .jump: return x >= 1 ? 1 : 0
        case .linear: return x
        case .easeIn: return x * x
        case .easeOut: return 1 - (1 - x) * (1 - x)
        case .easeInOut: return x * x * (3 - 2 * x)
        case .outBack:
            let c1: CGFloat = 1.70158, c3 = c1 + 1
            return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
        }
    }
}

public enum KeyPath2D: Equatable {
    case line
    case arc(gravity: CGFloat)
}

/// 这一段里角色在做什么（映射到动作包路径或静止姿势）。
enum Motion: Equatable {
    case frozenStand
    case stand
    case clip(path: String)
}

struct Key: Equatable {
    var t: Double
    var pos: CGPoint
    var cell: CGFloat
    var sx: CGFloat
    var sy: CGFloat
    var opacity: CGFloat
    var outlined: Bool
    var flipX: Bool
    var motion: Motion
    var ease: Ease
    var path: KeyPath2D
}

enum Cue: Equatable {
    case dust
    case heart
    case sparkle
    case lookAtPointer(Bool)
    /// 交接给 PalBehavior 自由互动（落地之后可摸、可拎、可甩）。
    case enterLive(seconds: Double)
    case mark(String)
}

struct TimelineSample: Equatable {
    var pos: CGPoint
    var vel: CGVector
    var cell: CGFloat
    var sx: CGFloat
    var sy: CGFloat
    var opacity: CGFloat
    var outlined: Bool
    var flipX: Bool
    var motion: Motion
    /// 当前动作段已播放的时间（秒）。
    var segmentElapsed: Double
}

struct Timeline: Equatable {
    var keys: [Key]
    var cues: [TimedCue]
    /// 关键帧里 [start, end) 这一段从 start 起反复播放，直到播放时间到 until（可以是无穷：不限时），
    /// 然后接着播 end 以后的部分。长时间停留只写一圈动作，不按停留时长生成成千上万个关键帧。
    var loop: Loop? = nil
    struct TimedCue: Equatable { var t: Double; var cue: Cue }
    struct Loop: Equatable { var start: Double; var end: Double; var until: Double }

    /// 循环让 end 以后的关键帧和提示往后推了多久。
    private var loopShift: Double { loop.map { $0.until - $0.end } ?? 0 }

    var duration: Double { (keys.last?.t ?? 0) + loopShift }

    /// 这条时间线演完会转成自由活动（满屏出岛、敲门）：停留时间从那时按设置算，巡逻剩多少不算数。
    var handsOverToLive: Bool { cues.contains { if case .enterLive = $0.cue { return true }; return false } }

    /// 播放时间 → 关键帧时间。
    func keyTime(_ time: Double) -> Double {
        guard let l = loop, time > l.start, l.end - l.start > 1e-6 else { return time }
        if time < l.until { return l.start + (time - l.start).truncatingRemainder(dividingBy: l.end - l.start) }
        return l.end + (time - l.until)
    }

    /// 关键帧时间上的提示 → 播放时间（循环里面的提示只在第一圈响）。
    private func playTime(ofCue t: Double) -> Double {
        guard let l = loop, t >= l.end else { return t }
        return t + loopShift
    }

    func sample(at playTime: Double) -> TimelineSample {
        let time = keyTime(playTime)
        guard let first = keys.first else {
            return TimelineSample(pos: .zero, vel: .zero, cell: 3, sx: 1, sy: 1, opacity: 0,
                                  outlined: false, flipX: false, motion: .frozenStand, segmentElapsed: 0)
        }
        if time <= first.t || keys.count == 1 {
            return TimelineSample(pos: first.pos, vel: .zero, cell: first.cell, sx: first.sx, sy: first.sy,
                                  opacity: first.opacity, outlined: first.outlined, flipX: first.flipX,
                                  motion: first.motion, segmentElapsed: 0)
        }
        guard let i = keys.firstIndex(where: { $0.t >= time }) else {
            let l = keys[keys.count - 1]
            return TimelineSample(pos: l.pos, vel: .zero, cell: l.cell, sx: l.sx, sy: l.sy,
                                  opacity: l.opacity, outlined: l.outlined, flipX: l.flipX,
                                  motion: l.motion, segmentElapsed: max(0, time - l.t))
        }
        let a = keys[i - 1], b = keys[i]
        let T = max(1e-6, b.t - a.t)
        let u = CGFloat((time - a.t) / T)
        let e = b.ease.apply(u)
        func lerp(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * e }
        var s = TimelineSample(
            pos: .zero,
            vel: .zero,
            cell: lerp(a.cell, b.cell),
            sx: lerp(a.sx, b.sx),
            sy: lerp(a.sy, b.sy),
            opacity: lerp(a.opacity, b.opacity),
            outlined: b.outlined,
            flipX: b.flipX,
            motion: b.motion,
            segmentElapsed: max(0, time - a.t)
        )
        switch b.path {
        case .line:
            s.pos = CGPoint(x: lerp(a.pos.x, b.pos.x), y: lerp(a.pos.y, b.pos.y))
            s.vel = CGVector(dx: (b.pos.x - a.pos.x) / CGFloat(T), dy: (b.pos.y - a.pos.y) / CGFloat(T))
        case .arc(let g):
            let Tc = CGFloat(T), tau = u * Tc
            let v0 = CGVector(dx: (b.pos.x - a.pos.x) / Tc, dy: (b.pos.y - a.pos.y - 0.5 * g * Tc * Tc) / Tc)
            let r = PalPhysics.ballistic(from: a.pos, v0: v0, gravity: g, at: tau)
            s.pos = r.pos
            s.vel = r.vel
        }
        return s
    }

    func cues(after t0: Double, upTo t1: Double) -> [Cue] {
        cues.filter { let t = playTime(ofCue: $0.t); return t > t0 && t <= t1 }.map { $0.cue }
    }

    func time(ofMark name: String) -> Double? {
        cues.first { $0.cue == .mark(name) }.map { playTime(ofCue: $0.t) }
    }
}

struct TimelineBuilder {
    private(set) var keys: [Key]
    private(set) var cues: [Timeline.TimedCue] = []
    var gravity: CGFloat

    init(at pos: CGPoint, cell: CGFloat, opacity: CGFloat = 1, outlined: Bool = false, gravity: CGFloat = 2600) {
        keys = [Key(t: 0, pos: pos, cell: cell, sx: 1, sy: 1, opacity: opacity, outlined: outlined,
                    flipX: false, motion: .frozenStand, ease: .linear, path: .line)]
        self.gravity = gravity
    }

    var now: Double { keys[keys.count - 1].t }
    var pos: CGPoint { keys[keys.count - 1].pos }
    private var last: Key { keys[keys.count - 1] }

    private mutating func add(_ d: Double, _ edit: (inout Key) -> Void) {
        var k = last
        k.t += max(0.001, d)
        k.ease = .linear
        k.path = .line
        edit(&k)
        keys.append(k)
    }

    mutating func hold(_ d: Double, motion: Motion = .stand, outlined: Bool? = nil) {
        add(d) {
            $0.motion = motion
            if let outlined { $0.outlined = outlined }
        }
    }

    mutating func squash(_ d: Double, sx: CGFloat, sy: CGFloat, ease: Ease = .easeOut, outlined: Bool? = nil) {
        add(d) {
            $0.sx = sx; $0.sy = sy; $0.ease = ease; $0.motion = .stand
            if let outlined { $0.outlined = outlined }
        }
    }

    mutating func recover(_ d: Double = 0.16) {
        add(d) { $0.sx = 1; $0.sy = 1; $0.ease = .outBack; $0.motion = .stand }
    }

    mutating func hop(to: CGPoint, rise: CGFloat, cell: CGFloat? = nil, motion: Motion = .clip(path: "stage.fall"),
                      outlined: Bool = true) {
        let h = PalPhysics.hop(from: pos, to: to, rise: rise, gravity: gravity)
        let g = gravity
        let goLeft = to.x < pos.x - 1
        add(Double(h.duration)) {
            $0.pos = to; $0.sx = 1; $0.sy = 1
            $0.outlined = outlined
            $0.flipX = goLeft
            $0.motion = motion
            $0.path = .arc(gravity: g)
            if let cell { $0.cell = cell }
        }
    }

    mutating func land(agent: AgentKind, squashX: CGFloat = 1.24, squashY: CGFloat = 0.72) {
        if agent != .antigravity { cue(.dust) }
        if agent == .claude {
            squash(0.07, sx: squashX, sy: squashY, ease: .easeOut)
            recover(0.16)
        } else {
            let d = StageSpriteCache.clipDuration(for: agent, path: "stage.land") ?? 0.22
            hold(min(0.45, d), motion: .clip(path: "stage.land"))
        }
    }

    mutating func walk(toX x: CGFloat, speed: CGFloat, path: String = "stage.walk") {
        let d = Double(abs(x - pos.x) / max(1, speed))
        let goLeft = x < pos.x - 1
        add(d) {
            $0.pos.x = x
            $0.outlined = true
            $0.flipX = goLeft
            $0.motion = .clip(path: path)
        }
    }

    mutating func move(to p: CGPoint, d: Double, ease: Ease = .easeInOut, motion: Motion = .stand,
                       cell: CGFloat? = nil, outlined: Bool = true) {
        let goLeft = p.x < pos.x - 1
        add(d) {
            $0.pos = p
            $0.ease = ease
            $0.outlined = outlined
            $0.flipX = goLeft
            $0.motion = motion
            if let cell { $0.cell = cell }
        }
    }

    mutating func teleport(to p: CGPoint, cell: CGFloat? = nil, opacity: CGFloat? = nil, outlined: Bool? = nil) {
        add(0.001) {
            $0.pos = p; $0.ease = .jump
            if let cell { $0.cell = cell }
            if let opacity { $0.opacity = opacity }
            if let outlined { $0.outlined = outlined }
        }
    }

    mutating func cue(_ c: Cue) { cues.append(.init(t: now, cue: c)) }

    private(set) var loop: Timeline.Loop?

    /// 把 [start, 现在) 这段设成循环，一直播到 until。
    mutating func loop(from start: Double, until: Double) {
        loop = Timeline.Loop(start: start, end: now, until: until)
    }

    func build() -> Timeline { Timeline(keys: keys, cues: cues, loop: loop) }
}

/// 生成出岛剧本（周边 / 满屏），起点和格子大小必须由岛报过来。
enum EscapeScript {

    struct Options: Equatable {
        var islandCell: CGFloat = 2
        var stageCell: CGFloat = 3
        var gravity: CGFloat = 2600
        var walkSpeed: CGFloat = 78
        var staySeconds: Double = 0
        init() {}
    }

    /// 周边出走：始终停留在岛周围约 120pt 内（探头、挂边、落一小段再爬/飘/瞬移回来）。
    /// 周边出走停留超过这么久（秒，原来设置的上限）就改成循环播放一圈来回；5 分钟以内照旧按秒写满。
    static let loopedPatrolAfter: Double = 300

    static func perimeter(agent: AgentKind, start: CGPoint, world: World, options o: Options = Options()) -> Timeline {
        let bodyH = PalFrame.bodySize(agent: agent, cell: o.stageCell).height
        let gravity: CGFloat = (agent == .antigravity) ? 900 : o.gravity
        var b = TimelineBuilder(at: start, cell: o.islandCell, opacity: 1, outlined: false, gravity: gravity)

        // 首帧与岛内重合，下一帧起岛隐藏并打开岛外 1 格描边
        b.hold(0.05, motion: .frozenStand, outlined: false)
        b.cue(.mark("appear"))

        let W = world.size.width
        let side: CGFloat = (start.x > W * 0.5) ? -1 : 1
        let dropY = min(world.floor.y, max(start.y + 34, world.menuBarHeight + bodyH + 14))
        let maxDx: CGFloat = 92
        let targetX = min(max(36, start.x + side * min(maxDx, 68)), W - 36)
        let targetY = min(start.y + 108, dropY)

        if agent == .antigravity && StageSpriteCache.stageClip(for: .antigravity, path: "stage.drift") != nil {
            // 四角星轻飘出岛，在周边悬停张望
            b.move(to: CGPoint(x: targetX, y: targetY), d: 0.65, ease: .easeOut,
                   motion: .clip(path: "stage.drift"), cell: o.stageCell, outlined: true)
        } else if agent == .codex && StageSpriteCache.stageClip(for: .codex, path: "stage.teleportOut") != nil
                    && StageSpriteCache.stageClip(for: .codex, path: "stage.teleportIn") != nil {
            // 机器人闪烁瞬移到岛下方周边
            let outD = min(0.55, StageSpriteCache.clipDuration(for: .codex, path: "stage.teleportOut") ?? 0.35)
            let inD = min(0.55, StageSpriteCache.clipDuration(for: .codex, path: "stage.teleportIn") ?? 0.35)
            b.hold(outD, motion: .clip(path: "stage.teleportOut"), outlined: true)
            b.teleport(to: CGPoint(x: targetX, y: targetY), cell: o.stageCell, outlined: true)
            b.hold(inD, motion: .clip(path: "stage.teleportIn"), outlined: true)
        } else {
            // 螃蟹或通用：蓄力小跳落到岛旁下方
            if agent == .claude { b.squash(0.14, sx: 1.24, sy: 0.72, ease: .easeOut, outlined: true) }
            let rise = min(10, max(2, start.y - bodyH - 2))
            b.hop(to: CGPoint(x: targetX, y: targetY), rise: rise, cell: o.stageCell, outlined: true)
            b.land(agent: agent)
        }

        // Patrol between two nearby spots. Custom time is spent moving and
        // performing at the destination, separate from departure and the trip home.
        let arrived = b.now
        b.cue(.mark("perimeter-arrival"))
        let lookDur = min(1.2, StageSpriteCache.clipDuration(for: agent, path: "stage.lookAround") ?? 0.9)
        let flourish = StageSpriteCache.clipDuration(for: agent, path: "stage.flourish") ?? 1
        let encore = StageSpriteCache.clipDuration(for: agent, path: "stage.encore") ?? 1
        b.cue(.lookAtPointer(true))
        b.hold(lookDur, motion: .clip(path: "stage.lookAround"), outlined: true)
        b.cue(.mark("perimeter-patrol"))

        let patrolX = min(max(36, start.x - side * 48), W - 36)
        let walkPath = (agent == .antigravity && StageSpriteCache.stageClip(for: .antigravity, path: "stage.drift") != nil)
            ? "stage.drift" : "stage.walk"
        let crossing = Double(abs(patrolX - targetX) / o.walkSpeed)
        let stay = o.staySeconds > 0 ? o.staySeconds : lookDur + flourish + crossing + encore
        let until = arrived + stay
        var outbound = true
        if stay > EscapeScript.loopedPatrolAfter {
            // 停得久（几分钟到不限时）：只写一圈来回，时间线循环播放。
            // 期满时间凑整到整圈，结束时正好回到出发点，接回岛的那一段不会跳。
            let loopStart = b.now
            b.hold(flourish, motion: .clip(path: "stage.flourish"))
            if abs(patrolX - targetX) > 0.5 { b.walk(toX: patrolX, speed: o.walkSpeed, path: walkPath) }
            b.hold(encore, motion: .clip(path: "stage.encore"))
            if abs(patrolX - targetX) > 0.5 { b.walk(toX: targetX, speed: o.walkSpeed, path: walkPath) }
            let lap = b.now - loopStart
            let left = until - loopStart
            b.loop(from: loopStart, until: left.isFinite ? loopStart + (left / lap).rounded(.up) * lap : .infinity)
        }
        while b.loop == nil, until - b.now > 0.001 {
            let trick = outbound ? "stage.flourish" : "stage.encore"
            b.hold(min(until - b.now, outbound ? flourish : encore), motion: .clip(path: trick))
            let distance = CGFloat(min(crossing, max(0, until - b.now))) * o.walkSpeed
            let goal = outbound ? patrolX : targetX
            if distance > 0.1 {
                let x = b.pos.x + (goal < b.pos.x ? -distance : distance)
                b.walk(toX: x, speed: o.walkSpeed, path: walkPath)
            }
            outbound.toggle()
        }
        b.cue(.lookAtPointer(false))

        // 周边返回阶段：按角色可用路径爬回 / 瞬移回 / 飘回 / 跳回
        b.cue(.mark("return-home"))
        return b.build()
    }

    /// 满屏出走：跳上最前窗口标题栏或程序坞/屏幕底，进入自由互动，再沿屏底跑或直接回岛。
    static func fullScreen(agent: AgentKind, start: CGPoint, world: World, options o: Options = Options()) -> Timeline {
        let W = world.size.width
        let bodyH = PalFrame.bodySize(agent: agent, cell: o.stageCell).height
        let gravity: CGFloat = (agent == .antigravity) ? 1050 : o.gravity
        var b = TimelineBuilder(at: start, cell: o.islandCell, opacity: 1, outlined: false, gravity: gravity)

        // 首帧与岛内完全重合，不描边
        b.hold(0.05, motion: .frozenStand, outlined: false)
        b.cue(.mark("appear"))

        let ground = world.dockLedge ?? world.floor
        let perch = world.frontLedge.flatMap { l -> Ledge? in
            (l.y >= start.y + 12 && l.y < ground.y - bodyH - 30) ? l : nil
        }
        let firstRise = min(10, max(2, start.y - bodyH - 2))

        if agent == .claude {
            b.squash(0.16, sx: 1.28, sy: 0.66, ease: .easeOut, outlined: true)
        }

        var x = start.x
        if let p = perch {
            let near = p.y - start.y < 90
            let toward: CGFloat = (p.midX >= start.x) ? 1 : -1
            x = p.clamp(x: start.x + (near ? toward * 64 : 0), margin: 26)
            if agent == .antigravity && StageSpriteCache.stageClip(for: .antigravity, path: "stage.drift") != nil {
                b.move(to: CGPoint(x: x, y: p.y), d: 0.75, ease: .easeInOut,
                       motion: .clip(path: "stage.drift"), cell: o.stageCell, outlined: true)
            } else {
                b.hop(to: CGPoint(x: x, y: p.y), rise: firstRise, cell: o.stageCell, outlined: true)
                b.land(agent: agent)
            }
            b.cue(.mark("perch-land"))
            let dir: CGFloat = (p.x1 - x >= x - p.x0) ? 1 : -1
            let wx = p.clamp(x: x + dir * 72, margin: 20)
            let walkPath = (agent == .antigravity && StageSpriteCache.stageClip(for: .antigravity, path: "stage.drift") != nil)
                ? "stage.drift" : "stage.walk"
            b.walk(toX: wx, speed: o.walkSpeed, path: walkPath)
            x = wx
            b.cue(.lookAtPointer(true))
            let lookDur = min(1.0, StageSpriteCache.clipDuration(for: agent, path: "stage.lookAround") ?? 0.8)
            b.hold(lookDur, motion: .clip(path: "stage.lookAround"), outlined: true)
            b.cue(.lookAtPointer(false))
        }

        // 跳到程序坞上沿或屏幕底，进入自由互动段（可摸、可拎、可甩）
        let goRight = x < W / 2
        let side: CGFloat = goRight ? 1 : -1
        let groundRange = ground.kind == .floor ? (CGFloat(36), W - 36) : (ground.x0 + 24, ground.x1 - 24)
        let landX = min(max(x + side * 140, groundRange.0), groundRange.1)
        if perch != nil && agent == .claude { b.squash(0.12, sx: 1.22, sy: 0.72, ease: .easeOut, outlined: true) }
        let secondRise = perch != nil ? min(32, max(2, b.pos.y - bodyH - 2)) : firstRise
        if agent == .antigravity && StageSpriteCache.stageClip(for: .antigravity, path: "stage.drift") != nil {
            b.move(to: CGPoint(x: landX, y: ground.y), d: 0.9, ease: .easeInOut,
                   motion: .clip(path: "stage.drift"), cell: o.stageCell, outlined: true)
        } else {
            b.hop(to: CGPoint(x: landX, y: ground.y), rise: secondRise, cell: o.stageCell, outlined: true)
            b.land(agent: agent, squashX: 1.30, squashY: 0.66)
        }
        b.cue(.mark("ground-land"))
        b.cue(.enterLive(seconds: 5.0))
        return b.build()
    }

    /// S1 等你很久：从岛上直奔那个会话所在窗口的上沿（中间偏右），落稳后转自由活动去敲门。
    /// 螃蟹大跳过去；机器人原地闪掉、在窗口上沿闪出来；四角星拖着尾巴飘过去。
    static func knock(agent: AgentKind, start: CGPoint, target: CGPoint, options o: Options = Options()) -> Timeline {
        let bodyH = PalFrame.bodySize(agent: agent, cell: o.stageCell).height
        let gravity: CGFloat = (agent == .antigravity) ? 1050 : o.gravity
        var b = TimelineBuilder(at: start, cell: o.islandCell, opacity: 1, outlined: false, gravity: gravity)
        b.hold(0.05, motion: .frozenStand, outlined: false)
        b.cue(.mark("appear"))
        if agent == .codex, StageSpriteCache.stageClip(for: .codex, path: "stage.teleportOut") != nil,
           StageSpriteCache.stageClip(for: .codex, path: "stage.teleportIn") != nil {
            let outD = min(0.55, StageSpriteCache.clipDuration(for: .codex, path: "stage.teleportOut") ?? 0.35)
            let inD = min(0.55, StageSpriteCache.clipDuration(for: .codex, path: "stage.teleportIn") ?? 0.35)
            b.hold(outD, motion: .clip(path: "stage.teleportOut"), outlined: true)
            b.teleport(to: target, cell: o.stageCell, outlined: true)
            b.hold(inD, motion: .clip(path: "stage.teleportIn"), outlined: true)
        } else if agent == .antigravity, StageSpriteCache.stageClip(for: .antigravity, path: "stage.drift") != nil {
            let d = min(1.6, max(0.8, Double(hypot(target.x - start.x, target.y - start.y) / 420)))
            b.move(to: target, d: d, ease: .easeInOut, motion: .clip(path: "stage.drift"), cell: o.stageCell, outlined: true)
        } else {
            if agent == .claude { b.squash(0.16, sx: 1.28, sy: 0.66, ease: .easeOut, outlined: true) }
            b.hop(to: target, rise: min(10, max(2, start.y - bodyH - 2)), cell: o.stageCell, outlined: true)
            b.land(agent: agent)
        }
        b.cue(.mark("knock-land"))
        b.cue(.enterLive(seconds: 5.0))
        return b.build()
    }

    /// S1 落脚点：那个 App 在这块屏上只有一个窗口露着上沿、不是贴顶最大化，就落在它上沿中间偏右，
    /// 离左边的红绿灯和右边的按钮都远。认不准（好几个窗口、全被挡住、在别的桌面）就返回 nil，照旧在岛边转一圈。
    static func knockSpot(world: World, pids: Set<pid_t>, safeTop: CGFloat, halfWidth: CGFloat) -> CGPoint? {
        guard !pids.isEmpty else { return nil }
        let mine = world.windowLedges.filter {
            if case .windowTop(_, let pid) = $0.kind { return pids.contains(pid) }
            return false
        }
        let ids = Set(mine.compactMap { l -> CGWindowID? in
            if case .windowTop(let id, _) = l.kind { return id }
            return nil
        })
        guard ids.count == 1, let id = ids.first, let frame = world.windowFrames[id], frame.minY > safeTop + 24,
              let l = mine.max(by: { $0.width < $1.width }), l.width >= 120 else { return nil }
        let x = min(max(frame.minX + frame.width * 0.62, l.x0 + max(halfWidth + 8, 90)), l.x1 - halfWidth - 40)
        guard l.contains(x: x) else { return nil }
        return CGPoint(x: x, y: l.y)
    }
}
