import XCTest
@testable import IslandPals

/// 岛外停留时间：档位换算，以及停得久（含不限时）时周边出走的剧本改成循环播放。
final class OutingStayTests: XCTestCase {
    private let world = World(
        size: CGSize(width: 1512, height: 982), menuBarHeight: 38,
        cutout: CGRect(x: 680, y: 0, width: 152, height: 38),
        dock: DockInfo(edge: .hidden, thickness: 0, autohide: false, shelf: nil, shelfSource: "none"),
        windowLedges: [], dockLedge: nil,
        floor: Ledge(kind: .floor, y: 982, x0: -10_000, x1: 11_512))
    private let start = CGPoint(x: 640, y: 34)

    private func perimeter(_ agent: AgentKind, stay: Double) -> Timeline {
        var o = EscapeScript.Options()
        o.staySeconds = stay
        return EscapeScript.perimeter(agent: agent, start: start, world: world, options: o)
    }

    /// 满屏出岛演完转自由活动：半路停下干活时，停留按设置算，不按巡逻剩下的几秒（「不限时」时 6 秒就回岛的问题）。
    func testOnlyFullScreenAndKnockHandOverTheStayToLiveMode() {
        var o = EscapeScript.Options()
        o.staySeconds = .infinity
        for agent in AgentKind.allCases {
            XCTAssertTrue(EscapeScript.fullScreen(agent: agent, start: start, world: world, options: o).handsOverToLive, "\(agent)")
            XCTAssertTrue(EscapeScript.knock(agent: agent, start: start, target: CGPoint(x: 900, y: 400), options: o).handsOverToLive, "\(agent)")
            XCTAssertFalse(perimeter(agent, stay: .infinity).handsOverToLive, "\(agent)")
            XCTAssertFalse(perimeter(agent, stay: 30).handsOverToLive, "\(agent)")
        }
    }

    func testStopsRunFromAutoToUnlimited() {
        let stops = Settings.outingStayStops
        XCTAssertEqual(stops.first, 0)
        XCTAssertEqual(stops.last, Settings.outingStayUnlimited)
        XCTAssertTrue(stops.contains(300))
        XCTAssertTrue(stops.contains(3600))
        let finite = stops.filter { $0 >= 0 }
        XCTAssertEqual(finite, finite.sorted())
    }

    func testOldFiveSecondValuesSnapToTheNearestStop() {
        XCTAssertEqual(Settings.outingStayStops[Settings.outingStayStopIndex(for: 35)], 30)
        XCTAssertEqual(Settings.outingStayStops[Settings.outingStayStopIndex(for: 300)], 300)
        XCTAssertEqual(Settings.outingStayStops[Settings.outingStayStopIndex(for: 250)], 300)
        XCTAssertEqual(Settings.outingStayStopIndex(for: -1), Settings.outingStayStops.count - 1)
    }

    func testStayLimitMeaning() {
        let s = Settings(defaults: UserDefaults(suiteName: "OutingStayTests-\(UUID().uuidString)")!)
        s.outingStaySeconds = 0
        XCTAssertNil(s.outingStayLimit)
        s.outingStaySeconds = 1800
        XCTAssertEqual(s.outingStayLimit, 1800)
        s.outingStaySeconds = Settings.outingStayUnlimited
        XCTAssertEqual(s.outingStayLimit, .infinity)
    }

    func testShortStayKeepsTheWrittenOutPatrol() {
        let t = perimeter(.claude, stay: 60)
        XCTAssertNil(t.loop)
        XCTAssertTrue(t.duration.isFinite)
    }

    func testLongStayLoopsOneLapInsteadOfThousandsOfKeys() {
        for agent in [AgentKind.claude, .codex, .antigravity] {
            let short = perimeter(agent, stay: 60)
            let long = perimeter(agent, stay: 7200)
            XCTAssertNotNil(long.loop, "\(agent)")
            XCTAssertLessThan(long.keys.count, short.keys.count + 8, "\(agent)")
            // 停够两小时（凑整到整圈，最多多一圈）才回家
            let arrived = long.time(ofMark: "perimeter-arrival")!
            let lap = long.loop!.end - long.loop!.start
            XCTAssertGreaterThanOrEqual(long.duration - arrived, 7200, "\(agent)")
            XCTAssertLessThan(long.duration - arrived, 7200 + lap + 2, "\(agent)")
            // 回家的提示跟着往后推，不会在第一圈结束时就响
            let home = long.time(ofMark: "return-home")!
            XCTAssertGreaterThan(home, 7200, "\(agent)")
            XCTAssertTrue(long.cues(after: 0, upTo: long.loop!.end + 1).allSatisfy { $0 != .mark("return-home") }, "\(agent)")
        }
    }

    func testLoopEndsWhereItStartedSoTheTripHomeDoesNotJump() {
        let t = perimeter(.claude, stay: 600)
        let l = t.loop!
        let atLoopStart = t.sample(at: l.start).pos
        let justBeforeEnd = t.sample(at: l.until - 0.001).pos
        let atEnd = t.sample(at: t.duration).pos
        XCTAssertEqual(atLoopStart.x, atEnd.x, accuracy: 0.5)
        XCTAssertEqual(justBeforeEnd.x, atEnd.x, accuracy: 1.5)
        XCTAssertEqual(justBeforeEnd.y, atEnd.y, accuracy: 1.5)
    }

    func testUnlimitedStayNeverEndsAndKeepsPatrolling() {
        let t = perimeter(.codex, stay: .infinity)
        XCTAssertEqual(t.duration, .infinity)
        XCTAssertNil(t.time(ofMark: "return-home").flatMap { $0.isFinite ? $0 : nil })
        // 几天后照样在岛边来回走，位置不会跑飞
        let l = t.loop!
        let lap = l.end - l.start
        let laps = (3 * 86_400 / lap).rounded(.down)
        let later = t.sample(at: l.start + laps * lap + lap * 0.3)
        let early = t.sample(at: l.start + lap * 0.3)
        XCTAssertEqual(later.pos.x, early.pos.x, accuracy: 1)
        XCTAssertEqual(later.pos.y, early.pos.y, accuracy: 1)
    }

    func testReleasingAtTheIslandSendsItHome() {
        let feet = CGPoint(x: 756, y: 34)
        XCTAssertTrue(EscapeDirector.releasedAtIsland(CGPoint(x: 760, y: 20), islandFeet: feet))
        XCTAssertTrue(EscapeDirector.releasedAtIsland(CGPoint(x: 700, y: 70), islandFeet: feet))
        XCTAssertFalse(EscapeDirector.releasedAtIsland(CGPoint(x: 756, y: 300), islandFeet: feet))
        XCTAssertFalse(EscapeDirector.releasedAtIsland(CGPoint(x: 1100, y: 30), islandFeet: feet))
    }
}
