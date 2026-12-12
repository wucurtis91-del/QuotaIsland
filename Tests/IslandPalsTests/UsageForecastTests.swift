import XCTest
import AppKit
@testable import IslandPals

final class UsageForecastTests: XCTestCase {
    let now = Date(timeIntervalSince1970:1_800_000_000)

    func testEveryProviderForecastsItsOwnPace() {
        var history = QuotaForecastHistory()
        var current = [AgentQuota]()
        for n in 0...3 {
            let time = now.addingTimeInterval(Double(n-3)*1200)
            let samples = zip([AgentKind.claude,.codex,.antigravity],[8.0,12.0,6.0]).map { (agent,rate) in
                QuotaReading(agent:agent,windowKey:"weekly",group:agent == .antigravity ? "Gemini" : nil,
                             remainingPercent:60-rate*Double(n)/3,resetsAt:now.addingTimeInterval(108000),
                             source:"fixture",fetchedAt:time)
            }
            current = history.project(samples,now:time)
        }
        let risks = current.compactMap { QuotaRisk($0,at:now) }
        XCTAssertEqual(risks.map(\.quota.agent),[.claude,.codex,.antigravity])
        XCTAssertEqual(risks.map(\.minutesRemaining),[390,240,540])
    }

    func testEachWindowExplainsMissingForecastWithoutAddingAWarning() {
        var quota = AgentQuota(agent:.antigravity,window:"Gemini · 每周",remainingPercent:14,
                               resetsAt:now.addingTimeInterval(3600),source:"fixture",fetchedAt:now)
        var explanations = Set<String>()
        for outlook in [QuotaOutlook.flat,.stale,.collecting,.unknownReset,
                        .projection(emptyAt:now.addingTimeInterval(7200),pointsPerHour:7,observedMinutes:60)] {
            quota.outlook = outlook
            XCTAssertNil(QuotaRisk(quota,at:now))
            XCTAssertTrue(quota.usageHelp.contains("Gemini"))
            XCTAssertFalse(quota.outlookDetail.isEmpty)
            explanations.insert(quota.usageHelp)
        }
        XCTAssertEqual(explanations.count,5)
    }

    func testExpiredWindowExplainsWhatWasActuallyMeasured() {
        let previous = QuotaReading(agent: .codex, windowKey: "5h", group: nil, remainingPercent: 17,
                                    resetsAt: now, source: "cross-ai", fetchedAt: now.addingTimeInterval(-20))
        let cache = QuotaReading(agent: .codex, windowKey: "5h", group: nil, remainingPercent: 100,
                                 resetsAt: nil, source: "Codex app-server", fetchedAt: now.addingTimeInterval(-5))
        for inputs in [[cache, previous], [previous, cache]] {
            let merged = QuotaMerger.merge(inputs, now: now)
            var history = QuotaForecastHistory()
            var row = history.project(merged, now: now)[0]
            XCTAssertTrue(row.isAwaitingRefresh)
            XCTAssertFalse(row.runsOutBeforeReset)
            XCTAssertNil(QuotaRisk(row, at: now))
            let help = row.usageHelp
            XCTAssertTrue(help.contains("cross-ai"))
            XCTAssertTrue(help.contains("17%"))
            XCTAssertTrue(help.contains(row.fetchedAt.formatted(date: .abbreviated, time: .standard)))
            XCTAssertFalse(help.contains("100%"))
            row.issue = .offline
            XCTAssertNotEqual(row.usageHelp, help)
        }
    }

    func testLongestQuotaValuesHaveSpaceForAllDigits() {
        func width(_ text: String, _ font:NSFont) -> CGFloat {
            ceil((text as NSString).size(withAttributes:[.font:font]).width)
        }
        let labels = ["Antigravity Claude/GPT · 每周","Antigravity Gemini · 5 小时","Claude 每周 · Fable","Antigravity Claude/GPT · Weekly"]
        for label in labels {
            let need = width(label, .systemFont(ofSize:11,weight:.medium))*0.85 + 19
            XCTAssertLessThanOrEqual(need,PalCompactQuotaRow.providerWidth,label)
        }
        XCTAssertLessThanOrEqual(width("100%",.monospacedDigitSystemFont(ofSize:11,weight:.medium)),PalCompactQuotaRow.percentWidth)
        XCTAssertLessThanOrEqual(width("23小时59分",.monospacedDigitSystemFont(ofSize:10,weight:.regular)),PalCompactQuotaRow.resetWidth)
    }
}
