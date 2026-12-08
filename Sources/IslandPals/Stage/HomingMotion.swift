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

    /// 放回岛上：不爬不跳，从手里那一帧（带着晃的角度）减速滑进自己的位子，同时缩到岛上的大小、摆正。
    /// 离得越近越快（0.18–0.34 秒），手一松就像被轻轻放进去。
    /// `speed`：朝岛甩回去的，按甩的速度飞进去（起步就是那个速度，越近越慢），最长 0.55 秒。
    static func settle(from f: PalFrame, target: CGPoint, targetCell: CGFloat, speed: CGFloat? = nil) -> HomingMotion {
        let dist = hypot(target.x - f.pos.x, target.y - f.pos.y)
        // 减速滑行（easeOut 是二次的）起步速度是平均速度的 2 倍：时长 = 2 × 距离 / 甩出速度，起步正好接上手里的速度
        let duration = speed.map { min(0.55, max(0.2, Double(2 * dist / max($0, 1)))) }
            ?? min(0.34, max(0.18, Double(dist / 900)))
        var m = HomingMotion(agent: f.look.agent, kind: .settle, duration: duration,
                             from: f.pos, fromCell: f.cell, target: target, targetCell: targetCell, v0: .zero)
        m.flingSpeed = speed
        m.fromRotation = f.rotation
        m.fromPivotTop = f.pivotTop
        m.fromContent = f.look.content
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
        let outlined = u < 0.94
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
            let e = Ease.easeOut.apply(CGFloat(u))
            pos = CGPoint(x: from.x + (target.x - from.x) * e, y: from.y + (target.y - from.y) * e)
            cell = fromCell + (targetCell - fromCell) * e
            content = (u < 0.3 ? fromContent : nil) ?? .frozenStand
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
