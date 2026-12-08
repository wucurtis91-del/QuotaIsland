import SwiftUI
import WidgetKit

// 中号 364×170，内容区 334×142（左右 15、上下 14）：左栏 154（26 格）| 竖发丝线 26 | 右栏 154。
//
//   Claude                       │ 每周
//                                │ 98% 剩余
//   [吉祥物 + 地上的道具]          │ 6天22小时后重置
//   ▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮    │ ───────────────
//   一笔一笔在写                   │ 每周 · Fable   ▮▮▮▮▮▮▮ 100%
//   IslandPals 小组件改版          │ 今日 423.4M          $332
//
// 左栏是小舞台（吉祥物是主角，比小号再大一号，地上能放道具）；右栏是这一家的细节。

struct PalMedium: View {
    let v: PalView
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    static let col: CGFloat = QGrid.wide     // 154 = 26 格
    static let stageH: CGFloat = 80

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Link(destination: PalsLinks.usage(v.a.id)) {
                left
            }
            .buttonStyle(.plain)
            QGutter(width: QGrid.gutter)
            right
        }
        .frame(width: QGrid.full, height: 142, alignment: .topLeading)
    }

    // MARK: 左栏：名字 / 舞台 / 状态词 / 会话标题

    private var left: some View {
        let st = PalsStyle(mode, theme)
        let b = v.b, a = v.a, w = v.focus
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                QT(a.name, QW.title(12), st.name).fixedSize()
                Spacer(minLength: 0)
                if v.auto && b.agents.count > 1 {
                    QT(b.l("自动", "Auto"), QW.label(10), st.faint).fixedSize()
                }
            }
            .row(16)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                PalStageFigure(v: v, width: PalMedium.col, height: PalMedium.stageH)
                QBar(cells: QGrid.cells(PalMedium.col), value: w.percent.map { $0 / 100 },
                     color: st.bar(a.id, low: w.low), cellH: 6)
            }
            .opacity(v.dim)
            Group {
                if b.freshness.isLive {
                    PalVoiceLine(lines: v.voice.isEmpty ? [b.l("更新于 \(QFmt.clock(b.updatedAt))", "Updated \(QFmt.clock(b.updatedAt))")] : v.voice, color: st.sub)
                } else {
                    FreshnessNote(freshness: b.freshness, updatedAt: b.updatedAt, l: b.l, now: b.now, compact: true)
                }
            }
            .row(14).gap(8)
            Group {
                if b.freshness.isLive, let d = v.detail {
                    QTClip(d, QW.label(10.5), st.faint)
                } else {
                    Color.clear
                }
            }
            .row(14).gap(1)
        }
        .frame(width: PalMedium.col, height: 142, alignment: .topLeading)
    }

    // MARK: 右栏：大数字 / 重置 / 其他窗口 / 今日用量

    private var right: some View {
        let st = PalsStyle(mode, theme)
        let b = v.b, a = v.a, w = v.focus
        let rest = Array(v.rest.prefix(2))
        let headerNeedsLeft = w.percent == nil
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                PalWindowName(raw: w.rawTitle, l: b.l, font: QW.label(11), color: st.sub)
                if headerNeedsLeft {
                    Spacer(minLength: 4)
                    QT(b.l("剩余", "left"), QW.label(10.5), st.faint).fixedSize()
                }
            }
            .row(14)
            PalReadout(w: w, l: b.l, sizes: [34, 30, 26], allowLeft: !headerNeedsLeft)
                .row(QPercent.rowHeight(34)).gap(4)
                .opacity(v.dim)
            Group {
                if b.config.showCountdown { QuotaResetLine(w: w, b: b, withTitle: false, siblings: a.allWindows) } else { Color.clear }
            }
                .row(14).gap(4)
                .opacity(b.freshness.isLive ? 1 : v.dim)
            QHairH().gap(9)
            Group {
                if rest.isEmpty {
                    HStack(spacing: 0) {
                        QInline(label: b.l("近 7 天", "7 days"), value: QFmt.tok(a.d7))
                        Spacer(minLength: 6)
                        QInline(label: b.l("30 天", "30d"), value: QFmt.tok(a.d30))
                    }
                    .row(14).gap(8)
                } else {
                    ForEach(Array(rest.enumerated()), id: \.element.id) { i, x in
                        PalWindowRow(w: x, a: a, b: b).gap(i == 0 ? 8 : 6)
                    }
                }
            }
            .opacity(v.dim)
            Spacer(minLength: 4)
            PalUsageLine(a: a, b: b).opacity(v.dim)
        }
        .frame(width: PalMedium.col, height: 142, alignment: .topLeading)
    }
}

/// 舞台：吉祥物站在底边（= 地面），一格的大小在 6 / 5 / 4 里取放得下的最大的。
struct PalStageFigure: View {
    let v: PalView
    let width: CGFloat
    let height: CGFloat
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.pixelArtKeepsColor) private var keepOverride
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let mono = mode != .fullColor
        let keep = (mode == .accented) && (keepOverride ?? PixelArtSupport.osKeepsColor)
        let grid = v.persona.scene(v.moment, look: theme.look(v.a.id), theme: theme, roomy: true, flat: mono && !keep)
        let cols = CGFloat(grid.first?.count ?? 1), rows = CGFloat(grid.count)
        let unit: CGFloat = [6, 5, 4].first { cols * $0 <= width && rows * $0 <= height } ?? 3
        PalHeroFigure(v: v, unit: unit, roomy: true)
            .frame(width: width, height: height, alignment: .bottomLeading)
    }
}

/// 其他窗口一行：名字 …… 小条 + 百分数（告急时带徽章、变红）。
struct PalWindowRow: View {
    let w: QWindow
    let a: QAgent
    let b: QBoard
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    var body: some View {
        let st = PalsStyle(mode, theme)
        let tags = QWindowTag.options(w, b.l, siblings: a.allWindows)
        let full = tags.first ?? b.l.window(w.rawTitle)
        let compact = tags.last ?? PalWindowName.compact(full)
        // 名字放得下就带小条；放不下先去掉小条，再不行才在行尾省略。
        ViewThatFits(in: .horizontal) {
            line(QT(full, QW.label(10.5), st.sub), bar: !w.expired, st)
            line(QT(compact, QW.label(10.5), st.sub), bar: !w.expired, st)
            line(QT(full, QW.label(10.5), st.sub), bar: false, st)
            line(QT(compact, QW.label(10.5), st.sub), bar: false, st)
            line(QTClip(compact, QW.label(10.5), st.sub), bar: false, st)
        }
        .row(14)
    }

    private func line<N: View>(_ name: N, bar: Bool, _ st: PalsStyle) -> some View {
        HStack(alignment: .center, spacing: 0) {
            name
            Spacer(minLength: 6)
            if w.low { LowBadge(size: 11).padding(.trailing, 4) }
            if bar {
                QBar(cells: 6, value: w.percent.map { $0 / 100 }, color: st.bar(a.id, low: w.low), cellW: 4, cellH: 4)
            }
            QT(quotaSecondaryValueText(w, b.l), w.expired ? QW.label(10.5) : QW.num(11.5),
               w.expired ? st.faint : st.numberColor(low: w.low))
                .fixedSize()
                .widgetAccentable()
                .frame(minWidth: 38, alignment: .trailing)
        }
    }
}

/// 右栏最底一行：今日（或 30 天）Token + 成本。
struct PalUsageLine: View {
    let a: QAgent
    let b: QBoard
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    var body: some View {
        let st = PalsStyle(mode, theme)
        let month = b.config.footer == .month
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            QInline(label: month ? b.l("30 天", "30d") : b.l("今日", "Today"),
                    value: QFmt.tok(month ? a.d30 : a.today))
            Spacer(minLength: 6)
            QT(QFmt.usd(month ? a.cost30 : a.costToday), QW.num(11.5), st.name).fixedSize()
        }
        .row(14)
    }
}
