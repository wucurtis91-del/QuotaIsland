import XCTest
import PalsCore
@testable import IslandPals

final class WidgetRefreshTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 20000000)
    private var initial: WidgetQuotaSnapshot {
        .init(updatedAt:t,items:[.init(agent:"codex",displayName:"Codex",remainingPercent:21,
             window:"Weekly",resetsAt:t.addingTimeInterval(600),mood:"normal",activeSessions:1,
             activity:"typing",sessionTitle:"First")],language:"en")
    }

    func testTitleDoesNotRepaintTokenGraphs() {
        var next = initial
        next.items[0].sessionTitle = "Latest"
        XCTAssertEqual(WidgetRefresh.changed(initial,next), [.pal,.quota])
        next.items[0].activity = "reading"
        XCTAssertEqual(WidgetRefresh.changed(initial,next), [.pal,.quota,.tokens])
    }

    func testSeriesAndHeartbeatDoNotInvalidateUnrelatedViews() {
        var next = initial
        next.heartbeatAt = t.addingTimeInterval(5)
        XCTAssertTrue(WidgetRefresh.changed(initial,next).isEmpty)
        next.dailySeries = [.init(day:"2026-12-11",label:"F",tokens:92,costUSD:0)]
        XCTAssertEqual(WidgetRefresh.changed(initial,next), [.quota,.tokens])
        next.language = "zh"
        XCTAssertEqual(WidgetRefresh.changed(initial,next), [.pal,.quota,.tokens])
    }

    func testRapidChangesHaveAFixedTrailingDeadlineAndForcedRefreshBypassesIt() {
        var gate = WidgetRefresh()
        XCTAssertEqual(gate.delay(at:t,force:false), 0)
        XCTAssertEqual(gate.delay(at:t.addingTimeInterval(1),force:false),14)
        XCTAssertEqual(gate.delay(at:t.addingTimeInterval(12),force:false),3)
        XCTAssertEqual(gate.delay(at:t.addingTimeInterval(15),force:false),0)
        XCTAssertEqual(gate.delay(at:t.addingTimeInterval(16),force:true),0)
        XCTAssertEqual(gate.delay(at:t.addingTimeInterval(17),force:false),14)
    }
}
