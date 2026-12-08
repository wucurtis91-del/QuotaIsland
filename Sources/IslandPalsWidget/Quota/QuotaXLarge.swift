import SwiftUI
import WidgetKit

// 特大号 748×382：一整块看板。内容区 718×350（左右 15、上下 16）。
// 一横一竖两根发丝线把它分成 2×2 四格：
//
//   左上  额度（每家一栏 / 一家时的大舞台）     │  右上  成本（大数字 + 30 天线性柱图，矮而安静）
//   ─────────────────────────────────────────┼──────────────────────────────────────
//   左下  统计三联 + 各家用量表 / 一家时近 14 天柱图 │  右下  13 周热力图 + 四个读数
//
// 左 334、右 358、中缝 26；上 186、下 135、横缝 29。

struct QuotaXLarge: View {
    let b: QBoard
    static let right: CGFloat = 358
    static let top: CGFloat = 186
    static let bottom: CGFloat = 135

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                quota.opacity(b.freshness.dim)
                    .frame(width: QGrid.full, height: Self.top, alignment: .topLeading)
                Color.clear.frame(width: QGrid.gutter, height: 1)
                CostPanel(b: b, width: Self.right, chartHeight: 70).opacity(b.freshness.dim)
                    .frame(width: Self.right, height: Self.top, alignment: .topLeading)
            }
            QHairH().padding(.top, 14).padding(.bottom, 14)
            HStack(alignment: .top, spacing: 0) {
                usage.frame(width: QGrid.full, height: Self.bottom, alignment: .topLeading)
                Color.clear.frame(width: QGrid.gutter, height: 1)
                HeatPanel(b: b, freshnessInHeader: b.agents.count > 1)
                    .frame(width: Self.right, height: Self.bottom, alignment: .topLeading)
            }
        }
        .frame(width: 718, height: 350, alignment: .topLeading)
        .background(alignment: .topLeading) {
            QHairV().frame(width: 1, height: 350).offset(x: QGrid.full + QGrid.gutter / 2)
        }
    }

    @ViewBuilder private var quota: some View {
        if b.agents.count == 1 {
            let a = b.agents[0]
            Link(destination: PalsLinks.usage(a.id)) {
                VStack(alignment: .leading, spacing: 0) {
                    QuotaSoloStage(a: a, b: b, unit: 3, number: 46)
                    ForEach(Array(a.rest.prefix(2).enumerated()), id: \.element.id) { i, w in
                        QuotaSecondaryRow(w: w, a: a, b: b, cells: 56).gap(i == 0 ? 12 : 9)
                    }
                }
            }
            .buttonStyle(.plain)
        } else {
            QuotaColumns(b: b, secondaries: 2, footer: true)
                .frame(height: Self.top, alignment: .top)
        }
    }

    @ViewBuilder private var usage: some View {
        VStack(alignment: .leading, spacing: 0) {
            TokenTriad(b: b, third: .lifetime, cellWidth: QGrid.narrow, gutter: QGrid.gutter)
                .opacity(b.freshness.dim)
            Spacer(minLength: 0)
            if b.agents.count > 1 {
                QuotaAgentTable(b: b)
            } else {
                // 一家：用近 14 天的 Token 柱图把左下填满，和右边热力图底边对齐。
                ActivityBand(b: b, slots: 14, height: 40, showFreshness: !b.freshness.isLive)
            }
        }
    }
}

/// 各家用量小表：色块 + 名字 / 近 7 天 / 30 天 / 30 天成本。数字右对齐、等宽。
/// 「今日」已经在每家栏底，这里不重复。表头只放列名：列名和数字列同一个固定宽度，
/// 新鲜度提示 / 更新时间不进表头（挪到右下热力图的标题行），列名永远对得上下面的数字。
struct QuotaAgentTable: View {
    let b: QBoard
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme
    private let numW: CGFloat = 56

    var body: some View {
        let st = PalsStyle(mode, theme)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                QT(b.l("各家用量", "By agent"), QW.label(10.5), st.faint).fixedSize()
                Spacer(minLength: 6)
                head(b.l("近 7 天", "7d"))
                head(b.l("30 天", "30d"))
                head(b.l("30 天成本", "30d cost"))
            }
            .row(14)
            .probeOverflow(QGrid.full, "XL 各家用量表头")
            ForEach(Array(b.agents.enumerated()), id: \.element.id) { _, a in
                Link(destination: PalsLinks.usage(a.id)) {
                    HStack(spacing: 0) {
                        Rectangle().fill(st.accent(a.id)).frame(width: 6, height: 6)
                        QT(a.name, QW.title(12), st.name).fixedSize().padding(.leading, 8)
                        Spacer(minLength: 4)
                        cell(QFmt.tok(a.d7))
                        cell(QFmt.tok(a.d30))
                        cell(QFmt.usd(a.cost30))
                    }
                }
                .buttonStyle(.plain)
                .row(16)
                .gap(5)
                .opacity(b.freshness.dim)
            }
        }
    }

    private func head(_ s: String) -> some View {
        QT(s, QW.label(10.5), PalsStyle(mode, theme).faint).frame(width: numW, alignment: .trailing)
    }
    private func cell(_ s: String) -> some View {
        QT(s, QW.num(11.5), PalsStyle(mode, theme).name).frame(width: numW, alignment: .trailing)
    }
}
