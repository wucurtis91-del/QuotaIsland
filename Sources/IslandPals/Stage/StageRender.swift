import AppKit
import QuartzCore

// 往舞台的根图层里画东西：一只角色（一个很小的 CALayer）加几样一次性的小特效（扬尘、爱心、星星、夹一下）。
// 角色每帧只改这一个小图层的位置 / 大小 / 贴图；特效用显式 CAAnimation 交给渲染服务器自己跑，进程里不用每帧管。

final class PalActor {
    let layer = CALayer()
    private var shownLook: PalLook?
    private var shownSprite: BakedStageSprite?
    private(set) var rect = CGRect.null

    init() {
        layer.magnificationFilter = .nearest       // 最近邻放大：点阵永远是硬边
        layer.minificationFilter = .nearest
        layer.contentsGravity = .resize
        layer.allowsEdgeAntialiasing = false
        layer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "transform": NSNull(),
                         "opacity": NSNull(), "anchorPoint": NSNull(), "hidden": NSNull()]
        layer.anchorPoint = .zero
    }

    /// 把一帧摆上去。不旋转时，图层的四条边都落在整数设备像素上。
    func apply(_ f: PalFrame, space: StageSpace) {
        if f.look != shownLook || shownSprite == nil {
            let baked = StageSpriteCache.sprite(for: f.look)
            shownSprite = baked
            shownLook = f.look
            layer.contents = baked?.image
        }
        let bodyR = f.bodyRect(scale: space.scale)
        rect = bodyR
        let lr: CGRect
        if let sp = shownSprite {
            lr = f.layerRect(sprite: sp, scale: space.scale)
        } else {
            lr = bodyR
        }
        let H = space.size.height
        if layer.bounds.size != lr.size { layer.bounds = CGRect(origin: .zero, size: lr.size) }
        if f.rotation == 0 {
            if layer.anchorPoint != .zero { layer.anchorPoint = .zero }
            layer.position = CGPoint(x: lr.minX, y: H - lr.maxY)
            if !CATransform3DIsIdentity(layer.transform) { layer.transform = CATransform3DIdentity }
        } else {
            let pivotX = bodyR.midX
            let pivotY = f.pivotTop ? bodyR.minY : bodyR.midY
            let ax = lr.width > 0 ? (pivotX - lr.minX) / lr.width : 0.5
            let ay = lr.height > 0 ? (lr.maxY - pivotY) / lr.height : (f.pivotTop ? 1.0 : 0.5)
            layer.anchorPoint = CGPoint(x: ax, y: ay)
            layer.position = CGPoint(x: pivotX, y: H - pivotY)
            layer.transform = CATransform3DMakeRotation(f.rotation, 0, 0, 1)
        }
        let o = Float(max(0, min(1, f.opacity)))
        if layer.opacity != o { layer.opacity = o }
    }
}

enum FXKind: Equatable {
    case dust, heart, sparkle, bang, pinch, twinkle
    /// S4 推送：小火箭往上飞一小段散成火花；或者放两三朵小烟花。都不穿菜单栏。
    case rocket
    case fireworks(AgentKind)
    /// S4 提交：一枚金币掉在脚边弹两下。
    case coin
}

final class StageFX {
    private let root: CALayer
    private let space: StageSpace
    private var live: Set<CALayer> = []
    private var stars: CALayer?
    private(set) var emitted = 0

    init(root: CALayer, space: StageSpace) {
        self.root = root
        self.space = space
    }

    private func sprite(_ img: CGImage?, cell: CGFloat) -> CALayer {
        let l = CALayer()
        l.contents = img
        l.magnificationFilter = .nearest
        l.minificationFilter = .nearest
        let c = space.snapCell(cell)
        l.bounds = CGRect(x: 0, y: 0, width: CGFloat(img?.width ?? 1) * c, height: CGFloat(img?.height ?? 1) * c)
        return l
    }

    private func square(_ hex: UInt32, size: CGFloat, alpha: CGFloat = 1) -> CALayer {
        let l = CALayer()
        l.backgroundColor = CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        let s = space.snapCell(size)
        l.bounds = CGRect(x: 0, y: 0, width: s, height: s)
        return l
    }

    /// 从 from 飘到 to 并淡出，然后自己移除。from / to 是舞台坐标。
    private func fly(_ l: CALayer, from: CGPoint, to: CGPoint, duration: Double, fadeFrom: Float = 1, delay: Double = 0,
                     timing: CAMediaTimingFunctionName = .easeOut, holdUntil: Double = 0.45) {
        let a = space.toLayer(space.snap(from)), b = space.toLayer(space.snap(to))
        l.position = b
        l.opacity = 0
        root.addSublayer(l)
        live.insert(l)
        emitted += 1
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: a)
        move.toValue = NSValue(point: b)
        move.timingFunction = CAMediaTimingFunction(name: timing)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [fadeFrom, fadeFrom, 0]
        fade.keyTimes = [0, NSNumber(value: holdUntil), 1]
        let g = CAAnimationGroup()
        g.animations = [move, fade]
        g.duration = duration
        g.beginTime = CACurrentMediaTime() + delay
        g.fillMode = .both
        g.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak l] in
            guard let l else { return }
            l.removeFromSuperlayer()
            self?.live.remove(l)
        }
        l.add(g, forKey: "fly")
        CATransaction.commit()
    }

    /// `at`：舞台坐标。扬尘给脚底，爱心 / 感叹号给头顶，夹一下给指针。
    func emit(_ kind: FXKind, at p: CGPoint, cell: CGFloat = 3) {
        switch kind {
        case .dust:
            let spots: [(CGFloat, CGFloat)] = [(-1, -0.25), (1, -0.25), (-0.55, -0.8), (0.55, -0.8)]
            for (i, s) in spots.enumerated() {
                let l = square(0xC9C7C0, size: cell * (i < 2 ? 1 : 0.67), alpha: 0.85)
                let from = CGPoint(x: p.x + s.0 * cell * 3, y: p.y - cell * 0.5)
                let to = CGPoint(x: p.x + s.0 * cell * 9, y: p.y + s.1 * cell * 5 - cell)
                fly(l, from: from, to: to, duration: 0.34, fadeFrom: 0.85)
            }
        case .heart:
            fly(sprite(PixelImage.heart, cell: cell * 0.67), from: CGPoint(x: p.x, y: p.y - 2),
                to: CGPoint(x: p.x + 3, y: p.y - 26), duration: 0.85)
        case .bang:
            fly(sprite(PixelImage.bang, cell: cell * 0.67), from: CGPoint(x: p.x, y: p.y - 4),
                to: CGPoint(x: p.x, y: p.y - 12), duration: 0.6)
        case .sparkle:
            for k in 0..<10 {
                let an = CGFloat(k) / 10 * 2 * .pi
                let colors: [UInt32] = [0xFAC775, 0x7FE3CF, 0xFFFFFF, 0xED93B1]
                let l = square(colors[k % colors.count], size: cell * 0.67)
                fly(l, from: p, to: CGPoint(x: p.x + cos(an) * 46, y: p.y + sin(an) * 34), duration: 0.6)
            }
        case .twinkle:
            // 一颗小星往上飘（刚重置冒的星、四角星飘过去拖的星点）
            fly(sprite(PixelImage.star, cell: cell * 0.67), from: p, to: CGPoint(x: p.x + 2, y: p.y - 18), duration: 0.7)
        case .pinch:
            let open = sprite(PixelImage.pinchOpen, cell: cell * 0.67)
            fly(open, from: p, to: p, duration: 0.12)
            let shut = sprite(PixelImage.pinchShut, cell: cell * 0.67)
            fly(shut, from: p, to: CGPoint(x: p.x, y: p.y - 2), duration: 0.42, delay: 0.1)
        case .rocket:
            // 从它身边升起一小段（最多 70pt，碰不到菜单栏），到顶散成一圈火花
            let rise = min(70, p.y - space.safeTop - 14)
            guard rise >= 18 else { emit(.sparkle, at: p, cell: cell); return }
            let top = CGPoint(x: p.x, y: p.y - rise)
            for (i, img) in [PropImages.image(.rocket(flame: true)), PropImages.image(.rocket(flame: false))].enumerated() {
                // 两张火焰轮流闪：同一条路线，错开半拍淡入淡出
                let l = sprite(img, cell: cell * 0.67)
                fly(l, from: p, to: top, duration: 0.95, delay: Double(i) * 0.04, timing: .easeIn, holdUntil: 0.92)
            }
            for k in 0..<3 {
                let puff = square(0xC9C7C0, size: cell * 0.67, alpha: 0.8)
                let dx = CGFloat(k - 1) * cell * 2.5
                fly(puff, from: CGPoint(x: p.x + dx, y: p.y + cell * 3), to: CGPoint(x: p.x + dx * 2.2, y: p.y + cell * 4),
                    duration: 0.45, fadeFrom: 0.8, delay: 0.05)
            }
            let colors: [UInt32] = [0xE24B4A, 0xF2F2F0, 0xF2C14E, 0xEF7A2F]
            for k in 0..<10 {
                let an = CGFloat(k) / 10 * 2 * .pi
                let l = square(colors[k % colors.count], size: cell * 0.67)
                fly(l, from: top, to: CGPoint(x: top.x + cos(an) * 20, y: top.y + sin(an) * 16), duration: 0.55, delay: 0.95)
            }
        case .fireworks(let agent):
            // 两三朵小烟花：一颗亮点升上去，散成一圈它家颜色的小方块
            let t = PropImages.tones(agent)
            let shells: [(dx: CGFloat, rise: CGFloat, delay: Double)] = [(-16, 54, 0), (15, 66, 0.35), (0, 44, 0.72)]
            for s in shells {
                let rise = min(s.rise, p.y - space.safeTop - 14)
                guard rise >= 18 else { continue }
                let from = CGPoint(x: p.x + s.dx * 0.3, y: p.y)
                let top = CGPoint(x: p.x + s.dx, y: p.y - rise)
                fly(square(0xFFF1C2, size: cell * 0.67), from: from, to: top, duration: 0.42, delay: s.delay,
                    timing: .easeOut, holdUntil: 0.9)
                let ring: [UInt32] = [t.lit, 0xFAC775, 0xFFFFFF, t.lit]
                for k in 0..<8 {
                    let an = CGFloat(k) / 8 * 2 * .pi + CGFloat(s.delay)
                    let l = square(ring[k % ring.count], size: cell * 0.67)
                    fly(l, from: top, to: CGPoint(x: top.x + cos(an) * 17, y: top.y + sin(an) * 15 + 4),
                        duration: 0.65, delay: s.delay + 0.42)
                }
            }
        case .coin:
            dropCoin(at: p, cell: cell)
        }
    }

    /// 金币从头顶上方掉到脚边，弹两下，淡掉。`p` 是脚底。
    private func dropCoin(at p: CGPoint, cell: CGFloat) {
        let l = sprite(PropImages.image(.coin), cell: cell * 0.67)
        let ground = p.y - l.bounds.height / 2
        let top = max(space.safeTop + 6, ground - 46)
        let ys: [CGFloat] = [top, ground, ground - 9, ground, ground - 3, ground, ground]
        let values = ys.map { NSValue(point: space.toLayer(space.snap(CGPoint(x: p.x, y: $0)))) }
        l.position = values.last!.pointValue
        l.opacity = 0
        root.addSublayer(l)
        live.insert(l)
        emitted += 1
        let move = CAKeyframeAnimation(keyPath: "position")
        move.values = values
        move.keyTimes = [0, 0.3, 0.42, 0.54, 0.62, 0.7, 1]
        move.timingFunctions = [CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .easeOut),
                                CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .easeOut),
                                CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .linear)]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.75, 1]
        let g = CAAnimationGroup()
        g.animations = [move, fade]
        g.duration = 1.5
        g.fillMode = .both
        g.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak l] in
            guard let l else { return }
            l.removeFromSuperlayer()
            self?.live.remove(l)
        }
        l.add(g, forKey: "fly")
        CATransaction.commit()
    }

    /// 晕的时候头顶转的三颗星。`above` 是角色的身体矩形（舞台坐标）；每帧调用来跟住角色，off 时传 nil。
    func setStars(above rect: CGRect?) {
        guard let rect else {
            stars?.removeFromSuperlayer()
            stars = nil
            return
        }
        if stars == nil {
            let c = CALayer()
            c.actions = ["position": NSNull()]
            let path = CGMutablePath()
            path.addEllipse(in: CGRect(x: -18, y: -4, width: 36, height: 8))
            for k in 0..<3 {
                let s = sprite(PixelImage.star, cell: 2)
                let a = CAKeyframeAnimation(keyPath: "position")
                a.path = path
                a.duration = 0.9
                a.repeatCount = .infinity
                a.calculationMode = .paced
                a.timeOffset = 0.3 * Double(k)
                s.add(a, forKey: "orbit")
                c.addSublayer(s)
            }
            root.addSublayer(c)
            stars = c
        }
        stars?.position = space.toLayer(space.snap(CGPoint(x: rect.midX, y: rect.minY - 5)))
    }

    func removeAll() {
        for l in live { l.removeAllAnimations(); l.removeFromSuperlayer() }
        live.removeAll()
        setStars(above: nil)
        sync([])
    }

    private var propLayers: [CALayer] = []
    private var propArts: [PropArt] = []

    /// 每帧对上要画的小道具（额度条、砖、沙漏……）：多的删、少的补、图换了才换。不接点击。
    func sync(_ props: [StageProp]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while propLayers.count > props.count {
            propLayers.removeLast().removeFromSuperlayer()
            propArts.removeLast()
        }
        for (i, p) in props.enumerated() {
            if i >= propLayers.count {
                let l = sprite(PropImages.image(p.art), cell: p.cell)
                l.actions = ["position": NSNull(), "opacity": NSNull(), "contents": NSNull(), "bounds": NSNull()]
                root.addSublayer(l)
                propLayers.append(l)
                propArts.append(p.art)
            } else if propArts[i] != p.art {
                let img = PropImages.image(p.art)
                let c = space.snapCell(p.cell)
                propLayers[i].contents = img
                propLayers[i].bounds = CGRect(x: 0, y: 0, width: CGFloat(img?.width ?? 1) * c, height: CGFloat(img?.height ?? 1) * c)
                propArts[i] = p.art
            }
            propLayers[i].position = space.toLayer(space.snap(p.center))
            propLayers[i].opacity = Float(p.opacity)
        }
        CATransaction.commit()
    }

    var liveCount: Int { live.count + (stars == nil ? 0 : 1) + propLayers.count }
}
