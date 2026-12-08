import SwiftUI
import WidgetKit

// 像素条、小伙伴舞台（吉祥物站在自己的额度条上）、成本柱图（线性刻度）、热力图。
// 条和图用 Canvas 画在整数点上（只有吉祥物必须是位图）。

/// 固定尺寸的像素画布（不依赖父级或嵌套 GeometryReader，避免小组件里拿到 0 尺寸）。
struct PixelCanvas: View {
    let width: CGFloat
    let height: CGFloat
    let draw: (inout GraphicsContext) -> Void

    var body: some View {
        let w = max(1, width), h = max(1, height)
        Canvas { gc, _ in
            draw(&gc)
        }
        .frame(width: w, height: h)
    }
}

// MARK: - 分段额度条（也是小伙伴脚下的地面）

/// 一格一格的条。宽 = cells × (cellW + gap) − gap，调用方按这个宽度排版，保证两端对齐。
struct QBar: View {
    let cells: Int
    let value: Double?          // 0...1；nil = 没数据（全灰）
    let color: Color
    var cellW: CGFloat = 4
    var cellH: CGFloat = 4
    var gap: CGFloat = 2
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    static func width(_ cells: Int, cellW: CGFloat = 4, gap: CGFloat = 2) -> CGFloat {
        CGFloat(cells) * (cellW + gap) - gap
    }
    /// 在 avail 宽度里放得下几格。
    static func cells(fitting avail: CGFloat, cellW: CGFloat = 4, gap: CGFloat = 2) -> Int {
        max(1, Int(((avail + gap) / (cellW + gap)).rounded(.down)))
    }

    var body: some View {
        let off = PalsStyle(mode, theme).off
        let n = cells
        let v = max(0, min(1, value ?? 0)) * Double(n)
        var full = Int(v + 0.0001)
        var frac = v - Double(full)
        if value != nil, v > 0, full == 0, frac < 0.35 { frac = 0.35 }   // 还剩一点点：至少看得见
        if frac > 0.97 { full += 1; frac = 0 }
        let fullCells = full, part = frac
        let w = cellW, h = cellH, g = gap
        return ZStack {
            PixelCanvas(width: QBar.width(n, cellW: w, gap: g), height: h) { gc in
                for i in fullCells..<n {
                    gc.fill(Path(CGRect(x: CGFloat(i) * (w + g), y: 0, width: w, height: h)), with: .color(off))
                }
            }
            PixelCanvas(width: QBar.width(n, cellW: w, gap: g), height: h) { gc in
                for i in 0..<min(n, fullCells + 1) {
                    let rect = CGRect(x: CGFloat(i) * (w + g), y: 0, width: w, height: h)
                    if i < fullCells {
                        gc.fill(Path(rect), with: .color(color))
                    } else if part > 0.04 {
                        gc.fill(Path(rect), with: .color(color.opacity(0.18 + 0.72 * part)))
                    }
                }
            }
            .widgetAccentable()
        }
        .frame(width: QBar.width(n, cellW: w, gap: g), height: h)
    }
}

// MARK: - 小伙伴舞台：吉祥物站在额度条左端（条就是地面），右端放读数

struct PalStage<Trailing: View>: View {
    let agent: QAgent
    let cells: Int
    var unit: CGFloat = 3
    var cellH: CGFloat = 6
    var stageHeight: CGFloat = 36
    var showProp: Bool = true
    var compact: Bool = false
    /// 额度条画哪个窗口（默认有效窗口 = 真正卡住它的那个）。
    var window: QWindow? = nil
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let w = window ?? agent.focus
        VStack(alignment: .leading, spacing: 0) {
            // 吉祥物（连同道具、头顶符号）占它自己的宽度，读数拿剩下的宽度，两者不会叠在一起。
            HStack(alignment: .bottom, spacing: 0) {
                // 舞台上方紧挨着名字行：打盹一律只画一个大 Z（两个 Z 的那张 10 格高，飘着的四角星会顶进名字行）。
                PalFigure(agent: agent.id, state: agent.state, unit: unit, showProp: showProp, compact: true)
                trailing()
                    .frame(maxWidth: .infinity, alignment: .bottomTrailing)
                    .padding(.leading, 4)
                    .padding(.bottom, 4)
            }
            .frame(width: QBar.width(cells), height: stageHeight, alignment: .bottomLeading)
            QBar(cells: cells, value: w.percent.map { $0 / 100 }, color: st.bar(agent.id, low: w.low), cellH: cellH)
        }
        .frame(width: QBar.width(cells), alignment: .leading)
    }
}

// MARK: - 柱图（线性刻度）：灰色柱子，今天那根薄荷色（#7CF6D9）；顶端标出最高值，让高度有据可查

struct QColumns: View {
    let values: [Double]        // 旧→新；不够 slots 的靠右；< 0 = 不知道（App 停着的那几天），画成更淡的虚位
    let slots: Int
    var colW: CGFloat = 8
    var pitch: CGFloat = 12
    var height: CGFloat = 48
    var step: CGFloat = 2       // 高度按 2pt 一档取整
    var highlightLast: Bool = true
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    static func width(_ slots: Int, colW: CGFloat = 8, pitch: CGFloat = 12) -> CGFloat {
        max(1, CGFloat(max(1, slots) - 1) * pitch + colW)
    }

    var body: some View {
        let st = PalsStyle(mode, theme)
        let n = max(1, slots)
        let vals = Array(values.suffix(n))
        let top = max(vals.max() ?? 0, 0.000001)      // -1（不知道）不影响最高值
        let offset = n - vals.count
        let h = height, cw = colW, p = pitch, s = step
        let base = st.mono ? Color.white.opacity(0.45) : Color.white.opacity(0.26)
        let peakC = st.mono ? Color.white.opacity(0.72) : Color.white.opacity(0.46)
        let todayC = st.mint
        let off = st.off
        let peakIdx = vals.firstIndex(of: vals.max() ?? -1)
        let totalW = QColumns.width(n, colW: cw, pitch: p)
        return ZStack {
            PixelCanvas(width: totalW, height: h) { gc in
                for i in 0..<n {
                    let x = CGFloat(i) * p
                    guard i >= offset else {
                        gc.fill(Path(CGRect(x: x, y: h - s, width: cw, height: s)), with: .color(off))
                        continue
                    }
                    let v = vals[i - offset]
                    if v < 0 {
                        gc.stroke(Path(CGRect(x: x + 0.5, y: h - s - 1.5, width: cw - 1, height: s + 1)),
                                  with: .color(off.opacity(0.9)), lineWidth: 1)
                        continue
                    }
                    if v <= 0 {
                        gc.fill(Path(CGRect(x: x, y: h - s, width: cw, height: s)), with: .color(off))
                        continue
                    }
                    let last = i == n - 1 && highlightLast
                    if last { continue }
                    let bh = max(s, ((h * CGFloat(v / top)) / s).rounded() * s)
                    let c = (i - offset == peakIdx) ? peakC : base
                    gc.fill(Path(CGRect(x: x, y: h - bh, width: cw, height: bh)), with: .color(c))
                }
            }
            if highlightLast, let lastVal = vals.last, lastVal > 0 {
                let bh = max(s, ((h * CGFloat(lastVal / top)) / s).rounded() * s)
                let x = CGFloat(n - 1) * p
                PixelCanvas(width: totalW, height: h) { gc in
                    gc.fill(Path(CGRect(x: x, y: h - bh, width: cw, height: bh)), with: .color(todayC))
                }
                .widgetAccentable()
            }
        }
        .frame(width: totalW, height: h)
    }
}

// MARK: - 热力图（周为列、星期为行；最右一列是本周，今天的格子描一圈）

struct QHeat: View {
    let days: [QDay]            // 旧→新
    let weeks: Int
    let now: Date
    var cell: CGFloat = 10
    var gap: CGFloat = 2
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    static func width(_ weeks: Int, cell: CGFloat, gap: CGFloat = 2) -> CGFloat {
        CGFloat(weeks) * (cell + gap) - gap
    }
    static func height(cell: CGFloat, gap: CGFloat = 2) -> CGFloat { 7 * (cell + gap) - gap }

    static let alphas: [Double] = [0, 0.30, 0.52, 0.76, 1.0]

    /// 5 档（开方分档，图例写明「少 … 多」）。
    static func level(_ v: Double, top: Double) -> Int {
        guard v > 0, top > 0 else { return 0 }
        let t = sqrt(v / top)
        return t <= 0.25 ? 1 : (t <= 0.5 ? 2 : (t <= 0.75 ? 3 : 4))
    }

    var body: some View {
        let st = PalsStyle(mode, theme)
        let cal = Calendar.current
        // 最后一格永远是此刻的日历日（不是序列的最后一天）：App 停了几天，今天的圈也画在今天。
        let today = cal.startOfDay(for: now)
        let todayRow = (cal.component(.weekday, from: today) - cal.firstWeekday + 7) % 7
        let lastPos = (weeks - 1) * 7 + todayRow
        let top = Double(days.filter(\.known).map(\.tokens).max() ?? 0)
        var levels = [Int](repeating: 0, count: lastPos + 1)
        var known = [Bool](repeating: false, count: lastPos + 1)
        for (k, d) in days.reversed().enumerated() where d.known {
            // 有日期就按日期落格；没有日期（极旧的快照）才按顺序从今天往回排
            let back = d.date.map { cal.dateComponents([.day], from: cal.startOfDay(for: $0), to: today).day ?? k } ?? k
            let pos = lastPos - back
            if pos < 0 || pos > lastPos { continue }
            levels[pos] = QHeat.level(Double(d.tokens), top: top)
            known[pos] = true
        }
        let lv = levels, kn = known
        let hue = st.heatHue
        let empty = Color.white.opacity(st.mono ? 0.24 : 0.07)
        let unknown = Color.white.opacity(st.mono ? 0.10 : 0.03)
        let ring = st.mint
        let c = cell, g = gap
        let totalW = QHeat.width(weeks, cell: c, gap: g)
        let totalH = QHeat.height(cell: c, gap: g)
        return ZStack {
            PixelCanvas(width: totalW, height: totalH) { gc in
                for pos in 0...lastPos {
                    let col = pos / 7, row = pos % 7
                    let rect = CGRect(x: CGFloat(col) * (c + g), y: CGFloat(row) * (c + g), width: c, height: c)
                    if !kn[pos] {
                        gc.fill(Path(rect), with: .color(unknown))
                    } else if lv[pos] == 0 {
                        gc.fill(Path(rect), with: .color(empty))
                    }
                }
            }
            PixelCanvas(width: totalW, height: totalH) { gc in
                for pos in 0...lastPos {
                    let col = pos / 7, row = pos % 7
                    let rect = CGRect(x: CGFloat(col) * (c + g), y: CGFloat(row) * (c + g), width: c, height: c)
                    if kn[pos], lv[pos] > 0 {
                        gc.fill(Path(rect), with: .color(hue.opacity(QHeat.alphas[lv[pos]])))
                    }
                    if pos == lastPos {
                        gc.stroke(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(ring), lineWidth: 1)
                    }
                }
            }
            .widgetAccentable()
        }
        .frame(width: totalW, height: totalH)
    }
}

/// 热力图图例：少 ▫▪▪▪▪ 多。
struct QHeatLegend: View {
    let l: QL
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    var body: some View {
        let st = PalsStyle(mode, theme)
        let hue = st.heatHue
        let empty = Color.white.opacity(st.mono ? 0.24 : 0.07)
        HStack(spacing: 5) {
            QT(l("少", "Less"), QW.label(10), st.faint)
            PixelCanvas(width: 5 * 8 - 2, height: 6) { gc in
                for i in 0..<5 {
                    let rect = CGRect(x: CGFloat(i) * 8, y: 0, width: 6, height: 6)
                    gc.fill(Path(rect), with: .color(i == 0 ? empty : hue.opacity(QHeat.alphas[i])))
                }
            }
            QT(l("多", "More"), QW.label(10), st.faint)
        }
        .fixedSize()
    }
}

/// 热力图上方的月份刻度：哪一列里有某月 1 号，就在那一列上方标月份。
struct QHeatMonths: View {
    let days: [QDay]
    let weeks: Int
    let now: Date
    let pitch: CGFloat
    let en: Bool
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let cal = Calendar.current
        let last = cal.startOfDay(for: now)
        let todayRow = (cal.component(.weekday, from: last) - cal.firstWeekday + 7) % 7
        let lastPos = (weeks - 1) * 7 + todayRow
        let f = DateFormatter()
        f.dateFormat = en ? "MMM" : "M月"
        f.locale = Locale(identifier: en ? "en_US" : "zh_CN")
        var marks: [(Int, String)] = []
        for col in 0..<weeks {
            for row in 0..<7 {
                let pos = col * 7 + row
                if pos > lastPos { break }
                guard let d = cal.date(byAdding: .day, value: -(lastPos - pos), to: last) else { continue }
                if cal.component(.day, from: d) == 1 { marks.append((col, f.string(from: d))) }
            }
        }
        let width = CGFloat(weeks) * pitch - 2
        return ZStack(alignment: .topLeading) {
            ForEach(marks, id: \.0) { m in
                QT(m.1, QW.label(10), st.faint).fixedSize().frame(height: 12)
                    .offset(x: CGFloat(m.0) * pitch)
            }
        }
        .frame(width: width, height: 12, alignment: .topLeading)
    }
}
