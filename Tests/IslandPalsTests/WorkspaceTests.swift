import XCTest
@testable import IslandPals

final class WorkspaceTests: XCTestCase {
    let now = Date(timeIntervalSince1970:1_800_000_000)
    func session(_ agent: AgentKind,_ id: String,project:String? = "/repo",parent:String? = nil) -> PalSession {
        var s = PalSession(key:agent.rawValue+":"+id,agent:agent,sessionId:id,title:"Title "+id,startedAt:now,
                           enteredAt:now,lastEventAt:now,activity:.writing,activityAt:now)
        s.projectPath = project; s.rootSessionId = parent
        return s
    }

    func testAwayBriefIsSinglePrioritizedAndHasNoStaleRequests() {
        var away = AwayTracker()
        let a = session(.claude,"a"), b = session(.codex,"b"), c = session(.antigravity,"c"), d = session(.antigravity,"d")
        away.record(a,.done,at:now)
        away.record(b,.failed,at:now)
        away.record(c,.waiting,at:now)
        away.record(d,.waiting,at:now)
        XCTAssertTrue(away.update(now:now.addingTimeInterval(290),idle:295,waiting:[c.key]).isEmpty)
        XCTAssertTrue(away.update(now:now.addingTimeInterval(305),idle:310,waiting:[c.key]).isEmpty)
        let brief = away.update(now:now.addingTimeInterval(312),idle:1,waiting:[c.key])
        XCTAssertEqual(brief.map(\.session.key),[c.key,b.key,a.key])
        XCTAssertTrue(away.update(now:now.addingTimeInterval(313),idle:0,waiting:[c.key]).isEmpty)
        away.record(d,.done,at:now.addingTimeInterval(319))
        _ = away.update(now:now.addingTimeInterval(326),idle:0,waiting:[])
        _ = away.update(now:now.addingTimeInterval(709),idle:384,waiting:[])
        XCTAssertTrue(away.update(now:now.addingTimeInterval(710),idle:0,waiting:[]).isEmpty)
    }

    func testConcurrentEditsUsePhysicalPathActiveIndependentSessionsAndCooldown() {
        var edits = EditTracker()
        let a = session(.claude,"a"), b = session(.codex,"b"), child = session(.claude,"c",parent:"a")
        func add(_ s: PalSession, _ file:String = "/repo/a", active:Set<String> = [a.key,b.key,child.key],seconds:Double = 0)->EditCollision? {
            edits.write(s,path:file,active:active,at:now.addingTimeInterval(seconds))
        }
        XCTAssertNil(add(a)); XCTAssertNil(add(child))
        XCTAssertNil(add(b,"/worktree/a"))
        XCTAssertNotNil(add(b,seconds:2)); XCTAssertNil(add(a,seconds:5))
        XCTAssertNil(add(a,seconds:120)); XCTAssertNil(add(b,active:[b.key],seconds:121))
        XCTAssertNil(add(a,seconds:241))
    }

    func testGroupsKeepBranchesAndElevateWaitingChildren() {
        let a = session(.claude,"a"), b = session(.codex,"b"), inactive = session(.codex,"u",project:nil)
        var child = session(.claude,"c",project:nil,parent:"a")
        child.waiting = true
        let groups = ProjectGroup.make([b,a,inactive,child],priority:[])
        XCTAssertEqual(groups.count,2)
        XCTAssertEqual(groups.first?.roots.first?.key,a.key)
        XCTAssertEqual(groups.first?.children[a.key]?.map(\.key),[child.key])
        XCTAssertEqual(groups.first?.roots.count,2)
    }

    func testCoordinatedFinishNeedsConcurrentIndependentAgentsNoFailures() {
        let a = session(.claude,"a"), b = session(.codex,"b"), c = session(.antigravity,"c")
        var tracker = TeamFinish()
        XCTAssertNil(tracker.finished(a,others:[b,c],success:true,at:now))
        XCTAssertNil(tracker.finished(b,others:[c],success:true,at:now))
        XCTAssertEqual(tracker.finished(c,others:[],success:true,at:now),[.claude,.codex,.antigravity])
        XCTAssertNil(tracker.finished(a,others:[],success:true,at:now))
        XCTAssertNil(tracker.finished(a,others:[b],success:false,at:now))
        XCTAssertNil(tracker.finished(b,others:[],success:true,at:now))
        XCTAssertNil(tracker.finished(a,others:[c],success:true,at:now))
        XCTAssertNil(tracker.finished(c,others:[],success:true,at:now.addingTimeInterval(901)))
    }

    func testQuotaRiskIsFreshBeforeResetAndDeduplicated() {
        var q = AgentQuota(agent:.codex,window:"5h",remainingPercent:8,resetsAt:now.addingTimeInterval(6000),
                           source:"local",fetchedAt:now,outlook:.projection(emptyAt:now.addingTimeInterval(3600),pointsPerHour:8,observedMinutes:120))
        var policy = RiskTracker()
        XCTAssertEqual(policy.newRisk(q,at:now)?.minutesEarly,40)
        XCTAssertNil(policy.newRisk(q,at:now))
        q.window = "Other"; q.fetchedAt = now.addingTimeInterval(-1800)
        XCTAssertNil(policy.newRisk(q,at:now))
        q.fetchedAt = now; q.resetsAt = now.addingTimeInterval(3000)
        XCTAssertNil(policy.newRisk(q,at:now))
        q.outlook = .collecting
        XCTAssertNil(policy.newRisk(q,at:now))
    }

    func testSingleRoundedDropCannotDriveAWeekLongWarning() {
        var history = QuotaForecastHistory()
        func sample(_ minute:Int,_ remaining:Double) -> AgentQuota {
            let fetched = now.addingTimeInterval(Double(minute * 60))
            let r = QuotaReading(agent:.claude,windowKey:"weekly",group:nil,remainingPercent:remaining,
                                 resetsAt:now.addingTimeInterval(240000),source:"fixture",fetchedAt:fetched)
            return history.project([r],now:fetched)[0]
        }
        _ = sample(0,6.4)
        _ = sample(20,6.3)
        _ = sample(40,6.3)
        XCTAssertEqual(sample(60,6.3).outlook,.collecting)
        XCTAssertNotNil(QuotaRisk(sample(65,6.1),at:now.addingTimeInterval(65*60)))
    }

    func testRemainingRunTimeIsDifferentFromTimeUntilReset() throws {
        let q = AgentQuota(agent:.codex,window:"weekly",remainingPercent:54,resetsAt:now.addingTimeInterval(525720),
                           source:"fixture",fetchedAt:now,outlook:.projection(emptyAt:now.addingTimeInterval(15120),pointsPerHour:12.86,observedMinutes:60))
        let risk = try XCTUnwrap(QuotaRisk(q,at:now))
        XCTAssertEqual(risk.minutesEarly,8510)
        XCTAssertEqual(risk.minutesRemaining,252)
        XCTAssertTrue(risk.summary.contains("4"))
        XCTAssertFalse(risk.summary.contains("141"))
        XCTAssertTrue(risk.detail.contains("60"))
    }

    func testGroupingKeepsTaskOrderAndNestedSessionIDsOnlyOnce() {
        let first = session(.claude,"a",project:"/Z")
        let child = session(.claude,"child",project:"/Z",parent:"a")
        let leaf = session(.claude,"leaf",project:"/other",parent:"child")
        let other = session(.codex,"b",project:"/A")
        let groups = ProjectGroup.make([first,other,child,leaf],priority:[])
        XCTAssertEqual(groups.map(\.id),["/Z","/A"])
        XCTAssertEqual(groups.first?.children[first.key]?.map(\.key),[child.key,leaf.key])
        let cycle = [session(.codex,"x",parent:"y"),session(.codex,"y",parent:"x")]
        let roots = ProjectGroup.make(cycle,priority:[]).flatMap(\.roots)
        XCTAssertEqual(Set(roots.map(\.key)),Set(cycle.map(\.key)))
    }
}
