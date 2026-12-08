import Foundation
import CoreGraphics
import SwiftUI

enum PoseImageCache {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

    private static var packIDs: [ObjectIdentifier?] = [nil, nil, nil]
    private static var slots: [[CGImage?]] = [[], [], []]

    private static func charIndex(_ c: MascotCharacter) -> Int {
        switch c {
        case .crab: return 0
        case .robot: return 1
        case .star: return 2
        }
    }

    static func image(_ p: CompiledPack, _ pose: Int32) -> CGImage? {
        let pi = Int(pose)
        guard pi >= 0, pi < p.poses.count else { return nil }
        let ci = charIndex(p.character)
        let pid = ObjectIdentifier(p)
        if packIDs[ci] != pid || slots[ci].count != p.poses.count {
            packIDs[ci] = pid
            slots[ci] = [CGImage?](repeating: nil, count: p.poses.count)
        }
        if let existing = slots[ci][pi] {
            return existing
        }
        let baked = bake(p, pose: p.poses[pi])
        slots[ci][pi] = baked
        return baked
    }

    private static func bake(_ p: CompiledPack, pose: CPose) -> CGImage? {
        let w = pose.w
        let h = pose.h
        guard w > 0, h > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let pal = p.palette
        let cells = pose.cells
        for i in 0..<cells.count {
            let idx = Int(cells[i])
            if idx == 0 { continue }
            let rgba = pal[idx - 1]
            let r = Int((rgba >> 24) & 0xFF)
            let g = Int((rgba >> 16) & 0xFF)
            let b = Int((rgba >> 8) & 0xFF)
            let a = Int(rgba & 0xFF)
            let o = i * 4
            if a == 255 {
                bytes[o] = UInt8(r)
                bytes[o + 1] = UInt8(g)
                bytes[o + 2] = UInt8(b)
                bytes[o + 3] = 255
            } else if a > 0 {
                bytes[o] = UInt8((r * a + 127) / 255)
                bytes[o + 1] = UInt8((g * a + 127) / 255)
                bytes[o + 2] = UInt8((b * a + 127) / 255)
                bytes[o + 3] = UInt8(a)
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: w * 4,
            space: space,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}

enum PackPainterMath {
    @inline(__always)
    static func poseBox(_ pose: CPose, homeX: CGFloat, baseY: CGFloat, cell: CGFloat,
                        dx: Int = 0, dy: Int = 0, flipX: Bool = false) -> MascotBox {
        let left: CGFloat
        if flipX {
            left = homeX + CGFloat(dx + pose.ax - (pose.w - 1)) * cell
        } else {
            left = homeX + CGFloat(dx - pose.ax) * cell
        }
        let top = baseY - CGFloat(pose.h - pose.ay + dy) * cell
        return MascotBox(x: left, y: top, w: CGFloat(pose.w) * cell, h: CGFloat(pose.h) * cell)
    }
}

extension Painter {
    @discardableResult
    func packFrame(_ p: CompiledPack, clip: Int32, frame: Int, homeX: CGFloat, baseY: CGFloat,
                   cell: CGFloat, opacity: Double, bodyPose: Int32? = nil) -> MascotBox {
        let ci = Int(clip)
        guard ci >= 0, ci < p.clips.count else {
            return MascotBox(x: homeX, y: baseY, w: 0, h: 0)
        }
        let c = p.clips[ci]
        guard frame >= 0, frame < c.frames.count else {
            return MascotBox(x: homeX, y: baseY, w: 0, h: 0)
        }
        let f = c.frames[frame]
        let start = Int(f.firstLayer)
        let end = start + Int(f.layerCount)
        var bodyBox = MascotBox(x: homeX, y: baseY, w: 0, h: 0)

        for li in start..<end {
            let layer = c.layers[li]
            let poseIdx = (layer.isBody && bodyPose != nil) ? bodyPose! : layer.pose
            let pose = p.poses[Int(poseIdx)]
            let box = PackPainterMath.poseBox(
                pose,
                homeX: homeX,
                baseY: baseY,
                cell: cell,
                dx: Int(layer.dx),
                dy: Int(layer.dy),
                flipX: layer.flipX
            )
            if layer.isBody {
                bodyBox = box
            }
            drawPackPose(p, poseIdx: poseIdx, pose: pose, box: box, flipX: layer.flipX,
                         effectiveOpacity: opacity * Double(layer.alpha))
        }
        return bodyBox
    }

    func packPose(_ p: CompiledPack, pose: Int32, homeX: CGFloat, baseY: CGFloat, cell: CGFloat,
                  flipX: Bool, alpha: Double) {
        let pi = Int(pose)
        guard pi >= 0, pi < p.poses.count else { return }
        let cp = p.poses[pi]
        let box = PackPainterMath.poseBox(cp, homeX: homeX, baseY: baseY, cell: cell, dx: 0, dy: 0, flipX: flipX)
        drawPackPose(p, poseIdx: pose, pose: cp, box: box, flipX: flipX, effectiveOpacity: alpha)
    }

    private func drawPackPose(_ p: CompiledPack, poseIdx: Int32, pose: CPose, box: MascotBox,
                              flipX: Bool, effectiveOpacity: Double) {
        if let cg {
            guard let img = PoseImageCache.image(p, poseIdx) else { return }
            let a = max(0, min(1, self.alpha * CGFloat(effectiveOpacity)))
            guard a > 0 else { return }
            cg.saveGState()
            cg.concatenate(xf)
            cg.setAlpha(a)
            cg.interpolationQuality = .none
            if flipX {
                cg.translateBy(x: box.x + box.w, y: box.y + box.h)
                cg.scaleBy(x: -1, y: -1)
            } else {
                cg.translateBy(x: box.x, y: box.y + box.h)
                cg.scaleBy(x: 1, y: -1)
            }
            cg.draw(img, in: CGRect(x: 0, y: 0, width: box.w, height: box.h))
            cg.restoreGState()
            return
        }
        // gc 后端最简回退（当前无可到达调用方）
        if let gc {
            var ctx = gc
            ctx.opacity = max(0, min(1, effectiveOpacity))
            let cw = box.w / CGFloat(pose.w)
            let ch = box.h / CGFloat(pose.h)
            let rw = cw + 0.25
            let rh = ch + 0.25
            let pal = p.palette
            for r in 0..<pose.h {
                let ry = box.y + CGFloat(r) * ch
                let rowBase = r * pose.w
                for c in 0..<pose.w {
                    let ci = Int(pose.cells[rowBase + c])
                    if ci == 0 { continue }
                    let rgba = pal[ci - 1]
                    let col = Color(
                        red: Double((rgba >> 24) & 0xFF) / 255.0,
                        green: Double((rgba >> 16) & 0xFF) / 255.0,
                        blue: Double((rgba >> 8) & 0xFF) / 255.0,
                        opacity: Double(rgba & 0xFF) / 255.0
                    )
                    let drawCol = flipX ? (pose.w - 1 - c) : c
                    ctx.fill(Path(CGRect(x: box.x + CGFloat(drawCol) * cw, y: ry, width: rw, height: rh)), with: .color(col))
                }
            }
        }
    }
}
