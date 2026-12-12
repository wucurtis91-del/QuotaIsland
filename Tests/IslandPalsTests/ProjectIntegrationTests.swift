import XCTest
@testable import IslandPals
@testable import PalsCore

final class ProjectIntegrationTests:XCTestCase {
    private var suite = "test-island-" + UUID().uuidString
    private var settings: Settings!
    private var store: SessionStore!
    override func setUp() {
        settings = Settings(defaults:UserDefaults(suiteName:suite)!)
        settings.celebrateMinSeconds = 0
        settings.sound = false
        store = SessionStore(settings:settings)
    }
    override func tearDown() {
        store = nil; settings = nil
        UserDefaults.standard.removePersistentDomain(forName:suite)
    }
    func send(_ id:String,_ event:String, _ extra:[String:Any] = [:]) {
        var m: [String:Any] = ["agent":id, "event":event, "session":id,"projectPath":"/repo",
                                "cwd":"/repo","branch":"feature", "snippet":"secret title"]
        m.merge(extra){ _,v in v }
        store.handle(m)
    }
    private func finishWhileAway(_ ids: [String]) {
        let now = Date()
        store.projectTick(now, idle: 360)
        for id in ids {
            send("claude", "UserPromptSubmit", ["session":id])
            send("claude", "Stop", ["session":id])
        }
        store.projectTick(now.addingTimeInterval(1), idle: 0)
    }

    func testClearFinishedAlsoRemovesAwayResultsWithoutRegularCards() {
        settings.keepFinishedCards = false
        send("codex", "UserPromptSubmit")
        finishWhileAway(["one","two"])
        let model = IslandModel()
        model.briefingExpanded = true
        XCTAssertEqual(store.briefing.count, 2)
        XCTAssertTrue(store.visibleFinished.isEmpty)
        XCTAssertEqual(model.taskRowCount(store), 4)
        XCTAssertEqual(store.clearableFinished.count, 2)
        store.clearFinished()
        XCTAssertTrue(store.briefing.isEmpty)
        XCTAssertEqual(model.taskList(store).map(\.id), ["codex:codex"])
        XCTAssertEqual(model.taskRowCount(store), 1)
    }

    func testRemoveFinishedClearsBothCopiesOnlyForSelectedSession() throws {
        finishWhileAway(["one","two"])
        XCTAssertEqual(store.visibleFinished.count, 2)
        XCTAssertEqual(store.briefing.count, 2)
        XCTAssertEqual(store.clearableFinished.count, 2)
        let record = try XCTUnwrap(store.visibleFinished.first { $0.id == "claude:one" }?.recordID)
        store.clearFinished([record])
        XCTAssertEqual(store.visibleFinished.map(\.id), ["claude:two"])
        XCTAssertEqual(store.briefing.map(\.id), ["claude:two"])
        store.clearFinished()
        XCTAssertTrue(store.briefing.isEmpty)
        XCTAssertTrue(store.visibleFinished.isEmpty)
    }

    func testClearFinishedPreservesWaitingAndFailedNotices() {
        let now = Date()
        store.projectTick(now, idle: 360)
        send("codex", "PreToolUse", ["tool":"request_user_input_async","question":"Choose?",
                                     "expectReply":true,"requestId":"unanswered"])
        send("claude","UserPromptSubmit")
        send("claude","StopFailure")
        send("claude","UserPromptSubmit",["session":"success"])
        send("claude","Stop",["session":"success"])
        store.projectTick(now.addingTimeInterval(1), idle: 0)
        XCTAssertEqual(store.briefing.map(\.result), [.waiting,.failed,.done])
        store.clearFinished()
        XCTAssertEqual(store.briefing.map(\.result), [.waiting,.failed])
        XCTAssertEqual(store.pendingRequest?.id, "unanswered")
        XCTAssertTrue(store.visibleSessions.contains { $0.key == "codex:codex" && $0.waiting })
    }

    func testClearingSnapshotKeepsLaterTurnsAndHiddenResults() {
        finishWhileAway(["one","two"])
        let snapshot = store.clearableFinished
        send("claude","UserPromptSubmit",["session":"one"])
        send("claude","Stop",["session":"one"])
        store.clearFinished(snapshot)
        XCTAssertEqual(store.visibleFinished.map(\.id), ["claude:one"])
        XCTAssertTrue(store.briefing.isEmpty)

        settings.keepFinishedCards = false
        finishWhileAway(["three"])
        settings.setFocus(.presentation)
        XCTAssertTrue(store.visibleBriefing.isEmpty)
        store.clearFinished()
        settings.setFocus(.normal)
        XCTAssertEqual(store.visibleBriefing.map(\.id), ["claude:three"])
    }

    func testQuietStillRetainsCardsAndFailureWhileManualModeExpires() {
        let now = Date()
        settings.setFocus(.quiet,minutes:30,now:now)
        send("claude","UserPromptSubmit");send("claude","Stop")
        XCTAssertNil(store.burst)
        XCTAssertEqual(store.quietCompletions,1)
        XCTAssertEqual(store.finished.count,1)
        send("codex","UserPromptSubmit");send("codex","StopFailure")
        XCTAssertEqual(store.displayedBurst?.kind,.error)
        settings.expireFocus(at:now.addingTimeInterval(1801))
        XCTAssertEqual(settings.focus,.normal)
    }
    func testPresentationHidesDataAndReturnsCardsWithoutAnswering() {
        var actions = [String]()
        store.onSendReply = { _,d in actions.append(d["action"] as? String ?? "");return true }
        send("codex","UserPromptSubmit")
        send("codex","PreToolUse",["tool":"request_user_input_async","question":"secret question","expectReply":true,"requestId":"r"])
        XCTAssertNotNil(store.pendingRequest)
        settings.setFocus(.presentation)
        XCTAssertNil(store.pendingRequest)
        XCTAssertEqual(actions,["passthrough"])
        XCTAssertFalse(store.visibleSessions.first!.title.contains("secret"))
        XCTAssertNil(store.visibleSessions.first!.cwd)
        XCTAssertNil(store.visibleSessions.first!.branch)
        XCTAssertFalse(store.visibleSessions.first!.waitingReason.contains("secret"))
        send("codex","StopFailure")
        XCTAssertFalse(store.displayedBurst?.subtitle.contains("secret") ?? true)
        XCTAssertFalse(store.visibleFinished.first?.title.contains("secret") ?? true)
        settings.setFocus(.normal)
        XCTAssertEqual(store.visibleFinished.first?.session.branch,"feature")
    }
    func testContextWarningsNeedACrossingAndCompactionResetsTheSnapshot() {
        send("codex","UserPromptSubmit",["contextUsed":83,"contextLimit":100])
        XCTAssertEqual(store.sessions.first?.contextFraction,0.83)
        XCTAssertNil(store.burst)
        send("codex","PreToolUse",["tool":"Read","contextUsed":93,"contextLimit":100])
        XCTAssertEqual(store.burst?.moment,.context)
        send("codex","PreCompact")
        XCTAssertNil(store.sessions.first?.contextFraction)
        XCTAssertEqual(store.burst?.kind,.compacting)
    }
    func testExplicitPlansChildrenAndProjects() {
        send("claude","UserPromptSubmit")
        send("claude","SubagentStart",["subagentId":"child","subagentType":"reader"])
        send("claude","PreToolUse",["tool":"TodoWrite","plan":["items":["done","active"],"current":"Run tests"]])
        let s = store.sessions.first
        XCTAssertEqual(s?.plan?.doneCount,1)
        XCTAssertEqual(s?.stepTitle,"Run tests")
        XCTAssertEqual(s?.subtaskNames["child"],"reader")
        XCTAssertEqual(s?.projectPath,"/repo")
        send("claude","SubagentStop",["subagentId":"child"])
        XCTAssertTrue(store.sessions[0].subtaskNames.isEmpty)
    }
    func testPreviewsDoNotSendResponsesOrAdvanceRealTasks() {
        for kind in ["egg-safe","briefing","collision","ensemble","context","quota"] {
            let store = SessionStore(settings:settings)
            store.demo(kind:kind,agent:.codex)
            XCTAssertTrue(store.displayedBurst?.isPreview == true,kind)
            XCTAssertNotNil(store.burst?.moment)
            store.demo(kind:"clear",agent:nil)
            XCTAssertNil(store.burst)
            XCTAssertTrue(store.sessions.isEmpty)
            XCTAssertTrue(store.finished.isEmpty)
        }
    }
    func testSafeModeOnlyForRareCodexErrorsAndOneDayCooldown() {
        let d = UserDefaults(suiteName:suite)!
        let now = Date()
        XCTAssertFalse(MascotDirector.safeModeDue(.claude,now:now,roll:0,defaults:d))
        XCTAssertFalse(MascotDirector.safeModeDue(.codex,now:now,roll:1,defaults:d))
        XCTAssertTrue(MascotDirector.safeModeDue(.codex,now:now,roll:0,defaults:d))
        XCTAssertFalse(MascotDirector.safeModeDue(.codex,now:now,roll:0,defaults:d))
        XCTAssertTrue(MascotDirector.safeModeDue(.codex,now:now.addingTimeInterval(86401),roll:0,defaults:d))
    }

    func testNestedFamiliesAppliedBeforeAndAfterHooksAvoidSameTaskWarning() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("x".utf8).write(to:path)
        defer { try? FileManager.default.removeItem(at:path) }
        send("codex","UserPromptSubmit")
        send("codex","UserPromptSubmit",["session":"grandchild"])
        store.setFamilies(["grandchild":"child","child":"codex","loop":"loop"],for:.codex)
        send("codex","UserPromptSubmit",["session":"child"])
        XCTAssertEqual(Set(store.sessions.map(\.rootKey)),["codex:codex"])
        for sid in ["codex","grandchild","child"] {
            send("codex","PreToolUse",["session":sid,"observed":true,"ts":Date().timeIntervalSince1970,
                 "verifiedWrites":[path.path],"tool":"apply_patch"])
        }
        XCTAssertTrue(store.collisions.isEmpty)
        send("claude","UserPromptSubmit")
        send("claude","PreToolUse",["observed":true,"ts":Date().timeIntervalSince1970,"verifiedWrites":[path.path],"tool":"Edit"])
        XCTAssertEqual(store.collisions.count,1)
        XCTAssertEqual(store.collisions.first?.sessions.count,2)
    }

    func testLateFailureCancelsGroupCelebrationForADifferentSource() {
        settings.celebrateMinSeconds = 900
        send("claude","UserPromptSubmit")
        send("codex","UserPromptSubmit")
        send("claude","Stop")
        send("codex","Stop")
        XCTAssertEqual(store.burst?.moment,.ensemble([.claude,.codex]))
        send("claude","StopFailure")
        XCTAssertEqual(store.burst?.kind,.error)
        XCTAssertEqual(store.finished.first { $0.id == "claude:claude" }?.failed,true)
    }

    func testFilesOpenInlineAndPresentationHidesSupplementalRows() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".pdf").resolvingSymlinksInPath()
        try Data("sample".utf8).write(to:path)
        defer { try? FileManager.default.removeItem(at:path) }
        send("claude","UserPromptSubmit")
        send("claude","Stop",["outputs":[path.path]])
        let model = IslandModel()
        XCTAssertEqual(model.taskRowCount(store),1)
        model.expandedDeliveryID = "claude:claude"
        XCTAssertEqual(model.taskRowCount(store),2)
        XCTAssertEqual(model.taskList(store).map(\.id).first,"claude:claude")
        settings.setFocus(.presentation)
        XCTAssertEqual(model.taskRowCount(store),1)
        XCTAssertEqual(model.taskList(store).count,1)
        store.removeFinished("claude:claude")
        XCTAssertEqual(model.taskRowCount(store),0)
    }
}
