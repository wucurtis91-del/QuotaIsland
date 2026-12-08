import Foundation
import CoreGraphics

struct ClipCursor {
    var clip: Int32 = -1
    var start: Double = 0
    var tempo: Float = 1
    var path: UInt16 = 0
}

enum ClipPlayer {
    static func state(_ p: CompiledPack, _ c: ClipCursor, now: Double) -> (frame: Int, finished: Bool) {
        let ci = Int(c.clip)
        guard ci >= 0, ci < p.clips.count else { return (0, true) }
        let clip = p.clips[ci]
        let tick = max(0, Int(floor((now - c.start) * 60.0)))
        let r = PackMath.frameIndex(clip, tick: tick, tempo: c.tempo)
        return (r.index, r.finished)
    }

    @discardableResult
    static func draw(_ P: Painter, _ p: CompiledPack, _ c: ClipCursor, now: Double, homeX: CGFloat,
                     baseY: CGFloat, cell: CGFloat, opacity: Double, bodyPose: Int32? = nil) -> MascotBox {
        guard c.clip >= 0, Int(c.clip) < p.clips.count else {
            return MascotBox(x: homeX, y: baseY, w: 0, h: 0)
        }
        let st = state(p, c, now: now)
        return P.packFrame(p, clip: c.clip, frame: st.frame, homeX: homeX, baseY: baseY,
                           cell: cell, opacity: opacity, bodyPose: bodyPose)
    }
}
