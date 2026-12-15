import CoreGraphics

// 出走时的物理：重力、单向平台（窗口上沿 / 程序坞上沿 / 屏幕底）、落地反弹、左右墙反弹、被甩出屏幕上方。
// 全部是纯函数：同样的输入一定得到同样的输出，没有时钟、没有随机数、不碰 AppKit。
// 坐标是舞台坐标（左上原点，y 向下），所以重力是正的。

public struct PhysicsParams: Equatable {
    /// 重力，pt/s²。2600 在 3pt 一格的角色上看起来「有分量但不沉」。
    public var gravity: CGFloat = 2600
    /// 第一次落地的反弹系数。
    public var restitution: CGFloat = 0.42
    /// 每多弹一次，反弹系数再乘这个数。
    public var restitutionDecay: CGFloat = 0.62
    /// 最多弹几下（之后直接站住）。
    public var maxBounces: Int = 2
    /// 反弹后的上升速度低于它就不弹了。
    public var minBounceSpeed: CGFloat = 170
    /// 撞左右屏幕边缘的反弹系数。
    public var wallRestitution: CGFloat = 0.55
    /// 每次落地水平速度保留多少。
    public var groundFriction: CGFloat = 0.55
    /// 空气阻力（1/s），作用在水平方向。
    public var airDrag: CGFloat = 0.12
    /// 下落时的竖直空气阻力（1/s），给四角星轻飘飘下落用。
    public var verticalAirDrag: CGFloat = 0
    /// 下落最大终速度（nil = 沿用 terminalSpeed）。
    public var maxFallSpeed: CGFloat? = nil
    public var terminalSpeed: CGFloat = 4200
    /// 角色半宽 / 身高（3pt 一格的螃蟹：33×24）。
    public var halfWidth: CGFloat = 16.5
    public var height: CGFloat = 24
    /// 脚可以探出平台边缘多少还算站得住（占半宽的比例）。
    public var overhang: CGFloat = 0.6
    /// 积分步长上限（秒）。帧间隔比它大就拆成几步，所以 60 / 120 / 240Hz 下轨迹一致。
    public var maxStep: CGFloat = 1.0 / 240.0
    /// 整个身体飞出屏幕上沿再多这么多才算「被甩出去了」。
    public var topExitMargin: CGFloat = 30
    public init() {}
}

public struct PhysicsWorld: Equatable {
    public var size: CGSize
    /// 单向平台：只在下落、并且这一步里脚底从上往下穿过它时接住。必须包含屏幕底。
    public var ledges: [Ledge]
    /// 天花板（可选）：往上飞时头撞到 `y` 就弹回来；`gap` 这一段横坐标是开口（岛），不挡，照常飞出上沿。
    /// 没有天花板时（默认）飞出上沿一律算 exitedTop。
    public var ceiling: Ceiling?
    public struct Ceiling: Equatable {
        public var y: CGFloat
        public var gap: ClosedRange<CGFloat>?
        public init(y: CGFloat, gap: ClosedRange<CGFloat>?) { self.y = y; self.gap = gap }
    }
    /// 给出了平台的那些窗口的整块矩形：用来认出平台的哪一端是窗口真正的边（坐窗边、跳隔壁窗口要），物理本身不用。
    public var windowFrames: [CGWindowID: CGRect] = [:]
    public init(size: CGSize, ledges: [Ledge], ceiling: Ceiling? = nil) {
        self.size = size; self.ledges = ledges; self.ceiling = ceiling
    }
    public init(_ w: World) {
        self.init(size: w.size, ledges: w.allLedges)
        windowFrames = w.windowFrames
    }

    /// 这条窗口上沿的左 / 右端是不是窗口真正的边（不是被别的窗口挡住切出来的）。
    public func trueEnds(of l: Ledge) -> (left: Bool, right: Bool) {
        guard case .windowTop(let id, _) = l.kind, let f = windowFrames[id] else { return (false, false) }
        return (abs(l.x0 - f.minX) <= 2, abs(l.x1 - f.maxX) <= 2)
    }
}

public struct PalBody: Equatable {
    /// 脚底中点。
    public var pos: CGPoint
    public var vel: CGVector
    public var grounded: Bool
    /// 站着的那条边。
    public var ledge: Ledge?
    /// 这次腾空以来已经弹了几下。
    public var bounces: Int

    public init(pos: CGPoint, vel: CGVector = .zero, grounded: Bool = false, ledge: Ledge? = nil, bounces: Int = 0) {
        self.pos = pos; self.vel = vel; self.grounded = grounded; self.ledge = ledge; self.bounces = bounces
    }
    public static func standing(on l: Ledge, x: CGFloat) -> PalBody {
        PalBody(pos: CGPoint(x: x, y: l.y), vel: .zero, grounded: true, ledge: l, bounces: 0)
    }
}

public enum PhysicsEvent: Equatable {
    /// 落地后又弹起来了。
    case bounced(ledge: Ledge, impactSpeed: CGFloat)
    /// 落地站住了。
    case landed(ledge: Ledge, impactSpeed: CGFloat)
    case hitWall(left: Bool, speed: CGFloat)
    /// 头撞到天花板弹回来了（见 PhysicsWorld.ceiling）。
    case hitCeiling(x: CGFloat, speed: CGFloat)
    /// 整个身体飞出了屏幕上沿（调用方应当让它从岛里掉回来）。
    case exitedTop(x: CGFloat, vx: CGFloat)
    /// 走出了平台的边，开始往下掉。
    case walkedOff(ledge: Ledge)
}

public enum PalPhysics {

    /// 往前走 dt 秒。站在平台上的身体不动（走路由行为层直接改 pos.x），只检查脚下还有没有平台。
    public static func step(_ body: PalBody, dt: CGFloat, world: PhysicsWorld,
                            params p: PhysicsParams = PhysicsParams()) -> (body: PalBody, events: [PhysicsEvent]) {
        var b = body
        var events: [PhysicsEvent] = []
        var remaining = max(0, dt)
        let foot = p.halfWidth * p.overhang
        while remaining > 1e-9 {
            let h = min(remaining, p.maxStep)
            remaining -= h

            if b.grounded {
                if let l = b.ledge, b.pos.x >= l.x0 - foot, b.pos.x <= l.x1 + foot {
                    b.pos.y = l.y
                    b.vel = .zero
                    continue
                }
                if let l = b.ledge { events.append(.walkedOff(ledge: l)) }
                b.grounded = false
                b.ledge = nil
                b.bounces = 0
            }

            // 半隐式欧拉：先改速度再改位置
            b.vel.dy += p.gravity * h
            b.vel.dx *= max(0, 1 - p.airDrag * h)
            if p.verticalAirDrag > 0 && b.vel.dy > 0 {
                b.vel.dy *= max(0, 1 - p.verticalAirDrag * h)
            }
            if let maxFall = p.maxFallSpeed, b.vel.dy > maxFall {
                b.vel.dy = maxFall
            }
            let sp = (b.vel.dx * b.vel.dx + b.vel.dy * b.vel.dy).squareRoot()
            if sp > p.terminalSpeed {
                let k = p.terminalSpeed / sp
                b.vel.dx *= k; b.vel.dy *= k
            }
            let prevY = b.pos.y
            b.pos.x += b.vel.dx * h
            b.pos.y += b.vel.dy * h

            // 左右墙
            if b.pos.x < p.halfWidth, b.vel.dx < 0 {
                events.append(.hitWall(left: true, speed: -b.vel.dx))
                b.pos.x = p.halfWidth + (p.halfWidth - b.pos.x) * p.wallRestitution
                b.vel.dx = -b.vel.dx * p.wallRestitution
            } else if b.pos.x > world.size.width - p.halfWidth, b.vel.dx > 0 {
                events.append(.hitWall(left: false, speed: b.vel.dx))
                let lim = world.size.width - p.halfWidth
                b.pos.x = lim - (b.pos.x - lim) * p.wallRestitution
                b.vel.dx = -b.vel.dx * p.wallRestitution
            }

            // 天花板：开口以外往上撞到就弹回来
            if let c = world.ceiling, b.vel.dy < 0, b.pos.y - p.height < c.y, !(c.gap?.contains(b.pos.x) ?? false) {
                events.append(.hitCeiling(x: b.pos.x, speed: -b.vel.dy))
                b.pos.y = c.y + p.height + (c.y + p.height - b.pos.y) * p.wallRestitution
                b.vel.dy = -b.vel.dy * p.wallRestitution
            }

            // 单向平台：只在下落时接（地面永远兜底接住，防止从屏幕底边下方松手后无限下坠）
            if b.vel.dy > 0 {
                var hit: Ledge? = nil
                for l in world.ledges where (l.y >= prevY - 0.001 || l.kind == .floor) && l.y <= b.pos.y
                    && b.pos.x >= l.x0 - foot && b.pos.x <= l.x1 + foot {
                    if hit == nil || l.y < hit!.y { hit = l }
                }
                if let l = hit {
                    let impact = b.vel.dy
                    b.pos.y = l.y
                    let rest = p.restitution * pow(p.restitutionDecay, CGFloat(b.bounces))
                    let up = impact * rest
                    if b.bounces < p.maxBounces, up >= p.minBounceSpeed {
                        b.vel.dy = -up
                        b.vel.dx *= p.groundFriction
                        b.bounces += 1
                        events.append(.bounced(ledge: l, impactSpeed: impact))
                    } else {
                        b.vel = .zero
                        b.grounded = true
                        b.ledge = l
                        events.append(.landed(ledge: l, impactSpeed: impact))
                    }
                }
            }

            // 被甩出屏幕上方
            if b.vel.dy < 0, b.pos.y < -(p.topExitMargin) {
                events.append(.exitedTop(x: b.pos.x, vx: b.vel.dx))
                return (b, events)
            }
        }
        return (b, events)
    }

    public struct Trajectory: Equatable {
        public var rest: PalBody
        /// 从开始到站住花了多久。
        public var time: CGFloat
        public var events: [PhysicsEvent]
        /// 飞行中到过的最高点（最小的 y）。
        public var apexY: CGFloat
        public var settled: Bool
    }

    /// 从某个状态一直算到站住（或超时）。被甩出屏幕上方时，按「从岛里掉回来」处理：
    /// 位置回到 `island`，水平速度留一点，往下掉。用来做单测，也可以用来预判落点。
    public static func simulate(_ body: PalBody, world: PhysicsWorld, params p: PhysicsParams = PhysicsParams(),
                                island: CGPoint? = nil, dt: CGFloat = 1.0 / 120.0, maxTime: CGFloat = 12) -> Trajectory {
        var b = body
        var t: CGFloat = 0
        var events: [PhysicsEvent] = []
        var apex = b.pos.y
        while t < maxTime {
            let r = step(b, dt: dt, world: world, params: p)
            b = r.body
            t += dt
            apex = min(apex, b.pos.y)
            for e in r.events {
                events.append(e)
                if case let .exitedTop(_, vx) = e, let island {
                    b = dropFromIsland(island: island, vx: vx)
                }
            }
            if b.grounded { return Trajectory(rest: b, time: t, events: events, apexY: apex, settled: true) }
        }
        return Trajectory(rest: b, time: t, events: events, apexY: apex, settled: false)
    }

    /// 被甩出屏幕上方之后：从岛的位置掉下来的初始状态。
    public static func dropFromIsland(island: CGPoint, vx: CGFloat) -> PalBody {
        PalBody(pos: island, vel: CGVector(dx: max(-220, min(220, vx * 0.15)), dy: 120), grounded: false, ledge: nil, bounces: 0)
    }

    // MARK: 时间线里的抛物线

    /// 从 a 跳到 b、最高点比两者中较高的那个再高 `rise`：返回起跳速度和飞行时间。
    public static func hop(from a: CGPoint, to b: CGPoint, rise: CGFloat, gravity g: CGFloat) -> (v0: CGVector, duration: CGFloat) {
        let apex = min(a.y, b.y) - max(1, rise)
        let tUp = (2 * (a.y - apex) / g).squareRoot()
        let tDown = (2 * (b.y - apex) / g).squareRoot()
        let T = tUp + tDown
        return (CGVector(dx: (b.x - a.x) / T, dy: -g * tUp), T)
    }

    /// 抛物线上 τ 时刻的位置和速度（起点 a，初速 v0）。
    public static func ballistic(from a: CGPoint, v0: CGVector, gravity g: CGFloat, at tau: CGFloat) -> (pos: CGPoint, vel: CGVector) {
        (CGPoint(x: a.x + v0.dx * tau, y: a.y + v0.dy * tau + 0.5 * g * tau * tau),
         CGVector(dx: v0.dx, dy: v0.dy + g * tau))
    }

    // MARK: 松手速度

    /// 由最近一小段时间的指针采样估计松手瞬间的速度（最小二乘直线拟合，比「最后两点相减」抗抖）。
    public static func releaseVelocity(samples: [(t: Double, p: CGPoint)], window: Double = 0.08,
                                       maxSpeed: CGFloat = 4200) -> CGVector {
        guard let last = samples.last else { return .zero }
        let recent = samples.filter { last.t - $0.t <= window }
        guard recent.count >= 2 else { return .zero }
        let n = Double(recent.count)
        let mt = recent.reduce(0) { $0 + $1.t } / n
        let mx = recent.reduce(0) { $0 + Double($1.p.x) } / n
        let my = recent.reduce(0) { $0 + Double($1.p.y) } / n
        var stt = 0.0, stx = 0.0, sty = 0.0
        for s in recent {
            let dt = s.t - mt
            stt += dt * dt
            stx += dt * (Double(s.p.x) - mx)
            sty += dt * (Double(s.p.y) - my)
        }
        guard stt > 1e-9 else { return .zero }
        var v = CGVector(dx: stx / stt, dy: sty / stt)
        let sp = (v.dx * v.dx + v.dy * v.dy).squareRoot()
        if sp > maxSpeed { v.dx *= maxSpeed / sp; v.dy *= maxSpeed / sp }
        return v
    }
}

/// 被拎着走时挂在指针下面晃的那个摆。角度 > 0 表示身体甩向右边。
public struct Pendulum: Equatable {
    public var angle: CGFloat = 0
    public var omega: CGFloat = 0
    public var length: CGFloat = 46
    public var gravity: CGFloat = 2600
    public var damping: CGFloat = 5.5
    public var maxAngle: CGFloat = 1.25
    public init() {}

    /// `pivotAccelX`：悬挂点（指针）的水平加速度，pt/s²。指针往右加速，身体往左甩。
    public mutating func step(pivotAccelX a: CGFloat, dt: CGFloat) {
        var remaining = max(0, dt)
        while remaining > 1e-9 {
            let h = min(remaining, 1.0 / 240.0)
            remaining -= h
            let alpha = -(gravity / length) * sin(angle) - (a / length) * cos(angle) - damping * omega
            omega += alpha * h
            angle += omega * h
            if angle > maxAngle { angle = maxAngle; omega = min(0, omega) }
            if angle < -maxAngle { angle = -maxAngle; omega = max(0, omega) }
        }
    }
}
