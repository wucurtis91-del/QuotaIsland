import Foundation
import PalsCore

/// WidgetKit renders the same three agents in all families, but only two show titles
/// and only two graph the daily series. Ignore heartbeat timestamps on ordinary updates.
struct WidgetRefresh {
    enum Kind: String, CaseIterable {
        case pal, quota, tokens
        var identifier: String { "com.keao.islandpals.\(rawValue)-widget" }
    }

    static func changed(_ old: WidgetQuotaSnapshot, _ new: WidgetQuotaSnapshot) -> Set<Kind> {
        let all = Set(Kind.allCases)
        guard old.language == new.language, old.items.count == new.items.count,
              old.appExitedAt == new.appExitedAt else { return all }
        var changes = Set<Kind>()
        if old.dailySeries != new.dailySeries || old.recentDaily != new.recentDaily {
            changes.formUnion([.quota, .tokens])
        }
        for (before, after) in zip(old.items,new.items) where before != after {
            var row = before
            if row.sessionTitle != after.sessionTitle {
                changes.formUnion([.pal, .quota])
                row.sessionTitle = after.sessionTitle
            }
            // Quota and Tokens include totals. All three also render today's activity
            // and a mascot whose pose depends on the agent state and quota.
            if row.lifetimeTokens != after.lifetimeTokens || row.sevenDayTokens != after.sevenDayTokens {
                changes.formUnion([.quota, .tokens])
                row.lifetimeTokens = after.lifetimeTokens
                row.sevenDayTokens = after.sevenDayTokens
            }
            if row != after { return all }
        }
        return changes
    }

    private var lastWrite: Date?
    mutating func delay(at now: Date, force: Bool) -> TimeInterval {
        if !force, let lastWrite {
            let elapsed = now.timeIntervalSince(lastWrite)
            if (0..<15).contains(elapsed) { return 15 - elapsed }
        }
        lastWrite = now
        return 0
    }
}
