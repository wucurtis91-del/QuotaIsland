import Foundation
import Combine

/// Local subscription balances only. Never log prompts, paths, accounts or tokens.
struct QuotaTrendHistory: Codable, Equatable {
    struct Sample: Codable, Equatable {
        var time: Date
        var remaining: Double
        var reset: Date?

        /// A gap, refill or changed reset means the two readings cannot measure consumption together.
        func follows(_ prior: Sample) -> Bool {
            guard time > prior.time, time.timeIntervalSince(prior.time) <= 1800,
                  remaining <= prior.remaining else { return false }
            switch (prior.reset, reset) {
            case (nil, nil): return true
            case let (old?, new?): return time < old && abs(new.timeIntervalSince(old)) <= 60
            default: return false
            }
        }
    }

    struct Series {
        let start: Date
        let end: Date
        let samples: [Sample]

        /// Only add real declines in a continuous segment. Don't interpolate sleep or resets.
        var consumed: Double? {
            var sum: Double?
            for (prior, next) in zip(samples, samples.dropFirst()) where next.follows(prior) {
                sum = (sum ?? 0) + (prior.remaining - next.remaining)
            }
            return sum
        }
    }

    private var readings = [String: [Sample]]()
    private static let retention: TimeInterval = 30 * 86400

    func series(for id: String, days: Int, now: Date) -> Series {
        let start = now.addingTimeInterval(-Double(days) * 86400)
        let samples = readings[id]?.filter { $0.time >= start && $0.time <= now } ?? []
        return Series(start: start, end: now, samples: samples)
    }

    @discardableResult
    mutating func ingest(_ quotas: [AgentQuota], now: Date, maxAge: TimeInterval = 1200) -> Bool {
        var changed = false
        let cutoff = now.addingTimeInterval(-Self.retention)
        for key in Array(readings.keys) {
            if let oldest = readings[key]?.first, oldest.time < cutoff {
                readings[key]?.removeAll { $0.time < cutoff }
                if readings[key]?.isEmpty == true { readings.removeValue(forKey: key) }
                changed = true
            }
        }
        for quota in quotas where !quota.isAwaitingRefresh && (0...100).contains(quota.remainingPercent) &&
            (0...maxAge).contains(now.timeIntervalSince(quota.fetchedAt)) && (quota.resetsAt ?? .distantFuture) > now {
            let sample = Sample(time: quota.fetchedAt, remaining: quota.remainingPercent, reset: quota.resetsAt)
            let key = quota.id
            if let previous = readings[key]?.last {
                guard sample.time > previous.time else { continue }
                // Keep the initial point and one real reading per 10 minutes, plus discontinuities.
                if sample.follows(previous) && sample.time.timeIntervalSince(previous.time) < 600 {
                    guard sample.remaining != previous.remaining || sample.reset != previous.reset else { continue }
                    if let prior = readings[key]?.dropLast().last, previous.follows(prior),
                       sample.time.timeIntervalSince(prior.time) < 600 {
                        readings[key]?.removeLast()
                    }
                }
            }
            readings[key, default: []].append(sample)
            changed = true
        }
        return changed
    }

    static var file: URL {
        URL.applicationSupportDirectory.appendingPathComponent("IslandPals/quota-trends-v1.plist")
    }

    static func load(from url: URL = file) -> Self {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16_000_000,
              let data = try? Data(contentsOf: url),
              let history = try? PropertyListDecoder().decode(Self.self, from: data) else { return Self() }
        return history
    }

    func save(to url: URL = file) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// Read on the main queue. Persistence and collection stay on the monitor queue.
final class QuotaTrendModel: ObservableObject {
    static let shared = QuotaTrendModel()
    @Published var history = QuotaTrendHistory()
    @Published var saveFailed = false
}

struct QuotaAdvice: Equatable {
    let limiting: AgentQuota
    let compared: Int
    let projectedShortage: Bool
    let skippedShortage: Bool

    /// Compare only active, recent windows. A stale or exhausted window disqualifies its group.
    /// Antigravity's independent model groups should never be treated as a single balance.
    static func choose(_ rows: [AgentQuota], now: Date) -> Self? {
        struct Choice {
            let limiting: AgentQuota
            let firstShortage: Date?
        }
        let groups = Dictionary(grouping: rows) { row -> String in
            guard row.agent == .antigravity,
                  let group = row.window.components(separatedBy: " · ").first, group != row.window else {
                return row.agent.rawValue
            }
            return row.agent.rawValue + "|" + group
        }
        var eligible = [Choice]()
        var observed = Set<AgentKind>()
        for group in groups.values {
            guard group.allSatisfy({ q in
                !q.isAwaitingRefresh && q.outlook != .stale && q.issue != .offline &&
                (0...1200).contains(now.timeIntervalSince(q.fetchedAt)) &&
                (q.resetsAt ?? .distantFuture) > now && (0...100).contains(q.remainingPercent)
            }), let limit = group.min(by: { ($0.remainingPercent, $0.id) < ($1.remainingPercent, $1.id) })
            else { continue }
            observed.insert(limit.agent)
            guard limit.remainingPercent >= 5 else { continue }
            let shortage = group.compactMap { quota -> Date? in
                guard case let .projection(empty, _, _) = quota.outlook, let reset = quota.resetsAt,
                      reset.timeIntervalSince(empty) >= 300 else { return nil }
                return empty
            }.min()
            eligible.append(Choice(limiting: limit, firstShortage: shortage))
        }
        guard observed.count > 1 else { return nil }
        // Prefer windows without a projected shortage. If all are at risk, preserve the longest runway.
        let best = eligible.sorted { lhs, rhs in
            let a = lhs.limiting, b = rhs.limiting
            if (a.remainingPercent < 20) != (b.remainingPercent < 20) {
                return a.remainingPercent >= 20
            }
            if lhs.firstShortage != rhs.firstShortage {
                return (lhs.firstShortage ?? .distantFuture) > (rhs.firstShortage ?? .distantFuture)
            }
            if a.remainingPercent != b.remainingPercent { return a.remainingPercent > b.remainingPercent }
            if a.resetsAt != b.resetsAt { return (a.resetsAt ?? .distantFuture) < (b.resetsAt ?? .distantFuture) }
            return a.id < b.id
        }.first
        guard let best else { return nil }
        return Self(limiting: best.limiting, compared: observed.count, projectedShortage: best.firstShortage != nil,
                    skippedShortage: best.firstShortage == nil && eligible.contains { $0.firstShortage != nil })
    }
}
