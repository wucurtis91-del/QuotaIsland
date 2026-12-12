import Foundation

/// 监控模块内部用的一条额度读数。发给岛之前会换成 Contracts 里的 AgentQuota。
struct QuotaReading: Equatable {
    var agent: AgentKind
    /// 窗口的稳定标识，用来在不同来源之间对上同一个窗口，比如 "5h"、"weekly"、"weekly:fable"。
    var windowKey: String
    /// Antigravity 的模型分组（"Gemini Models"、"Claude and GPT models"），别家为 nil。
    var group: String?
    /// 剩余百分比 0...100。
    var remainingPercent: Double
    var resetsAt: Date?
    /// 数据从哪来（显示给人看）。
    var source: String
    /// 这条数据是什么时候测的（不是我们读文件的时间）。
    var fetchedAt: Date
    /// agy 里没用过的模型组（100%、没有重置时间）。由 QuotaMerger 标记：
    /// 心情要看它（「配置的组还满着」和「这个组不存在」不一样），但不显示在岛上。
    var unused = false
    var isAwaitingRefresh = false

    /// 合并用的键：同一家、同一组、同一窗口。
    var mergeKey: String {
        [agent.rawValue, group.map(QuotaNaming.groupKey) ?? "-", windowKey].joined(separator: "|")
    }

    var asAgentQuota: AgentQuota {
        AgentQuota(agent: agent,
                   window: QuotaNaming.displayName(windowKey: windowKey, group: group),
                   remainingPercent: remainingPercent,
                   resetsAt: resetsAt,
                   source: source,
                   fetchedAt: fetchedAt, isAwaitingRefresh: isAwaitingRefresh)
    }
}

/// 窗口名字、分组名字的统一写法。
enum QuotaNaming {
    /// 把各来源五花八门的窗口名统一成 windowKey。scope 是只算某个模型的额度（比如 Fable）。
    /// cross-ai 遇到同名窗口会写成 "weekly#2"：先把 "#2" 拿下来，规范化前半段，最后再接回去，免得和第一个窗口撞键。
    static func windowKey(name: String?, minutes: Double?, scope: String? = nil) -> String {
        var n = (name ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        var dup = ""
        if let r = n.range(of: #"#\d+$"#, options: .regularExpression) {
            dup = String(n[r])
            n = String(n[..<r.lowerBound])
        }
        var base: String
        switch n {
        case "5h", "five_hour", "session", "five hour", "five_hour_limit":
            base = "5h"
        case "weekly", "seven_day", "week", "weekly_all", "7d":
            base = "weekly"
        case "30d", "monthly", "month":
            base = "30d"
        case "daily", "day", "1d":
            base = "daily"
        default:
            if let m = minutes {
                switch Int(m.rounded()) {
                case 300: base = "5h"
                case 1440: base = "daily"
                case 10080: base = "weekly"
                case 43200: base = "30d"
                default: base = n.isEmpty ? "m\(Int(m.rounded()))" : n
                }
            } else {
                base = n.isEmpty ? "unknown" : n
            }
        }
        if let s = scope?.trimmingCharacters(in: .whitespaces), !s.isEmpty {
            base += ":" + s.lowercased()
        }
        return base + dup
    }

    /// 同一份数据里出现了同键的窗口时，给后来的加上 "#2"、"#3"，保证谁都不会在合并时被吞掉。
    /// 编号会避开这份数据里本来就有的键（比如文件里已经写了 "weekly#2"）。
    static func uniquified(_ readings: [QuotaReading]) -> [QuotaReading] {
        let original = Set(readings.map(\.mergeKey))
        var used = Set<String>()
        return readings.map { r in
            var r = r
            if used.contains(r.mergeKey) {
                var base = r.windowKey
                if let s = base.range(of: #"#\d+$"#, options: .regularExpression) { base = String(base[..<s.lowerBound]) }
                var n = 2
                repeat {
                    r.windowKey = base + "#\(n)"
                    n += 1
                } while used.contains(r.mergeKey) || original.contains(r.mergeKey)
            }
            used.insert(r.mergeKey)
            return r
        }
    }

    static func groupKey(_ group: String) -> String {
        let g = group.lowercased()
        if g.contains("gemini") { return "gemini" }
        if g.contains("claude") || g.contains("gpt") { return "claude-gpt" }
        return g
    }

    static func displayName(windowKey: String, group: String?) -> String {
        var key = windowKey
        var dupNote = ""
        if let r = key.range(of: #"#\d+$"#, options: .regularExpression) {
            dupNote = "（第 \(key[r].dropFirst()) 个）"
            key = String(key[..<r.lowerBound])
        }
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        let base: String
        switch parts.first ?? "" {
        case "5h": base = "5 小时"
        case "weekly": base = "每周"
        case "30d": base = "30 天"
        case "daily": base = "每天"
        default:
            if let first = parts.first, first.hasPrefix("m"), let mins = Int(first.dropFirst()) {
                base = mins % 60 == 0 ? "\(mins / 60) 小时" : "\(mins) 分钟"
            } else {
                base = parts.first ?? key
            }
        }
        var name = base
        if parts.count > 1 { name += " · " + prettyScope(parts[1]) }
        name += dupNote
        if let g = group {
            switch groupKey(g) {
            case "gemini": name = "Gemini · " + name
            case "claude-gpt": name = "Claude/GPT · " + name
            default: name = g + " · " + name
            }
        }
        return name
    }

    private static func prettyScope(_ s: String) -> String {
        s.prefix(1).uppercased() + s.dropFirst()
    }
}

/// 各来源的时间格式不一样："2026-12-07T20:00:00Z"、带 6 位小数和 +00:00 的、秒级时间戳。
enum QuotaDates {
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ value: Any?) -> Date? {
        switch value {
        case let s as String:
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return nil }
            // 去掉小数秒再解析，ISO8601DateFormatter 不一定认 6 位小数。
            let noFraction = trimmed.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
            if let d = plain.date(from: noFraction) { return d }
            if let n = Double(trimmed) { return fromNumber(n) }
            return nil
        case let n as NSNumber:
            return fromNumber(n.doubleValue)
        default:
            return nil
        }
    }

    /// 秒或毫秒时间戳都认。1970 年附近的值（比如 agy 用来表示「没有」的 0）当作没有。
    static func fromNumber(_ n: Double) -> Date? {
        guard n > 100_000_000 else { return nil }
        return Date(timeIntervalSince1970: n > 100_000_000_000 ? n / 1000 : n)
    }

    /// agy 用 1970-01-01T00:00:00Z 表示「还没开始计时」，当作没有重置时间。
    static func meaningful(_ d: Date?) -> Date? {
        guard let d, d.timeIntervalSince1970 > 100_000_000 else { return nil }
        return d
    }
}
