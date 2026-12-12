import XCTest
@testable import IslandPals

final class CrossAITeamControlTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        .resolvingSymlinksInPath()
    private let id = "t-12345678901234"
    private var root: URL { home.appendingPathComponent("teams") }
    private var team: URL { root.appendingPathComponent(id) }
    private var cli: URL { home.appendingPathComponent("cross-ai") }
    private var client: CrossAITeamControl { CrossAITeamControl(root:root,executable:cli) }

    override func tearDown() {
        try? FileManager.default.removeItem(at:home)
    }

    private func json(_ value:Any, at path:URL) throws {
        try JSONSerialization.data(withJSONObject:value).write(to:path,options:.atomic)
    }

    @discardableResult
    private func fixture(_ status:String = "pending", run:String = "planned", key:String = "build",
                         owner:String = "agy", question:String? = nil, to:String = "lead",
                         unread:Int? = nil, questionPending:Bool? = nil, toLead:Bool? = nil,
                         coordinator:String = "codex") throws -> CrossAITeam {
        try FileManager.default.createDirectory(at:team,withIntermediateDirectories:true)
        var messages: [[String:String]] = []
        if let question {
            messages.append(["sender":key,"to":to,"id":"m-111122223333","kind":"question","body":question])
        }
        var task: [String:Any] = ["id":key,"owner":owner,"status":status,"title":"检查付款页面","detail":"简短快照","artifact":""]
        task["question_pending"] = questionPending
        task["question_to_lead"] = toLead
        let data: [String:Any] = [
            "version":1,"id":id,"title":"测试团队","project":"Example","status":run,
            "completed":0,"total":1,"tasks":[task],"calls":0,"max_calls":0,"unread":unread ?? messages.count,
            "updated":Date().timeIntervalSince1970,"coordinator":coordinator,"unresolved":messages
        ]
        try json(data,at:team.appendingPathComponent("island.json"))
        try json(data,at:team.appendingPathComponent("run.json"))
        let stub = """
        #!/bin/sh
        set -eu
        cd "$CROSS_AI_HOME"
        test "$1" = team
        case "$2" in
          handoff) /bin/cat "teams/$5/run.json" ;;
          *) printf '%s\\0' "$@" > argv; /bin/cat receipt ;;
        esac
        """
        try stub.write(to:cli,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:cli.path)
        return try XCTUnwrap(CrossAITeamReader.load(root:root).first)
    }

    private func args() throws -> [String] {
        try String(contentsOf:home.appendingPathComponent("argv"),encoding:.utf8)
            .split(separator:"\0").map(String.init)
    }

    func testControlsRespectPrivacyAndOldReadOnlySnapshots() throws {
        let suite = "test-team-control-" + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName:suite) }
        let settings = Settings(defaults:UserDefaults(suiteName:suite)!)
        let run = try fixture()
        settings.showSnippets = true
        XCTAssertTrue(try XCTUnwrap(run.visible(using:settings)?.tasks.first).controlAvailable)
        settings.showSnippets = false
        XCTAssertFalse(try XCTUnwrap(run.visible(using:settings)?.tasks.first).controlAvailable)
        settings.showSnippets = true
        settings.setFocus(.presentation)
        XCTAssertNil(run.visible(using:settings))
        settings.setFocus(.normal)
        settings.toggle(.antigravity)
        XCTAssertNil(run.visible(using:settings))
        let missing = CrossAITeamControl(root:root,executable:nil)
        XCTAssertThrowsError(try missing.inspect(id,task:run.tasks[0]))
        try "#!/bin/sh\nexit 2\n".write(to:cli,atomically:false,encoding:.utf8)
        XCTAssertThrowsError(try client.inspect(id,task:run.tasks[0]))
        XCTAssertEqual(CrossAITeamReader.load(root:root),[run])
        XCTAssertThrowsError(try args())
    }

    func testNoControlsForUnsafeTargetsActiveWorkOrCancelledTeams() throws {
        let invalid = [
            try fixture(key:"--option"), try fixture(key:"a;b"), try fixture(key:"bad\n"),
            try fixture(key:String(repeating:"a",count:41)), try fixture(owner:"local"),
            try fixture("ready",run:"cancelled"), try fixture("running",run:"running"),
            try fixture("ready",run:"running"), try fixture("failed",run:"partial")
        ]
        for run in invalid {
            XCTAssertFalse(CrossAITeamControl.eligible(run.tasks[0],in:run))
        }
        let task = try fixture().tasks[0]
        XCTAssertThrowsError(try client.inspect("../bad",task:task))
        let state = team.appendingPathComponent("run.json")
        try FileManager.default.removeItem(at:state)
        try FileManager.default.createSymbolicLink(at:state,withDestinationURL:team.appendingPathComponent("island.json"))
        XCTAssertThrowsError(try client.inspect(id,task:task))
        XCTAssertThrowsError(try args())
    }

    func testPendingQuestionRemainsActionableAfterReadingWhileWorkerRuns() throws {
        let run = try fixture("running",run:"running",question:"Still waiting",unread:0,questionPending:true,toLead:true)
        let task = run.tasks[0]
        XCTAssertTrue(CrossAITeamControl.eligible(task,in:run))
        let state = try client.inspect(id,task:task)
        XCTAssertEqual(state.question?.id,"m-111122223333")
        XCTAssertNil(state.replacement)
        XCTAssertFalse(state.canDefer)
        XCTAssertThrowsError(try args())
    }

    func testOtherMessagesCannotEnableAReplyButton() throws {
        let busy = try fixture("running",run:"running",unread:1,questionPending:false,toLead:false)
        XCTAssertFalse(CrossAITeamControl.eligible(busy.tasks[0],in:busy))
        let peer = try fixture("waiting",run:"blocked",question:"Peer",to:"other",unread:1,
                               questionPending:true,toLead:false)
        XCTAssertTrue(peer.needsAttention)
        XCTAssertFalse(CrossAITeamControl.eligible(peer.tasks[0],in:peer))
        XCTAssertThrowsError(try client.inspect(id,task:peer.tasks[0]))
        XCTAssertThrowsError(try args())
    }

    func testCoordinatorTakeoverInvalidatesAnOpenConfirmation() throws {
        let task = try fixture().tasks[0]
        let previous = try client.inspect(id,task:task)
        try fixture(coordinator:"claude")
        XCTAssertThrowsError(try client.submit(.assign(.claude),for:task,expected:previous,english:false))
        let current = try client.inspect(id,task:task)
        XCTAssertEqual(current.coordinator,"claude")
        XCTAssertEqual(current.replacement,.codex)
        XCTAssertThrowsError(try args())
    }

    func testOlderSnapshotCanStillBeCheckedAgainstCurrentHandoff() throws {
        let task = try fixture("waiting",run:"blocked",question:"Still waiting").tasks[0]
        let path = team.appendingPathComponent("island.json")
        let original = try Data(contentsOf:path)
        try fixture("waiting",run:"blocked",question:"Still waiting",questionPending:true,toLead:true)
        try original.write(to:path,options:.atomic)
        XCTAssertEqual(try client.inspect(id,task:task).question?.body,"Still waiting")
        try fixture("waiting",run:"blocked",question:"Peer",to:"other",questionPending:true,toLead:false)
        try original.write(to:path,options:.atomic)
        XCTAssertThrowsError(try client.inspect(id,task:task))
        XCTAssertThrowsError(try args())
    }

    func testOwnerAndControlStateCheckedAgainAtConfirmation() throws {
        let task = try fixture().tasks[0]
        let context = try client.inspect(id,task:task)
        XCTAssertTrue(context.canDefer)
        XCTAssertEqual(context.replacement,.claude)
        for forbidden in [CrossAITeamControl.Action.assign(.codex),.assign(.antigravity),.reply("No"),.release] {
            XCTAssertThrowsError(try client.submit(forbidden,for:task,expected:context,english:false))
        }
        try fixture("running",run:"running")
        XCTAssertThrowsError(try client.submit(.deferStart,for:task,expected:context,english:false))
        try fixture(owner:"claude")
        XCTAssertThrowsError(try client.submit(.assign(.claude),for:task,expected:context,english:false))
        XCTAssertThrowsError(try args())
    }

    func testReplyUsesExactOutstandingQuestionAndSingleLiteralArgument() throws {
        let body = "确认显示完整问题？"
        let task = try fixture("waiting",run:"blocked",question:body).tasks[0]
        let context = try client.inspect(id,task:task)
        XCTAssertEqual(context.question?.body,body)
        XCTAssertNil(context.replacement)
        XCTAssertFalse(context.canDefer)
        for invalid in [" ","a\0b",String(repeating:"x",count:4001)] {
            XCTAssertThrowsError(try client.submit(.reply(invalid),for:task,expected:context,english:true))
        }
        try fixture("waiting",run:"blocked",question:"Changed question")
        XCTAssertThrowsError(try client.submit(.reply("Yes"),for:task,expected:context,english:false))
        try fixture("waiting",run:"blocked",question:body,to:"other")
        XCTAssertThrowsError(try client.inspect(id,task:task))
        XCTAssertThrowsError(try args())
        try fixture("waiting",run:"blocked",question:body)
        let draft = "--json\n'$PATH' $(printf untouched) ; & \"保留\""
        try json(["kind":"reply","id":"m-123456789abc","sender":"lead","to":"build",
                  "reply_to":"m-111122223333","body":draft],at:home.appendingPathComponent("receipt"))
        try client.submit(.reply(draft),for:task,expected:context,english:false)
        XCTAssertEqual(try args(),["team","reply","--json","--",id,"m-111122223333",draft])
    }

    func testBadReceiptNeverReportsSuccessAndHoldDoesNotInvokeResume() throws {
        let task = try fixture().tasks[0]
        let context = try client.inspect(id,task:task)
        let receipt = home.appendingPathComponent("receipt")
        try json(["ok":true],at:receipt)
        XCTAssertThrowsError(try client.submit(.assign(.claude),for:task,expected:context,english:true)) {
            XCTAssertEqual($0 as? CrossAITeamControl.Failure,.unconfirmed)
        }
        XCTAssertEqual(try args(),["team","assign","--json","--to","claude","--",id,"build"])
        let hold = CrossAITeamControl.holdTexts[0]
        try json(["kind":"question","id":"m-111122223333","sender":"build","to":"lead","body":hold],at:receipt)
        try client.submit(.deferStart,for:task,expected:context,english:false)
        XCTAssertEqual(try args(),["team","ask","--json","--sender","build","--to","lead","--",id,hold])
        let held = try fixture("waiting",run:"blocked",question:hold).tasks[0]
        let suspended = try client.inspect(id,task:held)
        XCTAssertTrue(suspended.deferred)
        XCTAssertThrowsError(try client.submit(.reply("Proceed"),for:held,expected:suspended,english:true))
        try json(["kind":"reply","id":"m-123456789abc","sender":"lead","to":"build",
                  "reply_to":"m-111122223333","body":"Released"],at:receipt)
        try client.submit(.release,for:held,expected:suspended,english:true)
        XCTAssertEqual(try args().prefix(6),["team","reply","--json","--",id,"m-111122223333"])
    }

    /// Optional end-to-end check against a local executable. The fixture lives
    /// in a fresh temporary CROSS_AI_HOME. No run, resume or model call.
    func testOfflineCLIWhenExplicitlyEnabled() throws {
        guard let path = ProcessInfo.processInfo.environment["ISLANDPALS_TEST_CROSS_AI_CLI"],
              path.hasPrefix("/") else { throw XCTSkip("Set ISLANDPALS_TEST_CROSS_AI_CLI to run offline CLI checks") }
        let real = URL(fileURLWithPath:path)
        let control = CrossAITeamControl(root:root,executable:real)
        try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true)
        func offline(_ arguments:[String]) throws {
            let p = Process()
            p.executableURL = real
            p.currentDirectoryURL = home
            p.environment = ["PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                             "CROSS_AI_HOME":home.path,"HOME":home.path,"PYTHONDONTWRITEBYTECODE":"1"]
            p.arguments = ["team"] + arguments
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus,0)
        }
        try offline(["create","--from","codex","--to","agy","--max-calls","0","offline example"])
        let run = try XCTUnwrap(CrossAITeamReader.load(root:root).first)
        func current() throws -> CrossAITeam.Assignment {
            try XCTUnwrap(CrossAITeamReader.load(root:root).first?.tasks.first)
        }
        func apply(_ action: CrossAITeamControl.Action) throws {
            let task = try current()
            let state = try control.inspect(run.id,task:task)
            try control.submit(action,for:task,expected:state,english:false)
        }
        try apply(.assign(.claude))
        XCTAssertEqual(try current().owner,"claude")
        try apply(.deferStart)
        XCTAssertEqual(try current().status,"waiting")
        try apply(.release)
        XCTAssertEqual(try current().status,"ready")
        try offline(["ask","--sender",try current().id,"--to","lead","--",run.id,"两个选项里如何选择？"])
        try apply(.reply("--第二个；保持原有范围。"))
        XCTAssertEqual(try current().status,"ready")
        XCTAssertEqual(CrossAITeamReader.load(root:root).first?.calls,0)
    }
}
