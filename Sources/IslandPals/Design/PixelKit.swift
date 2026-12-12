import AppKit
import SwiftUI

// PixelKit：像素语言部件（吉祥物小图、像素块进度条、方格热力图、像素柱、9×9 像素小图标）及共用用量小部件。
// 规则：每个数据部件一个 Canvas；格子对齐到物理像素；点阵与强调色一律从 Sprites.swift / AgentKind 唯一来源读取。

// MARK: - 对齐到物理像素

@inline(__always)
func snap(_ v: CGFloat, _ scale: CGFloat) -> CGFloat {
    (v * scale).rounded() / scale
}

// MARK: - 静态吉祥物小图（直接读 Mascot/Sprites.swift 的站立帧）

struct PixelSprite: View {
    let agent: AgentKind
    var px: CGFloat = 1.5

    var body: some View {
        let g = Sprites.frames(agent)[0]
        let cols = g.first?.count ?? 0
        let w = CGFloat(cols) * px
        let h = CGFloat(g.count) * px
        Canvas(rendersAsynchronously: false) { gc, _ in
            var paths: [Color: Path] = [:]
            for (r, row) in g.enumerated() {
                for (c, col) in row.enumerated() {
                    if let col {
                        paths[col, default: Path()].addRect(
                            CGRect(x: CGFloat(c) * px, y: CGFloat(r) * px, width: px, height: px)
                        )
                    }
                }
            }
            for (c, p) in paths {
                gc.fill(p, with: .color(c))
            }
        }
        .frame(width: w, height: h)
    }
}

// MARK: - 像素块进度条

struct PixelProgress: View, Animatable {
    var value: Double            // 0...1
    var color: Color
    var cell: CGFloat = 5
    var gap: CGFloat = 2
    var height: CGFloat = 7
    @Environment(\.displayScale) private var scale

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { gc, size in
            guard size.width > 0, size.height > 0 else { return }
            let n = max(4, Int(((size.width + gap) / (cell + gap)).rounded(.down)))
            let cw = (size.width - CGFloat(n - 1) * gap) / CGFloat(n)
            let v = max(0, min(1, value))
            let filled = v <= 0 ? 0 : max(1, Int((Double(n) * v).rounded()))
            var on = Path(), off = Path(), shine = Path()
            for i in 0..<n {
                let x0 = snap(CGFloat(i) * (cw + gap), scale)
                let x1 = snap(CGFloat(i) * (cw + gap) + cw, scale)
                let w = max(1, x1 - x0)
                let r = CGRect(x: x0, y: 0, width: w, height: size.height)
                if i < filled {
                    on.addRoundedRect(in: r, cornerSize: CGSize(width: 1, height: 1))
                    if w > 2 && size.height > 2 {
                        shine.addRect(CGRect(x: x0 + 1, y: 1, width: w - 2, height: 1))
                    }
                } else {
                    off.addRoundedRect(in: r, cornerSize: CGSize(width: 1, height: 1))
                }
            }
            gc.fill(off, with: .color(Color.white.opacity(0.10)))
            gc.fill(on, with: .color(color))
            gc.fill(shine, with: .color(Color.white.opacity(0.28)))
        }
        .frame(height: height)
    }
}

// MARK: - 不抢焦点面板专用的悬停坐标追踪（NSTrackingArea，不拦截点击）

struct HoverTracker: NSViewRepresentable {
    var onHover: (CGPoint?, CGSize) -> Void

    final class TrackingView: NSView {
        var onHover: ((CGPoint?, CGSize) -> Void)?
        private var trackingArea: NSTrackingArea?
        private var isInside = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let old = trackingArea {
                removeTrackingArea(old)
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            isInside = true
            emitLocation(from: event)
        }

        override func mouseMoved(with event: NSEvent) {
            emitLocation(from: event)
        }

        override func mouseExited(with event: NSEvent) {
            isInside = false
            onHover?(nil, bounds.size)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil && isInside {
                isInside = false
                let size = bounds.size
                let callback = onHover
                DispatchQueue.main.async {
                    callback?(nil, size)
                }
            }
        }

        private func emitLocation(from event: NSEvent) {
            let size = bounds.size
            guard size.width > 0, size.height > 0 else { return }
            let p = convert(event.locationInWindow, from: nil)
            if bounds.contains(p) {
                isInside = true
                onHover?(p, size)
            } else if isInside {
                isInside = false
                onHover?(nil, size)
            }
        }
    }

    func makeNSView(context: Context) -> TrackingView {
        let v = TrackingView(frame: .zero)
        v.onHover = onHover
        return v
    }

    func updateNSView(_ nsView: TrackingView, context: Context) {
        nsView.onHover = onHover
    }
}

// MARK: - 方格热力图

struct PixelHeatmap: View {
    var values: [Double]
    var color: Color
    var cell: CGFloat = 10
    var gap: CGFloat = 3
    /// 最后一天是周几（0 = 周一 … 6 = 周日），决定最右一列填到第几行。
    var lastWeekday: Int = 6
    var highlightedIndex: Int? = nil
    @Environment(\.displayScale) private var scale

    /// 绘制与命中测试共用的几何布局。
    struct Layout {
        let count: Int
        let lastWeekday: Int
        let cell: CGFloat
        let gap: CGFloat
        let scale: CGFloat
        let cols: Int
        let total: Int
        let pad: Int

        init(count: Int, lastWeekday: Int, cell: CGFloat, gap: CGFloat, scale: CGFloat) {
            self.count = count
            self.lastWeekday = max(0, min(6, lastWeekday))
            self.cell = cell
            self.gap = gap
            self.scale = max(1, scale)
            self.cols = PixelHeatmap.columns(for: count, lastWeekday: self.lastWeekday)
            self.total = self.cols * 7
            self.pad = self.total - count - (6 - self.lastWeekday)
        }

        var size: CGSize {
            CGSize(
                width: PixelHeatmap.width(columns: cols, cell: cell, gap: gap),
                height: 7 * cell + 6 * gap
            )
        }

        func cellRect(col: Int, row: Int) -> CGRect? {
            guard col >= 0, col < cols, row >= 0, row < 7 else { return nil }
            if col == cols - 1 && row > lastWeekday { return nil }
            let x = snap(CGFloat(col) * (cell + gap), scale)
            let y = snap(CGFloat(row) * (cell + gap), scale)
            return CGRect(x: x, y: y, width: cell, height: cell)
        }

        func valueIndex(col: Int, row: Int) -> Int? {
            guard col >= 0, col < cols, row >= 0, row < 7 else { return nil }
            if col == cols - 1 && row > lastWeekday { return nil }
            let idx = col * 7 + row - pad
            guard idx >= 0 && idx < count else { return nil }
            return idx
        }

        func cellRect(forValueIndex idx: Int) -> CGRect? {
            guard idx >= 0 && idx < count else { return nil }
            let i = idx + pad
            guard i >= 0 && i < total else { return nil }
            return cellRect(col: i / 7, row: i % 7)
        }

        /// 左上原点坐标 -> 命中的值索引；格子间缝隙归属最近的有效格子，空白补位格返回 nil。
        func hitIndex(at point: CGPoint) -> Int? {
            let sz = size
            guard count > 0, sz.width > 0, sz.height > 0 else { return nil }
            guard point.x >= 0, point.x <= sz.width, point.y >= 0, point.y <= sz.height else { return nil }
            let step = cell + gap
            guard step > 0 else { return nil }

            let rawCol = min(cols - 1, max(0, Int(floor((point.x + gap * 0.5) / step))))
            let rawRow = min(6, max(0, Int(floor((point.y + gap * 0.5) / step))))

            // 用像素对齐后的实际格子中心在相邻格间精校列、行
            var col = rawCol
            var bestDX = CGFloat.greatestFiniteMagnitude
            for c in max(0, rawCol - 1)...min(cols - 1, rawCol + 1) {
                let cx = snap(CGFloat(c) * step, scale) + cell * 0.5
                let d = abs(point.x - cx)
                if d < bestDX {
                    bestDX = d
                    col = c
                }
            }

            var row = rawRow
            var bestDY = CGFloat.greatestFiniteMagnitude
            for r in max(0, rawRow - 1)...min(6, rawRow + 1) {
                let cy = snap(CGFloat(r) * step, scale) + cell * 0.5
                let d = abs(point.y - cy)
                if d < bestDY {
                    bestDY = d
                    row = r
                }
            }

            // 最右一列今天之后的空白区域不吸附到最后一天或前一列
            if col == cols - 1 && row > lastWeekday { return nil }
            if col == cols - 1 && row == lastWeekday, let rect = cellRect(col: col, row: row), point.y > rect.maxY {
                return nil
            }
            if cols >= 2 && col == cols - 2 && row > lastWeekday, let rect = cellRect(col: col, row: row), point.x > rect.maxX {
                return nil
            }
            return valueIndex(col: col, row: row)
        }
    }

    private static let dayParser: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar.current
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func parseDay(_ day: String) -> Date? {
        dayParser.date(from: day)
    }

    static func weekdayIndex(for date: Date = Date(), calendar: Calendar = .current) -> Int {
        // Calendar.current weekday: 1 = Sunday, 2 = Monday ... 7 = Saturday -> 0 = Monday ... 6 = Sunday
        (calendar.component(.weekday, from: date) + 5) % 7
    }

    /// 从按天序列的最后一天（yyyy-MM-dd）算出周几（0 = 周一 … 6 = 周日）；序列为空时才回退到今天。
    static func lastWeekdayIndex(from daily: [DailyPoint], calendar: Calendar = .current) -> Int {
        if let lastDay = daily.last?.day, let date = dayParser.date(from: lastDay) {
            return weekdayIndex(for: date, calendar: calendar)
        }
        return weekdayIndex(for: Date(), calendar: calendar)
    }

    /// 由完整周数与最后一天的周几反推天数，保证最左列是完整一周且总列数严格等于 weeks。
    static func days(forWeeks weeks: Int, lastWeekday: Int) -> Int {
        7 * max(0, weeks - 1) + lastWeekday + 1
    }

    static func columns(for count: Int, lastWeekday: Int) -> Int {
        max(1, Int((Double(count + (6 - lastWeekday)) / 7).rounded(.up)))
    }

    static func width(columns: Int, cell: CGFloat, gap: CGFloat) -> CGFloat {
        CGFloat(columns) * cell + CGFloat(max(0, columns - 1)) * gap
    }

    /// 统一构建热力图数据和 lastWeekday，保证 seriesValues 与 PixelHeatmap 用同一个 days 和 lastWeekday。
    static func build(from daily: [DailyPoint], mode: UsageChartMode, weeks: Int) -> (values: [Double], lastWeekday: Int) {
        let lastW = lastWeekdayIndex(from: daily)
        let count = days(forWeeks: weeks, lastWeekday: lastW)
        let values = seriesValues(from: daily, mode: mode, days: count, lastWeekday: lastW)
        return (values, lastW)
    }

    /// 按模式（每天 / 每周 / 累计）将按天序列转成热力图格子值。
    static func seriesValues(from daily: [DailyPoint], mode: UsageChartMode, days: Int, lastWeekday: Int? = nil) -> [Double] {
        let raw = Array(daily.suffix(days)).map { Double($0.tokens) }
        let padded: [Double] = raw.count < days ? Array(repeating: 0, count: days - raw.count) + raw : raw
        switch mode {
        case .daily:
            return padded
        case .weekly:
            // 按自然周列（与热力图列对齐）求每周合计，让整列反映当周活跃度。
            let lastW = lastWeekday ?? lastWeekdayIndex(from: daily)
            let cols = columns(for: padded.count, lastWeekday: lastW)
            let total = cols * 7
            let pad = total - padded.count - (6 - lastW)
            var out = padded
            for col in 0..<cols {
                var sum: Double = 0
                var indices: [Int] = []
                for row in 0..<7 {
                    if col == cols - 1 && row > lastW { continue }
                    let idx = col * 7 + row - pad
                    if idx >= 0 && idx < padded.count {
                        sum += padded[idx]
                        indices.append(idx)
                    }
                }
                for idx in indices {
                    out[idx] = sum
                }
            }
            return out
        case .cumulative:
            var running: Double = 0
            return padded.map { v in
                running += v
                return running
            }
        }
    }

    var body: some View {
        let layout = Layout(count: values.count, lastWeekday: lastWeekday, cell: cell, gap: gap, scale: scale)
        let sz = layout.size
        Canvas(rendersAsynchronously: false) { gc, _ in
            let levels: [Double] = [0.30, 0.50, 0.74, 1.0]
            var buckets = [Path](repeating: Path(), count: 5)
            var sparkle = Path()
            let rawPeak = values.max() ?? 0
            let peak = max(rawPeak, 0.0001)
            let peakIndex = rawPeak > 0 ? (values.lastIndex(of: rawPeak) ?? -1) : -1
            for i in 0..<layout.total {
                let col = i / 7
                let row = i % 7
                guard let r = layout.cellRect(col: col, row: row) else { continue }
                let idx = i - layout.pad
                let v = (idx >= 0 && idx < values.count) ? values[idx] / peak : 0
                let b: Int = v <= 0 ? 0 : (v < 0.25 ? 1 : (v < 0.5 ? 2 : (v < 0.8 ? 3 : 4)))
                buckets[b].addRoundedRect(in: r, cornerSize: CGSize(width: 2.5, height: 2.5))
                if v > 0 && idx == peakIndex {
                    sparkle.addRect(CGRect(x: r.minX + 2, y: r.minY + 2, width: 2, height: 2))
                }
            }
            gc.fill(buckets[0], with: .color(Pal.cellEmpty))
            for k in 1...4 {
                gc.fill(buckets[k], with: .color(color.opacity(levels[k - 1])))
            }
            gc.fill(sparkle, with: .color(Color.white.opacity(0.85)))
            if let hi = highlightedIndex, let r = layout.cellRect(forValueIndex: hi) {
                let px = 1 / layout.scale
                let inset = r.insetBy(dx: px * 0.5, dy: px * 0.5)
                let cr = max(0, 2.5 - px * 0.5)
                let outline = Path(roundedRect: inset, cornerSize: CGSize(width: cr, height: cr))
                gc.stroke(outline, with: .color(Color.white.opacity(0.90)), lineWidth: px)
            }
        }
        .frame(width: sz.width, height: sz.height)
    }
}

// MARK: - 像素柱（成本 / Token 迷你柱图）

struct PixelBars: View {
    var values: [Double]
    var accent: Color
    var block: CGFloat = 3
    var blockGap: CGFloat = 1
    var gap: CGFloat = 2
    var sqrtScale: Bool = true
    var highlightedIndex: Int? = nil
    @Environment(\.displayScale) private var scale

    /// 绘制与命中测试共用的几何布局。
    struct Layout {
        let count: Int
        let size: CGSize
        let gap: CGFloat
        let scale: CGFloat
        let columnWidth: CGFloat

        init(count: Int, size: CGSize, gap: CGFloat, scale: CGFloat) {
            self.count = count
            self.size = size
            self.gap = gap
            self.scale = max(1, scale)
            let n = max(1, count)
            self.columnWidth = (size.width - CGFloat(n - 1) * gap) / CGFloat(n)
        }

        func barSpan(at index: Int) -> (x0: CGFloat, width: CGFloat)? {
            guard index >= 0, index < count, size.width > 0, size.height > 0 else { return nil }
            let x0 = snap(CGFloat(index) * (columnWidth + gap), scale)
            let x1 = snap(CGFloat(index) * (columnWidth + gap) + columnWidth, scale)
            return (x0, max(1, x1 - x0))
        }

        /// 左上原点坐标 -> 命中的柱子索引；柱间缝隙归属最近一根柱子。
        func hitIndex(at point: CGPoint) -> Int? {
            guard count > 0, size.width > 0, size.height > 0 else { return nil }
            guard point.x >= 0, point.x <= size.width, point.y >= 0, point.y <= size.height else { return nil }
            let step = columnWidth + gap
            guard step > 0 else { return nil }
            let raw = min(count - 1, max(0, Int(floor((point.x + gap * 0.5) / step))))
            var best = raw
            var bestDist = CGFloat.greatestFiniteMagnitude
            for candidate in max(0, raw - 1)...min(count - 1, raw + 1) {
                if let span = barSpan(at: candidate) {
                    let mid = span.x0 + span.width * 0.5
                    let d = abs(point.x - mid)
                    if d < bestDist {
                        bestDist = d
                        best = candidate
                    }
                }
            }
            return best
        }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { gc, size in
            guard size.width > 0, size.height > 0 else { return }
            let layout = Layout(count: values.count, size: size, gap: gap, scale: scale)
            let n = max(1, values.count)
            let maxBlocks = max(1, Int((size.height + blockGap) / (block + blockGap)))
            let rawPeak = values.max() ?? 0
            let peak = max(rawPeak, 0.0001)
            let peakIndex = rawPeak > 0 ? (values.firstIndex(of: rawPeak) ?? -1) : -1
            var normal = Path(), hot = Path(), today = Path(), floor = Path(), highlighted = Path()
            for (i, v) in values.enumerated() {
                guard let span = layout.barSpan(at: i) else { continue }
                let x0 = span.x0
                let w = span.width
                let ratio = sqrtScale ? (max(0, v) / peak).squareRoot() : max(0, v) / peak
                let blocks = v <= 0 ? 0 : max(1, Int((ratio * Double(maxBlocks)).rounded()))
                let isHighlighted = (highlightedIndex == i)
                if blocks == 0 {
                    let r = CGRect(x: x0, y: size.height - 1, width: w, height: 1)
                    if isHighlighted {
                        highlighted.addRect(r)
                    } else {
                        floor.addRect(r)
                    }
                    continue
                }
                for b in 0..<blocks {
                    let y = size.height - CGFloat(b + 1) * block - CGFloat(b) * blockGap
                    let r = CGRect(x: x0, y: y, width: w, height: block)
                    if isHighlighted {
                        highlighted.addRect(r)
                    } else if i == peakIndex {
                        hot.addRect(r)
                    } else if i == n - 1 {
                        today.addRect(r)
                    } else {
                        normal.addRect(r)
                    }
                }
            }
            gc.fill(floor, with: .color(Color.white.opacity(0.14)))
            gc.fill(normal, with: .color(Color.white.opacity(0.36)))
            gc.fill(today, with: .color(Color.white.opacity(0.92)))
            gc.fill(hot, with: .color(accent))
            if !highlighted.isEmpty {
                gc.fill(highlighted, with: .color(Color.white.opacity(0.95)))
            }
        }
    }
}

// MARK: - 像素小图标（9×9 格）

enum PixelGlyph {
    static let refresh = [
        "..XXXX...",
        ".X....X.X",
        "X......XX",
        "X.....XXX",
        ".........",
        "XXX.....X",
        "XX......X",
        "X.X....X.",
        "...XXXX..",
    ]
    static let pin = [
        "..XXXXX..",
        "...XXX...",
        "...XXX...",
        "...XXX...",
        "..XXXXX..",
        ".XXXXXXX.",
        "....X....",
        "....X....",
        "....X....",
    ]
    static let gear = [
        "....X....",
        ".X.XXX.X.",
        "..XXXXX..",
        ".XX...XX.",
        "XXX...XXX",
        ".XX...XX.",
        "..XXXXX..",
        ".X.XXX.X.",
        "....X....",
    ]
    static let jump = [
        ".........",
        "...XXXXX.",
        ".....XXX.",
        "....X.XX.",
        "...X...X.",
        "..X......",
        ".X.......",
        ".........",
        ".........",
    ]
    static let bang = [
        "...XXX...",
        "...XXX...",
        "...XXX...",
        "...XXX...",
        "...XXX...",
        ".........",
        "...XXX...",
        "...XXX...",
        ".........",
    ]
    static let trash = [
        "...XXX...",
        ".XXXXXXX.",
        ".........",
        "..XXXXX..",
        "..X.X.X..",
        "..X.X.X..",
        "..X.X.X..",
        "..XXXXX..",
        ".........",
    ]
    static let trashOpen = [
        ".XXXXXXX.",
        ".........",
        ".........",
        "..XXXXX..",
        "..X.X.X..",
        "..X.X.X..",
        "..X.X.X..",
        "..XXXXX..",
        ".........",
    ]
    static let close = [
        ".........",
        ".XX...XX.",
        "..XX.XX..",
        "...XXX...",
        "....X....",
        "...XXX...",
        "..XX.XX..",
        ".XX...XX.",
        ".........",
    ]
    static let chevronLeft = [
        ".........",
        ".....XX..",
        "....XX...",
        "...XX....",
        "..XX.....",
        "...XX....",
        "....XX...",
        ".....XX..",
        ".........",
    ]
    static let check = [
        ".........",
        ".........",
        ".......X.",
        "......XX.",
        ".X...XX..",
        ".XX.XX...",
        "..XXX....",
        "...X.....",
        ".........",
    ]
}

struct PixelIcon: View {
    let rows: [String]
    var px: CGFloat = 1.5
    var color: Color = Pal.ink

    var body: some View {
        let cols = rows.first?.count ?? 0
        let w = CGFloat(cols) * px
        let h = CGFloat(rows.count) * px
        Canvas(rendersAsynchronously: false) { gc, _ in
            var p = Path()
            for (r, row) in rows.enumerated() {
                for (c, ch) in row.enumerated() where ch != "." {
                    p.addRect(CGRect(x: CGFloat(c) * px, y: CGFloat(r) * px, width: px, height: px))
                }
            }
            gc.fill(p, with: .color(color))
        }
        .frame(width: w, height: h)
    }
}

// MARK: - 共用数据格式化与用量小部件

enum PalUsageFormat {
    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static func updatedText(_ date: Date?) -> String {
        guard let date else { return L("等待统计…", "Updating…") }
        let hm = timeFmt.string(from: date)
        return L("更新于 \(hm)", "Updated \(hm)")
    }

    static func resetLabel(_ date: Date?) -> String {
        guard let date else { return L("等待刷新", "Pending") }
        let s = Int(date.timeIntervalSinceNow)
        if s <= 0 { return L("即将重置", "Resetting") }
        let d = s / 86400
        let h = (s % 86400) / 3600
        let m = (s % 3600) / 60
        if d > 0 { return L("\(d)天\(h)小时后重置", "Resets in \(d)d \(h)h") }
        if h > 0 { return L("\(h)小时\(m)分后重置", "Resets in \(h)h \(m)m") }
        return L("\(max(1, m))分后重置", "Resets in \(max(1, m))m")
    }

    static func shortReset(_ date: Date?) -> String {
        guard let date else { return "—" }
        let s = Int(date.timeIntervalSinceNow)
        if s <= 0 { return L("重置中", "Now") }
        let d = s / 86400
        let h = (s % 86400) / 3600
        let m = (s % 3600) / 60
        if d > 0 { return L("\(d)天\(h)小时", "\(d)d \(h)h") }
        if h > 0 { return L("\(h)小时\(m)分", "\(h)h \(m)m") }
        return L("\(max(1, m))分", "\(max(1, m))m")
    }

    static func moodLabel(_ mood: PalMood) -> String {
        switch mood {
        case .normal: return L("精神不错", "Feeling good")
        case .tired: return L("有点累了", "Getting tired")
        case .exhausted: return L("快没电了", "Exhausted")
        case .refreshed: return L("刚充完电", "Refreshed")
        }
    }

    static func exactUSD(_ v: Double) -> String {
        if v >= 1000 { return String(format: "$%.0f", v) }
        return String(format: "$%.2f", v)
    }

    /// 把原始模型 ID 格式化成易读短名；认不出来的原样返回。
    static func modelName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        let lower = trimmed.lowercased()

        func isDateToken(_ s: String) -> Bool {
            s.count == 8 && s.allSatisfy(\.isNumber)
        }

        func isNumberToken(_ s: String) -> Bool {
            !s.isEmpty && s.allSatisfy { $0.isNumber || $0 == "." }
        }

        func capitalizeWord(_ s: String) -> String {
            guard let first = s.first else { return s }
            return String(first).uppercased() + s.dropFirst().lowercased()
        }

        if lower.hasPrefix("claude-") {
            var parts = lower.dropFirst("claude-".count)
                .split(separator: "-")
                .map(String.init)
            while let last = parts.last, isDateToken(last) {
                parts.removeLast()
            }
            guard !parts.isEmpty else { return "Claude" }

            // 支持 claude-opus-5-5 / claude-fable-5-2 / claude-haiku-5-5-20261001 以及 claude-3-5-sonnet
            if isNumberToken(parts[0]) {
                let nums = parts.prefix(while: { isNumberToken($0) })
                let rest = parts.dropFirst(nums.count)
                if let family = rest.first {
                    let tail = rest.dropFirst().map(capitalizeWord)
                    var out = [capitalizeWord(family), nums.joined(separator: ".")]
                    out.append(contentsOf: tail)
                    return out.joined(separator: " ")
                }
            } else {
                let family = capitalizeWord(parts[0])
                let rest = Array(parts.dropFirst())
                var out: [String] = [family]
                var numBuf: [String] = []
                for tok in rest {
                    if isNumberToken(tok) {
                        numBuf.append(tok)
                    } else {
                        if !numBuf.isEmpty {
                            out.append(numBuf.joined(separator: "."))
                            numBuf.removeAll()
                        }
                        out.append(capitalizeWord(tok))
                    }
                }
                if !numBuf.isEmpty {
                    out.append(numBuf.joined(separator: "."))
                }
                return out.joined(separator: " ")
            }
        }

        if lower.hasPrefix("gpt-") {
            var parts = lower.dropFirst("gpt-".count)
                .split(separator: "-")
                .map(String.init)
            while let last = parts.last, isDateToken(last) {
                parts.removeLast()
            }
            guard let first = parts.first else { return raw }
            var out = ["GPT-\(first)"]
            for tok in parts.dropFirst() {
                out.append(capitalizeWord(tok))
            }
            return out.joined(separator: " ")
        }

        if lower.hasPrefix("gemini-") {
            var parts = lower.dropFirst("gemini-".count)
                .split(separator: "-")
                .map(String.init)
            while let last = parts.last, isDateToken(last) {
                parts.removeLast()
            }
            guard !parts.isEmpty else { return "Gemini" }
            var out: [String] = ["Gemini"]
            var numBuf: [String] = []
            for tok in parts {
                if isNumberToken(tok) {
                    numBuf.append(tok)
                } else {
                    if !numBuf.isEmpty {
                        out.append(numBuf.joined(separator: "."))
                        numBuf.removeAll()
                    }
                    out.append(capitalizeWord(tok))
                }
            }
            if !numBuf.isEmpty {
                out.append(numBuf.joined(separator: "."))
            }
            return out.joined(separator: " ")
        }

        return raw
    }
}

/// 说明在上、主数字在下。
struct PalStatBlock: View {
    var label: String
    var value: String
    var heroSize: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(Pal.label())
                .foregroundStyle(Pal.ink2)
                .lineLimit(1)
            Text(value)
                .font(Pal.hero(heroSize))
                .foregroundStyle(Pal.ink)
                .tracking(-0.2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 单个大号额度栏（用于单家模式的前两个额度窗口）。
struct PalQuotaColumn: View {
    var quota: AgentQuota
    var accent: Color
    var heroSize: CGFloat = 22

    var body: some View {
        let rem = max(0, min(100, Int(quota.remainingPercent.rounded())))
        let used = max(0, 100 - rem)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(localizeWindow(quota.window))
                    .font(Pal.label())
                    .foregroundStyle(Pal.ink2)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(quota.isAwaitingRefresh ? "" : PalUsageFormat.resetLabel(quota.resetsAt))
                    .font(Pal.micro())
                    .foregroundStyle(Pal.ink3)
                    .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(quota.isAwaitingRefresh ? "—" : "\(rem)%")
                    .font(Pal.hero(heroSize))
                    .foregroundStyle(Pal.ink)
                    .tracking(-0.2)
                Text(quota.isAwaitingRefresh ? L("等待刷新", "Awaiting refresh") : L("剩余", "left"))
                    .font(Pal.label())
                    .foregroundStyle(Pal.ink2)
                Spacer(minLength: 4)
                Text(quota.isAwaitingRefresh ? "" : L("已使用 \(used)%", "Used \(used)%"))
                    .font(Pal.micro().monospacedDigit())
                    .foregroundStyle(Pal.ink3)
                    .lineLimit(1)
            }
            PixelProgress(
                value: quota.isAwaitingRefresh ? 0 : Double(rem) / 100.0,
                color: !quota.isAwaitingRefresh && rem < 20 ? Pal.alert : accent
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(quota.usageHelp)
    }
}

/// 紧凑额度行（用于「全部」筛选或单家超过两个窗口时的其余窗口）。
struct PalCompactQuotaRow: View {
    var quota: AgentQuota
    var showAgentSprite: Bool = true
    // Reserve the name, percentage and reset columns before sizing the pixel
    // bar. A weekly Gemini window must remain distinct from its 5h counterpart.
    static let providerWidth: CGFloat = 178
    static let percentWidth: CGFloat = 40
    static let resetWidth: CGFloat = 72
    var labelWidth: CGFloat = PalCompactQuotaRow.providerWidth

    var body: some View {
        let rem = max(0, min(100, Int(quota.remainingPercent.rounded())))
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if showAgentSprite {
                    PixelSprite(agent: quota.agent, px: 1)
                }
                Text(showAgentSprite
                     ? "\(quota.agent.displayName) \(localizeWindow(quota.window))"
                     : localizeWindow(quota.window))
                    .font(Pal.label())
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(Pal.ink2)
                    .lineLimit(1)
            }
            .frame(width: labelWidth, alignment: .leading)

            PixelProgress(
                value: quota.isAwaitingRefresh ? 0 : Double(rem) / 100.0,
                color: !quota.isAwaitingRefresh && rem < 20 ? Pal.alert : quota.agent.accent,
                cell: 4,
                gap: 1.5,
                height: 5
            )

            Text(quota.isAwaitingRefresh ? "—" : "\(rem)%")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(!quota.isAwaitingRefresh && rem < 20 ? Pal.alert : Pal.ink)
                .lineLimit(1)
                .frame(width: Self.percentWidth, alignment: .trailing)

            if let reset = quota.resetsAt {
                Text(quota.isAwaitingRefresh ? L("等待刷新", "Waiting") : PalUsageFormat.shortReset(reset))
                    .font(Pal.micro().monospacedDigit())
                    .foregroundStyle(Pal.ink3)
                    .frame(width: Self.resetWidth, alignment: .trailing)
                    .lineLimit(1)
            }
        }
        .frame(height: 20)
        .contentShape(Rectangle())
        .help(quota.usageHelp)
    }
}

/// 顶部服务商切换胶囊：「全部」（无吉祥物小图）排第一，后面是各家（带吉祥物小图）。
/// 一整排包在一个 GlassEffectContainer 里；选中靠亮玻璃与透玻璃的亮度差，绝不给控件背景上强调色。
struct PalProviderSwitch: View {
    var agents: [AgentKind]
    @Binding var selection: AgentKind?
    var wrapInGlassGroup: Bool = true

    var body: some View {
        if wrapInGlassGroup {
            PalGlassGroup(spacing: 6) { pills }
        } else {
            pills
        }
    }

    private var pills: some View {
        HStack(spacing: 6) {
            let allOn = selection == nil
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    selection = nil
                }
            } label: {
                Text(L("全部", "All"))
                    .font(Pal.label(11.5))
                    .foregroundStyle(allOn ? Pal.ink : Pal.ink2)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .modifier(PalControlGlass(shape: Capsule(), selected: allOn))

            ForEach(agents, id: \.self) { a in
                let on = selection == a
                let px: CGFloat = Sprites.size(a).h >= 12 ? 1.0 : 1.5
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        selection = a
                    }
                } label: {
                    HStack(spacing: 6) {
                        PixelSprite(agent: a, px: px)
                        Text(a.displayName)
                            .font(Pal.label(11.5))
                            .foregroundStyle(on ? Pal.ink : Pal.ink2)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .modifier(PalControlGlass(shape: Capsule(), selected: on))
            }
        }
    }
}
