import SwiftUI
import WidgetKit
import PalsCore

// 「额度」小组件的入口视图。上线时：
//   .containerBackground(for: .widget) { QuotaWidgetBackground(family:) }
//   .contentMarginsDisabled()（内边距全由这里自己负责）
//   .containerBackgroundRemovable(true)
// 时间线条目把快照（读不到就是 nil，绝不回落到假数字）、条目时间和配置交给 QuotaWidgetView。

enum QuotaWidgetSpec {
    static let kind = "com.keao.islandpals.quota-widget"     // 沿用线上 kind，已放好的小组件不丢
    static let families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge]
}

struct QuotaWidgetBackground: View {
    let family: WidgetFamily
    var body: some View { PalsGlassBackground() }
}

struct QuotaWidgetView: View {
    let snapshot: WidgetQuotaSnapshot?
    let family: WidgetFamily
    let now: Date
    var config: PalsWidgetConfig = .default
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let b = QBoard(snapshot, now: now, config: config, theme: theme)
        let pad: EdgeInsets = {
            switch family {
            case .systemSmall: return EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
            case .systemMedium: return EdgeInsets(top: 14, leading: 15, bottom: 14, trailing: 15)
            default: return EdgeInsets(top: 16, leading: 15, bottom: 16, trailing: 15)
            }
        }()
        let isEmpty = b.freshness == .noData || b.missingAgent != nil
        PalsFit(family: family) {
            Group {
                if b.freshness == .noData {
                    EmptyStage(l: b.l, family: family)
                } else if let missing = b.missingAgent {
                    EmptyStage(l: b.l, family: family, only: missing)
                } else {
                    switch family {
                    case .systemSmall: QuotaSmall(b: b)
                    case .systemMedium: QuotaMedium(b: b)
                    case .systemLarge: QuotaLarge(b: b)
                    default: QuotaXLarge(b: b)
                    }
                }
            }
            .padding(pad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isEmpty ? .center : .topLeading)
        }
        .widgetURL(b.tapURL)
        .environment(\.locale, b.l.locale)
    }
}
