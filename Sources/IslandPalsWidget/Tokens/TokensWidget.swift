import SwiftUI
import WidgetKit
import PalsCore

// 「Token 活动」小组件：中号、大号。上线时和额度小组件一样：
//   .containerBackground(for: .widget) { TokensWidgetBackground(family:) }
//   .contentMarginsDisabled()（内边距全由这里自己负责）
//   .containerBackgroundRemovable(true)
//
// 中号 364×170，内容区 334×142：
//   页眉（小伙伴站在发丝线上 · Token 活动 · 近 13 周 · 图例）
//   13 周热力图 │ 今日 / 30 天 / 累计
//
// 大号 364×382，内容区 334×350：上半块和中号一模一样，下面两段用发丝线隔开：
//   30 天成本估算（左：合计 + 今日；右：30 根线性柱，今天金色）
//   各家用量表（小吉祥物 + 名字 / 今日 / 30 天 / 30 天成本）

enum TokensWidgetSpec {
    static let kind = "com.keao.islandpals.tokens-widget"
    static let families: [WidgetFamily] = [.systemMedium, .systemLarge]
}

struct TokensWidgetBackground: View {
    let family: WidgetFamily
    var body: some View { PalsGlassBackground() }
}

struct TokensWidgetView: View {
    let snapshot: WidgetQuotaSnapshot?
    let family: WidgetFamily
    let now: Date
    var config: PalsWidgetConfig = .default
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let b = QBoard(snapshot, now: now, config: config, theme: theme)
        let pad: EdgeInsets = family == .systemMedium
            ? EdgeInsets(top: 14, leading: 15, bottom: 14, trailing: 15)
            : EdgeInsets(top: 16, leading: 15, bottom: 16, trailing: 15)
        let isEmpty = b.freshness == .noData || b.missingAgent != nil
        PalsFit(family: family) {
            Group {
                if b.freshness == .noData {
                    EmptyStage(l: b.l, family: family)
                } else if let missing = b.missingAgent {
                    EmptyStage(l: b.l, family: family, only: missing)
                } else if family == .systemMedium {
                    TokensMedium(b: b)
                } else {
                    TokensLarge(b: b)
                }
            }
            .padding(pad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isEmpty ? .center : .topLeading)
        }
        .widgetURL(b.tapURL)
        .environment(\.locale, b.l.locale)
    }
}

struct TokensMedium: View {
    let b: QBoard
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TokensHeader(b: b) { TokensHeaderTrailing(b: b) }
            Spacer(minLength: 0)
            TokensHeatAndStats(b: b).opacity(b.freshness.dim)
        }
        .frame(width: QGrid.full, height: 142, alignment: .topLeading)
    }
}

struct TokensLarge: View {
    let b: QBoard
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TokensHeader(b: b) { TokensHeaderTrailing(b: b) }
            TokensHeatAndStats(b: b).opacity(b.freshness.dim).gap(12)
            Spacer(minLength: 10)
            QHairH()
            Spacer(minLength: 10)
            TokensCostBand(b: b).opacity(b.freshness.dim)
            Spacer(minLength: 10)
            QHairH()
            Spacer(minLength: 8)
            TokensAgentTable(b: b)
            if b.agents.count == 1 { soloExtras.gap(6) }
        }
        .frame(width: QGrid.full, height: 350, alignment: .topLeading)
    }

    /// 只有一家时表格只有一行：补一行这一家能说清的读数（近 7 天、峰值那天、活跃天数），把底部填实。
    private var soloExtras: some View {
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return HStack(spacing: 0) {
            QInline(label: b.l("近 7 天", "7 days"), value: QFmt.tok(b.agents.first?.d7 ?? b.d7))
            Spacer(minLength: 8)
            if b.seriesIsTotal {
                QInline(label: b.l("全部 · 峰值", "All · peak"),
                        value: b.peak.map { ($0.date.map { f.string(from: $0) + " " } ?? "") + QFmt.tok($0.tokens) } ?? "—")
            } else {
                QInline(label: b.l("峰值", "Peak"),
                        value: b.peak.map { ($0.date.map { f.string(from: $0) + " " } ?? "") + QFmt.tok($0.tokens) } ?? "—")
            }
            Spacer(minLength: 8)
            QInline(label: b.l("活跃", "Active"),
                    value: b.days.isEmpty ? "—" : b.l("\(b.activeDays) 天", "\(b.activeDays) d"))
        }
        .row(14)
        .opacity(b.freshness.dim)
    }
}
