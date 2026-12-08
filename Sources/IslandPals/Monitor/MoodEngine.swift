import Foundation

/// 额度 → 吉祥物心情。
/// - 只看「算心情的窗口」：Antigravity 只看 antigravityGroup 那一组（和 cross-ai 的 agy_quota_group 一致，
///   这一组整个不存在时才看全部）；别家看全部窗口。
/// - 最紧的窗口剩余低于 tiredBelow：tired；低于 exhaustedBelow：exhausted。回升要多过 hysteresis 才恢复，免得来回跳。
/// - 算心情的某个窗口刚重置：refreshed，持续 refreshedFor。只在按剩余算出来是 normal 时才显示，
///   别的窗口还很低时照样累。
/// - 不按数据新旧筛：重置之前剩余只会越用越少，旧的低读数仍然是上限；过了重置时间的已由 QuotaMerger 换成 100%。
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
        var agent: AgentKind
        var window: String
        var remaining: Double
        var resetsAt: Date?
        /// 上次见到它时，它算不算心情。
        var watched: Bool
    }
    private var lastSeen: [String: Seen] = [:]
    /// 最近一次检测到的重置（给调试输出看）。
    private(set) var lastResets: [(agent: AgentKind, window: String, at: Date)] = []

    /// readings 是合并后的结果（QuotaMerger.merge 的输出，含 unused 的）。返回每家的心情；没有数据的那家不出现。
    @discardableResult
    func update(_ readings: [QuotaReading], now: Date) -> [AgentKind: PalMood] {
        var watchedByAgent: [AgentKind: [QuotaReading]] = [:]
        for agent in AgentKind.allCases {
            watchedByAgent[agent] = relevant(readings.filter { $0.agent == agent }, agent: agent)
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
            let isWatched = watched.contains(r.mergeKey)
            let window = r.asAgentQuota.window
            seenNow[r.mergeKey] = Seen(agent: r.agent, window: window, remaining: r.remainingPercent,
                                       resetsAt: r.resetsAt, watched: isWatched)
            guard let prev = lastSeen[r.mergeKey] else { continue }   // 第一次见到：不算重置
            var didReset = false
            // 1) 之前记的重置时间已经过了，而且那时剩得不多（不然重置了也看不出变化）。
            if let prevReset = prev.resetsAt, prevReset <= now, prev.remaining < 90 {
                didReset = true
            }
            // 2) 数字一下子涨了很多：只有重置才会这样（额度只会越用越少）。
            if r.remainingPercent - prev.remaining >= 25, prev.remaining < 75 {
                didReset = true
            }
            // 不算心情的窗口（比如 Antigravity 另一组）重置了，不让吉祥物开心。
            if didReset, isWatched {
                forgetHysteresisIfBinding(r.agent, key: r.mergeKey)
                markReset(r.agent, window: window, now: now)
            }
        }

        // 这次没出现的窗口（比如 Claude 的 5 小时窗口闲着时变成 null）：重置时间一过就当它重置了，然后忘掉它，
        // 免得几小时后它再出现时拿旧数据对比，误报一次「刚重置」。重置时间没到或没有的先留着。
        var gone: [String] = []
        for (key, prev) in lastSeen where seenNow[key] == nil {
            guard let prevReset = prev.resetsAt, prevReset <= now else { continue }
            if prev.remaining < 90, prev.watched {
                forgetHysteresisIfBinding(prev.agent, key: key)
                markReset(prev.agent, window: prev.window, now: now)
            }
            gone.append(key)
        }
        for key in gone { lastSeen.removeValue(forKey: key) }
        for (k, v) in seenNow { lastSeen[k] = v }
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
