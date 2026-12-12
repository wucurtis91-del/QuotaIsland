import XCTest
@testable import IslandPals

final class CrossAITeamTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let suite = "test-teams-" + UUID().uuidString
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        .resolvingSymlinksInPath().appendingPathComponent(".cross-ai/teams")
    private var settings: Settings!
    private var store: SessionStore!
    override func setUp() {
        settings = Settings(defaults: UserDefaults(suiteName: suite)!)
        store = SessionStore(settings: settings)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent().deletingLastPathComponent())
        UserDefaults.standard.removePersistentDomain(forName: suite)
        store = nil
        settings = nil
    }

    @discardableResult
    private func publish(_ id: String = "t-0000000000ab12", _ overrides: [String: Any] = [:]) throws -> URL {
        let directory = root.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var data: [String: Any] = [
            "version": 1, "id": id, "status": "blocked", "updated": now.timeIntervalSince1970,
            "project": "Sample", "title": "Secret project", "completed": 1, "total": 2, "calls": 2,
            "max_calls": 4, "unread": 1, "tasks": [
                ["id":"ui","title":"View","owner":"claude","status":"done","detail":"Secret output","artifact":""],
                ["id":"test","title":"Verify","owner":"agy","status":"waiting","detail":"Need input","artifact":""]
            ]
        ]
        data.merge(overrides) { _,new in new }
        let url = directory.appendingPathComponent("island.json")
        try JSONSerialization.data(withJSONObject: data).write(to: url, options: .atomic)
        return url
    }

    func testNoFilesIsNoChangeAndSnapshotReplacedAtomically() throws {
        XCTAssertEqual(CrossAITeamReader.load(root: root, now: now), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        let url = try publish()
        let team = try XCTUnwrap(CrossAITeamReader.load(root:root,now:now).first)
        XCTAssertEqual(team.status, "blocked")
        XCTAssertTrue(team.needsAttention)
        XCTAssertEqual(team.tasks.first { $0.id == "test" }?.agent, .antigravity)
        XCTAssertEqual(team.statusCommand, "cross-ai team status t-0000000000ab12")
        try publish("t-0000000000ab12", ["status":"partial","unread":0])
        XCTAssertEqual(CrossAITeamReader.load(root:root,now:now).first?.status, "partial")
        try FileManager.default.removeItem(at: url)
        XCTAssertTrue(CrossAITeamReader.load(root:root,now:now).isEmpty)
    }

    func testNeverMakesACompletedSessionAndPresentationModeHidesSupplementaryRows() throws {
        try publish()
        let model = IslandModel()
        model.crossAITeams = CrossAITeamReader.load(root:root,now:now)
        XCTAssertEqual(model.taskRowCount(store), 1)
        model.expandedTeamID = "t-0000000000ab12"
        XCTAssertEqual(model.taskList(store).map(\.id), ["team-t-0000000000ab12","task-t-0000000000ab12-test","task-t-0000000000ab12-ui"])
        XCTAssertEqual(model.taskRowCount(store), 3)
        XCTAssertTrue(store.visibleFinished.isEmpty)
        XCTAssertNil(store.burst)
        settings.setFocus(.presentation)
        XCTAssertTrue(model.taskList(store).isEmpty)
        XCTAssertEqual(model.taskRowCount(store), 0)
        settings.setFocus(.normal)
        settings.toggle(.claude)
        XCTAssertEqual(model.taskList(store).map(\.id), ["team-t-0000000000ab12","task-t-0000000000ab12-test"])
        XCTAssertEqual(model.taskRowCount(store), 2)
        settings.toggle(.antigravity)
        XCTAssertEqual(model.taskRowCount(store), 0)
    }

    func testRejectsCorruptSnapshotsUnsafeRunIdentifiersAndSymbolicLinks() throws {
        let valid = try publish()
        try publish("t-00000000001234", ["id":"t-00000000001234;echo bad"])
        try publish("t-01")
        try publish("t-00000000000004", ["completed":0])
        try publish("t-00000000000005", ["version":2])
        try publish("t-00000000000006", ["completed":4])
        try publish("t-00000000000007", ["id":"t-00000000000086"])
        try publish("t-00000000000008", ["status":"done"])
        try publish("t-00000000000009", ["status":"unknown"])
        try publish("t-0000000000ab12;whoami")
        let broken = try publish("t-00000000000010")
        try Data("not JSON".utf8).write(to:broken)
        let other = try publish("t-00000000000011")
        let outside = root.deletingLastPathComponent().appendingPathComponent("elsewhere")
        try FileManager.default.moveItem(at: other, to: outside)
        try FileManager.default.createSymbolicLink(at: other, withDestinationURL: outside)
        XCTAssertEqual(CrossAITeamReader.load(root:root,now:now).map(\.id), ["t-0000000000ab12"])
        try Data(repeating:65,count:1_048_577).write(to:valid)
        XCTAssertTrue(CrossAITeamReader.load(root:root,now:now).isEmpty)
    }

    func testCompletedRunsExpireAndStaleWorkIsNotPresentedAsRunning() throws {
        try publish("t-00000000000001",["status":"running","updated":now.timeIntervalSince1970-7200])
        try publish("t-00000000000002",["status":"cancelled","updated":now.timeIntervalSince1970-86400])
        try publish("t-00000000000003",["status":"running","updated":now.timeIntervalSince1970+86400])
        try publish()
        let runs = CrossAITeamReader.load(root:root,now:now)
        XCTAssertEqual(runs.map(\.id), ["t-0000000000ab12","t-00000000000001"])
        XCTAssertTrue(runs[1].stale)
    }

    func testHiddenSnippetsNeverEnterVisibleRowContent() throws {
        try publish()
        let model = IslandModel()
        model.crossAITeams = CrossAITeamReader.load(root:root,now:now)
        settings.showSnippets = false
        let redacted = try XCTUnwrap(model.visibleTeams(store).first)
        XCTAssertTrue(redacted.project.isEmpty && redacted.title.isEmpty)
        XCTAssertTrue(redacted.tasks.allSatisfy { $0.title.isEmpty && $0.detail == nil && $0.artifact == nil })
        settings.showSnippets = true
        XCTAssertEqual(model.visibleTeams(store).first?.project, "Sample")
        settings.toggle(.claude)
        let filtered = try XCTUnwrap(model.visibleTeams(store).first)
        XCTAssertTrue(filtered.title.isEmpty)
        XCTAssertTrue(filtered.tasks.allSatisfy { $0.agent != .claude })
    }

    func testNoRedirectedTeamRootOrRunDirectories() throws {
        try publish()
        let fm = FileManager.default
        let redirect = root.deletingLastPathComponent().appendingPathComponent("alias")
        try fm.createSymbolicLink(at:redirect,withDestinationURL:root)
        XCTAssertTrue(CrossAITeamReader.load(root:redirect,now:now).isEmpty)
        let run = try publish("t-00000000000002").deletingLastPathComponent()
        let target = root.deletingLastPathComponent().appendingPathComponent("outside")
        try fm.moveItem(at:run,to:target)
        try fm.createSymbolicLink(at:run,withDestinationURL:target)
        XCTAssertEqual(CrossAITeamReader.load(root:root,now:now).count,1)
    }

    func testAcceptedRunRespectsCardPreferenceAndNeverTriggersBurst() throws {
        let id = "t-00000000000001"
        try publish(id,["status":"done","total":1,"completed":1,"unread":0,
                        "tasks":[["id":"verify","owner":"local","title":"Check","status":"done"]]])
        let model = IslandModel()
        model.crossAITeams = CrossAITeamReader.load(root:root,now:now)
        XCTAssertEqual(model.taskList(store).map(\.id), ["team-" + id])
        XCTAssertEqual(model.taskRowCount(store),1)
        settings.keepFinishedCards = false
        XCTAssertTrue(model.taskList(store).isEmpty)
        XCTAssertFalse(try XCTUnwrap(model.crossAITeams.first).needsAttention)
        XCTAssertTrue(store.visibleFinished.isEmpty)
        XCTAssertNil(store.burst)
    }

    func testReviewVerdictOutranksDoneAndSupportsAdditionalLocalSteps() throws {
        let id = "t-00000000000001"
        let tasks = (1...43).map { ["id":"step\($0)","title":"Review","owner":"local","status":"done"] }
        var values: [String:Any] = ["status":"done","total":43,"completed":43,"unread":0,
                                    "tasks":tasks,"verdict":"needs-attention"]
        try publish(id,values)
        let team = try XCTUnwrap(CrossAITeamReader.load(root:root,now:now).first)
        XCTAssertTrue(team.needsAttention)
        XCTAssertFalse(team.closed)
        values["verdict"] = "verified"
        try publish(id,values)
        let accepted = try XCTUnwrap(CrossAITeamReader.load(root:root,now:now).first)
        XCTAssertFalse(accepted.needsAttention)
        XCTAssertTrue(accepted.closed)
        XCTAssertNil(store.burst)
    }

    private func checkSnapshot(_ changes: [String:Any]) throws -> CrossAITeam {
        var data: [String:Any] = [
            "status":"done", "verdict":"verified", "total":1, "completed":1, "unread":0,
            "tasks":[["id":"check","owner":"local","title":"Check","status":"done"]]
        ]
        data.merge(changes) { _,new in new }
        try publish("t-00000000000001",data)
        return try XCTUnwrap(CrossAITeamReader.load(root:root,now:now).first)
    }

    func testPendingUnconfirmedAndFailedCICannotBeClosedByLocalVerification() throws {
        for ci in ["pending","unknown","failed","unexpected"] {
            let run = try checkSnapshot(["ci_status":ci])
            XCTAssertFalse(run.closed,ci)
            XCTAssertTrue(run.needsAttention,ci)
        }
        let routed = try checkSnapshot(["ci_status":"failed","status":"ready","verdict":"needs-attention",
            "completed":0,"tasks":[["id":"change","title":"Fix","owner":"claude","status":"ready"]]])
        XCTAssertTrue(routed.needsAttention)
        XCTAssertEqual(routed.badge,.ciFailed)
        XCTAssertEqual(try checkSnapshot(["status":"blocked","ci_status":"pending"]).badge,.ciPending)
        XCTAssertEqual(try checkSnapshot(["status":"blocked","ci_status":"unknown"]).badge,.ciUnknown)
        XCTAssertEqual(try checkSnapshot(["status":"ready","verdict":"needs-attention"]).badge,.review)
        XCTAssertNil(store.burst)
    }

    func testDoneWithUnreadRemainsVisibleUntilRead() throws {
        settings.keepFinishedCards = false
        let team = try checkSnapshot(["unread":1])
        XCTAssertTrue(team.needsAttention)
        XCTAssertNotNil(team.visible(using:settings))
        XCTAssertEqual(CrossAITeamReader.load(root:root,now:now.addingTimeInterval(13*3600)).first?.id,team.id)
        settings.setFocus(.presentation)
        XCTAssertNil(team.visible(using:settings))
        settings.setFocus(.normal)
        let read = try checkSnapshot(["unread":0])
        XCTAssertFalse(read.needsAttention)
        XCTAssertNil(read.visible(using:settings))
        XCTAssertNil(store.burst)
    }

    func testQuestionIsStillPendingAfterReadWhileWorkerIsRunning() throws {
        let running = ["id":"run","title":"Write","owner":"claude","status":"running"]
        let asking: [String:Any] = ["id":"ask","title":"Review","owner":"agy","status":"running",
                                    "question_pending":true]
        let run = try checkSnapshot(["status":"running","total":2,"completed":0,"unread":0,
                                     "unresolved_count":1,"tasks":[running,asking]])
        XCTAssertTrue(run.needsAttention)
        XCTAssertEqual(run.tasks.first?.id,"ask")
        XCTAssertEqual(run.tasks.first?.status,"running")
        XCTAssertEqual(run.tasks.first?.displayStatus,"waiting")
        XCTAssertEqual(run.badge,.waiting(1))
        let countOnly = try checkSnapshot(["status":"running","completed":0,"unresolved_count":1,
                                           "tasks":[running]])
        XCTAssertTrue(countOnly.needsAttention)
        let flagOnly = try checkSnapshot(["status":"running","completed":0,"tasks":[asking]])
        XCTAssertTrue(flagOnly.needsAttention)
        let answered = try checkSnapshot(["status":"running","completed":0,"unresolved_count":0,
                                         "tasks":[running]])
        XCTAssertFalse(answered.needsAttention)
        XCTAssertNil(store.burst)
    }

    func testLegacyAndConfirmedDeliveryDoNotCreateWarnings() throws {
        for fields in [[:],["ci_status":""],["ci_status":"passed"],["verdict":"delivered"]] {
            let team = try checkSnapshot(fields)
            XCTAssertTrue(team.closed)
            XCTAssertFalse(team.needsAttention)
        }
        XCTAssertEqual(try checkSnapshot([:]).badge,.verified)
        XCTAssertEqual(try checkSnapshot(["ci_status":"passed"]).badge,.ciPassed)
        XCTAssertEqual(try checkSnapshot(["verdict":"delivered"]).badge,.collected)
        let review = try checkSnapshot(["ci_status":"passed","verdict":"needs-attention"])
        XCTAssertTrue(review.reviewPending && review.needsAttention)
        XCTAssertFalse(review.closed)
    }

    func testPendingQuestionsAndNewMailSurviveTheEightCardLimit() throws {
        for i in 2...10 {
            try publish(String(format:"t-%014x",i),["status":"blocked","ci_status":"pending","unread":0,
                "completed":1,"total":1,"tasks":[["id":"review","owner":"local","title":"Review","status":"done"]]])
        }
        let mail = "t-00000000000011", question = "t-00000000000012"
        try publish(mail,["status":"done","completed":1,"total":1,"unread":1,
            "updated":now.timeIntervalSince1970-90,
            "tasks":[["id":"run","owner":"agy","title":"Result","status":"done"]]])
        try publish(question,["status":"running","unread":0,"updated":now.timeIntervalSince1970-180,
            "completed":0,"total":1,"unresolved_count":1,
            "tasks":[["id":"worker","owner":"agy","title":"Progress","status":"running"]]])
        let runs = CrossAITeamReader.load(root:root,now:now)
        XCTAssertEqual(runs.count,8)
        XCTAssertEqual(Set(runs.prefix(2).map(\.id)),[mail,question])
    }

    func testCardLimitKeepsAttentionFirst() throws {
        for n in 1...10 {
            try publish(String(format:"t-%014x",n),["status":"ready","unread":0,
                "updated":now.timeIntervalSince1970-Double(n),"total":1,"completed":0,
                "tasks":[["id":"verify","owner":"local","title":"Review","status":"ready"]]])
        }
        try publish("t-0000000000ab12",["updated":now.timeIntervalSince1970-600])
        let runs = CrossAITeamReader.load(root:root,now:now)
        XCTAssertEqual(runs.count,8)
        XCTAssertEqual(runs.first?.id,"t-0000000000ab12")
        XCTAssertEqual(runs.last?.id,"t-00000000000007")
    }

    func testOnlyRevealsOrdinaryFilesAndDoesNotFollowLinks() throws {
        let dir = try publish().deletingLastPathComponent()
        let file = dir.appendingPathComponent("results/answer.md")
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("ok".utf8).write(to:file)
        let alias = dir.appendingPathComponent("alias.md")
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:file)
        XCTAssertTrue(CrossAITeamReader.canReveal(file.path,run:"t-0000000000ab12",root:root))
        XCTAssertFalse(CrossAITeamReader.canReveal(file.path,run:"t-00000000000123",root:root))
        for path in [alias.path, dir.path, "relative", "/dev/null", dir.appendingPathComponent("island.json").path] {
            XCTAssertFalse(CrossAITeamReader.canReveal(path,run:"t-0000000000ab12",root:root), path)
        }
        let outside = root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("other.md")
        try Data("ok".utf8).write(to:outside)
        XCTAssertFalse(CrossAITeamReader.canReveal(outside.path,run:"t-0000000000ab12",root:root))
        try FileManager.default.removeItem(at:file)
        XCTAssertFalse(CrossAITeamReader.canReveal(file.path,run:"t-0000000000ab12",root:root))
    }
}
