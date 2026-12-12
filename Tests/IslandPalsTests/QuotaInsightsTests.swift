import XCTest
@testable import IslandPals

final class QuotaInsightsTests: XCTestCase {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private func q(_ agent: AgentKind, _ percent: Double, _ seconds: Double = 0,
                   _ reset: Double = 86_400, _ window: String = "每周") -> AgentQuota {
        AgentQuota(agent: agent, window: window, remainingPercent: percent, resetsAt: epoch.addingTimeInterval(reset),
                   source: "fixture", fetchedAt: epoch.addingTimeInterval(seconds))
    }

    func testHistoryKeepsWindowsSeparateAndBreaksAtRefillsGapsAndResets() throws {
        var history = QuotaTrendHistory()
        for item in [q(.codex, 70), q(.codex, 67, 300), q(.codex, 90, 620), q(.codex, 85, 780),
                     q(.codex, 10, 900, 345600), q(.codex, 4, 7200, 345600), q(.codex, 88, 7200, 8000, "5h")] {
            XCTAssertTrue(history.ingest([item], now: item.fetchedAt))
            XCTAssertFalse(history.ingest([item], now: item.fetchedAt))
        }
        let now = epoch.addingTimeInterval(7200)
        XCTAssertEqual(history.series(for: "codex:每周", days: 1, now: now).consumed, 8)
        XCTAssertEqual(history.series(for: "codex:5h", days: 1, now: now).samples.count, 1)
        XCTAssertNil(history.series(for: "codex:5h", days: 1, now: now).consumed)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try history.save(to: url)
        XCTAssertEqual(QuotaTrendHistory.load(from: url), history)
        try Data("corrupt".utf8).write(to: url)
        XCTAssertEqual(QuotaTrendHistory.load(from: url), QuotaTrendHistory())
    }

    func testHistorySkipsUnconfirmedAndStaleAndTrimsAtThirtyDays() {
        var history = QuotaTrendHistory()
        var stale = q(.claude, 20)
        XCTAssertFalse(history.ingest([stale], now: epoch.addingTimeInterval(1201)))
        stale.isAwaitingRefresh = true
        XCTAssertFalse(history.ingest([stale], now: epoch))
        XCTAssertFalse(history.ingest([q(.codex, 5, 0, 0)], now: epoch))
        for day in [0, 6, 29] {
            let row = q(.claude, 80, Double(day)*86400, 31*86400)
            history.ingest([row], now: row.fetchedAt)
        }
        let late = epoch.addingTimeInterval(29*86400+1)
        XCTAssertEqual([1,7,30].map { history.series(for: "claude:每周", days: $0, now: late).samples.count }, [1,1,3])
        XCTAssertTrue(history.ingest([], now: epoch.addingTimeInterval(31*86400)))
        XCTAssertEqual(history.series(for: "claude:每周", days: 30, now: late).samples.count, 2)
    }

    func testUpgradeReusesOnlyRecentReadingsFromTheMatchingCycle() {
        var forecast = QuotaForecastHistory()
        var row = QuotaReading(agent: .codex, windowKey: "weekly", group: nil,
                               remainingPercent: 64, resetsAt: epoch.addingTimeInterval(86400),
                               source: "fixture", fetchedAt: epoch)
        _ = forecast.project([row], now: epoch)
        let latest = epoch.addingTimeInterval(1500)
        row.fetchedAt = latest
        row.remainingPercent = 53
        let seeds = forecast.seedTrends(for: [row], now: latest)
        var trends = QuotaTrendHistory()
        XCTAssertTrue(trends.ingest(seeds, now: latest, maxAge: 7200))
        trends.ingest([row.asAgentQuota], now: latest)
        XCTAssertEqual(trends.series(for: row.asAgentQuota.id, days: 1, now: latest).consumed, 11)
        row.resetsAt = latest.addingTimeInterval(86400)
        XCTAssertTrue(forecast.seedTrends(for: [row], now: latest).isEmpty)
    }

    func testAdviceUsesTightestWindowAndAvoidsShortages() {
        let claude = q(.claude, 50)
        var codex = q(.codex, 85)
        XCTAssertEqual(QuotaAdvice.choose([codex, claude], now: epoch)?.limiting, codex)
        XCTAssertEqual(QuotaAdvice.choose([codex, claude, q(.codex, 12, 0, 18000, "5h")], now: epoch)?.limiting, claude)
        codex.outlook = .projection(emptyAt: epoch.addingTimeInterval(3600), pointsPerHour: 85, observedMinutes: 45)
        let advice = QuotaAdvice.choose([codex, claude], now: epoch)
        XCTAssertEqual(advice?.limiting, claude)
        XCTAssertTrue(advice?.skippedShortage == true)
        XCTAssertEqual(QuotaAdvice.choose([claude,q(.codex, 50, 0, 7200)], now: epoch)?.limiting.agent, .codex)
    }

    func testAdviceExcludesStaleAndKeepsModelGroupsIndependent() {
        let claude = q(.claude, 50)
        let gemini = q(.antigravity, 83, 0, 86400, "Gemini · 每周")
        let otherGroup = q(.antigravity, 1, 0, 21600, "Claude/GPT · 5 小时")
        XCTAssertEqual(QuotaAdvice.choose([claude, gemini, otherGroup], now: epoch)?.limiting, gemini)
        XCTAssertNil(QuotaAdvice.choose([gemini, otherGroup], now: epoch))
        XCTAssertNil(QuotaAdvice.choose([claude, q(.codex, 97, -1201)], now: epoch))
        var waiting = gemini
        waiting.isAwaitingRefresh = true
        XCTAssertNil(QuotaAdvice.choose([claude, waiting], now: epoch))
        XCTAssertNil(QuotaAdvice.choose([q(.claude, 0), q(.codex, 0)], now: epoch))
    }
}
