import SwiftUI
import WidgetKit

// 小号 170×170，内容区 142×142（四边 14）：142 = 24 格 × 6 − 2，地面条正好顶满两端。
//
//   Claude                 每周      ← 名字 + 大数字看的那个窗口
//
//   [吉祥物 5pt 一格]       98%      ← 站在自己的额度条上，右端大数字
//   ▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮
//   一笔一笔在写                     ← 它口吻的一句（数据旧了 / App 没开时换成新鲜度提示）
//   6天22小时后重置
//
// 整块只有一个点击目标（widgetURL）。地上的道具放不下，只留手里拿的、脸上的、头顶的。

struct PalSmall: View {
    let v: PalView
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    static let unit: CGFloat = 5
    static let stageH: CGFloat = 70

    var body: some View {
        let st = PalsStyle(mode, theme)
        let b = v.b, a = v.a, w = v.focus
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                QT(a.name, QW.title(12), st.name).fixedSize()
                Spacer(minLength: 0)
                // 右上角写「每周 剩余」：大数字后面放不下「剩余」，在这里说清楚它是剩余、不是已用。
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    PalWindowName(raw: w.rawTitle, l: b.l, color: st.faint)
                    QT(b.l("剩余", "left"), QW.label(10.5), st.faint).fixedSize()
                }
                .layoutPriority(-1)
            }
            .row(16)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom, spacing: 0) {
                    PalHeroFigure(v: v, unit: PalSmall.unit)
                    PalReadout(w: w, l: b.l, sizes: [34, 30, 26], allowLeft: false)
                        .frame(maxWidth: .infinity, alignment: .bottomTrailing)
                        .padding(.leading, 4)
                        .padding(.bottom, 3)
                }
                .frame(width: 142, height: PalSmall.stageH, alignment: .bottomLeading)
                QBar(cells: 24, value: w.percent.map { $0 / 100 }, color: st.bar(a.id, low: w.low), cellH: 6)
            }
            .opacity(v.dim)
            Group {
                if b.freshness.isLive {
                    PalVoiceLine(lines: v.voice.isEmpty ? [b.l("更新于 \(QFmt.clock(b.updatedAt))", "Updated \(QFmt.clock(b.updatedAt))")] : v.voice, color: a.working ? st.sub : st.sub)
                } else {
                    FreshnessNote(freshness: b.freshness, updatedAt: b.updatedAt, l: b.l, now: b.now, compact: true)
                }
            }
            .row(14).gap(8)
            // 关了倒计时：窗口名已经在右上角，这一行空着，不重复写。
            Group {
                if b.config.showCountdown { QuotaResetLine(w: w, b: b, withTitle: false, siblings: a.allWindows) } else { Color.clear }
            }
            .row(14).gap(1)
            .opacity(b.freshness.isLive ? 1 : v.dim)
        }
        .frame(width: 142, height: 142, alignment: .topLeading)
    }
}
