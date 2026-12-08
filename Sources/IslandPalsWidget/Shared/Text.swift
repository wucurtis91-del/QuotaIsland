import SwiftUI
import WidgetKit

// 文字和读数：单行字、发丝线、大百分数、带小单位的数字、统计格、告急徽章、像素小图标。

// MARK: - 截断探针钩子（线上为 nil，什么都不做；渲染台装上它来检查有没有字被压成省略号）

enum PalsTextProbe {
    static var report: ((_ text: String, _ want: CGFloat, _ got: CGFloat) -> Void)? = nil
}

struct ProbeModifier: ViewModifier {
    let s: String
    let text: Text
    func body(content: Content) -> some View {
        if let report = PalsTextProbe.report {
            content.background(
                GeometryReader { actual in
                    text.lineLimit(1).fixedSize().hidden()
                        .background(GeometryReader { ideal in
                            let _ = report(s, ideal.size.width, actual.size.width)
                            Color.clear
                        })
                }
            )
        } else {
            content
        }
    }
}

enum PalsOverflowProbe {
    static var report: ((_ what: String, _ want: CGFloat, _ limit: CGFloat) -> Void)? = nil
}

extension View {
    /// 溢出探针：这一行排出来的实际宽度超过它所在容器的宽度（limit）就报出来（截断探针只看单行字被压窄，抓不到整行被撑宽）。
    /// 线上 report 为 nil，什么都不做。
    @ViewBuilder func probeOverflow(_ limit: CGFloat, _ what: String) -> some View {
        if let report = PalsOverflowProbe.report {
            self.background(GeometryReader { g in
                let _ = report(what, g.size.width, limit)
                Color.clear
            })
        } else {
            self
        }
    }
}

/// 单行字。放不下时由调用方用 ViewThatFits 准备更短的写法；探针会报出被压窄的字。
struct QT: View {
    let s: String
    let text: Text
    init(_ s: String, _ font: Font, _ color: Color) {
        self.s = s
        text = Text(s).font(font).foregroundStyle(color)
    }
    var body: some View {
        text.lineLimit(1).modifier(ProbeModifier(s: s, text: text))
    }
}

/// 有意截断的单行字（用户自己起的会话标题、很长的窗口名的最后一档）：放不下就在行尾省略，不报给探针。
struct QTClip: View {
    let s: String
    let font: Font
    let color: Color
    init(_ s: String, _ font: Font, _ color: Color) { self.s = s; self.font = font; self.color = color }
    var body: some View {
        Text(s).font(font).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
    }
}

extension View {
    /// 固定行高（中英文、有没有汉字都一样高，排版落在整数点上）。
    func row(_ h: CGFloat, _ a: Alignment = .leading) -> some View { frame(height: h, alignment: a) }
    func gap(_ h: CGFloat) -> some View { padding(.top, h) }
}

// MARK: - 发丝线（1 个物理像素）

struct QHairH: View {
    @Environment(\.displayScale) private var scale
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    var body: some View {
        Rectangle().fill(PalsStyle(mode, theme).hair).frame(height: 1 / max(1, scale))
            .frame(height: 1, alignment: .top)
    }
}

struct QHairV: View {
    @Environment(\.displayScale) private var scale
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    var body: some View {
        Rectangle().fill(PalsStyle(mode, theme).hair).frame(width: 1 / max(1, scale))
            .frame(maxHeight: .infinity)
    }
}

/// 两栏之间的竖发丝线（占 gutter 宽，线在正中）。
struct QGutter: View {
    var width: CGFloat = 26
    var body: some View { QHairV().frame(width: width) }
}

// MARK: - 告急徽章：圆角块里挖空一个「!」。靠形状认，强调 / 单色模式下也认得出

struct LowBadge: View {
    var size: CGFloat = 16
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    var body: some View {
        let st = PalsStyle(mode, theme)
        ZStack {
            RoundedRectangle(cornerRadius: (size * 0.3).rounded(), style: .continuous).fill(st.red)
            Text("!").font(.system(size: (size * 0.78).rounded(), weight: .heavy))
                .foregroundStyle(.black).blendMode(.destinationOut)
        }
        .compositingGroup()
        .frame(width: (size * 0.8).rounded(), height: size)
        .widgetAccentable()
        .accessibilityLabel(Text("!"))
    }
}

// MARK: - 大百分数：「98」+ 小一号的「%」；没有数时是暗的「--」

struct QPercent: View {
    let value: Double?
    let size: CGFloat
    var low: Bool = false
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    /// 行高：只包住数字本身（大写高度）上下各留一点。
    static func rowHeight(_ size: CGFloat) -> CGFloat { (size * 0.82).rounded() }

    var body: some View {
        let st = PalsStyle(mode, theme)
        let color: Color = value == nil ? Color.white.opacity(0.34) : st.numberColor(low: low)
        HStack(alignment: .firstTextBaseline, spacing: (size * 0.03).rounded()) {
            if let v = value {
                Text(QFmt.pct(v)).font(QW.num(size)).tracking(-size * 0.03)
                Text("%").font(.system(size: (size * 0.56).rounded(), weight: .semibold))
            } else {
                Text("--").font(QW.num(size, .medium)).tracking(size * 0.04)
            }
        }
        .foregroundStyle(color)
        .lineLimit(1)
        .fixedSize()
        .widgetAccentable()
    }
}

/// 百分数 + 「剩余」；告急时左边贴一个徽章。tag：大数字看的不是主窗口时，数字前写出窗口名（「每周 8%」）。
struct QReadout: View {
    let value: Double?
    let size: CGFloat
    var low: Bool = false
    var badge: Bool = false
    var left: Bool = true
    var tag: String? = nil
    let l: QL
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if badge {
                LowBadge(size: max(11, (size * 0.5).rounded()))
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 1 }
            }
            if let tag {
                QT(tag, QW.title(max(11, (size * 0.42).rounded())), st.numberColor(low: low)).fixedSize()
                    .widgetAccentable()
            }
            QPercent(value: value, size: size, low: low)
            if left, value != nil {
                QT(l("剩余", "left"), QW.label(11), st.sub).fixedSize()
            }
        }
        .fixedSize()
    }
}

/// 读数的退让顺序：先缩字号，再去掉窗口名的长写法，再去掉「剩余」；告急徽章永远不去掉。
/// 窗口名（有效窗口不是主窗口时）若实在放不下行内，由下方重置行承接（如「Claude/GPT · 4天6小时后重置」）。
struct QReadoutFit: View {
    let w: QWindow
    let l: QL
    let sizes: [CGFloat]
    var allowLeft: Bool = true
    /// nil = 主窗口，不写名字。
    var tag: [String]? = nil

    private struct Opt: Identifiable {
        let id: Int
        let size: CGFloat
        let badge: Bool
        let left: Bool
        let tag: String?
    }

    var body: some View {
        let tags: [String?] = (tag?.isEmpty == false) ? tag!.map { Optional($0) } : [nil]
        var opts: [Opt] = []
        if allowLeft {
            for s in sizes { opts.append(Opt(id: opts.count, size: s, badge: w.low, left: true, tag: tags[0])) }
        }
        for t in tags {
            for s in sizes { opts.append(Opt(id: opts.count, size: s, badge: w.low, left: false, tag: t)) }
        }
        let last = sizes.last ?? 20
        let tiny = max(14, (last * 0.82).rounded())
        if tags.last ?? nil != nil {
            opts.append(Opt(id: opts.count, size: tiny, badge: w.low, left: false, tag: tags.last ?? nil))
        }
        // 徽章永远保留（badge: w.low），绝不退让掉告急徽章
        opts.append(Opt(id: opts.count, size: last, badge: w.low, left: false, tag: nil))
        opts.append(Opt(id: opts.count, size: tiny, badge: w.low, left: false, tag: nil))
        return ViewThatFits(in: .horizontal) {
            ForEach(opts) { o in
                QReadout(value: w.percent, size: o.size, low: w.low, badge: o.badge, left: o.left, tag: o.tag, l: l)
            }
        }
    }

    static func sizes(_ s: CGFloat) -> [CGFloat] { [s, (s * 0.86).rounded(), (s * 0.74).rounded()] }
}

/// 数字 + 小一号的单位：「423.4」「M」。
struct QNumber: View {
    let text: String
    var size: CGFloat = 22
    var color: Color = .white
    var body: some View {
        let (num, unit) = QFmt.splitUnit(text)
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(num).font(QW.num(size))
            if !unit.isEmpty {
                Text(unit).font(QW.num((size * 0.64).rounded()))
            }
        }
        .foregroundStyle(color)
        .lineLimit(1)
        .modifier(ProbeModifier(s: text, text: Text(num).font(QW.num(size))
                                + Text(unit).font(QW.num((size * 0.64).rounded()))))
    }
}

// MARK: - 统计格：小标签在上，大数字在下

struct QStat: View {
    let label: String
    let value: String
    var size: CGFloat = 22
    var width: CGFloat? = nil
    var alignment: HorizontalAlignment = .leading
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    var body: some View {
        let st = PalsStyle(mode, theme)
        VStack(alignment: alignment, spacing: 0) {
            QT(label, QW.label(11), st.sub).row(14, alignment == .trailing ? .trailing : .leading)
            QNumber(text: value, size: size, color: value == "—" ? st.faint : st.number)
                .widgetAccentable()
                .row((size * 0.9).rounded(), alignment == .trailing ? .trailing : .leading).gap(3)
        }
        .frame(width: width, alignment: alignment == .trailing ? .trailing : .leading)
    }
}

/// 一排统计格（统计三联），中间用竖发丝线隔开。
struct QStatRow: View {
    let items: [(String, String)]
    let cellWidth: CGFloat
    let gutter: CGFloat
    var size: CGFloat = 22
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                if i > 0 { QGutter(width: gutter) }
                QStat(label: it.0, value: it.1, size: size, width: cellWidth)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 行内「标签 数字」（数字和标签同一级字号，只是更亮）。
struct QInline: View {
    let label: String
    let value: String
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    var body: some View {
        let st = PalsStyle(mode, theme)
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            QT(label, QW.label(10.5), st.sub)
            QT(value, QW.num(11.5), st.name)
        }
        .fixedSize()
    }
}

// MARK: - 像素小图标（一格 1~2pt）

enum QGlyph {
    /// 数据旧了：小钟。
    static let clock = ["..###..", ".#...#.", "#..#..#", "#..##.#", "#.....#", ".#...#.", "..###.."]
    /// App 没在运行：小月亮。
    static let moon = ["..###..", ".##....", "##.....", "##.....", "##.....", ".##...#", "..####."]
}

struct QGlyphView: View {
    let rows: [String]
    let color: Color
    var unit: CGFloat = 2
    var body: some View {
        let u = unit
        Canvas { gc, _ in
            var p = Path()
            for (r, row) in rows.enumerated() {
                for (c, ch) in row.enumerated() where ch == "#" {
                    p.addRect(CGRect(x: CGFloat(c) * u, y: CGFloat(r) * u, width: u, height: u))
                }
            }
            gc.fill(p, with: .color(color))
        }
        .frame(width: max(1, CGFloat(rows.first?.count ?? 1) * u), height: max(1, CGFloat(rows.count) * u))
    }
}
