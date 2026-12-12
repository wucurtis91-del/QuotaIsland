import Foundation

/// 把各来源的读数合成一份：同一个窗口只留最新的那条，过了重置时间的等待读数确认。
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
            guard (0...100).contains(r.remainingPercent), r.fetchedAt <= now.addingTimeInterval(60) else { continue }
            r.isAwaitingRefresh = r.resetsAt.map { $0 <= now } ?? false
            // agy 官方明确返回的未使用模型组。
            r.unused = r.group != nil && r.remainingPercent >= 99.95 && r.resetsAt == nil
            if let cur = best[r.mergeKey] {
                // 同一份数据被不同来源转手时 fetchedAt 会差几秒，差 60 秒以内按来源优先级挑。
                let newer = r.fetchedAt.timeIntervalSince(cur.fetchedAt)
                // 刚跨周期时，新的实测必须胜过仍在报告上一周期的高优先级来源。
                if cur.isAwaitingRefresh != r.isAwaitingRefresh {
                    let expired = cur.isAwaitingRefresh ? cur : r
                    let candidate = cur.isAwaitingRefresh ? r : cur
                    // 未注明重置时间的旧缓存也不能把已经到期的窗口变回可用。
                    if let reset = expired.resetsAt {
                        best[r.mergeKey] = candidate.fetchedAt >= reset ? candidate : expired
                    }
                } else {
                    let rank = sourceRank(r.source), oldRank = sourceRank(cur.source)
                    if newer > 60 || (abs(newer) <= 60 && (rank < oldRank || (rank == oldRank && newer > 0))) {
                        best[r.mergeKey] = r
                    }
                }
            } else {
                best[r.mergeKey] = r
            }
        }

        let order = Dictionary(uniqueKeysWithValues: AgentKind.allCases.enumerated().map { ($1, $0) })
        return best.values.sorted {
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
