import SwiftUI
import WidgetKit

// 额度小组件各尺寸共用的「一家一栏」零件。吉祥物的呈现在所有尺寸、一家 / 两家 / 三家里都一样：
// 站在自己的额度条左端（条就是地面），读数在同一条地面的右端；名字和状态在上，重置时间在下。

enum QGrid {
    static let wide: CGFloat = 154      // 26 格
    static let narrow: CGFloat = 94     // 16 格
    static let gutter: CGFloat = 26
    static let full: CGFloat = 334      // 56 格
    static func cells(_ w: CGFloat) -> Int { QBar.cells(fitting: w) }
}

/// 名字 + 状态（放不下就退到短的，再不行就只留名字）；可选右端统一标「剩余」。
struct QuotaHeader: View {
    let a: QAgent
    let b: QBoard
    var nameSize: CGFloat = 12
    var title: Bool = false
    var showStatus: Bool = true
    var trailingLeft: Bool = false
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let lines = showStatus ? a.statusLines(b.l, title: title) : []
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            QT(a.name, QW.title(nameSize), st.name).fixedSize()
            if !lines.isEmpty {
                ViewThatFits(in: .horizontal) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, s in
                        QT(s, QW.label(10.5), a.working ? st.sub : st.faint)
                    }
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            Spacer(minLength: 0)
            if trailingLeft {
                QT(b.l("剩余", "left"), QW.label(10.5), st.faint).fixedSize()
            }
        }
        .row(16)
    }
}

/// 重置时间那一行。配置里关了倒计时，就只写窗口名；缩写窗口名遵循 QWindowTag 区分规则。
struct QuotaResetLine: View {
    let w: QWindow
    let b: QBoard
    var withTitle: Bool = true
    var shortOnly: Bool = false
    var forceTiny: Bool = false
    var mustKeepTitle: Bool = false
    var siblings: [QWindow] = []
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let tags = QWindowTag.options(w, b.l, siblings: siblings)
        let fullTitle = tags.first ?? b.l.window(w.rawTitle)
        let shortTitle = tags.last ?? fullTitle
        if !b.config.showCountdown {
            ViewThatFits(in: .horizontal) {
                ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                    QT(tag, QW.label(10.5), st.sub)
                }
                QTClip(shortTitle, QW.label(10.5), st.sub)
            }
        } else if forceTiny {
            CountdownLabel(date: w.resetsAt, now: b.now, l: b.l,
                           title: mustKeepTitle ? shortTitle : nil, style: .tiny, color: st.sub)
        } else {
            ViewThatFits(in: .horizontal) {
                if !shortOnly {
                    if withTitle {
                        ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                            CountdownLabel(date: w.resetsAt, now: b.now, l: b.l, title: tag, style: .full, color: st.sub)
                        }
                        if mustKeepTitle {
                            CountdownLabel(date: w.resetsAt, now: b.now, l: b.l, title: shortTitle, style: .short, color: st.sub)
                            CountdownLabel(date: w.resetsAt, now: b.now, l: b.l, title: shortTitle, style: .tiny, color: st.sub)
                        }
                    }
                    CountdownLabel(date: w.resetsAt, now: b.now, l: b.l, style: .mid, color: st.sub)
                }
                CountdownLabel(date: w.resetsAt, now: b.now, l: b.l, style: .short, color: st.sub)
                CountdownLabel(date: w.resetsAt, now: b.now, l: b.l, style: .tiny, color: st.sub)
            }
        }
    }
}

/// 舞台右端的读数：看有效窗口；它不是主窗口时数字前写窗口名。放不下先缩字号，最后才去掉「剩余」。
struct QuotaStageReadout: View {
    let a: QAgent
    let b: QBoard
    let size: CGFloat
    var window: QWindow? = nil
    var allowLeft: Bool = true
    var body: some View {
        let w = window ?? a.focus
        QReadoutFit(w: w, l: b.l, sizes: QReadoutFit.sizes(size), allowLeft: allowLeft,
                    tag: w.id != a.primary.id ? QWindowTag.options(w, b.l, siblings: [a.primary] + a.others) : nil)
    }
}

/// 写在数字前的窗口名：全名 →「Claude/GPT·每周」这样的紧凑写法 → 最短的那一截。
/// 最短那一截要能区分：这一家还有别的窗口也叫「…· 每周」时，留前半截（「Claude/GPT」），否则留周期（「每周」）。
enum QWindowTag {
    static func options(_ w: QWindow, _ l: QL, siblings: [QWindow] = []) -> [String] {
        let full = l.window(w.rawTitle)
        let compact = full.replacingOccurrences(of: " · ", with: "·").replacingOccurrences(of: " 小时", with: "小时")
        var out = [full]
        if compact != full { out.append(compact) }
        if let r = full.range(of: " · ") {
            let head = String(full[..<r.lowerBound]), tail = String(full[r.upperBound...])
            let tailShared = siblings.contains { $0.id != w.id && l.window($0.rawTitle).hasSuffix(" · " + tail) }
            let pick = tailShared ? head : tail
            if !pick.isEmpty, !out.contains(pick) { out.append(pick) }
        }
        return out
    }
    static func options(_ a: QAgent, _ l: QL) -> [String] {
        options(a.focus, l, siblings: [a.primary] + a.others)
    }
}

/// 一家站在自己的额度条上 + 右端读数。
struct QuotaStage: View {
    let a: QAgent
    let b: QBoard
    let cells: Int
    var unit: CGFloat = 3
    var cellH: CGFloat = 6
    var number: CGFloat = 30
    var showProp: Bool = true
    var allowLeft: Bool = true
    var compact: Bool = false
    var body: some View {
        let stageH = max(12 * unit, QPercent.rowHeight(number) + 6)
        PalStage(agent: a, cells: cells, unit: unit, cellH: cellH, stageHeight: stageH, showProp: showProp, compact: compact) {
            QuotaStageReadout(a: a, b: b, size: number, allowLeft: allowLeft)
        }
    }
}

// MARK: - 次级窗口：标题 + 百分数一行（和标签同一级字号），下面一条细条

/// 次级窗口百分比文本：已过重置时间写「待刷新」，不只写「—」。
func quotaSecondaryValueText(_ w: QWindow, _ l: QL) -> String {
    if w.expired { return l("待刷新", "Refreshing") }
    return w.percent.map { QFmt.pct($0) + "%" } ?? "—"
}

struct QuotaSecondaryRow: View {
    let w: QWindow
    let a: QAgent
    let b: QBoard
    let cells: Int
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let tags = QWindowTag.options(w, b.l, siblings: a.allWindows)
        let short = tags.last ?? b.l.window(w.rawTitle)
        VStack(alignment: .leading, spacing: 0) {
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
                    .fixedSize()
                    .widgetAccentable()
            }
            .row(14)
            QBar(cells: cells, value: w.percent.map { $0 / 100 }, color: st.bar(a.id, low: w.low)).gap(5)
        }
        .frame(width: QBar.width(cells), alignment: .leading)
    }
}

/// 中号 1~2 家时的紧凑次级窗口行：左边名字、右边百分比，不画条。
struct QuotaCompactSecondaryRow: View {
    let w: QWindow
    let a: QAgent
    let b: QBoard
    let width: CGFloat
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let tags = QWindowTag.options(w, b.l, siblings: a.allWindows)
        let short = tags.last ?? b.l.window(w.rawTitle)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                    QT(tag, QW.label(10.5), st.sub)
                }
                QTClip(short, QW.label(10.5), st.sub)
            }
            Spacer(minLength: 4)
            if w.low { LowBadge(size: 11).alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 1 } }
            QT(quotaSecondaryValueText(w, b.l), w.expired ? QW.label(10.5) : QW.num(11.5),
               w.expired ? st.faint : st.numberColor(low: w.low))
                .fixedSize()
                .widgetAccentable()
        }
        .frame(width: width)
        .row(13)
    }
}

/// 窄栏里的次级窗口：标题一行；下面短条 + 百分数。
struct QuotaSecondaryNarrow: View {
    let w: QWindow
    let a: QAgent
    let b: QBoard
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let tags = QWindowTag.options(w, b.l, siblings: a.allWindows)
        let short = tags.last ?? b.l.window(w.rawTitle)
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                    QT(tag, QW.label(10.5), st.sub)
                }
                QTClip(short, QW.label(10.5), st.sub)
            }
            .row(14)
            HStack(alignment: .center, spacing: 0) {
                if !w.expired {
                    QBar(cells: 9, value: w.percent.map { $0 / 100 }, color: st.bar(a.id, low: w.low))
                }
                Spacer(minLength: 0)
                if w.low { LowBadge(size: 11).padding(.trailing, 3) }
                QT(quotaSecondaryValueText(w, b.l), w.expired ? QW.label(10.5) : QW.num(11.5),
                   w.expired ? st.faint : st.numberColor(low: w.low))
                    .fixedSize()
                    .widgetAccentable()
            }
            .row(14)
            .gap(2)
        }
        .frame(width: QGrid.narrow, alignment: .leading)
    }
}

/// 每家栏底下的一行用量（按配置：今日 / 30 天 / 最紧的次级窗口）。
struct QuotaAgentFooter: View {
    let a: QAgent
    let b: QBoard
    let width: CGFloat
    var narrow: Bool = false
    var footer: PalsWidgetConfig.Footer? = nil
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let which = footer ?? b.config.footer
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            switch which {
            case .today:
                QInline(label: b.l("今日", "Today"), value: QFmt.tok(a.today))
                Spacer(minLength: 4)
                if !narrow { QT(QFmt.usd(a.costToday), QW.num(11.5), st.name).fixedSize() }
            case .month:
                QInline(label: b.l("30 天", "30d"), value: QFmt.tok(a.d30))
                Spacer(minLength: 4)
                if !narrow { QT(QFmt.usd(a.cost30), QW.num(11.5), st.name).fixedSize() }
            case .windows:
                if let w = a.tightest {
                    let tags = QWindowTag.options(w, b.l, siblings: a.allWindows)
                    let short = tags.last ?? b.l.window(w.rawTitle)
                    ViewThatFits(in: .horizontal) {
                        ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                            QT(tag, QW.label(10.5), st.sub)
                        }
                        QTClip(short, QW.label(10.5), st.sub)
                    }
                    Spacer(minLength: 4)
                    if w.low { LowBadge(size: 12).alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 1 }.padding(.trailing, 4) }
                    QT(quotaSecondaryValueText(w, b.l), w.expired ? QW.label(10.5) : QW.num(11.5),
                       w.expired ? st.faint : st.numberColor(low: w.low)).fixedSize()
                } else {
                    QT(b.l("只有一个额度窗口", "Single quota window"), QW.label(10.5), st.faint)
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(width: width)
        .row(14)
    }
}

// MARK: - 宽栏（154）：名字 / 舞台 / 重置 / 次级窗口 / （可选）底部一行用量，底部一行永远贴底，各栏一样高

struct QuotaWideColumn: View {
    let a: QAgent
    let b: QBoard
    var secondaries: Int = 0
    var compactSecondaries: Int = 0
    var footer: Bool = false
    var inlineLeft: Bool = true
    var width: CGFloat = QGrid.wide
    var number: CGFloat = 30

    var body: some View {
        let cells = QGrid.cells(width)
        let w = QBar.width(cells)
        VStack(alignment: .leading, spacing: 0) {
            QuotaHeader(a: a, b: b, trailingLeft: !inlineLeft)
            QuotaStage(a: a, b: b, cells: cells, number: number, allowLeft: inlineLeft).gap(4)
            QuotaResetLine(w: a.focus, b: b, siblings: a.allWindows).row(14).gap(7)
            ForEach(Array(a.rest.prefix(secondaries).enumerated()), id: \.element.id) { i, win in
                QuotaSecondaryRow(w: win, a: a, b: b, cells: cells).gap(i == 0 ? 13 : 10)
            }
            if secondaries == 0 && compactSecondaries > 0 {
                ForEach(Array(a.restByTightest.prefix(compactSecondaries).enumerated()), id: \.element.id) { i, win in
                    QuotaCompactSecondaryRow(w: win, a: a, b: b, width: w).gap(i == 0 ? 5 : 2)
                }
            }
            if footer {
                Spacer(minLength: 10)
                QuotaAgentFooter(a: a, b: b, width: w, footer: .today)
            }
        }
        .frame(width: w, alignment: .topLeading)
    }
}

// MARK: - 窄栏（94）：名字 / 舞台（不带道具）/ 短倒计时 / 次级窗口

struct QuotaNarrowColumn: View {
    let a: QAgent
    let b: QBoard
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    var secondaries: Int = 0
    var footer: Bool = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 窄栏的数字旁放不下「剩余」：放在栏头右端，正对下面的数字。
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                QTClip(a.name, QW.title(11.5), PalsStyle(mode, theme).name)
                Spacer(minLength: 0)
                QT(b.l("剩余", "left"), QW.label(10.5), PalsStyle(mode, theme).faint).fixedSize()
            }
            .row(16)
            QuotaStage(a: a, b: b, cells: 16, cellH: 4, number: 22, showProp: false, allowLeft: false, compact: true).gap(4)
            // 若卡住额度的是次级窗口，重置行一定带上区分后的窗口名（如「Claude/GPT · 4天6小时后重置」）
            QuotaResetLine(w: a.focus, b: b, withTitle: a.focusIsSecondary, shortOnly: false,
                           mustKeepTitle: a.focusIsSecondary, siblings: a.allWindows).row(14).gap(6)
            ForEach(Array(a.rest.prefix(secondaries).enumerated()), id: \.element.id) { i, w in
                QuotaSecondaryNarrow(w: w, a: a, b: b).gap(i == 0 ? 12 : 8)
            }
            if footer {
                Spacer(minLength: 10)
                QuotaAgentFooter(a: a, b: b, width: QGrid.narrow, narrow: true, footer: .today)
            }
        }
        .frame(width: QGrid.narrow, alignment: .topLeading)
    }
}

/// 几家并排（两家宽栏 / 三家窄栏），中间竖发丝线；每一栏点进那一家的用量页。
struct QuotaColumns: View {
    let b: QBoard
    var secondaries: Int = 0
    var compactSecondaries: Int = 0
    var footer: Bool = false
    var body: some View {
        // 同一小组件里各栏要么都行内带「剩余」，要么全部改由栏头统一说明，绝不出现一栏有一栏没有。
        let uniformInlineLeft = b.agents.allSatisfy { !$0.focusIsSecondary && $0.focus.percent != nil }
        return HStack(alignment: .top, spacing: 0) {
            ForEach(Array(b.agents.enumerated()), id: \.element.id) { i, a in
                if i > 0 { QGutter(width: QGrid.gutter) }
                Link(destination: PalsLinks.usage(a.id)) {
                    if b.agents.count >= 3 {
                        QuotaNarrowColumn(a: a, b: b, secondaries: secondaries, footer: footer)
                    } else {
                        QuotaWideColumn(a: a, b: b, secondaries: secondaries,
                                        compactSecondaries: compactSecondaries,
                                        footer: footer, inlineLeft: uniformInlineLeft)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - 只有一家时的大舞台：名字 + 状态（含会话标题）+ 更新时间；大吉祥物站在整宽的条上

struct QuotaSoloStage: View {
    let a: QAgent
    let b: QBoard
    var width: CGFloat = QGrid.full
    var unit: CGFloat = 3
    var number: CGFloat = 34
    var showUpdated: Bool = true
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        let cells = QGrid.cells(width)
        let headerNeedsLeft = a.focus.percent == nil
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QuotaHeader(a: a, b: b, title: true, trailingLeft: headerNeedsLeft && !(showUpdated && b.freshness.isLive))
                if showUpdated, b.freshness.isLive {
                    if headerNeedsLeft {
                        QT(b.l("剩余", "left"), QW.label(10.5), st.faint).fixedSize().padding(.leading, 8)
                    }
                    QT(b.l("更新于 \(QFmt.clock(b.updatedAt))", "Updated \(QFmt.clock(b.updatedAt))"), QW.label(10.5), st.faint)
                        .fixedSize().padding(.leading, 8)
                }
            }
            .row(16)
            PalStage(agent: a, cells: cells, unit: unit, cellH: 6, stageHeight: max(12 * unit, QPercent.rowHeight(number) + 6)) {
                QuotaStageReadout(a: a, b: b, size: number, allowLeft: !headerNeedsLeft)
            }
            .gap(unit >= 4 ? 2 : 4)
            QuotaResetLine(w: a.focus, b: b, siblings: a.allWindows).row(14).gap(7)
        }
        .frame(width: QBar.width(cells), alignment: .leading)
    }
}
