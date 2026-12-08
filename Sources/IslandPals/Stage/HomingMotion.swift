import CoreGraphics
import Foundation

/// 回岛的那一小段：机器人传送回去，四角星飘回去，螃蟹近处爬回去、远了跳回去。
/// 纯计算：给时间，吐一帧；出岛导演和拖出来的那几只共用。
struct HomingMotion {
    /// settle：被放回岛上的那一下，从手里那一帧顺滑地落进自己的位子（见 `settle(from:target:targetCell:)`）。
    enum Kind { case hop, climb, drift, teleport, settle }

    let agent: AgentKind
    let kind: Kind
    let duration: Double
    let from: CGPoint
    let fromCell: CGFloat
    let target: CGPoint
    let targetCell: CGFloat
    let v0: CGVector
    /// settle 用：松手那一帧的倾斜、转轴和姿势，头一小段还保持着，之后摆正成 stand。
    var fromRotation: CGFloat = 0
    var fromPivotTop = false
    var fromContent: PalContent? = nil
    /// 是甩回去的：松手时的速度（pt/s），重算路线时沿用。
    var flingSpeed: CGFloat? = nil
    /// settle 用：临界阻尼弹簧（critically damped spring）的角频率（1/s）和起步速度（pt/s）。
    var omega: CGFloat = 0
    var startVel: CGVector = .zero
    /// settle 用：目标挪了重算路线之前已经走了多久。缩小、摆正、换姿势按从松手算起的总时间走，重算不重来。
    var ageOffset: Double = 0

    /// 放回岛上：不爬不跳，从手里那一帧（带着晃的角度）滑进自己的位子，同时缩到岛上的大小、摆正。
    /// 走法是临界阻尼弹簧：轻轻放下的从静止慢慢起步、快到时软着陆；甩回去的起步就是甩的速度，越近越慢，不冲过头。
    /// 中途目标挪了（面板收起、岛换位置）用 `retargeted` 接着走，位置和速度都连着，看不出重新起步。
    static let settleOmega: CGFloat = 17
    static func settle(from f: PalFrame, target: CGPoint, targetCell: CGFloat, speed: CGFloat? = nil) -> HomingMotion {
        let dx = target.x - f.pos.x, dy = target.y - f.pos.y
        let dist = hypot(dx, dy)
        var omega = settleOmega
        var v0 = CGVector.zero
        if let sp = speed, dist > 1 {
            // 甩回去的：ω = 速度 / 距离 时正好是一条从甩的速度开始的指数减速，不冲过头；太近就封顶
            omega = min(45, max(settleOmega, sp / dist))
            let v = min(sp, omega * dist)
            v0 = CGVector(dx: dx / dist * v, dy: dy / dist * v)
        }
        var m = HomingMotion(agent: f.look.agent, kind: .settle, duration: 0,
                             from: f.pos, fromCell: f.cell, target: target, targetCell: targetCell, v0: .zero)
        m.flingSpeed = speed
        m.fromRotation = f.rotation
        m.fromPivotTop = f.pivotTop
        m.fromContent = f.look.content
        m.omega = omega
        m.startVel = v0
        m = m.withSettleDuration()
        return m
    }

    /// 走了 `elapsed` 秒后目标换到 `target`：从这一刻的位置和速度接着走（同一根弹簧），姿势和大小按总时间继续。
    func retargeted(elapsed: Double, target newTarget: CGPoint, targetCell newCell: CGFloat) -> HomingMotion {
        let st = springState(at: CGFloat(elapsed))
        var m = HomingMotion(agent: agent, kind: .settle, duration: 0, from: st.pos, fromCell: fromCell,
                             target: newTarget, targetCell: newCell, v0: .zero)
        m.flingSpeed = flingSpeed
        m.fromRotation = fromRotation
        m.fromPivotTop = fromPivotTop
        m.fromContent = fromContent
        m.omega = omega
        m.startVel = st.vel
        m.ageOffset = ageOffset + elapsed
        return m.withSettleDuration()
    }

    /// 弹簧在 t 秒时的位置和速度：x(t) = 目标 + (c1 + c2·t)·e^(−ωt)，c1 = 起点 − 目标，c2 = v0 + ω·c1。
    func springState(at t: CGFloat) -> (pos: CGPoint, vel: CGVector) {
        let k = exp(-omega * t)
        func axis(_ x0: CGFloat, _ x1: CGFloat, _ v: CGFloat) -> (CGFloat, CGFloat) {
            let c1 = x0 - x1, c2 = v + omega * c1
            return (x1 + (c1 + c2 * t) * k, (v - omega * c2 * t) * k)
        }
        let (x, vx) = axis(from.x, target.x, startVel.dx)
        let (y, vy) = axis(from.y, target.y, startVel.dy)
        return (CGPoint(x: x, y: y), CGVector(dx: vx, dy: vy))
    }

    /// 走到离位子不到半个点、几乎停下为止（最短 0.12 秒，最长 1.2 秒）。
    private func withSettleDuration() -> HomingMotion {
        var m = self
        var t: CGFloat = 0
        while t < 1.2 {
            t += 1.0 / 240
            let st = springState(at: t)
            if t >= 0.12, hypot(st.pos.x - target.x, st.pos.y - target.y) < 0.5, hypot(st.vel.dx, st.vel.dy) < 20 { break }
        }
        m = HomingMotion(agent: agent, kind: .settle, duration: Double(t), from: from, fromCell: fromCell,
                         target: target, targetCell: targetCell, v0: .zero)
        m.flingSpeed = flingSpeed
        m.fromRotation = fromRotation
        m.fromPivotTop = fromPivotTop
        m.fromContent = fromContent
        m.omega = omega
        m.startVel = startVel
        m.ageOffset = ageOffset
        return m
    }

    static func plan(agent: AgentKind, from: CGPoint, fromCell: CGFloat, target: CGPoint, targetCell: CGFloat) -> HomingMotion {
        let dist = hypot(target.x - from.x, target.y - from.y)
        let kind: Kind
        let duration: Double
        var v0: CGVector = .zero

        if agent == .codex,
           StageSpriteCache.stageClip(for: .codex, path: "stage.teleportOut") != nil,
           StageSpriteCache.stageClip(for: .codex, path: "stage.teleportIn") != nil {
            kind = .teleport
            let outD = min(0.5, StageSpriteCache.clipDuration(for: .codex, path: "stage.teleportOut") ?? 0.32)
            let inD = min(0.5, StageSpriteCache.clipDuration(for: .codex, path: "stage.teleportIn") ?? 0.32)
            duration = outD + inD
        } else if agent == .antigravity,
                  StageSpriteCache.stageClip(for: .antigravity, path: "stage.drift") != nil {
            kind = .drift
            duration = min(1.4, max(0.55, Double(dist / 260)))
        } else if agent == .claude,
                  dist <= 180,
                  StageSpriteCache.stageClip(for: .claude, path: "stage.climb") != nil {
            kind = .climb
            duration = min(1.1, max(0.45, Double(dist / 160)))
        } else {
            kind = .hop
            let g: CGFloat = (agent == .antigravity) ? 1050 : 2600
            let rise = min(46, max(10, min(from.y, target.y) - 24))
            let hop = PalPhysics.hop(from: from, to: target, rise: rise, gravity: g)
            v0 = hop.v0
            duration = max(0.25, Double(hop.duration))
        }
        return HomingMotion(agent: agent, kind: kind, duration: duration, from: from, fromCell: fromCell,
                            target: target, targetCell: targetCell, v0: v0)
    }

    /// 走到 `elapsed` 秒时的一帧；到头了返回 nil（这时画 `finalFrame`）。
    func frame(elapsed: Double) -> PalFrame? {
        let u = min(1.0, max(0.0, elapsed / max(0.001, duration)))
        guard u < 1.0 else { return nil }

        var cell = fromCell + (targetCell - fromCell) * CGFloat(u)
        let pos: CGPoint
        let content: PalContent
        var flipX = target.x < from.x - 1
        let outlined = kind == .settle
            ? (1 - (1 + omega * CGFloat(ageOffset + elapsed)) * exp(-omega * CGFloat(ageOffset + elapsed))) < 0.97
            : u < 0.94
        var rotation: CGFloat = 0
        var pivotTop = false

        switch kind {
        case .teleport:
            if u < 0.45 {
                pos = from
                content = StageSpriteCache.clipContent(for: agent, path: "stage.teleportOut", elapsed: elapsed)?.content ?? .stand(eyeDX: 0, eyeDY: 0)
            } else {
                pos = target
                let tIn = max(0, elapsed - duration * 0.45)
                content = StageSpriteCache.clipContent(for: agent, path: "stage.teleportIn", elapsed: tIn)?.content ?? .stand(eyeDX: 0, eyeDY: 0)
            }
        case .climb:
            let e = Ease.easeInOut.apply(CGFloat(u))
            pos = CGPoint(x: from.x + (target.x - from.x) * e, y: from.y + (target.y - from.y) * e)
            content = StageSpriteCache.clipContent(for: agent, path: "stage.climb", elapsed: elapsed)?.content ?? .stand(eyeDX: 0, eyeDY: 0)
        case .drift:
            let e = Ease.easeInOut.apply(CGFloat(u))
            let sway = sin(CGFloat(u) * .pi * 2) * 8 * (1 - e)
            pos = CGPoint(x: from.x + (target.x - from.x) * e + sway, y: from.y + (target.y - from.y) * e)
            content = StageSpriteCache.clipContent(for: agent, path: "stage.drift", elapsed: elapsed)?.content ?? .stand(eyeDX: 0, eyeDY: 0)
        case .hop:
            let g: CGFloat = (agent == .antigravity) ? 1050 : 2600
            let b = PalPhysics.ballistic(from: from, v0: v0, gravity: g, at: CGFloat(elapsed))
            pos = b.pos
            content = StageSpriteCache.clipContent(for: agent, path: "stage.fall", elapsed: elapsed)?.content ?? .stand(eyeDX: 0, eyeDY: 0)
        case .settle:
            pos = springState(at: CGFloat(elapsed)).pos
            // 缩小、摆正、换姿势：按从松手算起的总时间走一条同样的弹簧曲线（0 → 1，起步慢、收尾软）
            let w = omega * CGFloat(ageOffset + elapsed)
            let e = min(1, 1 - (1 + w) * exp(-w))
            cell = fromCell + (targetCell - fromCell) * e
            content = (e < 0.45 ? fromContent : nil) ?? .frozenStand
            flipX = false
            rotation = fromRotation * (1 - e)
            pivotTop = fromPivotTop
        }

        return PalFrame(
            pos: pos,
            cell: cell,
            sx: 1, sy: 1,
            look: PalLook(agent: agent, content: content, flipX: flipX, outlined: outlined),
            rotation: rotation, pivotTop: pivotTop, opacity: 1,
            snapCell: kind != .settle
        )
    }

    /// 回到岛上的最后一帧：去掉岛外描边，用岛上实测的 cell，不取整，和岛内像素对齐。
    var finalFrame: PalFrame {
        PalFrame(
            pos: target,
            cell: targetCell,
            sx: 1, sy: 1,
            look: PalLook(agent: agent, content: .frozenStand, flipX: false, outlined: false),
            rotation: 0, pivotTop: false, opacity: 1, snapCell: false
        )
    }
}
