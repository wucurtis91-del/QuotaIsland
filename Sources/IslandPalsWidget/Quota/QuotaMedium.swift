import SwiftUI
import WidgetKit

// 中号 364×170，内容区 334×142（左右 15、上下 14）。
// 上：每家一栏（站在条上的小伙伴 + 读数）；一根横发丝线；下：一行安静的用量（按配置）或新鲜度提示。

struct QuotaMedium: View {
    let b: QBoard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if b.agents.count == 1 {
                solo(b.agents[0])
            } else {
                // 两家时中间空白用最紧的次级窗口填上（每行名字 + 百分比，不画条），最多放 2 行
                QuotaColumns(b: b, compactSecondaries: b.agents.count == 2 ? 2 : 0).opacity(b.freshness.dim)
                Spacer(minLength: 0)
                QHairH()
                bottom.row(14).gap(9)
            }
        }
        .frame(width: QGrid.full, height: 142, alignment: .topLeading)
    }

    @ViewBuilder private var bottom: some View {
        if !b.freshness.isLive {
            FreshnessNote(freshness: b.freshness, updatedAt: b.updatedAt, l: b.l, now: b.now)
        } else {
            HStack(spacing: 0) {
                ForEach(Array(b.agents.enumerated()), id: \.element.id) { i, a in
                    if i > 0 { Color.clear.frame(width: QGrid.gutter, height: 1) }
                    QuotaAgentFooter(a: a, b: b, width: b.agents.count >= 3 ? QGrid.narrow : QGrid.wide,
                                     narrow: b.agents.count >= 3)
                }
            }
        }
    }

    // 一家：整宽的大舞台；中间空白用最紧的次级窗口填上（最多 2 行，不画条）；底部按配置放用量。
    private func solo(_ a: QAgent) -> some View {
        let middleWindows = Array(a.restByTightest.prefix(2))
        let overflowWindow = a.restByTightest.dropFirst(2).first
        let showOverflowWindow = b.config.footer == .windows && overflowWindow != nil
        return VStack(alignment: .leading, spacing: 0) {
            Link(destination: PalsLinks.usage(a.id)) {
                VStack(alignment: .leading, spacing: 0) {
                    QuotaSoloStage(a: a, b: b, number: 34)
                    ForEach(Array(middleWindows.enumerated()), id: \.element.id) { i, w in
                        QuotaCompactSecondaryRow(w: w, a: a, b: b, width: QGrid.full).gap(i == 0 ? 5 : 2)
                    }
                }
            }
            .buttonStyle(.plain)
            .opacity(b.freshness.dim)
            Spacer(minLength: 0)
            QHairH()
            Group {
                if !b.freshness.isLive {
                    FreshnessNote(freshness: b.freshness, updatedAt: b.updatedAt, l: b.l, now: b.now)
                } else if showOverflowWindow, let w = overflowWindow {
                    SmallWindowLine(w: w, b: b, siblings: a.allWindows)
                } else {
                    HStack(spacing: 0) {
                        if b.config.footer == .month {
                            QInline(label: b.l("30 天", "30d"), value: QFmt.tok(b.d30))
                            Spacer(minLength: 8)
                            QInline(label: b.l("30 天成本", "30d cost"), value: QFmt.usd(b.cost30))
                            Spacer(minLength: 8)
                            QInline(label: b.l("累计", "Lifetime"), value: QFmt.tok(b.life))
                        } else {
                            QInline(label: b.l("今日", "Today"), value: QFmt.tok(b.today))
                            Spacer(minLength: 8)
                            QInline(label: b.l("今日成本", "Cost today"), value: QFmt.usd(b.costToday))
                            Spacer(minLength: 8)
                            QInline(label: b.l("30 天", "30d"), value: QFmt.tok(b.d30))
                        }
                    }
                }
            }
            .row(14)
            .gap(9)
        }
    }
}
