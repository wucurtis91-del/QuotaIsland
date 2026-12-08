import CoreGraphics
import Foundation

/// 回岛的那一小段：机器人传送回去，四角星飘回去，螃蟹近处爬回去、远了跳回去。
/// 纯计算：给时间，吐一帧；出岛导演和拖出来的那几只共用。
struct HomingMotion {
    enum Kind { case hop, climb, drift, teleport }

    let agent: AgentKind
    let kind: Kind
    let duration: Double
    let from: CGPoint
    let fromCell: CGFloat
    let target: CGPoint
    let targetCell: CGFloat
    let v0: CGVector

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

        let cell = fromCell + (targetCell - fromCell) * CGFloat(u)
        let pos: CGPoint
        let content: PalContent
        let flipX = target.x < from.x - 1
        let outlined = u < 0.94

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
        }

        return PalFrame(
            pos: pos,
            cell: cell,
            sx: 1, sy: 1,
            look: PalLook(agent: agent, content: content, flipX: flipX, outlined: outlined),
            rotation: 0, pivotTop: false, opacity: 1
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
