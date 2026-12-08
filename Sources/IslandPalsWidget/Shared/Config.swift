import Foundation

// 小组件的可配置项。上线时是「编辑小组件」里的选项（AppIntent 配置意图里的参数，见
// widget-platform/exp/Sources/ProbeWidget/ProbeIntents.swift），由时间线条目把选中的值转成这个结构体交给视图；
// 渲染台里直接构造。视图只认这个结构体，不碰 AppIntents。

struct PalsWidgetConfig: Equatable {
    enum Agent: String, CaseIterable { case all, claude, codex, antigravity }
    /// 底部看什么：今日用量 / 30 天用量 / 其他额度窗口。
    enum Footer: String, CaseIterable { case today, month, windows }

    var agent: Agent = .all
    var footer: Footer = .today
    var showCountdown: Bool = true

    static let `default` = PalsWidgetConfig()
}

/// 点击跳转（主 App 要登记 islandpals:// 并处理这些路径）。
enum PalsLinks {
    static let settingsUsage = URL(string: "islandpals://settings/usage")!
    static let usage = URL(string: "islandpals://usage")!
    static let open = URL(string: "islandpals://open")!
    static func usage(_ agent: String) -> URL {
        URL(string: "islandpals://usage/\(agent)") ?? settingsUsage
    }
}
