import SwiftUI
import WidgetKit

// 小号 170×170，内容区 142×142（四边 14）：142 = 24 格 × 6 − 2，条正好顶满两端。
// 小号整块只有一个点击目标（widgetURL），不放 Link；道具省掉，只留姿势。

struct QuotaSmall: View {
    let b: QBoard
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        Group {
            switch b.agents.count {
            case 1: one(b.agents[0])
            case 2: two
            default: three
            }
        }
        .frame(width: 142, height: 142, alignment: .topLeading)
    }

    // 一家：名字 + 状态；吉祥物站在条上，右端大数字（有效窗口，带「剩余」）；重置时间；副行里最紧的窗口。
    private func one(_ a: QAgent) -> some View {
        let inlineLeft = !a.focusIsSecondary && a.focus.percent != nil
        return VStack(alignment: .leading, spacing: 0) {
            QuotaHeader(a: a, b: b, trailingLeft: !inlineLeft)
            Spacer(minLength: 0)
            Group {
                QuotaStage(a: a, b: b, cells: 24, number: 38, showProp: false, allowLeft: inlineLeft)
                if b.freshness.isLive {
                    QuotaResetLine(w: a.focus, b: b, withTitle: a.focusIsSecondary, siblings: a.allWindows).row(14).gap(8)
                }
            }
            .opacity(b.freshness.dim)
            if !b.freshness.isLive {
                FreshnessNote(freshness: b.freshness, updatedAt: b.updatedAt, l: b.l, now: b.now, compact: true)
                    .row(14).gap(8)
            }
            if let w = a.tightest {
                SmallWindowLine(w: w, b: b, siblings: a.allWindows).gap(6).opacity(b.freshness.dim)
            }
        }
    }

    // 两家：上下两块，各是「名字 · 倒计时 / 吉祥物站在条上 + 数字」。两行倒计时和「剩余」保持同一档写法。
    private var two: some View {
        let st = PalsStyle(mode, theme)
        let uniformInlineLeft = b.agents.allSatisfy { !$0.focusIsSecondary && $0.focus.percent != nil }
        let uniformTiny = b.l.en || b.agents.contains { $0.name.count >= 8 }
        return VStack(alignment: .leading, spacing: 0) {
            if !uniformInlineLeft {
                HStack(spacing: 0) {
                    QT(b.l("剩余额度", "Quota left"), QW.label(10.5), st.faint)
                    Spacer(minLength: 0)
                }
                .row(14)
            }
            block(b.agents[0], allowLeft: uniformInlineLeft, forceTiny: uniformTiny, compactUnit: !uniformInlineLeft)
            Spacer(minLength: 0)
            block(b.agents[1], allowLeft: uniformInlineLeft, forceTiny: uniformTiny, compactUnit: !uniformInlineLeft)
            if !b.freshness.isLive {
                FreshnessNote(freshness: b.freshness, updatedAt: b.updatedAt, l: b.l, now: b.now, compact: true)
                    .row(14).gap(6)
            }
        }
    }

    private func block(_ a: QAgent, allowLeft: Bool, forceTiny: Bool, compactUnit: Bool) -> some View {
        let unit: CGFloat = (b.freshness.isLive && !compactUnit) ? 3 : 2
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                QuotaHeader(a: a, b: b, nameSize: 12, showStatus: false)
                if b.freshness.isLive {
                    QuotaResetLine(w: a.focus, b: b, withTitle: false, shortOnly: true,
                                   forceTiny: forceTiny, siblings: a.allWindows)
                        .layoutPriority(1)
                }
            }
            .row(14)
            .probeOverflow(142, "小号两家标题行")
            PalStage(agent: a, cells: 24, unit: unit, cellH: 4, stageHeight: 12 * unit, showProp: false) {
                QuotaStageReadout(a: a, b: b, size: compactUnit ? 22 : 24, allowLeft: allowLeft)
            }
            .gap(2)
        }
        .opacity(b.freshness.dim)
    }

    // 三家：栏头一行「剩余额度」（说明右端的数是剩余，不是已用）；下面三行，吉祥物放在同宽的槽位里，
    // 名字从同一条竖线开始，数字在右端。倒计时舍掉。
    private var three: some View {
        let st = PalsStyle(mode, theme)
        let unit: CGFloat = 2
        let slot = CGFloat(PalFigure.slotCols(theme, ids: b.agents.map(\.id))) * unit
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                QT(b.l("剩余额度", "Quota left"), QW.label(10.5), st.faint)
                Spacer(minLength: 0)
            }
            .row(14)
            ForEach(Array(b.agents.enumerated()), id: \.element.id) { i, a in
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .bottom, spacing: 0) {
                        PalFigure(agent: a.id, state: a.state, unit: unit, showProp: false, compact: true)
                            .frame(width: slot, alignment: .bottomLeading)
                        nameAndNumber(a)
                            .padding(.leading, 4)
                            .padding(.bottom, 3)
                    }
                    .probeOverflow(QBar.width(24), "小号三家一行")
                    .frame(width: QBar.width(24), height: 24, alignment: .bottomLeading)
                    QBar(cells: 24, value: a.focus.percent.map { $0 / 100 }, color: st.bar(a.id, low: a.focus.low), cellH: 4)
                }
                .opacity(b.freshness.dim)
            }
            if !b.freshness.isLive {
                FreshnessNote(freshness: b.freshness, updatedAt: b.updatedAt, l: b.l, now: b.now, compact: true)
                    .row(14).gap(6)
            }
        }
    }

    /// 名字 + 读数。有效窗口不是主窗口时，数字前写出窗口名（「每周 8%」），放不下先把名字截短，窗口名留着。
    @ViewBuilder private func nameAndNumber(_ a: QAgent) -> some View {
        let st = PalsStyle(mode, theme)
        let w = a.focus
        let tags: [String?] = a.focusIsSecondary ? QWindowTag.options(a, b.l).map { Optional($0) } : [nil]
        let short = tags.last ?? nil
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QT(a.name, QW.title(11.5), st.name).fixedSize()
                Spacer(minLength: 4)
                QReadout(value: w.percent, size: 20, low: w.low, badge: w.low, left: false, tag: tags[0], l: b.l)
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QT(a.name, QW.title(11.5), st.name).fixedSize()
                Spacer(minLength: 4)
                QReadout(value: w.percent, size: 20, low: w.low, badge: w.low, left: false, tag: short, l: b.l)
            }
            // 放不下全名：名字截短，但不丢，免得认不出是哪一家。
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QTClip(a.name, QW.title(11.5), st.name).frame(minWidth: 30, alignment: .leading)
                Spacer(minLength: 4)
                QReadout(value: w.percent, size: 20, low: w.low, badge: w.low, left: false, tag: short, l: b.l)
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QTClip(a.name, QW.title(11.5), st.name).frame(minWidth: 24, alignment: .leading)
                Spacer(minLength: 4)
                QReadout(value: w.percent, size: 17, low: w.low, badge: w.low, left: false, tag: short, l: b.l)
            }
            // 最后一档：窗口名也放不下（「Claude/GPT」这种长前缀）。徽章 + 红字仍然标出它卡住了，
            // 窗口名留给中号以上和小伙伴小组件。
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QTClip(a.name, QW.title(11.5), st.name).frame(minWidth: 24, alignment: .leading)
                Spacer(minLength: 4)
                QReadout(value: w.percent, size: 20, low: w.low, badge: w.low, left: false, l: b.l)
            }
        }
    }
}

/// 小号单家底部：最紧的那个次级窗口一行「每周 · Fable ………… 100%」（告急时带徽章、变红；已过重置时间写「待刷新」）。
struct SmallWindowLine: View {
    let w: QWindow
    let b: QBoard
    var siblings: [QWindow] = []
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    var body: some View {
        let st = PalsStyle(mode, theme)
        let tags = QWindowTag.options(w, b.l, siblings: siblings)
        let short = tags.last ?? b.l.window(w.rawTitle)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                    QT(tag, QW.label(10.5), st.sub)
                }
                QTClip(short, QW.label(10.5), st.sub)
            }
            Spacer(minLength: 0)
            if w.low { LowBadge(size: 12).alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 1 } }
            QT(quotaSecondaryValueText(w, b.l), w.expired ? QW.label(10.5) : QW.num(11.5),
               w.expired ? st.faint : st.numberColor(low: w.low))
                .fixedSize().widgetAccentable()
        }
        .row(14)
    }
}
