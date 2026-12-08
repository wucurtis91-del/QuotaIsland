import SwiftUI
import WidgetKit
import PalsCore

// 三种小组件的登记表：id、名称、支持的尺寸、背景、内容。
// 渲染台按这张表出图；上线时 WidgetBundle 里的三个 Widget 也照这张表写（kind / 名称 / supportedFamilies），
// 背景放进 containerBackground(for: .widget)，内容放进 AppIntentConfiguration 的视图闭包。

struct PalsWidgetKind {
    let id: String                     // 渲染台里的短名（build.sh 的 kind 参数）
    let kind: String                   // WidgetKit 的 kind
    let name: (zh: String, en: String)
    let blurb: (zh: String, en: String)
    let families: [WidgetFamily]
    let background: (WidgetFamily) -> AnyView
    let content: (_ snapshot: WidgetQuotaSnapshot?, _ family: WidgetFamily, _ now: Date, _ config: PalsWidgetConfig) -> AnyView
}

enum PalsWidgetRegistry {
    static let all: [PalsWidgetKind] = [
        PalsWidgetKind(
            id: "quota", kind: QuotaWidgetSpec.kind,
            name: ("QuotaIsland · 额度", "QuotaIsland · Quota"),
            blurb: ("各家 AI 还剩多少额度、什么时候重置", "How much quota each AI has left"),
            families: QuotaWidgetSpec.families,
            background: { AnyView(QuotaWidgetBackground(family: $0)) },
            content: { AnyView(QuotaWidgetView(snapshot: $0, family: $1, now: $2, config: $3)) }),
        PalsWidgetKind(
            id: "pal", kind: PalWidgetSpec.kind,
            name: ("QuotaIsland · AI 状态", "QuotaIsland · AI Status"),
            blurb: ("一只 AI 吉祥物此刻的状态与额度", "What an AI mascot is up to"),
            families: PalWidgetSpec.families,
            background: { AnyView(PalWidgetBackground(family: $0)) },
            content: { AnyView(PalWidgetView(snapshot: $0, family: $1, now: $2, config: $3)) }),
        PalsWidgetKind(
            id: "tokens", kind: TokensWidgetSpec.kind,
            name: ("QuotaIsland · Token 活动", "QuotaIsland · Token Activity"),
            blurb: ("用量、成本和最近几周的热力图", "Usage, cost and recent activity"),
            families: TokensWidgetSpec.families,
            background: { AnyView(TokensWidgetBackground(family: $0)) },
            content: { AnyView(TokensWidgetView(snapshot: $0, family: $1, now: $2, config: $3)) }),
    ]

    static func find(_ id: String) -> PalsWidgetKind? { all.first { $0.id == id } }
}
