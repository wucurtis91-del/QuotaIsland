import Foundation

/// One rolling two-hour history per provider, model group and quota window.
/// Only provider observation times count. Polling the same cache again adds no evidence.
struct QuotaForecastHistory: Codable, Equatable {
    private struct Sample: Codable, Equatable {
        let time: Date
        let remaining: Double
    }

    private struct Window: Codable, Equatable {
        var reset: Date
        var samples: [Sample]
    }

    private var windows: [String: Window] = [:]

    /// Carry over only measured points in the matching active cycle when upgrading.
    func seedTrends(for readings: [QuotaReading], now: Date) -> [AgentQuota] {
        var points = [AgentQuota]()
        for reading in readings where !reading.isAwaitingRefresh {
            guard let old = windows[reading.mergeKey], let next = reading.resetsAt,
                  old.reset > now, abs(old.reset.timeIntervalSince(next)) <= 60 else { continue }
            for sample in old.samples where sample.time < reading.fetchedAt &&
                (0...7200).contains(now.timeIntervalSince(sample.time)) {
                var point = reading.asAgentQuota
                point.fetchedAt = sample.time
                point.remainingPercent = sample.remaining
                point.resetsAt = old.reset
                points.append(point)
            }
        }
        return points
    }

    mutating func project(_ readings: [QuotaReading], now: Date) -> [AgentQuota] {
        let cutoff = now.addingTimeInterval(-2 * 3600)
        windows = windows.filter { window in
            window.value.reset > now && (window.value.samples.last?.time ?? .distantPast) >= cutoff
        }
        return readings.map { reading in
            var quota = reading.asAgentQuota
            quota.outlook = reading.isAwaitingRefresh ? .stale : forecast(reading, now: now, cutoff: cutoff)
            return quota
        }
    }

    private mutating func forecast(_ reading: QuotaReading, now: Date, cutoff: Date) -> QuotaOutlook {
        let time = reading.fetchedAt
        let remaining = reading.remainingPercent
        guard (0...1200).contains(now.timeIntervalSince(time)), (0...100).contains(remaining) else { return .stale }
        guard let reset = reading.resetsAt, reset > now else { return .unknownReset }
        let key = reading.mergeKey
        var window = windows[key] ?? Window(reset: reset, samples: [])
        if let last = window.samples.last {
            guard time >= last.time else { return .stale }
            // Restarts, refills, quota changes and gaps after sleep begin a new baseline.
            if abs(reset.timeIntervalSince(window.reset)) > 60 || remaining > last.remaining ||
                time.timeIntervalSince(last.time) > 1800 {
                window.samples.removeAll()
            }
        }
        window.reset = reset
        window.samples.removeAll { $0.time < cutoff }
        let sample = Sample(time: time, remaining: remaining)
        if let last = window.samples.last,
           floor(last.time.timeIntervalSince1970 / 60) == floor(time.timeIntervalSince1970 / 60) {
            window.samples[window.samples.count - 1] = sample
        } else {
            window.samples.append(sample)
        }
        windows[key] = window

        if remaining == 0 { return .empty }
        guard window.samples.count >= 3, let first = window.samples.first else { return .collecting }
        let span = time.timeIntervalSince(first.time)
        guard span >= 1800 else { return .collecting }
        let used = first.remaining - remaining
        guard used > 0 else { return .flat }
        // One rounded change in a whole hour is insufficient evidence for
        // extrapolation. In particular, a 0.1 point tick can move a weekly
        // projection by hours while the actual balance stays unchanged.
        let decreases = zip(window.samples,window.samples.dropFirst()).filter { $0.remaining > $1.remaining }.count
        guard decreases >= 2 else { return .collecting }
        let rate = used * 3600 / span
        return .projection(emptyAt: time.addingTimeInterval(remaining * 3600 / rate),
                           pointsPerHour: rate, observedMinutes: Int(span / 60))
    }
}
