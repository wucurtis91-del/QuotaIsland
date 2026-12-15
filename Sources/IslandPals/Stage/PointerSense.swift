import AppKit
import CoreGraphics

// 鼠标感知：指针在哪、多快、离角色多远、是不是正在靠近；角色的眼睛该往哪边偏；该不该有反应。
//
// 读指针用轮询：舞台开着的时候，每一帧（显示器同步的时钟里）读一次 NSEvent.mouseLocation 和
// NSEvent.pressedMouseButtons。这两个都是不需要任何权限的类属性，一次调用是微秒级的。
// 不用全局事件监听（NSEvent.addGlobalMonitorForEvents 对鼠标移动同样不要权限，但它按事件来、
// 指针不动就没有回调，而角色自己在动的时候「距离」也在变，所以反正每帧都得算一遍）；
// 更不用 CGEventTap（要辅助功能 / 输入监控权限，还会让系统多一个全局事件环节）。
// 下面的状态机本身不碰 AppKit，喂样本就行，所以可以脱离屏幕单测。

public struct PointerSample: Equatable {
    public var t: Double
    /// 舞台坐标。
    public var p: CGPoint
    /// NSEvent.pressedMouseButtons（第 0 位是左键）。
    public var buttons: Int
    public init(t: Double, p: CGPoint, buttons: Int = 0) { self.t = t; self.p = p; self.buttons = buttons }
    public var leftDown: Bool { buttons & 1 != 0 }
}

public enum PointerProbe {
    /// 现在的指针（舞台坐标）。不需要任何权限。
    public static func sample(space: StageSpace, now: Double) -> PointerSample {
        PointerSample(t: now, p: space.fromAppKit(NSEvent.mouseLocation), buttons: NSEvent.pressedMouseButtons)
    }
}

public enum ProximityZone: Int, Comparable {
    case far = 0, aware, near, touching
    public static func < (a: ProximityZone, b: ProximityZone) -> Bool { a.rawValue < b.rawValue }
}

public struct PointerSense: Equatable {
    public struct Config: Equatable {
        /// 进入「注意到了」的距离（指针到角色身体矩形的最近距离）。
        public var awareRadius: CGFloat = 190
        public var nearRadius: CGFloat = 78
        /// 指针压在身上或贴着身体。
        public var touchRadius: CGFloat = 8
        /// 退出一个区要比进入时远这么多倍，免得在边界上来回抖。
        public var hysteresis: CGFloat = 1.2
        /// 速度平滑的时间常数（秒）。
        public var smoothing: Double = 0.05
        /// 眼睛：指针在眼睛正上 / 正下 / 正侧这么近的范围内不偏。
        public var gazeDeadX: CGFloat = 12
        public var gazeDeadY: CGFloat = 20
        /// 超过这个距离就不看了。
        public var gazeRange: CGFloat = 900
        public init() {}
    }

    public var cfg = Config()
    public private(set) var last: PointerSample?
    /// 平滑后的指针速度，pt/s。
    public private(set) var velocity: CGVector = .zero
    /// 平滑后的指针水平加速度，pt/s²（给拎着走的摆用）。
    public private(set) var accelX: CGFloat = 0
    public private(set) var distance: CGFloat = .infinity
    /// 朝角色靠近的速度（> 0 是在靠近），pt/s。
    public private(set) var approachSpeed: CGFloat = 0
    public private(set) var zone: ProximityZone = .far
    public private(set) var previousZone: ProximityZone = .far
    public private(set) var zoneSince: Double = 0
    /// 指针基本没动已经多久了（从这个时刻起）。
    public private(set) var stillSince: Double = 0
    /// 累计走过的路程（诊断用：演示期间用户有没有动过鼠标）。
    public private(set) var traveled: CGFloat = 0

    public init() {}

    public var speed: CGFloat { (velocity.dx * velocity.dx + velocity.dy * velocity.dy).squareRoot() }

    public static func distance(from p: CGPoint, to r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// 喂一个新样本。`pal` 是角色此刻的身体矩形（舞台坐标）。
    public mutating func feed(_ s: PointerSample, pal: CGRect) {
        let d = Self.distance(from: s.p, to: pal)
        if let l = last, s.t > l.t {
            let dt = s.t - l.t
            let raw = CGVector(dx: (s.p.x - l.p.x) / CGFloat(dt), dy: (s.p.y - l.p.y) / CGFloat(dt))
            let k = CGFloat(1 - exp(-dt / cfg.smoothing))
            let prevVX = velocity.dx
            velocity.dx += (raw.dx - velocity.dx) * k
            velocity.dy += (raw.dy - velocity.dy) * k
            let rawAX = (velocity.dx - prevVX) / CGFloat(dt)
            accelX += (rawAX - accelX) * k
            let step = ((s.p.x - l.p.x) * (s.p.x - l.p.x) + (s.p.y - l.p.y) * (s.p.y - l.p.y)).squareRoot()
            traveled += step
            if step > 0.75 { stillSince = s.t }
            if distance.isFinite {
                let rawApproach = (distance - d) / CGFloat(dt)
                approachSpeed += (rawApproach - approachSpeed) * k
            }
        } else {
            stillSince = s.t
            zoneSince = s.t
        }
        distance = d
        last = s

        // 分区（带滞回）
        let enter: [(ProximityZone, CGFloat)] = [(.touching, cfg.touchRadius), (.near, cfg.nearRadius), (.aware, cfg.awareRadius)]
        var z = ProximityZone.far
        for (zz, r) in enter {
            let limit = zone >= zz ? r * cfg.hysteresis : r
            if d <= limit { z = zz; break }
        }
        if z != zone {
            previousZone = zone
            zone = z
            zoneSince = s.t
        }
    }

    /// 眼睛该往哪偏（各 -1 / 0 / 1 格）。`eye` 是两眼之间的那个点。
    public func gaze(from eye: CGPoint) -> (dx: Int, dy: Int) {
        guard let p = last?.p else { return (0, 0) }
        let dx = p.x - eye.x, dy = p.y - eye.y
        if (dx * dx + dy * dy).squareRoot() > cfg.gazeRange { return (0, 0) }
        return (abs(dx) < cfg.gazeDeadX ? 0 : (dx > 0 ? 1 : -1),
                abs(dy) < cfg.gazeDeadY ? 0 : (dy > 0 ? 1 : -1))
    }
}

public enum PointerReaction: Equatable {
    case none
    /// 指针靠过来了：挥挥钳子。
    case wave
    /// 指针冲过来：往后缩（`awayDX` 是往哪边躲，±1）。
    case flinch(awayDX: CGFloat)
    /// 指针走开了：追几步。
    case chase
    /// 指针贴着不动：举钳夹它一下。
    case pinch
}

/// 什么时候该有什么反应。只管决定，不管怎么演。
public struct ReactionPolicy: Equatable {
    public struct Config: Equatable {
        public var waveCooldown: Double = 6
        public var flinchApproachSpeed: CGFloat = 900
        public var flinchDistance: CGFloat = 150
        public var flinchCooldown: Double = 1.2
        public var chaseMinDistance: CGFloat = 90
        public var chaseMaxDistance: CGFloat = 340
        public var chaseCooldown: Double = 3
        /// 贴着不动多久就夹。
        public var pinchDwell: Double = 0.45
        public var pinchCooldown: Double = 3.5
        public init() {}
    }
    public var cfg = Config()
    var lastWave = -Double.infinity
    var lastFlinch = -Double.infinity
    var lastChase = -Double.infinity
    var lastPinch = -Double.infinity
    var lastNear = -Double.infinity

    public init() {}

    /// `busy`：角色正忙（被拎着、在天上、晕着、正在演别的反应）。
    /// `engaged`：你最近 10 秒跟它玩过（见 Courtesy.swift）。没玩过时一律不反应：挥手、躲、追、夹都要你先主动。
    public mutating func decide(sense s: PointerSense, now: Double, palCenterX: CGFloat, busy: Bool,
                                engaged: Bool = true) -> PointerReaction {
        if s.zone >= .near { lastNear = now }
        guard engaged, !busy, let p = s.last else { return .none }
        if p.leftDown { return .none }

        if s.zone == .touching, now - s.stillSince >= cfg.pinchDwell, now - s.zoneSince >= cfg.pinchDwell * 0.5,
           now - lastPinch >= cfg.pinchCooldown {
            lastPinch = now
            return .pinch
        }
        if s.zone >= .aware, s.distance <= cfg.flinchDistance, s.approachSpeed >= cfg.flinchApproachSpeed,
           now - lastFlinch >= cfg.flinchCooldown {
            lastFlinch = now
            return .flinch(awayDX: p.p.x >= palCenterX ? -1 : 1)
        }
        if s.zone == .aware, s.previousZone == .far, now - s.zoneSince < 0.12, s.speed < 700,
           now - lastWave >= cfg.waveCooldown {
            lastWave = now
            return .wave
        }
        if now - lastNear < 1.6, s.zone <= .aware, s.distance >= cfg.chaseMinDistance, s.distance <= cfg.chaseMaxDistance,
           s.approachSpeed < -60, now - lastChase >= cfg.chaseCooldown {
            lastChase = now
            return .chase
        }
        return .none
    }
}
