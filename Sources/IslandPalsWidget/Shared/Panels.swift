import SwiftUI
import WidgetKit

// 几块可以拼进任何小组件的面板：统计三联、成本（线性柱图）、热力图、玻璃背景、尺寸保险、空状态。

// MARK: - 统计三联：今日 / 30 天 / 累计（或成本）

struct TokenTriad: View {
    let b: QBoard
    var third: Third = .lifetime
    var cellWidth: CGFloat = 94
    var gutter: CGFloat = 26
    var size: CGFloat = 22
    enum Third { case lifetime, cost30 }
    var body: some View {
        QStatRow(items: [
            (b.l("今日 Tokens", "Tokens today"), QFmt.tok(b.today)),
            (b.l("30 天 Tokens", "30d tokens"), QFmt.tok(b.d30)),
            third == .lifetime ? (b.l("累计 Tokens", "Lifetime"), QFmt.tok(b.life))
                               : (b.l("30 天成本", "30d cost"), QFmt.usd(b.cost30)),
        ], cellWidth: cellWidth, gutter: gutter, size: size)
    }
}

// MARK: - 成本：大数字 + 30 天线性柱图（灰柱，今天金色），轴上标出最高一天

struct CostPanel: View {
    let b: QBoard
    let width: CGFloat
    var chartHeight: CGFloat = 44
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        // 旧快照只有 7 天：画 7 根宽柱，标题照实写「近 7 天」，不拿 7 天冒充 30 天。
        let legacy = !b.hasSeries
        let n = legacy ? 7 : 30
        let days = b.lastDays(n)
        let colW: CGFloat = legacy ? 34 : 8
        let pitch: CGFloat = legacy ? ((width - colW) / 6).rounded(.down) : ((width - colW) / 29).rounded(.down)
        let peak = days.max { $0.cost < $1.cost }
        let f = DateFormatter()
        f.dateFormat = b.l.en ? "MMM d" : "M月d日"
        f.locale = Locale(identifier: b.l.en ? "en_US" : "zh_CN")
        let title = legacy ? b.l("成本估算 · 近 7 天", "Estimated cost · 7 days")
                           : b.l("成本估算 · 最近 30 天", "Estimated cost · 30 days")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QT(title, QW.label(11), st.sub)
                Spacer(minLength: 8)
                QT(b.l("估算值 · 非账单", "Estimate · not a bill"), QW.label(10.5), st.faint)
            }
            .row(14)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QNumber(text: QFmt.usd(legacy ? days.reduce(0) { $0 + $1.cost } : b.cost30), size: 30,
                        color: st.number).fixedSize()
                Spacer(minLength: 8)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    QT(b.l("今日", "Today"), QW.label(11), st.sub)
                    QNumber(text: QFmt.usd(b.costToday), size: 20, color: st.number).fixedSize()
                }
                .fixedSize()
            }
            .row(QPercent.rowHeight(30))
            .gap(6)
            Spacer(minLength: 6)
            QColumns(values: QBoard.costValues(days), slots: n, colW: colW, pitch: pitch, height: chartHeight)
            HStack(spacing: 0) {
                if days.count >= n, let d = days.first?.date {
                    QT(f.string(from: d), QW.label(10), st.faint).fixedSize()
                }
                Spacer(minLength: 6)
                if let p = peak, p.cost > 0 {
                    QT(b.l("最高一天 \(QFmt.usd(p.cost))", "Peak \(QFmt.usd(p.cost))"), QW.label(10), st.faint).fixedSize()
                }
                Spacer(minLength: 6)
                QT(b.l("今天", "Today"), QW.label(10), st.mint.opacity(st.mono ? 0.75 : 0.92)).fixedSize()
            }
            .row(12)
            .gap(5)
        }
        .frame(width: width, alignment: .leading)
    }
}

// MARK: - 热力图 + 四个读数

struct HeatPanel: View {
    let b: QBoard
    var weeks: Int = 13
    var statWidth: CGFloat = 84
    var width: CGFloat = 358
    /// 标题行右端放新鲜度（特大号几家并排时：左下的用量表头不再塞它）。数据新鲜时是「更新于 22:40」。
    var freshnessInHeader: Bool = false
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let pitch: CGFloat = 12
        let f = DateFormatter()
        f.dateFormat = "M/d"
        let title = b.hasSeries ? b.l("Token 活动 · 近 \(weeks) 周", "Token activity · \(weeks) weeks")
                                : b.l("Token 活动 · 仅有近 7 天", "Token activity · last 7 days only")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                QT(b.seriesIsTotal ? title + b.l(" · 全部", " · all") : title, QW.label(11), st.sub).fixedSize()
                Spacer(minLength: 8)
                if freshnessInHeader && !b.freshness.isLive {
                    // 旧了 / 没在运行：比图例要紧，占图例的位置；不加 fixedSize，放不下就退到短写法。
                    FreshnessNote(freshness: b.freshness, updatedAt: b.updatedAt, l: b.l, now: b.now, trailing: true)
                } else {
                    if freshnessInHeader {
                        QT(b.l("更新于 \(QFmt.clock(b.updatedAt))", "Updated \(QFmt.clock(b.updatedAt))"), QW.label(10.5), st.faint)
                            .fixedSize().padding(.trailing, 12)
                    }
                    QHeatLegend(l: b.l)
                }
            }
            .row(14)
            .probeOverflow(width, "XL 热力图标题行")
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    QHeatMonths(days: b.days, weeks: weeks, now: b.now, pitch: pitch, en: b.l.en)
                    QHeat(days: b.days, weeks: weeks, now: b.now, cell: pitch - 2).gap(4)
                }
                Spacer(minLength: 16)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 14) {
                        QStat(label: b.peak?.date.map { b.l("峰值 · \(f.string(from: $0))", "Peak · \(f.string(from: $0))") }
                                  ?? b.l("峰值", "Peak day"),
                              value: QFmt.tok(b.peak?.tokens), size: 20, width: statWidth)
                        QStat(label: b.l("活跃天数", "Active days"),
                              value: b.days.isEmpty ? "—" : (b.hasSeries ? "\(b.activeDays)" : "\(b.activeDays)/\(b.days.filter(\.known).count)"),
                              size: 20, width: statWidth)
                    }
                    HStack(spacing: 14) {
                        QStat(label: b.l("近 7 天", "Last 7 days"), value: QFmt.tok(b.d7), size: 20, width: statWidth)
                        QStat(label: b.l("30 天日均", "Daily avg"), value: QFmt.tok(b.d30.map { $0 / 30 }), size: 20, width: statWidth)
                    }
                    .gap(12)
                }
                .fixedSize()
            }
            .opacity(b.freshness.dim)
        }
    }
}

// MARK: - 玻璃背景（上线时放进 containerBackground(for: .widget)）

/// 一整块近黑的玻璃：上亮下暗、左上一片很淡的反光、一圈左上亮右下暗的 1 像素描边。
/// （小组件里用不了真正的毛玻璃，这是画出来的；上线时描边换成 ContainerRelativeShape。）
struct PalsGlassBackground: View {
    @Environment(\.displayScale) private var scale
    var body: some View {
        ZStack {
            LinearGradient(colors: [palsRGB(0x1D1E25), palsRGB(0x121318), palsRGB(0x0B0C10)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color.white.opacity(0.075), Color.white.opacity(0)],
                           center: UnitPoint(x: 0.08, y: 0), startRadius: 0, endRadius: 300)
            ContainerRelativeShape()
                .strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.30), Color.white.opacity(0.07),
                                            Color.white.opacity(0.03), Color.white.opacity(0.10)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1 / max(1, scale))
        }
    }
}

// MARK: - 尺寸保险（方案2）：系统给的尺寸比设计尺寸小就整体等比缩小，大了就居中，绝不溢出

enum PalsSizes {
    static func nominal(_ f: WidgetFamily) -> CGSize {
        switch f {
        case .systemSmall: return CGSize(width: 170, height: 170)
        case .systemMedium: return CGSize(width: 364, height: 170)
        case .systemLarge: return CGSize(width: 364, height: 382)
        case .systemExtraLarge: return CGSize(width: 748, height: 382)
        default: return CGSize(width: 364, height: 170)
        }
    }
}

struct PalsFit<Content: View>: View {
    let family: WidgetFamily
    @ViewBuilder var content: () -> Content

    var body: some View {
        let n = PalsSizes.nominal(family)
        GeometryReader { geo in
            let valid = geo.size.width > 1 && geo.size.height > 1
            let k = valid ? min(1, geo.size.width / n.width, geo.size.height / n.height) : 1
            let dx = valid ? max(0, ((geo.size.width - n.width * k) / 2).rounded(.down)) : 0
            let dy = valid ? max(0, ((geo.size.height - n.height * k) / 2).rounded(.down)) : 0
            content()
                .frame(width: n.width, height: n.height, alignment: .topLeading)
                .coordinateSpace(name: QW.space)
                .scaleEffect(k, anchor: .topLeading)
                .offset(x: dx, y: dy)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 空状态：吉祥物站在未铺好的额度条上待命

struct EmptyStage: View {
    let l: QL
    let family: WidgetFamily
    /// 只等某一家（配置里选了它、快照里却没有）。nil = 全部无数据。
    var only: String? = nil
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    /// 按尺寸放大：小号 2pt 一格，中号 3pt，大号、特大号 4pt；地面条和字号跟着放大一级。
    private struct Spec {
        let unit: CGFloat
        let cells: Int
        let cellW: CGFloat
        let title: CGFloat
        let sub: CGFloat
        let gap: CGFloat
    }
    private var spec: Spec {
        switch family {
        case .systemSmall: return Spec(unit: 2, cells: 20, cellW: 4, title: 13, sub: 10.5, gap: 12)
        case .systemMedium: return Spec(unit: 3, cells: 30, cellW: 4, title: 13, sub: 10.5, gap: 12)
        case .systemLarge: return Spec(unit: 4, cells: 37, cellW: 6, title: 17, sub: 12.5, gap: 20)
        default: return Spec(unit: 4, cells: 26, cellW: 4, title: 18, sub: 13, gap: 24)
        }
    }

    var body: some View {
        let st = PalsStyle(mode, theme)
        let sp = spec
        let xl = family == .systemExtraLarge
        let large = family == .systemLarge
        let ids = only.map { [$0] } ?? ["claude", "codex", "antigravity"]
        let name = only.map { theme.look($0).name } ?? ""
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                if xl && ids.count > 1 {
                    HStack(alignment: .bottom, spacing: 40) {
                        ForEach(ids, id: \.self) { a in
                            VStack(alignment: .leading, spacing: 0) {
                                PalFigure(agent: a, state: PalState(pose: .nap, zzz: true), unit: sp.unit)
                                    .frame(width: QBar.width(sp.cells), alignment: .bottomLeading)
                                QBar(cells: sp.cells, value: nil, color: .clear)
                                QT(theme.look(a).name, QW.title(12), st.faint).row(14).gap(8)
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .bottom, spacing: sp.unit * 4) {
                            ForEach(ids, id: \.self) { a in
                                PalFigure(agent: a, state: PalState(pose: .nap, zzz: a == ids.last), unit: sp.unit, compact: large)
                            }
                        }
                        .frame(width: QBar.width(sp.cells, cellW: sp.cellW), alignment: .center)
                        QBar(cells: sp.cells, value: nil, color: .clear, cellW: sp.cellW, cellH: sp.cellW)
                    }
                }
                QT(only == nil ? l("还没有额度数据", "No quota data yet")
                               : l("还没有 \(name) 的额度数据", "No quota data for \(name)"),
                   QW.title(sp.title), st.name)
                    .gap(sp.gap)
                QT(l("打开 QuotaIsland", "Open QuotaIsland"), QW.label(sp.sub), st.sub)
                    .gap(sp.title > 14 ? 6 : 4)
            }
            .padding(.top, large ? 8 : 0)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}
