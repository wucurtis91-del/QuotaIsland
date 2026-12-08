import Foundation

/// 把各来源的读数合成一份：同一个窗口只留最新的那条，过了重置时间的按 100% 算。
/// agy 里没用过的模型组不丢掉，只标上 unused：心情要靠它分清「配置的组还满着」和「这个组不存在」，
/// 显示时再用 visible(_:) 滤掉。
enum QuotaMerger {
    /// 同样新的读数，按来源可靠程度挑（数字越小越优先）。
    static func sourceRank(_ source: String) -> Int {
        // 直接问官方的最可靠；其次是官方客户端自己写下的（缓存、对话记录、agy 自己的输出）；cross-ai 转手的排最后。
        if source.hasPrefix(ClaudeOAuthUsageSource.sourceLabel) || source.hasPrefix(CodexAppServerSource.sourceLabel) { return 0 }
        if source.hasPrefix("Claude Code") || source.hasPrefix(CodexSessionLogSource.sourceLabel) { return 1 }
        if source.hasPrefix("agy") { return 1 }
        if source.hasPrefix("cross-ai") { return 2 }
        return 3
    }

    /// - Parameters:
    ///   - maxAge: 比这更旧的读数直接丢掉。
    static func merge(_ readings: [QuotaReading], now: Date, maxAge: TimeInterval = 48 * 3600) -> [QuotaReading] {
        var best: [String: QuotaReading] = [:]
        for var r in readings where now.timeIntervalSince(r.fetchedAt) <= maxAge {
            // agy 里没用过的模型组：100% 且没有重置时间。在换算「已过重置时间」之前就标好，
            // 免得把刚过重置时间、推算成 100% 的窗口也当成没用过。
            r.unused = r.group != nil && r.remainingPercent >= 99.95 && r.resetsAt == nil
            if let cur = best[r.mergeKey] {
                // 同一份数据被不同来源转手时 fetchedAt 会差几秒，差 60 秒以内按来源优先级挑。
                let newer = r.fetchedAt.timeIntervalSince(cur.fetchedAt)
                if newer > 60 || (abs(newer) <= 60 && sourceRank(r.source) < sourceRank(cur.source)) {
                    best[r.mergeKey] = r
                }
            } else {
                best[r.mergeKey] = r
            }
        }

        let order = Dictionary(uniqueKeysWithValues: AgentKind.allCases.enumerated().map { ($1, $0) })
        return best.values.map { r -> QuotaReading in
            var r = r
            if let reset = r.resetsAt, reset <= now {
                // 已经过了重置时间，新数据还没来：按满额算，标明是推算的。
                r.remainingPercent = 100
                r.resetsAt = nil
                r.source += "，已过重置时间"
            }
            return r
        }
        .sorted {
            if $0.agent != $1.agent { return order[$0.agent, default: 9] < order[$1.agent, default: 9] }
            if $0.remainingPercent != $1.remainingPercent { return $0.remainingPercent < $1.remainingPercent }
            return $0.mergeKey < $1.mergeKey
        }
    }

    /// 要显示在岛上的那些（去掉没用过的模型组）。
    static func visible(_ merged: [QuotaReading]) -> [QuotaReading] {
        merged.filter { !$0.unused }
    }
}
