import SwiftUI
import WidgetKit
import PalsCore
import Darwin

// MARK: - 沙盒安全快照读取（读不到返回 nil，绝不回落到假数字）

enum PalsSnapshotReader {
    /// 沙盒扩展内 FileManager.homeDirectoryForCurrentUser 指向容器目录，取真实家目录需查 getpwuid。
    static func realHomeURL() -> URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static func candidateURLs() -> [URL] {
        var out: [URL] = []
        if let group = Bundle.main.object(forInfoDictionaryKey: "PalsAppGroupIdentifier") as? String,
           !group.isEmpty,
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            out.append(container.appendingPathComponent("widget-snapshot.json"))
        }
        out.append(
            realHomeURL()
                .appendingPathComponent("Library/Application Support/IslandPals/widget-snapshot.json")
        )
        return out
    }

    static func load() -> WidgetQuotaSnapshot? {
        for url in candidateURLs() {
            if let snap = WidgetQuotaSnapshot.load(from: url) {
                return snap
            }
        }
        return nil
    }

    /// 仅用于 WidgetKit placeholder(in:) 骨架图（系统会自动施加 .redacted(reason: .placeholder)）。
    static func placeholder(now: Date = Date()) -> WidgetQuotaSnapshot {
        let cal = Calendar.current
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")
        let lf = DateFormatter()
        lf.dateFormat = "MM/dd"
        let series: [WidgetQuotaSnapshot.DayBar] = (0..<28).reversed().compactMap { offset in
            guard let d = cal.date(byAdding: .day, value: -offset, to: now) else { return nil }
            let tok = Int64(((offset * 37 + 19) % 100 + 20) * 1_000_000)
            return .init(day: df.string(from: d), label: lf.string(from: d), tokens: tok, costUSD: Double(tok) / 2_000_000)
        }
        return WidgetQuotaSnapshot(
            updatedAt: now,
            items: [
                .init(
                    agent: "claude",
                    displayName: "Claude",
                    remainingPercent: 82,
                    window: "每周",
                    resetsAt: now.addingTimeInterval(3600 * 52),
                    mood: "normal",
                    windows: [
                        .init(title: "每周", remainingPercent: 82, resetsAt: now.addingTimeInterval(3600 * 52)),
                        .init(title: "每周 · Fable", remainingPercent: 96, resetsAt: now.addingTimeInterval(3600 * 52)),
                    ],
                    todayTokens: 120_000_000,
                    todayCostUSD: 84,
                    thirtyDayTokens: 2_400_000_000,
                    thirtyDayCostUSD: 1_240,
                    lifetimeTokens: 4_800_000_000,
                    sevenDayTokens: 640_000_000,
                    activeSessions: 1,
                    activity: "writing",
                    sessionTitle: nil
                ),
                .init(
                    agent: "antigravity",
                    displayName: "Antigravity",
                    remainingPercent: 74,
                    window: "Gemini · 每周",
                    resetsAt: now.addingTimeInterval(3600 * 96),
                    mood: "normal",
                    windows: [
                        .init(title: "Gemini · 每周", remainingPercent: 74, resetsAt: now.addingTimeInterval(3600 * 96)),
                        .init(title: "Claude/GPT · 每周", remainingPercent: 60, resetsAt: now.addingTimeInterval(3600 * 80)),
                    ],
                    todayTokens: 0,
                    todayCostUSD: 0,
                    thirtyDayTokens: 146_000_000,
                    thirtyDayCostUSD: 78,
                    lifetimeTokens: 146_000_000,
                    sevenDayTokens: 31_000_000,
                    activeSessions: 0,
                    activity: nil,
                    sessionTitle: nil
                ),
            ],
            recentDaily: Array(series.suffix(7)),
            language: QL.isEnglish(nil) ? "en" : "zh",
            dailySeries: series,
            heartbeatAt: now,
            appExitedAt: nil
        )
    }
}

// MARK: - 时间线（至少「现在」+ 15 分钟后两条 + 重置前 1 小时 / 10 分钟 / 重置后 1 秒 / 午夜，上限 12 条）

struct PalsWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetQuotaSnapshot?
    let config: PalsWidgetConfig
}

enum PalsTimeline {
    static let refreshInterval: TimeInterval = 15 * 60
    static let maxEntries = 12

    static func entries(now: Date, snapshot: WidgetQuotaSnapshot?, config: PalsWidgetConfig) -> [PalsWidgetEntry] {
        var dates = Set<Date>()
        dates.insert(now)
        dates.insert(now.addingTimeInterval(refreshInterval))
        for t in PalsFreshness.transitions(snapshot, after: now) {
            dates.insert(t)
        }
        let sorted = dates.sorted()
        let capped = Array(sorted.prefix(maxEntries))
        return capped.map { PalsWidgetEntry(date: $0, snapshot: snapshot, config: config) }
    }

    static func timeline(now: Date, snapshot: WidgetQuotaSnapshot?, config: PalsWidgetConfig) -> Timeline<PalsWidgetEntry> {
        let list = entries(now: now, snapshot: snapshot, config: config)
        return Timeline(entries: list, policy: .after(now.addingTimeInterval(refreshInterval)))
    }
}

struct PalsStaticProvider: TimelineProvider {
    let config: PalsWidgetConfig

    init(config: PalsWidgetConfig = .default) {
        self.config = config
    }

    func placeholder(in context: Context) -> PalsWidgetEntry {
        let now = Date()
        return PalsWidgetEntry(date: now, snapshot: PalsSnapshotReader.placeholder(now: now), config: config)
    }

    func getSnapshot(in context: Context, completion: @escaping (PalsWidgetEntry) -> Void) {
        let now = Date()
        let snap = PalsSnapshotReader.load()
        completion(PalsWidgetEntry(date: now, snapshot: snap, config: config))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PalsWidgetEntry>) -> Void) {
        let now = Date()
        let snap = PalsSnapshotReader.load()
        completion(PalsTimeline.timeline(now: now, snapshot: snap, config: config))
    }
}

// MARK: - 三个小组件容器（仅背景放 containerBackground，内容层无铺满底色）

private struct QuotaWidgetRoot: View {
    @Environment(\.widgetFamily) private var family
    let entry: PalsWidgetEntry

    var body: some View {
        QuotaWidgetView(snapshot: entry.snapshot, family: family, now: entry.date, config: entry.config)
            .containerBackground(for: .widget) {
                QuotaWidgetBackground(family: family)
            }
    }
}

private struct PalWidgetRoot: View {
    @Environment(\.widgetFamily) private var family
    let entry: PalsWidgetEntry

    var body: some View {
        PalWidgetView(snapshot: entry.snapshot, family: family, now: entry.date, config: entry.config)
            .containerBackground(for: .widget) {
                PalWidgetBackground(family: family)
            }
    }
}

private struct TokensWidgetRoot: View {
    @Environment(\.widgetFamily) private var family
    let entry: PalsWidgetEntry

    var body: some View {
        TokensWidgetView(snapshot: entry.snapshot, family: family, now: entry.date, config: entry.config)
            .containerBackground(for: .widget) {
                TokensWidgetBackground(family: family)
            }
    }
}

// MARK: - 三种小组件（使用 StaticConfiguration；AppIntentConfiguration 需 scripts/build.sh 补 appintentsmetadataprocessor）

struct IslandPalsQuotaWidget: Widget {
    let kind = QuotaWidgetSpec.kind

    var body: some WidgetConfiguration {
        let l = QL(en: QL.isEnglish(nil))
        return StaticConfiguration(kind: kind, provider: PalsStaticProvider()) { entry in
            QuotaWidgetRoot(entry: entry)
        }
        .configurationDisplayName(l("QuotaIsland · 额度", "QuotaIsland · Quota"))
        .description(l("各家 AI 剩余额度与重置倒计时，点一下直达偏好设置。",
                       "Remaining quota and reset countdowns for your AIs. Click to open preferences."))
        .supportedFamilies(QuotaWidgetSpec.families)
        .contentMarginsDisabled()
        .containerBackgroundRemovable(true)
    }
}

struct IslandPalsPalWidget: Widget {
    let kind = PalWidgetSpec.kind

    var body: some WidgetConfiguration {
        let l = QL(en: QL.isEnglish(nil))
        return StaticConfiguration(kind: kind, provider: PalsStaticProvider()) { entry in
            PalWidgetRoot(entry: entry)
        }
        .configurationDisplayName(l("QuotaIsland · AI 状态", "QuotaIsland · AI Status"))
        .description(l("查看 AI 吉祥物此刻在做什么与剩余额度，点一下直达偏好设置。",
                       "See what your AI mascot is doing alongside its remaining quota."))
        .supportedFamilies(PalWidgetSpec.families)
        .contentMarginsDisabled()
        .containerBackgroundRemovable(true)
    }
}

struct IslandPalsTokensWidget: Widget {
    let kind = TokensWidgetSpec.kind

    var body: some WidgetConfiguration {
        let l = QL(en: QL.isEnglish(nil))
        return StaticConfiguration(kind: kind, provider: PalsStaticProvider()) { entry in
            TokensWidgetRoot(entry: entry)
        }
        .configurationDisplayName(l("QuotaIsland · Token 活动", "QuotaIsland · Token Activity"))
        .description(l("最近几周 Token 活动热力图、用量统计与成本估算。",
                       "Recent token activity heatmap, usage totals, and estimated cost."))
        .supportedFamilies(TokensWidgetSpec.families)
        .contentMarginsDisabled()
        .containerBackgroundRemovable(true)
    }
}

@main
struct IslandPalsWidgetBundle: WidgetBundle {
    var body: some Widget {
        IslandPalsQuotaWidget()
        IslandPalsPalWidget()
        IslandPalsTokensWidget()
    }
}
