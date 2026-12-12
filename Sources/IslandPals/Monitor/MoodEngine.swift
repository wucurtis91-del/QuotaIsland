import Foundation

/// 额度 → 吉祥物心情。
/// - 只看「算心情的窗口」：Antigravity 只看 antigravityGroup 那一组（和 cross-ai 的 agy_quota_group 一致，
///   这一组整个不存在时才看全部）；别家看全部窗口。
/// - 最紧的窗口剩余低于 tiredBelow：tired；低于 exhaustedBelow：exhausted。回升要多过 hysteresis 才恢复，免得来回跳。
/// - 算心情的某个窗口刚重置：refreshed，持续 refreshedFor。只在按剩余算出来是 normal 时才显示，
///   别的窗口还很低时照样累。
/// - 不按数据新旧筛：重置之前剩余只会越用越少，旧的低读数仍然是上限；过了重置时间的等待新读数。
///   这样心情和岛上的额度小环看的是同一批窗口。
final class MoodEngine {
    var tiredBelow: Double = 20
    var exhaustedBelow: Double = 5
    var hysteresis: Double = 3
    var refreshedFor: TimeInterval = 10 * 60
    /// Antigravity 只看名字里带这个词的模型组；nil 或空表示全部一起看。
    var antigravityGroup: String? = "Gemini"

    private(set) var moods: [AgentKind: PalMood] = [:]
    /// 每家决定心情的那个窗口（算心情的窗口里剩得最少的）。岛上的额度小环用它，和心情保持一致。
    private(set) var primary: [AgentKind: QuotaReading] = [:]
    private var levels: [AgentKind: PalMood] = [:]          // 不含 refreshed 的底层心情
    private var refreshedUntil: [AgentKind: Date] = [:]

    private struct Seen {
        var remaining: Double
        var resetsAt: Date?
        var fetchedAt: Date
    }
    private var lastSeen: [String: Seen] = [:]
    /// 最近一次检测到的重置（给调试输出看）。
    private(set) var lastResets: [(agent: AgentKind, window: String, at: Date)] = []

    /// readings 是合并后的结果（QuotaMerger.merge 的输出，含 unused 的）。返回每家的心情；没有数据的那家不出现。
    @discardableResult
    func update(_ readings: [QuotaReading], now: Date) -> [AgentKind: PalMood] {
        var watchedByAgent: [AgentKind: [QuotaReading]] = [:]
        for agent in AgentKind.allCases {
            let group = relevant(readings.filter { $0.agent == agent }, agent: agent)
            let current = group.filter { !$0.isAwaitingRefresh }
            watchedByAgent[agent] = current
            if let key = primary[agent]?.mergeKey, !current.contains(where: { $0.mergeKey == key }) {
                levels[agent] = nil
            }
        }
        let watched = Set(watchedByAgent.values.flatMap { $0.map(\.mergeKey) })
        detectResets(readings, watched: watched, now: now)

        var result: [AgentKind: PalMood] = [:]
        var primaryNow: [AgentKind: QuotaReading] = [:]
        for agent in AgentKind.allCases {
            // readings 已按剩余从少到多排好，min 遇到并列时取排在前面的，每轮结果稳定。
            primaryNow[agent] = watchedByAgent[agent]?.min { $0.remainingPercent < $1.remainingPercent }
            let refreshing = refreshedUntil[agent].map { $0 > now } ?? false
            if !refreshing { refreshedUntil[agent] = nil }
            guard let lowest = watchedByAgent[agent]?.map(\.remainingPercent).min() else {
                levels[agent] = nil
                if refreshing { result[agent] = .refreshed }
                continue
            }
            let level = levelFor(lowest, previous: levels[agent] ?? .normal)
            levels[agent] = level
            if refreshing, level != .normal {
                // 别的窗口还很低，这次重置不显示；也别再为它安排一次没用的刷新。
                refreshedUntil[agent] = nil
            }
            result[agent] = (refreshing && level == .normal) ? .refreshed : level
        }
        moods = result
        primary = primaryNow
        return result
    }

    /// 下一次心情会自己变（refreshed 结束）的时间，调度方据此安排一次刷新。
    func nextMoodChange(after now: Date) -> Date? {
        refreshedUntil.values.filter { $0 > now }.min()
    }

    /// 算心情的窗口。Antigravity：配置的组只要还有窗口（哪怕都是没用过的 100%）就只看它；
    /// 一个都没有（比如 agy 改了组名）才退回看全部，和 cross-ai 的 group_split 一样。
    private func relevant(_ readings: [QuotaReading], agent: AgentKind) -> [QuotaReading] {
        guard agent == .antigravity, let g = antigravityGroup?.lowercased(), !g.isEmpty else { return readings }
        let inGroup = readings.filter { ($0.group ?? "").lowercased().contains(g) }
        return inGroup.isEmpty ? readings : inGroup
    }

    private func levelFor(_ remaining: Double, previous: PalMood) -> PalMood {
        if remaining < exhaustedBelow { return .exhausted }
        if previous == .exhausted, remaining < exhaustedBelow + hysteresis { return .exhausted }
        if remaining < tiredBelow { return .tired }
        if previous == .tired || previous == .exhausted, remaining < tiredBelow + hysteresis { return .tired }
        return .normal
    }

    private func detectResets(_ readings: [QuotaReading], watched: Set<String>, now: Date) {
        var seenNow: [String: Seen] = [:]
        for r in readings {
            let key = r.mergeKey
            let previous = lastSeen[key]
            // 重复读同一个过期缓存既不庆祝，也不丢掉原周期的对照值。
            if r.isAwaitingRefresh, let previous {
                seenNow[key] = previous
                continue
            }
            seenNow[key] = Seen(remaining: r.remainingPercent, resetsAt: r.resetsAt, fetchedAt: r.fetchedAt)
            guard let prev = previous, watched.contains(key), !r.isAwaitingRefresh,
                  r.fetchedAt > prev.fetchedAt, (0...refreshedFor).contains(now.timeIntervalSince(r.fetchedAt))
            else { continue }
            let confirmed: Bool
            if let reset = prev.resetsAt, reset <= now {
                // 不用旧缓存、超时的网络回复或刚唤醒时几小时前的重置来庆祝。
                confirmed = r.fetchedAt >= reset && now.timeIntervalSince(reset) < refreshedFor &&
                    prev.remaining < 90 && (r.resetsAt != nil || r.remainingPercent > prev.remaining)
            } else {
                confirmed = r.remainingPercent - prev.remaining >= 25 && prev.remaining < 75
            }
            if confirmed {
                forgetHysteresisIfBinding(r.agent, key: key)
                markReset(r.agent, window: r.asAgentQuota.window, now: now)
            }
        }

        // 窗口消失不代表重置。下次出现时从新读数开始。
        lastSeen = seenNow
    }

    /// 上一轮决定心情的窗口重置了：回差 (hysteresis) 是防同一个窗口在阈值上下来回跳的，
    /// 换成别的窗口决定心情后不该带着旧窗口的「累」。primary 此时还是上一轮的值。
    private func forgetHysteresisIfBinding(_ agent: AgentKind, key: String) {
        if primary[agent]?.mergeKey == key { levels[agent] = nil }
    }

    private func markReset(_ agent: AgentKind, window: String, now: Date) {
        refreshedUntil[agent] = now.addingTimeInterval(refreshedFor)
        lastResets.append((agent, window, now))
        if lastResets.count > 20 { lastResets.removeFirst(lastResets.count - 20) }
    }
}
