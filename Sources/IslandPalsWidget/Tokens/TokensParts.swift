import SwiftUI
import WidgetKit

// 「Token 活动」小组件的零件。和额度小组件是一家：同样的两级字号、发丝线、15/14 内边距、
// 吉祥物用点阵位图、站在「地面」上——这里的地面是页眉下面那根发丝线。
//
// 新增的共用候选（都写在 Tokens/ 里，合并时可以挪进 Shared/）：
//   TokensHeader      页眉：一只此刻在干活（没有就打盹）的小伙伴站在发丝线上 + 标题 + 时间跨度 + 右端图例 / 新鲜度
//   TokensSpan        热力图时间跨度的诚实写法（近 13 周 / 近 N 天 / 仅有近 7 天）
//   TokensHeatBlock   月份刻度 + 13 周热力图（固定 154×98）
//   TokensStatStack   竖排三个读数（今日 / 30 天 / 累计），发丝线隔开，和热力图等高
//   TokensCostBand    矮的 30 天成本柱图（线性刻度，今天金色，「估算值 · 非账单」）
//   TokensAgentTable  各家用量表：小吉祥物 + 名字 / 今日 / 30 天 / 30 天成本

enum TokGrid {
    static let heatCell: CGFloat = 10
    static let heatPitch: CGFloat = 12
    static let weeks = 13
    static var heatW: CGFloat { QHeat.width(weeks, cell: heatCell) }          // 154
    static var heatH: CGFloat { QHeat.height(cell: heatCell) }                // 82
    static let monthsH: CGFloat = 12
    static let monthsGap: CGFloat = 4
    static var blockH: CGFloat { monthsH + monthsGap + heatH }                // 98
    static var statW: CGFloat { QGrid.full - heatW - QGrid.gutter }           // 154
    static let headerH: CGFloat = 34
}

// MARK: - 时间跨度：数据不足 13 周就照实写天数；旧快照没有按天序列就写「仅有近 7 天」

enum TokensSpan {
    static func label(_ b: QBoard, short: Bool = false) -> String {
        if !b.hasSeries { return short ? b.l("近 7 天", "7 days") : b.l("仅有近 7 天", "Last 7 days only") }
        let n = b.days.count
        if n >= TokGrid.weeks * 7 { return b.l("近 \(TokGrid.weeks) 周", "\(TokGrid.weeks) weeks") }
        return b.l("近 \(n) 天", "\(n) day\(n == 1 ? "" : "s")")
    }
}

// MARK: - 页眉上的小伙伴：此刻在干活的那只（带道具）；没有就让第一只打盹

enum TokensMascot {
    static func pick(_ b: QBoard) -> (id: String, state: PalState)? {
        guard let first = b.agents.first else { return nil }
        if let a = b.agents.first(where: { $0.working }) { return (a.id, a.state) }
        return (first.id, PalState(pose: .nap, zzz: true))
    }
}

/// 页眉：小伙伴（一格 2pt）的脚踩在下面那根发丝线上。标题 + 时间跨度在它右边，右端放图例或新鲜度。
struct TokensHeader<Trailing: View>: View {
    let b: QBoard
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let span = TokensSpan.label(b)
        let total = b.seriesIsTotal
        // 只看一家时：标题写那一家，热力图却是全部合计，要说清楚。
        // 标题只写名字（吉祥物已经说明是谁），把位置留给「全部」这个必须写出来的说明。
        let title = total ? (b.agents.first?.name ?? "") : b.l("Token 活动", "Token activity")
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                if let m = TokensMascot.pick(b) {
                    PalFigure(agent: m.id, state: m.state, unit: 3, showProp: true, compact: true)
                        .opacity(b.freshness.isLive ? 1 : max(0.6, b.freshness.dim + 0.2))
                        .padding(.trailing, 8)
                }
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    QT(title, QW.title(12), st.name).fixedSize()
                    ViewThatFits(in: .horizontal) {
                        if total {
                            // 只看一家：读数是这一家的，热力图却是全部合计。这句说明不能被挤掉。
                            QT(span + b.l(" · 热力图为全部合计", " · heatmap: all agents"), QW.label(10.5), st.faint)
                            QT(span + b.l(" · 全部合计", " · all agents"), QW.label(10.5), st.faint)
                            QT(TokensSpan.label(b, short: true) + b.l(" · 全部", " · all"), QW.label(10.5), st.faint)
                        } else {
                            QT(span, QW.label(10.5), st.faint)
                            QT(TokensSpan.label(b, short: true), QW.label(10.5), st.faint)
                            Color.clear.frame(width: 0, height: 0)
                        }
                    }
                }
                .padding(.bottom, 4)
                Spacer(minLength: 8)
                trailing().padding(.bottom, 5)
            }
            .frame(height: TokGrid.headerH, alignment: .bottomLeading)
            .probeOverflow(QGrid.full, "Token 页眉")
            QHairH()
        }
    }
}

/// 页眉右端：数据新鲜时放「少 … 多」图例；旧了 / App 没在运行时换成新鲜度提示（更要紧）。
struct TokensHeaderTrailing: View {
    let b: QBoard
    var body: some View {
        if b.freshness.isLive {
            // 只看一家时页眉要留位置写「全部合计」，图例让出来。
            if !b.seriesIsTotal { QHeatLegend(l: b.l) }
        } else {
            FreshnessNote(freshness: b.freshness, updatedAt: b.updatedAt, l: b.l, now: b.now, compact: true, trailing: true)
        }
    }
}

// MARK: - 热力图块：月份刻度 + 13 周（周为列、星期为行；今天描一圈）

struct TokensHeatBlock: View {
    let b: QBoard
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QHeatMonths(days: b.days, weeks: TokGrid.weeks, now: b.now, pitch: TokGrid.heatPitch, en: b.l.en)
                .frame(height: TokGrid.monthsH, alignment: .topLeading)
            QHeat(days: b.days, weeks: TokGrid.weeks, now: b.now, cell: TokGrid.heatCell)
                .gap(TokGrid.monthsGap)
        }
        .frame(width: TokGrid.heatW, height: TokGrid.blockH, alignment: .topLeading)
    }
}

// MARK: - 竖排三个读数：标签在左、数字在右，发丝线隔开

struct TokensStatStack: View {
    let items: [(String, String)]
    var width: CGFloat = TokGrid.statW
    var height: CGFloat = TokGrid.blockH
    var size: CGFloat = 20
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let n = CGFloat(max(1, items.count))
        let rowH = ((height - (n - 1)) / n).rounded(.down)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                if i > 0 { QHairH() }
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    QT(it.0, QW.label(11), st.sub).fixedSize()
                    Spacer(minLength: 6)
                    QNumber(text: it.1, size: size, color: it.1 == "—" ? st.faint : st.number).fixedSize()
                        .widgetAccentable()
                }
                .frame(height: rowH)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}

/// 中号、大号共用的上半块：热力图 | 三个读数。
struct TokensHeatAndStats: View {
    let b: QBoard
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            TokensHeatBlock(b: b)
            QGutter(width: QGrid.gutter).frame(height: TokGrid.blockH)
            TokensStatStack(items: [
                (b.l("今日", "Today"), QFmt.tok(b.today)),
                (b.l("30 天", "30 days"), QFmt.tok(b.d30)),
                (b.l("累计", "Lifetime"), QFmt.tok(b.life)),
            ])
        }
        .frame(width: QGrid.full, alignment: .topLeading)
    }
}

// MARK: - 矮的成本柱图：左边 30 天合计和今日，右边 30 根线性柱（今天金色），下面一行刻度

struct TokensCostBand: View {
    let b: QBoard
    var width: CGFloat = QGrid.full
    var chartHeight: CGFloat = 36
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let legacy = !b.hasSeries
        let n = legacy ? 7 : 30
        let days = b.lastDays(n)
        let leftW: CGFloat = QGrid.narrow + 10
        let chartW = width - leftW
        let colW: CGFloat = legacy ? 12 : 5
        let pitch = ((chartW - colW) / CGFloat(n - 1)).rounded(.down)
        let realW = QColumns.width(n, colW: colW, pitch: pitch)
        let peak = days.max { $0.cost < $1.cost }
        let f = DateFormatter()
        f.dateFormat = b.l.en ? "MMM d" : "M月d日"
        f.locale = Locale(identifier: b.l.en ? "en_US" : "zh_CN")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QT(b.l("成本估算 · 最近 30 天", "Estimated cost · 30 days"), QW.label(11), st.sub).fixedSize()
                Spacer(minLength: 8)
                QT(b.l("估算值 · 非账单", "Estimate · not a bill"), QW.label(10.5), st.faint).fixedSize()
            }
            .row(14)
            HStack(alignment: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    QNumber(text: QFmt.usd(b.cost30), size: 24, color: b.cost30 == nil ? st.faint : st.number)
                        .fixedSize()
                        .widgetAccentable()
                        .row(QPercent.rowHeight(24) + 2)
                    QInline(label: b.l("今日", "Today"), value: QFmt.usd(b.costToday)).row(14).gap(6)
                }
                .frame(width: leftW, alignment: .leading)
                VStack(alignment: .trailing, spacing: 0) {
                    QColumns(values: QBoard.costValues(days), slots: n, colW: colW, pitch: pitch, height: chartHeight)
                    HStack(spacing: 0) {
                        if legacy {
                            QT(b.l("柱图仅有近 7 天", "Chart: last 7 days only"), QW.label(10), st.faint).fixedSize()
                        } else if days.count >= n, let d = days.first?.date {
                            QT(f.string(from: d), QW.label(10), st.faint).fixedSize()
                        }
                        Spacer(minLength: 6)
                        if let p = peak, p.cost > 0 {
                            // 只看一家时柱子是全部合计，最高值也要标「全部」。
                            QT(b.seriesIsTotal ? b.l("全部 · 最高 \(QFmt.usd(p.cost))", "All · peak \(QFmt.usd(p.cost))")
                                               : b.l("最高 \(QFmt.usd(p.cost))", "Peak \(QFmt.usd(p.cost))"),
                               QW.label(10), st.faint).fixedSize()
                            Spacer(minLength: 6)
                        }
                        QT(b.l("今天", "Today"), QW.label(10), st.mint.opacity(st.mono ? 0.75 : 0.92)).fixedSize()
                    }
                    .frame(width: realW)
                    .row(12)
                    .gap(4)
                }
                .frame(width: chartW, alignment: .trailing)
            }
            .gap(6)
        }
        .frame(width: width, alignment: .leading)
    }
}

// MARK: - 各家用量表：小吉祥物 + 名字 / 今日 / 30 天 / 30 天成本；表头右边放更新时间或新鲜度

struct TokensAgentTable: View {
    let b: QBoard
    var rowH: CGFloat = 24
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    private let numW: CGFloat = 58

    var body: some View {
        let st = PalsStyle(mode, theme)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QT(b.l("各家用量", "By agent"), QW.label(10.5), st.faint).fixedSize()
                // 数据新鲜时在这里写更新时间；旧了 / 没在运行的提示在页眉右端（更显眼），这里不重复。
                if b.freshness.isLive {
                    QT(b.l(" · 更新于 \(QFmt.clock(b.updatedAt))", " · \(QFmt.clock(b.updatedAt))"), QW.label(10.5), st.faint)
                        .fixedSize()
                }
                Spacer(minLength: 6)
                head(b.l("今日", "Today"))
                head(b.l("30 天", "30d"))
                head(b.l("30 天成本", "30d cost"))
            }
            .row(14)
            .probeOverflow(QGrid.full, "Token 各家用量表头")
            ForEach(Array(b.agents.enumerated()), id: \.element.id) { _, a in
                Link(destination: PalsLinks.usage(a.id)) {
                    HStack(alignment: .center, spacing: 0) {
                        PalFigure(agent: a.id, state: PalState(pose: tablePose(a)), unit: 2, showProp: false)
                            .frame(width: 24, height: rowH - 2, alignment: .bottomLeading)
                        QT(a.name, QW.title(12), st.name).fixedSize().padding(.leading, 6)
                        Spacer(minLength: 4)
                        cell(QFmt.tok(a.today))
                        cell(QFmt.tok(a.d30))
                        cell(QFmt.usd(a.cost30))
                    }
                }
                .buttonStyle(.plain)
                .frame(height: rowH)
                .opacity(b.freshness.dim)
            }
        }
    }

    /// 表里的小伙伴只用姿势（不带道具和符号，一行 24pt 放得下）：干活 / 累 / 趴下 / 睡 / 站。
    private func tablePose(_ a: QAgent) -> PalPose {
        let p = a.state.pose
        return p == .work || p == .tired || p == .exhausted || p == .nap ? p : .stand
    }

    private func head(_ s: String) -> some View {
        QT(s, QW.label(10.5), PalsStyle(mode, theme).faint).frame(width: numW, alignment: .trailing)
    }
    private func cell(_ s: String) -> some View {
        QT(s, QW.num(11.5), s == "—" ? PalsStyle(mode, theme).faint : PalsStyle(mode, theme).name)
            .frame(width: numW, alignment: .trailing)
    }
}
