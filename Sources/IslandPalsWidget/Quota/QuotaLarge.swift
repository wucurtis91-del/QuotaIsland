import SwiftUI
import WidgetKit

// 大号 364×382，内容区 334×350（左右 15、上下 16）。
// 三段，用横发丝线隔开：额度（每家一栏，含次级窗口，栏底的用量一行贴底，各栏一样高）/ 统计三联 / 近 4 周柱图。

struct QuotaLarge: View {
    let b: QBoard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if b.agents.count == 1 {
                    solo(b.agents[0])
                } else {
                    QuotaColumns(b: b, secondaries: 2, footer: true)
                        .frame(height: b.agents.count >= 3 ? 196 : 186, alignment: .top)
                }
            }
            .opacity(b.freshness.dim)
            Spacer(minLength: 0)
            QHairH()
            Spacer(minLength: 0)
            TokenTriad(b: b, third: .cost30, cellWidth: QGrid.narrow, gutter: QGrid.gutter)
                .opacity(b.freshness.dim)
            Spacer(minLength: 0)
            QHairH()
            Spacer(minLength: 0)
            ActivityBand(b: b, slots: 28, height: b.agents.count == 1 ? 64 : 34,
                         showFreshness: !(b.agents.count == 1 && b.freshness.isLive))
        }
        .frame(width: QGrid.full, height: 350, alignment: .topLeading)
    }

    private func solo(_ a: QAgent) -> some View {
        Link(destination: PalsLinks.usage(a.id)) {
            VStack(alignment: .leading, spacing: 0) {
                QuotaSoloStage(a: a, b: b, unit: 3, number: 42)
                ForEach(Array(a.rest.prefix(2).enumerated()), id: \.element.id) { i, w in
                    QuotaSecondaryRow(w: w, a: a, b: b, cells: 56).gap(i == 0 ? 14 : 10)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

/// 最近 N 天的 Token 柱图（线性刻度）+ 一行标题（右端是更新时间或新鲜度）。
struct ActivityBand: View {
    let b: QBoard
    let slots: Int
    var height: CGFloat = 36
    var width: CGFloat = QGrid.full
    var showFreshness: Bool = true
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        // 旧快照只有最近 7 天：标题照实写「近 7 天」，7 根宽柱铺满同样的宽度。不拿 7 天冒充 4 周。
        let legacy = !b.hasSeries
        let n = legacy ? 7 : slots
        let colW: CGFloat = legacy ? 30 : 8
        let pitch: CGFloat = ((width - colW) / CGFloat(n - 1)).rounded(.down)
        let days = b.lastDays(n)
        let peak = days.max { $0.tokens < $1.tokens }
        let base = legacy ? b.l("近 7 天 Token", "Tokens · 7 days")
                          : (slots % 7 == 0 ? b.l("近 \(slots / 7) 周 Token", "Tokens · \(slots / 7) weeks")
                                            : b.l("近 \(slots) 天 Token", "Tokens · \(slots) days"))
        let title = b.seriesIsTotal ? base + b.l(" · 全部", " · all") : base
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                QT(title, QW.label(11), st.sub).fixedSize()
                if let p = peak, p.tokens > 0 {
                    QT(b.l("  最高 \(QFmt.tok(p.tokens))", "  peak \(QFmt.tok(p.tokens))"), QW.label(10.5), st.faint).fixedSize()
                }
                Spacer(minLength: 8)
                if showFreshness {
                    // 不加 fixedSize：放不下就退到更短的写法（最后只剩「3 天前」），不把左边撑出去。
                    FreshnessNote(freshness: b.freshness, updatedAt: b.updatedAt, l: b.l, now: b.now, compact: true, trailing: true)
                }
            }
            .row(14)
            .probeOverflow(width, "近 N 周柱图标题行")
            QColumns(values: QBoard.tokenValues(days), slots: n, colW: colW, pitch: pitch, height: height)
                .gap(9)
                .opacity(b.freshness.dim)
        }
        .frame(width: width, alignment: .leading)
    }
}
