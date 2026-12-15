import CoreGraphics

// 「你不主动碰，它就不挡你」（岛外分镜 v2 的第一条规矩）。三块纯逻辑，可单测：
// - HoverClaim：指针自己移进角色身体、停稳半秒，才算你想摸它。之前命中小窗不出现，点击全落到下面的 App。
// - Engagement：你摸过、拎过、认领过它之后的 10 秒「主动期」。追指针、夹指针、跳起来够、群体手势只在这期间有。
// - YieldPolicy：没主动时，指针朝它过来，它沿平台挪开一个身位（一次接近只让一次）。

/// 指针停在角色身上半秒 = 认领。角色自己走到不动的指针底下不算：要指针「自己移进来」。
struct HoverClaim: Equatable {
    var dwell: Double = 0.5
    /// 停着时允许的手抖。
    var jitter: CGFloat = 5
    /// 认领之后，指针离身体超过这么远才算走开。
    var leaveSlop: CGFloat = 6

    private(set) var claimed = false
    /// 指针是自己移进身体的（不是角色走到指针底下）。
    private(set) var entered = false
    private var inside = false
    private var anchor: CGPoint?
    private var since = 0.0
    private var lastPointer: CGPoint?

    /// 喂一帧。`distance` 是指针到身体矩形的距离（在里面为 0）。返回这一帧是不是刚认领。
    @discardableResult
    mutating func feed(_ p: PointerSample, distance: CGFloat) -> Bool {
        let moved = lastPointer.map { hypot($0.x - p.p.x, $0.y - p.p.y) > 0.5 } ?? false
        lastPointer = p.p
        let nowInside = distance <= 1
        defer { inside = nowInside }
        guard nowInside else {
            entered = false
            anchor = nil
            if claimed, distance > leaveSlop { claimed = false }
            return false
        }
        if !inside { entered = moved }
        guard p.buttons == 0 else { anchor = nil; return false }
        guard entered, !claimed else { return false }
        if let a = anchor, hypot(a.x - p.p.x, a.y - p.p.y) <= jitter {
            if p.t - since >= dwell {
                claimed = true
                return true
            }
        } else {
            anchor = p.p
            since = p.t
        }
        return false
    }

    /// 指针正停在身上、算数地在等（用来让角色先别走开）。
    var pending: Bool { inside && entered && !claimed }

    /// 让路后你跟了过去、或者从脚本切进自由活动时指针本来就在身上：直接算你自己移进来的。
    mutating func markEntered() { entered = true; inside = true }
    mutating func claimNow() { claimed = true; entered = true; inside = true }
    mutating func reset() { self = HoverClaim(dwell: dwell, jitter: jitter, leaveSlop: leaveSlop) }
}

/// 主动期：最后一次你明确跟它玩之后的 10 秒。
struct Engagement: Equatable {
    static let window: Double = 10
    private(set) var until = -Double.infinity
    func active(at now: Double) -> Bool { now < until }
    mutating func touch(_ now: Double) { until = max(until, now + Self.window) }
}

/// 没主动时给指针让路。只决定往哪边让，不管怎么演。
struct YieldPolicy: Equatable {
    var minDistance: CGFloat = 4
    var maxDistance: CGFloat = 42
    /// 指针自己朝角色走的速度（速度在「指针→角色中心」方向上的分量）至少这么快。
    var minApproach: CGFloat = 40
    /// 指针甩得太快是路过，只看不躲。
    var maxSpeed: CGFloat = 650
    /// 往前看这么久，看指针会不会碰到身体。
    var lookahead: Double = 0.22
    var cooldown: Double = 2
    /// 指针离开这么远，下一次接近才可以再让。
    var rearmDistance: CGFloat = 90

    private var last = -Double.infinity
    private var spent = false

    /// 返回往哪边让（-1 左、+1 右），不让为 nil。`velocity` 必须是指针自己的速度，不是距离变化率
    /// （否则角色自己朝不动的指针走过去也会被当成指针在靠近）。
    mutating func decide(pointer: PointerSample, velocity: CGVector, distance: CGFloat,
                         body: CGRect, now: Double) -> CGFloat? {
        if distance > rearmDistance { spent = false }
        guard !spent, now - last >= cooldown, pointer.buttons == 0 else { return nil }
        guard distance >= minDistance, distance <= maxDistance else { return nil }
        let speed = hypot(velocity.dx, velocity.dy)
        guard speed <= maxSpeed else { return nil }
        let to = CGVector(dx: body.midX - pointer.p.x, dy: body.midY - pointer.p.y)
        let len = max(1, hypot(to.dx, to.dy))
        let approach = (velocity.dx * to.dx + velocity.dy * to.dy) / len
        guard approach >= minApproach else { return nil }
        let reach = body.insetBy(dx: -6, dy: -6)
        let hits = (1...6).contains { i -> Bool in
            let k = CGFloat(lookahead) * CGFloat(i) / 6
            return reach.contains(CGPoint(x: pointer.p.x + velocity.dx * k, y: pointer.p.y + velocity.dy * k))
        }
        guard hits else { return nil }
        last = now
        spent = true
        // 指针从侧面过来：往远离它的一边让，不横穿它的来路；从上下过来：往它落点的另一边让
        let aheadX = pointer.p.x + velocity.dx * CGFloat(lookahead)
        let refX = (pointer.p.x < body.minX || pointer.p.x > body.maxX) ? pointer.p.x : aheadX
        return refX <= body.midX ? 1 : -1
    }

    var lastYield: Double { last }
}
