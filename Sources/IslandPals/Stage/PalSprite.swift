import AppKit
import CoreGraphics
import Foundation

// 出走舞台的像素精灵渲染与缓存：
// 全部角色点阵与调色板都来自包 04 的动作包（CompiledPack），不再手写点阵。
// 岛外绘制时在烘焙位图时一次性外扩 1 格深色描边（#0B0D12，不透明度 0.85），不每帧重算；
// 出岛第一帧与回岛最后一帧关闭描边（outlined = false），与岛内像素完全重合。

struct StandMetrics: Equatable {
    let w: Int
    let h: Int
    let ax: Int
    let ay: Int
    let visibleH: Int
}

struct BakedStageSprite {
    let image: CGImage
    /// 位图左边缘相对 home 格的格数（x 向右为正）。
    let originX: Int
    /// 位图顶边缘相对地线（y 向上为正）的格数。
    let topY: Int
    let widthCells: Int
    let heightCells: Int
    let metrics: StandMetrics
}

enum PalContent: Hashable {
    /// 站立（或按 mouse.eyes.* 看向鼠标；eyeDX/eyeDY 均为 0 时画 stand 姿势）。
    case stand(eyeDX: Int, eyeDY: Int)
    /// 冻结为 stand 姿势（同帧交接用，不受鼠标影响）。
    case frozenStand
    /// 动作包内某个片段的指定帧。
    case clipFrame(clip: Int32, frame: Int)
}

struct PalLook: Hashable {
    var agent: AgentKind
    var content: PalContent
    var flipX: Bool
    var outlined: Bool

    init(agent: AgentKind = .claude,
         content: PalContent = .stand(eyeDX: 0, eyeDY: 0),
         flipX: Bool = false,
         outlined: Bool = true) {
        self.agent = agent
        self.content = content
        self.flipX = flipX
        self.outlined = outlined
    }
}

enum StageSpriteCache {
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    private static let lock = NSLock()
    private static var cache: [PalLook: BakedStageSprite] = [:]

    // 岛外 1 格描边：#0B0D12，不透明度 0.85（预乘 RGBA）
    private static let outlineA: UInt8 = 217 // round(0.85 * 255)
    private static let outlineR: UInt8 = 9   // (0x0B * 217 + 127) / 255
    private static let outlineG: UInt8 = 11  // (0x0D * 217 + 127) / 255
    private static let outlineB: UInt8 = 15  // (0x12 * 217 + 127) / 255

    static func standMetrics(for agent: AgentKind) -> StandMetrics {
        if let pack = MascotPacks.pack(agent) {
            let sp = pack.poses[Int(pack.stand)]
            return StandMetrics(w: sp.w, h: sp.h, ax: sp.ax, ay: sp.ay, visibleH: pack.standVisibleH)
        }
        let sz = Sprites.size(agent)
        return StandMetrics(w: sz.w, h: sz.h, ax: sz.w / 2, ay: 0, visibleH: sz.h)
    }

    static func standSize(for agent: AgentKind, cell: CGFloat) -> CGSize {
        let m = standMetrics(for: agent)
        return CGSize(width: CGFloat(m.w) * cell, height: CGFloat(m.h) * cell)
    }

    /// 选取指定绑定路径在舞台上的片段下标（优先 stage / any / solo / collapsed 宽变体）。路径不存在返回 nil。
    static func stageClip(for agent: AgentKind, path: String, rotate: Int = 0) -> Int32? {
        guard let pack = MascotPacks.pack(agent), let v = pack.variants(path: path) else { return nil }
        return PackMath.pick(v, in: pack, roomL: 24, roomR: 24,
                             allowed: [.collapsed, .any, .solo, .expanded, .stage], rotate: rotate)
    }

    /// 片段总时长（秒）；路径不存在返回 nil。
    static func clipDuration(for agent: AgentKind, path: String, rotate: Int = 0) -> Double? {
        guard let pack = MascotPacks.pack(agent), let cid = stageClip(for: agent, path: path, rotate: rotate) else { return nil }
        let ticks = pack.clips[Int(cid)].totalTicks
        return ticks > 0 ? Double(ticks) / 60.0 : nil
    }

    /// 根据路径和已播放秒数，算出当前应该展示的 PalContent（路径不存在返回 nil）。
    static func clipContent(for agent: AgentKind, path: String, elapsed: Double, rotate: Int = 0) -> (content: PalContent, finished: Bool)? {
        guard let pack = MascotPacks.pack(agent), let cid = stageClip(for: agent, path: path, rotate: rotate) else { return nil }
        let cursor = ClipCursor(clip: cid, start: 0, tempo: 1.0, path: 0)
        let st = ClipPlayer.state(pack, cursor, now: max(0, elapsed))
        return (.clipFrame(clip: cid, frame: st.frame), st.finished)
    }

    static func sprite(for look: PalLook) -> BakedStageSprite? {
        lock.lock()
        if let existing = cache[look] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        guard let baked = bake(look) else { return nil }

        lock.lock()
        cache[look] = baked
        lock.unlock()
        return baked
    }

    private static func resolveEyePose(_ pack: CompiledPack, dx: Int, dy: Int) -> Int32 {
        if dx == 0 && dy == 0 { return pack.stand }
        if dx != 0 && dy != 0 {
            let key: String
            if dy < 0 {
                key = dx < 0 ? "upLeft" : "upRight"
            } else {
                key = dx < 0 ? "downLeft" : "downRight"
            }
            if let diag = pack.eyes[key] { return diag }
            let hKey = dx < 0 ? "left" : "right"
            return pack.eyes[hKey] ?? pack.eyes["front"] ?? pack.stand
        }
        if dx < 0 { return pack.eyes["left"] ?? pack.stand }
        if dx > 0 { return pack.eyes["right"] ?? pack.stand }
        if dy < 0 { return pack.eyes["up"] ?? pack.stand }
        return pack.eyes["down"] ?? pack.stand
    }

    private static func bake(_ look: PalLook) -> BakedStageSprite? {
        guard let pack = MascotPacks.pack(look.agent) else {
            return bakeFallback(look)
        }
        let sp = pack.poses[Int(pack.stand)]
        let metrics = StandMetrics(w: sp.w, h: sp.h, ax: sp.ax, ay: sp.ay, visibleH: pack.standVisibleH)

        // 收集要合成的图层列表
        var layers: [CLayer] = []
        switch look.content {
        case .frozenStand:
            layers = [CLayer(pose: pack.stand, dx: 0, dy: 0, flipX: false, alpha: 1.0, isBody: true)]
        case .stand(let dx, let dy):
            let pi = resolveEyePose(pack, dx: dx, dy: dy)
            layers = [CLayer(pose: pi, dx: 0, dy: 0, flipX: false, alpha: 1.0, isBody: true)]
        case .clipFrame(let clipIdx, let frameIdx):
            let ci = Int(clipIdx)
            guard ci >= 0, ci < pack.clips.count else {
                layers = [CLayer(pose: pack.stand, dx: 0, dy: 0, flipX: false, alpha: 1.0, isBody: true)]
                break
            }
            let clip = pack.clips[ci]
            let fi = max(0, min(clip.frames.count - 1, frameIdx))
            let f = clip.frames[fi]
            let start = Int(f.firstLayer)
            let end = start + Int(f.layerCount)
            layers = Array(clip.layers[start..<end])
        }

        // 计算覆盖格范围（至少包含 stand 的范围，保证同帧交接时尺寸和锚点一致）
        var minX = -sp.ax
        var maxX = sp.w - 1 - sp.ax
        var minY = -sp.ay
        var maxY = sp.h - 1 - sp.ay

        for layer in layers {
            let pi = Int(layer.pose)
            guard pi >= 0, pi < pack.poses.count else { continue }
            let pose = pack.poses[pi]
            let effFlip = (layer.flipX != look.flipX)
            let effDX = look.flipX ? -Int(layer.dx) : Int(layer.dx)
            let effDY = Int(layer.dy)
            if pose.minOpaqueCol <= pose.maxOpaqueCol {
                let loX = effFlip ? (pose.ax - pose.maxOpaqueCol) + effDX : (pose.minOpaqueCol - pose.ax) + effDX
                let hiX = effFlip ? (pose.ax - pose.minOpaqueCol) + effDX : (pose.maxOpaqueCol - pose.ax) + effDX
                if loX < minX { minX = loX }
                if hiX > maxX { maxX = hiX }
            }
            let loY = -pose.ay + effDY
            let hiY = (pose.h - 1) - pose.ay + effDY
            if loY < minY { minY = loY }
            if hiY > maxY { maxY = hiY }
        }

        let pad = look.outlined ? 1 : 0
        let originX = minX - pad
        let bottomY = minY - pad
        let topY = maxY + 1 + pad
        let w = (maxX - minX + 1) + pad * 2
        let h = (maxY - minY + 1) + pad * 2
        guard w > 0, h > 0 else { return nil }

        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let pal = pack.palette

        for layer in layers {
            let pi = Int(layer.pose)
            guard pi >= 0, pi < pack.poses.count else { continue }
            let pose = pack.poses[pi]
            let effFlip = (layer.flipX != look.flipX)
            let effDX = look.flipX ? -Int(layer.dx) : Int(layer.dx)
            let effDY = Int(layer.dy)
            let layerAlpha = Double(layer.alpha)
            let cells = pose.cells

            for r in 0..<pose.h {
                let cellY = (pose.h - 1 - r) - pose.ay + effDY
                let dstRow = (topY - 1) - cellY
                guard dstRow >= 0, dstRow < h else { continue }
                let srcRowBase = r * pose.w
                let dstRowBase = dstRow * w

                for c in 0..<pose.w {
                    let ci = Int(cells[srcRowBase + c])
                    if ci == 0 { continue }
                    let cellX = (effFlip ? -(c - pose.ax) : (c - pose.ax)) + effDX
                    let dstCol = cellX - originX
                    guard dstCol >= 0, dstCol < w else { continue }

                    let rgba = pal[ci - 1]
                    let sr = Int((rgba >> 24) & 0xFF)
                    let sg = Int((rgba >> 16) & 0xFF)
                    let sb = Int((rgba >> 8) & 0xFF)
                    let saRaw = Int(rgba & 0xFF)
                    let sa = max(0, min(255, Int((Double(saRaw) * layerAlpha).rounded())))
                    if sa == 0 { continue }

                    let o = (dstRowBase + dstCol) * 4
                    let pr = (sr * sa + 127) / 255
                    let pg = (sg * sa + 127) / 255
                    let pb = (sb * sa + 127) / 255

                    if sa == 255 || bytes[o + 3] == 0 {
                        bytes[o] = UInt8(pr)
                        bytes[o + 1] = UInt8(pg)
                        bytes[o + 2] = UInt8(pb)
                        bytes[o + 3] = UInt8(sa)
                    } else {
                        let inv = 255 - sa
                        bytes[o] = UInt8(min(255, pr + (Int(bytes[o]) * inv + 127) / 255))
                        bytes[o + 1] = UInt8(min(255, pg + (Int(bytes[o + 1]) * inv + 127) / 255))
                        bytes[o + 2] = UInt8(min(255, pb + (Int(bytes[o + 2]) * inv + 127) / 255))
                        bytes[o + 3] = UInt8(min(255, sa + (Int(bytes[o + 3]) * inv + 127) / 255))
                    }
                }
            }
        }

        // 岛外统一加 1 格深色描边（按不透明像素四邻域外扩 1 格）
        if look.outlined {
            let srcAlpha = (0..<(w * h)).map { bytes[$0 * 4 + 3] }
            for row in 0..<h {
                let rowBase = row * w
                for col in 0..<w {
                    let idx = rowBase + col
                    if srcAlpha[idx] != 0 { continue }
                    let hit =
                        (col > 0 && srcAlpha[idx - 1] >= 128) ||
                        (col + 1 < w && srcAlpha[idx + 1] >= 128) ||
                        (row > 0 && srcAlpha[idx - w] >= 128) ||
                        (row + 1 < h && srcAlpha[idx + w] >= 128)
                    if hit {
                        let o = idx * 4
                        bytes[o] = outlineR
                        bytes[o + 1] = outlineG
                        bytes[o + 2] = outlineB
                        bytes[o + 3] = outlineA
                    }
                }
            }
        }

        _ = bottomY
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let img = CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return nil
        }

        return BakedStageSprite(
            image: img,
            originX: originX,
            topY: topY,
            widthCells: w,
            heightCells: h,
            metrics: metrics
        )
    }

    /// 极少数动作包未加载时的兜底：从手绘 Sprites 烘焙一张 stand 图。
    private static func bakeFallback(_ look: PalLook) -> BakedStageSprite? {
        let frames = Sprites.frames(look.agent)
        guard let grid = frames.first else { return nil }
        let gh = grid.count
        let gw = grid.first?.count ?? 0
        guard gw > 0, gh > 0 else { return nil }
        let ax = gw / 2
        let pad = look.outlined ? 1 : 0
        let w = gw + pad * 2
        let h = gh + pad * 2
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        for r in 0..<gh {
            for c in 0..<gw {
                guard let col = grid[r][c] else { continue }
                let ns = NSColor(col).usingColorSpace(.sRGB)
                let rr = UInt8(max(0, min(255, Int(((ns?.redComponent ?? 1) * 255).rounded()))))
                let gg = UInt8(max(0, min(255, Int(((ns?.greenComponent ?? 1) * 255).rounded()))))
                let bb = UInt8(max(0, min(255, Int(((ns?.blueComponent ?? 1) * 255).rounded()))))
                let dc = (look.flipX ? (gw - 1 - c) : c) + pad
                let dr = r + pad
                let o = (dr * w + dc) * 4
                bytes[o] = rr; bytes[o + 1] = gg; bytes[o + 2] = bb; bytes[o + 3] = 255
            }
        }
        if look.outlined {
            let srcAlpha = (0..<(w * h)).map { bytes[$0 * 4 + 3] }
            for row in 0..<h {
                for col in 0..<w {
                    let idx = row * w + col
                    if srcAlpha[idx] != 0 { continue }
                    let hit =
                        (col > 0 && srcAlpha[idx - 1] >= 128) ||
                        (col + 1 < w && srcAlpha[idx + 1] >= 128) ||
                        (row > 0 && srcAlpha[idx - w] >= 128) ||
                        (row + 1 < h && srcAlpha[idx + w] >= 128)
                    if hit {
                        let o = idx * 4
                        bytes[o] = outlineR; bytes[o + 1] = outlineG; bytes[o + 2] = outlineB; bytes[o + 3] = outlineA
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let img = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                space: colorSpace, bitmapInfo: bitmapInfo, provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        let m = StandMetrics(w: gw, h: gh, ax: ax, ay: 0, visibleH: gh)
        return BakedStageSprite(image: img, originX: -ax - pad, topY: gh + pad, widthCells: w, heightCells: h, metrics: m)
    }
}

/// 舞台一次性小道具图标（爱心、星星、感叹号、夹一下），供 StageFX 使用。
enum PixelImage {
    static func make(_ grid: [[Character]], palette: [Character: UInt32]) -> CGImage? {
        let h = grid.count, w = grid.first?.count ?? 0
        guard w > 0, h > 0, let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        for (r, row) in grid.enumerated() {
            for (c, ch) in row.enumerated() {
                guard let v = palette[ch] else { continue }
                ctx.setFillColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                                 blue: CGFloat(v & 0xFF) / 255, alpha: 1)
                ctx.fill(CGRect(x: c, y: h - 1 - r, width: 1, height: 1))
            }
        }
        return ctx.makeImage()
    }

    static func make(_ rows: [String], palette: [Character: UInt32]) -> CGImage? {
        make(rows.map { Array($0) }, palette: palette)
    }

    static let fxPalette: [Character: UInt32] = [
        "R": 0xE24B4A, "P": 0xF6AEC0, "G": 0xFAC775, "M": 0x7FE3CF, "W": 0xFFFFFF, "D": 0x9A9A96,
        "H": 0xF09B7D, "O": 0xD97757, "K": 0x161618,
    ]
    static let heart = make([".R.R.", "RPRRR", "RRRRR", ".RRR.", "..R.."], palette: fxPalette)
    static let star = make([".G.", "GWG", ".G."], palette: fxPalette)
    static let bang = make(["R", "R", "R", ".", "R"], palette: fxPalette)
    static let pinchOpen = make(["H.....H", "OO...OO", "H.....H"], palette: fxPalette)
    static let pinchShut = make([".H...H.", "..OWO..", ".H...H."], palette: fxPalette)
}

/// 画一帧需要的全部信息。位置是舞台坐标（左上原点，y 向下）。
struct PalFrame: Equatable {
    /// 脚底中点（对应岛内 stand 的水平中心、groundY）。
    var pos: CGPoint
    /// 一格多少 pt（岛里通常 2，出走时 3）。
    var cell: CGFloat
    /// 挤压 / 拉伸（宽、高各乘多少）。脚底不动。
    var sx: CGFloat
    var sy: CGFloat
    var look: PalLook
    /// 逆时针为正（弧度）。非 0 时像素不再对齐网格（被拎着晃、被甩出去翻滚时才用）。
    var rotation: CGFloat
    /// true：绕头顶中点转（被拎着）；false：绕身体中心转。
    var pivotTop: Bool
    var opacity: CGFloat
    /// 交接帧置 false：沿用岛实测的 cell，不做整像素取整，避免出岛首帧 / 回岛末帧大小跳变。
    var snapCell: Bool

    init(pos: CGPoint, cell: CGFloat = 3, sx: CGFloat = 1, sy: CGFloat = 1, look: PalLook = PalLook(),
         rotation: CGFloat = 0, pivotTop: Bool = false, opacity: CGFloat = 1, snapCell: Bool = true) {
        self.pos = pos; self.cell = cell; self.sx = sx; self.sy = sy; self.look = look
        self.rotation = rotation; self.pivotTop = pivotTop; self.opacity = opacity; self.snapCell = snapCell
    }

    /// 角色本体占的矩形（不含描边和道具外扩），供命中、指针距离、头顶星星使用。
    func bodyRect(scale: CGFloat) -> CGRect {
        let m = StageSpriteCache.standMetrics(for: look.agent)
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        let c = snapCell ? max(1, (cell * scale).rounded()) / scale : cell
        let w = max(1 / scale, snap(CGFloat(m.w) * c * sx))
        let h = max(1 / scale, snap(CGFloat(m.h) * c * sy))
        let bottom = snap(pos.y)
        let x = snap(pos.x - w / 2)
        return CGRect(x: x, y: bottom - h, width: w, height: h)
    }

    /// 整张烘焙位图（含 1 格描边与道具层）占的矩形，确保角色本体格始终落在与 bodyRect 相同的整数设备像素上。
    func layerRect(sprite: BakedStageSprite, scale: CGFloat) -> CGRect {
        let m = sprite.metrics
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        let c = snapCell ? max(1, (cell * scale).rounded()) / scale : cell
        let bodyW = max(1 / scale, snap(CGFloat(m.w) * c * sx))
        let bodyLeft = snap(pos.x - bodyW / 2)
        let baseY = snap(pos.y)
        let cellX = c * sx
        let cellY = c * sy
        let left = snap(bodyLeft + CGFloat(sprite.originX + m.ax) * cellX)
        let top = snap(baseY - CGFloat(sprite.topY - m.ay) * cellY)
        let w = max(1 / scale, snap(CGFloat(sprite.widthCells) * cellX))
        let h = max(1 / scale, snap(CGFloat(sprite.heightCells) * cellY))
        return CGRect(x: left, y: top, width: w, height: h)
    }

    /// 不挤压时的身体尺寸。
    static func bodySize(agent: AgentKind = .claude, cell: CGFloat) -> CGSize {
        StageSpriteCache.standSize(for: agent, cell: cell)
    }
}
