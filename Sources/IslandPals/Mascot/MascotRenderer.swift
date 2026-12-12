import SwiftUI
import AppKit
import CoreText

/// 画像素的小工具。两种后端：
/// - gc：SwiftUI Canvas 的 GraphicsContext
/// - cg：CGContext（给 PixelStage 用：不经过 SwiftUI 逐帧更新，直接画进小位图）
struct Painter {
    let gc: GraphicsContext?
    let cg: CGContext?
    /// 只对 cg 后端有用（gc 后端的透明度、变换存在 GraphicsContext 自己身上）。
    var alpha: CGFloat = 1
    var xf: CGAffineTransform = .identity

    init(gc: GraphicsContext) { self.gc = gc; self.cg = nil }
    init(cg: CGContext) { self.gc = nil; self.cg = cg }

    // MARK: 派生画笔（代替直接改 GraphicsContext）

    /// 整支画笔换一个透明度。
    func faded(_ o: Double) -> Painter {
        if let gc { var c = gc; c.opacity = o; return Painter(gc: c) }
        var p = self; p.alpha = CGFloat(max(0, min(1, o))); return p
    }
    func moved(x: CGFloat, y: CGFloat) -> Painter {
        if let gc { var c = gc; c.translateBy(x: x, y: y); return Painter(gc: c) }
        var p = self; p.xf = xf.translatedBy(x: x, y: y); return p
    }
    func rotated(_ radians: Double) -> Painter {
        if let gc { var c = gc; c.rotate(by: .radians(radians)); return Painter(gc: c) }
        var p = self; p.xf = xf.rotated(by: CGFloat(radians)); return p
    }

    @inline(__always)
    private func withCG(_ body: (CGContext) -> Void) {
        guard let cg else { return }
        if xf.isIdentity {
            cg.setAlpha(alpha); body(cg)
        } else {
            cg.saveGState(); cg.concatenate(xf); cg.setAlpha(alpha); body(cg); cg.restoreGState()
        }
    }

    // MARK: 基本图形

    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: Color) {
        if let gc { gc.fill(Path(CGRect(x: x, y: y, width: w + 0.25, height: h + 0.25)), with: .color(c)); return }
        withCG { cg in
            cg.setFillColor(PixelColors.cg(c))
            cg.fill(CGRect(x: x, y: y, width: w + 0.25, height: h + 0.25))
        }
    }
    func rects(_ rs: [CGRect], _ c: Color) {
        guard !rs.isEmpty else { return }
        if let gc { var p = Path(); p.addRects(rs); gc.fill(p, with: .color(c)); return }
        withCG { cg in cg.setFillColor(PixelColors.cg(c)); cg.fill(rs) }
    }
    func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ c: Color) {
        if let gc { gc.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)), with: .color(c)); return }
        withCG { cg in
            cg.setFillColor(PixelColors.cg(c))
            cg.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
        }
    }
    func ring(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ c: Color, _ lw: CGFloat) {
        if let gc { gc.stroke(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)), with: .color(c), lineWidth: lw); return }
        withCG { cg in
            cg.setStrokeColor(PixelColors.cg(c)); cg.setLineWidth(lw)
            cg.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
        }
    }
    /// 圆头折线（对勾这类）。
    func polyline(_ pts: [CGPoint], _ c: Color, _ lw: CGFloat) {
        guard pts.count > 1 else { return }
        if let gc {
            var path = Path(); path.move(to: pts[0]); for q in pts.dropFirst() { path.addLine(to: q) }
            gc.stroke(path, with: .color(c), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)); return
        }
        withCG { cg in
            cg.setStrokeColor(PixelColors.cg(c)); cg.setLineWidth(lw); cg.setLineCap(.round); cg.setLineJoin(.round)
            cg.beginPath(); cg.addLines(between: pts); cg.strokePath()
        }
    }
    func sprite(_ g: PixelGrid, x: CGFloat, y: CGFloat, px: CGFloat, py: CGFloat, opacity: Double = 1) {
        let w = px + 0.25, h = py + 0.25
        if let gc {
            var ctx = gc
            ctx.opacity = opacity
            var paths: [Color: Path] = [:]
            for (r, row) in g.enumerated() {
                let ry = y + CGFloat(r) * py
                for (k, c) in row.enumerated() {
                    if let c {
                        paths[c, default: Path()].addRect(CGRect(x: x + CGFloat(k) * px, y: ry, width: w, height: h))
                    }
                }
            }
            for (c, p) in paths {
                ctx.fill(p, with: .color(c))
            }
            return
        }
        var q = self; q.alpha = CGFloat(max(0, min(1, opacity)))
        q.withCG { cg in
            for (r, row) in g.enumerated() {
                let ry = y + CGFloat(r) * py
                for (k, c) in row.enumerated() {
                    if let c {
                        cg.setFillColor(PixelColors.cg(c))
                        cg.fill(CGRect(x: x + CGFloat(k) * px, y: ry, width: w, height: h))
                    }
                }
            }
        }
    }
    /// 吉祥物本体：用预先烤好的位图（每格 1 像素，最近邻放大），一次 draw 画完。只有 cg 后端走这里。
    func spriteBaked(_ a: AgentKind, _ i: Int, _ g: PixelGrid, x: CGFloat, y: CGFloat, px: CGFloat, py: CGFloat, opacity: Double = 1) {
        guard let cg, let img = SpriteCache.cgImage(a, i, g) else { sprite(g, x: x, y: y, px: px, py: py, opacity: opacity); return }
        let w = CGFloat(g[0].count) * px, h = CGFloat(g.count) * py
        cg.saveGState()
        cg.concatenate(xf)
        cg.setAlpha(CGFloat(max(0, min(1, opacity))))
        cg.interpolationQuality = .none
        cg.translateBy(x: x, y: y + h); cg.scaleBy(x: 1, y: -1) // 画布是 y 朝下的，位图要翻回来
        cg.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        cg.restoreGState()
    }
    func text(_ s: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat, color: Color, weight: Font.Weight = .heavy) {
        if let gc {
            gc.draw(Text(s).font(.system(size: size, weight: weight, design: .rounded)).foregroundColor(color),
                    at: CGPoint(x: x, y: y), anchor: .center)
            return
        }
        guard let cg else { return }
        let line = PixelColors.line(s, size: size, color: color)
        let b = CTLineGetBoundsWithOptions(line, [])
        cg.saveGState()
        cg.concatenate(xf); cg.setAlpha(alpha)
        cg.translateBy(x: x, y: y); cg.scaleBy(x: 1, y: -1)
        cg.textPosition = CGPoint(x: -b.midX, y: -b.midY)
        CTLineDraw(line, cg)
        cg.restoreGState()
    }
    func plus(_ x: CGFloat, _ y: CGFloat, _ p: CGFloat, _ c: Color) {
        rect(x - p, y, 3 * p, p, c); rect(x, y - p, p, 3 * p, c)
    }
}

/// SwiftUI Color → CGColor、文字 → CTLine 的小缓存（只在主线程用）。
enum PixelColors {
    private static var colors: [Color: CGColor] = [:]
    private static var lines: [String: CTLine] = [:]
    static func cg(_ c: Color) -> CGColor {
        if let v = colors[c] { return v }
        if colors.count > 512 { colors.removeAll(keepingCapacity: true) } // 渐隐的颜色每帧一个新值，别让它无限涨
        let v = c.resolve(in: EnvironmentValues()).cgColor
        colors[c] = v
        return v
    }
    static func line(_ s: String, size: CGFloat, color: Color) -> CTLine {
        let key = "\(s)|\(size)|\(color.hashValue)"
        if let l = lines[key] { return l }
        if lines.count > 128 { lines.removeAll(keepingCapacity: true) }
        let base = NSFont.systemFont(ofSize: size, weight: .heavy)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        let attr = NSAttributedString(string: s, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): cg(color)])
        let l = CTLineCreateWithAttributedString(attr)
        lines[key] = l
        return l
    }
}

struct MascotBox { var x: CGFloat; var y: CGFloat; var w: CGFloat; var h: CGFloat }

/// 0~1 的伪随机数（按整数种子固定），给彩纸、星星这些用。
func rnd(_ k: Int, _ salt: Double = 0) -> Double {
    let v = sin(Double(k) * 12.9898 + salt * 78.233) * 43758.5453
    return v - floor(v)
}

enum MascotRenderer {
    static let paper = hex(0xF3EEE3)
    static let ink = hex(0x555555)
    static let green = hex(0x34C759)
    static let red = hex(0xE24B4A)
    static let gold = hex(0xFAC775)
    static let mint = hex(0x7FE3CF)

    // MARK: 吉祥物本身

    @discardableResult
    static func mascot(_ P: Painter, _ a: AgentKind, x: CGFloat, baseY: CGFloat, px: CGFloat, t: Double,
                       seed: Int, walking: Bool, squash: CGFloat = 1, mood: PalMood = .normal,
                       opacity: Double = 1) -> MascotBox {
        let f = Sprites.frames(a)
        var gi = 0
        if walking && a != .antigravity { gi = Int(t * 7) % 2 }
        if fmod(t + Double(seed) * 1.3, 3.2) < 0.13 || mood == .tired || mood == .exhausted { gi = 2 }
        let g = f[gi]
        let py = px * squash, pw = px * (2 - squash)
        let w = CGFloat(g[0].count) * pw, h = CGFloat(g.count) * py
        let x0 = x - (pw - px) * CGFloat(g[0].count) / 2
        if P.cg != nil {
            P.spriteBaked(a, gi, g, x: x0, y: baseY - h, px: pw, py: py, opacity: opacity)
        } else {
            P.sprite(g, x: x0, y: baseY - h, px: pw, py: py, opacity: opacity)
        }
        let box = MascotBox(x: x0, y: baseY - h, w: w, h: h)
        switch mood {
        case .tired:
            let ph = fmod(t, 1.6) / 1.6
            P.rect(box.x + box.w, box.y + px + CGFloat(ph) * 3 * px, px * 0.8, px * 1.4, hex(0x8FC8FF))
        case .exhausted:
            for k in 0..<2 {
                let ph = fmod(t * 0.7 + Double(k) * 0.5, 1)
                P.faded(1 - ph).text("z", box.x + box.w + CGFloat(k) * 2 * px, box.y - CGFloat(ph) * 4 * px + 2 * px,
                                    size: px * (3 + CGFloat(k)), color: .white)
            }
        case .refreshed:
            for k in 0..<3 {
                let an = t * 3 + Double(k) * 2.1
                let on = fmod(t * 2 + Double(k), 1) < 0.6
                if on { P.plus(box.x + box.w / 2 + CGFloat(cos(an)) * (box.w / 2 + 2 * px),
                               box.y + box.h / 2 + CGFloat(sin(an)) * (box.h / 2), px * 0.7, gold) }
            }
        case .normal: break
        }
        return box
    }

    // MARK: 一只吉祥物 + 它此刻在做的事（道具）

    @discardableResult
    static func scene(_ P: Painter, _ a: AgentKind, _ act: Activity, slotX: CGFloat, slotW: CGFloat,
                      baseY by: CGFloat, px p: CGFloat, t: Double, seed: Int, mood: PalMood = .normal,
                      opacity: Double = 1) -> MascotBox {
        let (gw, gh) = Sprites.size(a)
        let mw = CGFloat(gw) * p, mh = CGFloat(gh) * p
        let tt = CGFloat(t), sd = CGFloat(seed)
        var mx = slotX + p
        var walk = false, hop: CGFloat = 0, sq: CGFloat = 1

        switch act {
        case .walk:
            walk = true
            mx = slotX + max(0, slotW - mw - 2 * p) * (0.5 + 0.5 * sin(tt * 1.3 + sd))
        case .ball:
            walk = true; hop -= abs(sin(tt * 4)) * 3 * p
        case .dance:
            mx = slotX + 3 * p + sin(tt * 2.5) * 2 * p; hop -= abs(sin(tt * 5)) * 2.5 * p
        case .waiting:
            hop -= abs(sin(tt * 9)) * 2 * p
        case .typing:
            hop -= CGFloat(Int(t * 8) % 2) * p * 0.5
        case .squish:
            sq = 0.62 + 0.38 * abs(cos(tt * 3))
        case .signature:
            switch a {
            case .claude:   // 横着小碎步
                walk = true
                mx = slotX + max(0, slotW - mw - 2 * p) * (0.5 + 0.5 * sin(tt * 3.2 + sd))
            case .codex:
                hop -= CGFloat(Int(t * 3) % 2) * p
            case .antigravity:
                hop -= abs(sin(tt * 1.6)) * 2 * p
            }
        default: break
        }
        if a == .antigravity { hop += sin(tt * 3 + sd) * p * 0.8 }
        if mood == .exhausted { sq = min(sq, 0.9); hop *= 0.3; walk = false }
        if mood == .refreshed { hop -= abs(sin(tt * 6)) * 1.5 * p }

        let box = mascot(P, a, x: mx, baseY: by + hop, px: p, t: t, seed: seed, walking: walk, squash: sq,
                         mood: mood, opacity: opacity)
        let rx = mx + mw + p
        let top = by - mh * sq + hop

        switch act {
        case .thinking:
            let n = Int(t * 2.5) % 4
            for k in 0..<n { P.rect(rx + CGFloat(k) * 2 * p, top + 4 * p - CGFloat(k) * 2 * p, p, p, .white.opacity(0.85)) }

        case .typing:
            P.rect(rx, by - p, 9 * p, p, hex(0x9A9A96))
            P.rect(rx + p, by - 7 * p, 7 * p, 6 * p, hex(0x3A3B40))
            for k in 0..<3 {
                let l = 1 + (Int(t * 9) + k * 3) % 5
                P.rect(rx + 2 * p, by - 6 * p + CGFloat(k) * 2 * p, CGFloat(l) * p, p, mint)
            }

        case .reading:
            let c = mx + mw / 2
            P.rect(c - 4 * p, by - 5 * p, 4 * p, 4 * p, paper)
            P.rect(c, by - 5 * p, 4 * p, 4 * p, paper)
            P.rect(c - 0.5 * p, by - 5 * p, p, 4 * p, hex(0xB07A55))
            P.rect(c - 3 * p, by - 4 * p, 2 * p, 0.5 * p, hex(0x9B958A))
            P.rect(c + p, by - 4 * p, 2 * p, 0.5 * p, hex(0x9B958A))
            P.rect(c - 3 * p, by - 3 * p, 2 * p, 0.5 * p, hex(0x9B958A))
            let ph = CGFloat(fmod(t, 1.6) / 1.6)
            if ph < 0.35 {
                let fw = 4 * p * (1 - ph / 0.35 * 2)
                P.rect(min(c, c + fw), by - 5.5 * p, abs(fw), 4 * p, .white)
            }

        case .writing:
            P.rect(rx, by - 3 * p, 8 * p, 3 * p, paper)
            let n = Int(t * 6) % 9
            for k in 0..<n { P.rect(rx + 0.5 * p + CGFloat(k) * 0.8 * p, by - 2 * p + (k % 2 == 1 ? 0.5 * p : 0), 0.7 * p, 0.5 * p, ink) }
            let tx = rx + 0.5 * p + CGFloat(n) * 0.8 * p, ty = by - 2 * p
            for k in 0..<5 {
                P.rect(tx + CGFloat(k) * p, ty - CGFloat(k + 1) * p, p, p,
                       k == 0 ? hex(0x333333) : (k == 4 ? hex(0xE88E8E) : hex(0xF2C14E)))
            }

        case .searching:
            let cx = rx + 4 * p + sin(tt * 2.2) * 3 * p
            let cy = by - mh / 2 + sin(tt * 4.4) * 2 * p
            P.circle(cx, cy, 2.5 * p, hex(0x8CC8FF, 0.28))
            P.ring(cx, cy, 2.5 * p, hex(0xCFD8E3), p * 0.8)
            P.rect(cx + 2 * p, cy + 2 * p, p, p, hex(0x8A6A4A))
            P.rect(cx + 3 * p, cy + 3 * p, p, p, hex(0x8A6A4A))

        case .browsing:
            P.rect(rx, by - 8 * p, 10 * p, 8 * p, hex(0x3A3B40))
            P.rect(rx, by - 8 * p, 10 * p, p, hex(0x5D5E66))
            P.rect(rx + 1.5 * p, by - 6 * p, 5 * p, 0.6 * p, hex(0x7A7B85))
            P.rect(rx + 1.5 * p, by - 4.5 * p, 7 * p, 0.6 * p, hex(0x7A7B85))
            P.rect(rx + 1.5 * p, by - 3 * p, 4 * p, 1.2 * p, hex(0x378ADD))
            let targets: [(CGFloat, CGFloat)] = [(2, 6), (7, 4.5), (3, 2.6), (8, 6.5)]
            let cycle = t / 1.3
            let i = Int(cycle) % targets.count, j = (i + 1) % targets.count
            let ph = CGFloat(cycle - floor(cycle))
            let m = min(1, ph / 0.7)
            let ease = m * m * (3 - 2 * m)
            let cx = rx + (targets[i].0 + (targets[j].0 - targets[i].0) * ease) * p
            let cy = by - (targets[i].1 + (targets[j].1 - targets[i].1) * ease) * p
            if ph > 0.7 { P.ring(cx, cy, (ph - 0.7) * 8 * p, .white.opacity(Double(1 - (ph - 0.7) / 0.3)), p * 0.5) }
            for (dy, w) in [(0, 1), (1, 2), (2, 3), (3, 2), (4, 1)] as [(CGFloat, CGFloat)] {
                P.rect(cx, cy + dy * p * 0.6, w * p * 0.6, p * 0.6, .white)
            }

        case .planning:
            P.rect(rx, by - 9 * p, 7 * p, 9 * p, hex(0xB07A55))
            P.rect(rx + 2 * p, by - 9.6 * p, 3 * p, p, hex(0x9A9A96))
            P.rect(rx + p, by - 8 * p, 5 * p, 7 * p, paper)
            let n = Int(t * 1.2) % 4
            for k in 0..<3 {
                let y = by - 7 * p + CGFloat(k) * 2 * p
                P.rect(rx + 1.5 * p, y, p, p, k < n ? green : hex(0x999999))
                P.rect(rx + 3 * p, y + 0.2 * p, 2.4 * p, 0.6 * p, hex(0xB9B2A5))
            }

        case .tinkering:
            let W = P.moved(x: rx + 2 * p, y: by - 2 * p).rotated(Double(sin(tt * 6)) * 0.7)
            W.rect(-0.5 * p, -5 * p, p, 5 * p, hex(0xB4B2A9))
            W.rect(-1.5 * p, -7 * p, 3 * p, 2 * p, hex(0xB4B2A9))
            W.rect(-0.5 * p, -7 * p, p, p, .black)
            if Int(t * 6) % 3 == 0 {
                P.rect(rx + (3 + CGFloat(rnd(Int(t * 6)) * 3)) * p, by - (6 + CGFloat(rnd(Int(t * 6), 1)) * 2) * p, p * 0.7, p * 0.7, gold)
            }

        case .subagent:
            for k in 0..<2 {
                mascot(P, a, x: rx + CGFloat(k) * (mw / 2 + p), baseY: by - abs(sin(tt * 6 + CGFloat(k) * 1.7)) * 2 * p,
                       px: p / 2, t: t + Double(k), seed: seed + k + 1, walking: true, mood: .normal, opacity: opacity)
            }

        case .ball:
            let span = max(0, slotX + slotW - rx - 4 * p)
            let bx = rx + span * abs(sin(tt * 2))
            let bb = by - 2 * p - abs(sin(tt * 5)) * 5 * p
            P.circle(bx + 1.6 * p, bb, 1.6 * p, hex(0xF5F5F5))
            P.rect(bx + 1.1 * p, bb - 0.5 * p, p, p, red)

        case .dance:
            for k in 0..<2 {
                let ph = CGFloat(fmod(t * 0.8 + Double(k) * 0.5, 1))
                let nx = box.x + box.w + CGFloat(k) * 3 * p, ny = box.y + box.h * 0.6 - ph * 6 * p
                let N = P.faded(Double(1 - ph)), col = k == 0 ? gold : hex(0xAFA9EC)
                N.rect(nx, ny, 1.4 * p, p, col)
                N.rect(nx + 0.9 * p, ny - 3 * p, 0.5 * p, 3 * p, col)
                N.rect(nx + 0.9 * p, ny - 3 * p, 1.3 * p, 0.6 * p, col)
            }

        case .signature:
            switch a {
            case .codex:   // 天线发信号
                for k in 0..<2 {
                    let ph = CGFloat(fmod(t * 1.2 + Double(k) * 0.5, 1))
                    P.ring(box.x + box.w / 2, box.y + p * 0.5, 0.5 * p + ph * 4 * p, hex(0x19C37D, Double(1 - ph)), p * 0.5)
                }
            case .antigravity:  // 小星星绕着转
                for k in 0..<3 {
                    let an = t * 2.4 + Double(k) * 2.09
                    P.plus(box.x + box.w / 2 + CGFloat(cos(an)) * (box.w / 2 + 2 * p),
                           box.y + box.h / 2 + CGFloat(sin(an)) * (box.h / 2.6), p * 0.6, k == 1 ? .white : gold)
                }
            case .claude:  // 横着跑，脚下扬起小灰尘
                if Int(t * 7) % 2 == 0 { P.rect(box.x - p, by - p, p, p, hex(0x9A9A96, 0.6)) }
            }

        case .waiting:
            P.circle(rx + 3 * p, top + 3 * p, 3 * p, red)
            P.text("!", rx + 3 * p, top + 3 * p, size: 4.6 * p, color: .white)

        case .dizzy:
            for k in 0..<3 {
                let an = tt * 5 + CGFloat(k) * 2.09
                P.plus(mx + mw / 2 + cos(an) * (mw / 2 + p), top + sin(an) * 1.5 * p, p, gold)
            }

        case .squish, .walk:
            break
        }
        return box
    }

    // MARK: 收起状态里的小提示（完成一步、提交）

    static func pop(_ P: Painter, _ kind: PopKind, x: CGFloat, baseY: CGFloat, px p: CGFloat, age: Double) {
        let ph = CGFloat(min(1, age / 1.5))
        let Q = P.faded(Double(1 - ph * ph))
        let y = baseY - ph * 6 * p
        switch kind {
        case .step:
            Q.rect(x, y - p, p, p, green); Q.rect(x + p, y, p, p, green)
            Q.rect(x + 2 * p, y - p, p, p, green); Q.rect(x + 3 * p, y - 2 * p, p, p, green)
        case .commit:
            Q.circle(x + 2 * p, y - p, 2 * p, gold)
            Q.ring(x + 2 * p, y - p, 1.3 * p, hex(0xBA7517), p * 0.5)
        }
    }

    // MARK: 展开时的大动画

    static func burstScene(_ P: Painter, _ b: Burst, size: CGSize, t: Double, mood: PalMood) {
        let bt = max(0, t - b.start.timeIntervalSinceReferenceDate)
        let p: CGFloat = 4
        let a = b.agent
        let (gw, gh) = Sprites.size(a)
        let mw = CGFloat(gw) * p, mh = CGFloat(gh) * p
        let by = size.height - 8
        let bx: CGFloat = 10

        switch b.kind {
        case .started:
            scene(P, a, .thinking, slotX: bx, slotW: 110, baseY: by, px: p, t: t, seed: 0, mood: mood)
        case .done:
            let hop = -abs(sin(CGFloat(bt) * 5)) * 12
            mascot(P, a, x: bx, baseY: by + hop, px: p, t: t, seed: 0, walking: false)
            let cx = bx + mw + 16, cy = by - mh - 4 + hop
            P.circle(cx, cy, 10, green)
            P.polyline([CGPoint(x: cx - 5, y: cy), CGPoint(x: cx - 1, y: cy + 4), CGPoint(x: cx + 6, y: cy - 5)], .white, 2.6)
            confetti(P, origin: CGPoint(x: bx + mw / 2, y: by - mh), t: bt)

        case .restored, .deleted, .stopped:
            // Minimal fallback if a resource pack is missing or invalid.
            let progress = CGFloat(min(1, bt / 1.5))
            mascot(P, a, x: bx, baseY: by - 6 * sin(progress * .pi), px: p, t: t, seed: 0, walking: false)
            let mark = b.kind == .restored ? "↩" : b.kind == .deleted ? "×" : "■"
            P.text(mark, bx + mw + 20, by - 12 - progress * 15, size: 22, color: b.kind == .restored ? mint : red)
        case .archived:
            let cabX = size.width - 40, cabY = by - 44
            let k = CGFloat(min(1, bt / 1.4))
            let open = bt < 1.6 ? 1 : CGFloat(max(0, 1 - (bt - 1.6) / 0.4))
            P.rect(cabX, cabY, 34, 44, hex(0x6B6B70))
            P.rect(cabX + 3, cabY + 28, 28, 12, hex(0x7C7C80))
            P.rect(cabX + 13, cabY + 33, 8, 2, hex(0xD1D1D6))
            P.rect(cabX - 18 * open, cabY + 7, 34, 14, hex(0x8E8E93))
            P.rect(cabX - 18 * open + 13, cabY + 12, 8, 2, hex(0xD1D1D6))
            let sx = bx + mw + 2
            let boxX = sx + k * (cabX - 18 - sx)
            let boxY = by - 14 - max(0, (k - 0.7) / 0.3) * (by - 14 - (cabY + 5))
            if bt < 1.55 {
                P.rect(boxX, boxY, 16, 14, hex(0xC8955A))
                P.rect(boxX + 6, boxY, 4, 14, hex(0xE6C08F))
            }
            mascot(P, a, x: max(bx, boxX - mw - 2), baseY: by, px: p, t: t, seed: 0, walking: k < 1)
            if bt > 2 { P.text("✓", cabX + 17, cabY - 10, size: 18, color: green) }

        case .waiting:
            scene(P, a, .waiting, slotX: bx, slotW: 110, baseY: by, px: p, t: t, seed: 0, mood: mood)
        case .error:
            scene(P, a, .dizzy, slotX: bx, slotW: 110, baseY: by, px: p, t: t, seed: 0, mood: mood)
        case .compacting:
            scene(P, a, .squish, slotX: bx, slotW: 110, baseY: by, px: p, t: t, seed: 0, mood: mood)

        case .push:
            let hop = -abs(sin(CGFloat(bt) * 7)) * 6
            mascot(P, a, x: bx, baseY: by + hop, px: p, t: t, seed: 0, walking: false)
            let rx = bx + mw + 30
            let lift = bt < 0.6 ? 0 : CGFloat(pow(bt - 0.6, 2)) * 70
            let ry = by - 34 - lift
            rocket(P, x: rx, y: ry, p: 3.4, t: t)
            if lift < 30 {
                for k in 0..<3 {
                    let ph = CGFloat(fmod(bt * 1.5 + Double(k) * 0.33, 1))
                    P.circle(rx + 8 + (CGFloat(k) - 1) * 10 * ph, by - 4 - ph * 4, 3 + ph * 4, hex(0xBBBBBB, Double(0.7 * (1 - ph))))
                }
            }

        case .hello:
            let order: [AgentKind] = [.claude, .codex, .antigravity]
            var x: CGFloat = 4
            for (i, ag) in order.enumerated() {
                let ph = fmod(bt * 1.6 - Double(i) * 0.25, 1.6)
                let hop = ph < 0.5 ? -CGFloat(sin(ph / 0.5 * .pi)) * 12 : 0
                let box = mascot(P, ag, x: x, baseY: by + hop, px: 3, t: t, seed: i, walking: false)
                x += box.w + 8
            }
        }
    }

    static func rocket(_ P: Painter, x: CGFloat, y: CGFloat, p: CGFloat, t: Double) {
        let R = hex(0xE24B4A), W = hex(0xF2F2F0), B = hex(0x378ADD)
        let rows: [String] = ["..R..", ".RRR.", ".WWW.", ".WBW.", ".WWW.", ".WWW.", "RWWWR", "R...R"]
        let g: PixelGrid = rows.map { $0.map { ch in ch == "R" ? R : ch == "W" ? W : ch == "B" ? B : nil } }
        P.sprite(g, x: x, y: y, px: p, py: p)
        let fl = Int(t * 12) % 2 == 0
        P.rect(x + 1.5 * p, y + 8 * p, 2 * p, (fl ? 2.4 : 1.6) * p, hex(0xF2C14E))
        P.rect(x + 2 * p, y + 8 * p, p, (fl ? 1.4 : 2.2) * p, hex(0xEF7A2F))
    }

    static func confetti(_ P: Painter, origin: CGPoint, t: Double) {
        guard t < 2.4 else { return }
        let colors = [hex(0xD97757), mint, gold, hex(0xAFA9EC), hex(0xED93B1)]
        let Q = P.faded(t < 1.8 ? 1 : (2.4 - t) / 0.6)
        var paths = Array(repeating: [CGRect](), count: colors.count)
        for k in 0..<44 {
            let vx = (rnd(k) * 2 - 1) * 110
            let vy = -(90 + rnd(k, 1) * 150)
            let x = origin.x + CGFloat(vx * t)
            let y = origin.y + CGFloat(vy * t + 0.5 * 320 * t * t)
            let s: CGFloat = rnd(k, 2) > 0.5 ? 3 : 2.2
            paths[k % colors.count].append(CGRect(x: x, y: y, width: s, height: s))
        }
        for i in 0..<colors.count {
            Q.rects(paths[i], colors[i])
        }
    }
}

// MARK: - 预先烤好的精灵位图（供 CGContext 后端单次最近邻绘制）

enum SpriteCache {
    private static let lock = NSLock()
    private static var cgImages: [Int: CGImage] = [:]

    static func key(_ a: AgentKind, _ i: Int) -> Int {
        (AgentKind.allCases.firstIndex(of: a) ?? 0) * 16 + i
    }

    /// 每格 1 像素的位图（放大时用最近邻，不糊）。
    static func cgImage(_ a: AgentKind, _ i: Int, _ g: PixelGrid) -> CGImage? {
        let k = key(a, i)
        lock.lock(); defer { lock.unlock() }
        if let c = cgImages[k] { return c }
        let rows = g.count, cols = g[0].count
        var data = [UInt8](repeating: 0, count: rows * cols * 4)
        let env = EnvironmentValues()
        for (r, row) in g.enumerated() {
            for (c, col) in row.enumerated() {
                guard let col else { continue }
                let rc = col.resolve(in: env)
                let o = (r * cols + c) * 4
                let al = max(0, min(1, rc.opacity))
                data[o] = UInt8(max(0, min(255, rc.red * al * 255 + 0.5)))
                data[o + 1] = UInt8(max(0, min(255, rc.green * al * 255 + 0.5)))
                data[o + 2] = UInt8(max(0, min(255, rc.blue * al * 255 + 0.5)))
                data[o + 3] = UInt8(al * 255 + 0.5)
            }
        }
        guard let provider = CGDataProvider(data: Data(data) as CFData),
              let img = CGImage(width: cols, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: cols * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        cgImages[k] = img
        return img
    }
}
