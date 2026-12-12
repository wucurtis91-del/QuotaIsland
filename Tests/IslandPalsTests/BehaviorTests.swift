import XCTest
@testable import IslandPals

final class BehaviorTests: XCTestCase {
    func testOrdinaryToolsAndNewNames() {
        let expected: [(String, Activity)] = [
            ("update_steps", .planning), ("update_focus", .planning), ("manage_task", .planning),
            ("enter_plan_mode", .planning), ("exit_plan_mode", .waiting),
            ("read_file", .reading), ("list_dir", .reading), ("view_file", .reading),
            ("write_file", .writing), ("replace_file_content", .writing), ("apply_patch", .writing),
            ("run_command", .typing), ("webrun", .searching), ("web_search", .searching),
            ("mcp__cua_repl__js", .browsing), ("browser_subagent", .browsing),
            ("computer_use", .browsing), ("invoke_subagent", .subagent),
            ("collaborationspawn_agent", .subagent), ("collaborationwait_agent", .subagent),
            ("mcp__unknown__tool", .tinkering), ("mcp__foo__request_user_input", .tinkering)
        ]
        for (tool, activity) in expected { XCTAssertEqual(Activity.forTool(tool), activity, tool) }
    }

    func testEveryAgentCanPreviewAllSessionChangesWithoutTouchingRealSessions() {
        for agent in AgentKind.allCases {
            for (name, kind) in [("archive", "archived"), ("restore", "restored"),
                                 ("delete", "deleted"), ("stop", "stopped")] {
                let store = SessionStore()
                store.handle(["agent": agent.rawValue, "event": "UserPromptSubmit", "session": "keep"])
                store.demo(kind: name, agent: agent)
                XCTAssertEqual(store.burst?.kind.rawValue, kind)
                XCTAssertEqual(store.burst?.agent, agent)
                XCTAssertEqual(store.sessions.filter { !$0.isDemo }.map(\.sessionId), ["keep"])
                XCTAssertTrue(store.finished.isEmpty)
            }
        }
    }

    func testInterruptedTurnDoesNotCelebrateOrCreateFinishedCard() {
        for agent in AgentKind.allCases {
            let store = SessionStore()
            func send(_ event: String, _ reason: String = "") {
                store.handle(["event": event, "agent": agent.rawValue, "session": "active", "stopReason": reason])
            }
            send("UserPromptSubmit")
            if agent == .antigravity { send("Stop", "USER_CANCELED") }
            else { send("Interrupt") }
            send("Stop")
            XCTAssertTrue(store.sessions.isEmpty)
            XCTAssertTrue(store.finished.isEmpty)
            XCTAssertEqual(store.burst?.kind.rawValue, "stopped")
            XCTAssertEqual(store.burst?.agent, agent)
            send("UserPromptSubmit")
            XCTAssertEqual(store.sessions.count, 1)
        }
    }

    func testAntigravityLimitsAreNotSuccess() {
        for reason in ["MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS", "MAX_TOKEN_BUDGET_EXCEEDED"] {
            let store = SessionStore()
            store.handle(["event":"PreInvocation","agent":"antigravity", "session":"a"])
            store.handle(["event":"Stop", "agent":"antigravity","session":"a", "stopReason":reason])
            XCTAssertEqual(store.burst?.kind.rawValue, "error")
            XCTAssertFalse(store.finished.contains { !$0.failed })
        }
    }

    func testListPlanTransitionsShowOnlyOneTickPerAdvance() {
        for agent in AgentKind.allCases {
            let store = SessionStore()
            let tool = agent == .antigravity ? "update_steps" : "update_plan"
            func plan(_ statuses: [String], extra: String = "") {
                store.handle(["event":"PreToolUse", "tool":tool, "session":"a", "agent":agent.rawValue,
                              "kind":extra, "plan":["items":statuses]])
            }
            plan(["done","active","pending"])
            XCTAssertTrue(store.pops.isEmpty)
            plan(["done","done","active"])
            plan(["done","done","active"])
            XCTAssertEqual(store.pops.count, 1)
            plan(["done","done","done"], extra:"step")
            XCTAssertEqual(store.pops.count, 2)
            XCTAssertNil(store.burst)
        }
    }

    func testDemoAndRealArchiveStaySeparate() {
        for agent in AgentKind.allCases {
            let store = SessionStore()
            for id in ["a","b"] {
                store.handle(["agent":agent.rawValue, "session":id, "event":"UserPromptSubmit"])
            }
            store.handle(["agent":agent.rawValue, "session":"a", "event":"SessionArchived"])
            XCTAssertEqual(store.sessions.map(\.sessionId), ["b"])
            XCTAssertEqual(store.burst?.agent,agent)
            XCTAssertEqual(store.burst?.kind.rawValue,"archived")
            XCTAssertTrue(store.finished.isEmpty)
        }
    }

    func testCodexHistoryEventsCanEndAnExistingWorkSessionWithoutCreatingASecondOne() {
        let store = SessionStore()
        let thread = UUID().uuidString, executor = UUID().uuidString
        let start = Date().addingTimeInterval(-42)
        let turn = CodexWorkTurns.Turn(started:start, ids:[thread,executor], renderer:nil)
        store.updateWorkTurns([thread:turn], completed:[])
        store.handle(["agent":"codex","session":executor,"event":"PreCompact","observed":true])
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.burst?.agent, .codex)
        XCTAssertEqual(store.burst?.kind.rawValue, "compacting")
        XCTAssertEqual(store.currentActivity(store.sessions[0],now:Date(),index:0), .squish)
        store.handle(["agent":"codex","session":executor,"event":"SessionDeleted"])
        store.updateWorkTurns([thread:turn], completed:[])
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.burst?.kind.rawValue, "deleted")
    }

    func testLateFailureCorrectsCompletedCardAndNeverRevivesAClosedTurn() {
        let store = SessionStore()
        store.handle(["event":"UserPromptSubmit","agent":"codex","session":"one", "turnID":"first"])
        store.handle(["event":"Stop","agent":"codex","session":"one", "turnID":"first"])
        store.handle(["event":"StopFailure","agent":"codex","session":"one", "turnID":"first", "observed":true])
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.burst?.kind.rawValue,"error")
        XCTAssertFalse(store.finished.contains { !$0.failed })
        store.handle(["event":"UserPromptSubmit","agent":"codex","session":"one", "turnID":"next"])
        store.handle(["event":"Interrupt","agent":"codex","session":"one", "turnID":"first", "observed":true])
        XCTAssertEqual(store.sessions.count,1)
    }

    func testLateCompactAndStaleToolDoNotRecreateTasks() {
        let store = SessionStore()
        store.handle(["event":"PreCompact","agent":"antigravity","session":"one","observed":true])
        XCTAssertEqual(store.burst?.kind.rawValue, "compacting")
        XCTAssertTrue(store.sessions.isEmpty)
        store.handle(["event":"PreToolUse","tool":"web_search","agent":"codex","session":"one","observed":true])
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func testManualCompactionAfterACompletedTurnDoesNotReviveIt() {
        let store = SessionStore()
        store.handle(["event":"UserPromptSubmit","agent":"codex","session":"one","turnID":"first"])
        store.handle(["event":"Stop","agent":"codex","session":"one","turnID":"first"])
        let count = store.recentEvents.count
        store.handle(LocalNotice(event:"PreCompact",session:"one",turn:"manual",item:"result").message(.codex))
        XCTAssertEqual(store.recentEvents.count,count+1)
        XCTAssertTrue(store.sessions.isEmpty)
        store.handle(LocalNotice(event:"PreCompact",session:"one",turn:"manual",item:"result").message(.codex))
        XCTAssertEqual(store.recentEvents.count,count+1)
    }

    func testHookAndConfirmedBoundaryAnimateOnceForEachAgent() {
        for agent in AgentKind.allCases {
            let store = SessionStore()
            store.handle(["event":"PreCompact","agent":agent.rawValue,"session":"one"])
            let count = store.recentEvents.count
            store.handle(LocalNotice(event:"PreCompact",session:"one",item:"boundary").message(agent))
            XCTAssertEqual(store.recentEvents.count,count)
            XCTAssertEqual(store.burst?.kind.rawValue,"compacting")
            XCTAssertTrue(store.sessions.isEmpty)
        }
    }

    func testMatchingGitAndCompactionHintsOnlyFireOnce() {
        let store = SessionStore()
        store.handle(["event":"UserPromptSubmit","agent":"codex","session":"one","turnID":"first"])
        store.handle(["event":"PreToolUse","agent":"codex","session":"one","tool":"Bash","kind":"commit"])
        store.handle(["event":"PreToolUse","agent":"codex","session":"one","tool":"Bash","kind":"commit","observed":true])
        XCTAssertEqual(store.pops.count,1)
        store.handle(["event":"PreCompact","agent":"codex","session":"one","turnID":"first"])
        store.handle(["event":"PreCompact","agent":"codex","session":"one","observed":true,"turnID":"first"])
        XCTAssertEqual(store.recentEvents.filter { $0.message.contains("压缩") || $0.message.contains("ompact") }.count,1)
    }

    func testClearingPreviewDoesNotDropALiveSession() {
        let store = SessionStore()
        store.handle(["event":"UserPromptSubmit","agent":"codex","session":"ongoing"])
        store.demo(kind:"start",agent:.claude)
        store.demo(kind:"clear",agent:nil)
        XCTAssertEqual(store.sessions.map(\.sessionId),["ongoing"])
    }

    func testAllCharacterPacksHaveDistinctEndings() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for name in ["crab","robot","star"] {
            let data = try Data(contentsOf: root.appendingPathComponent("Resources/Mascots/\(name).json"))
            let pack = try CompiledPack.compile(data)
            var ids = Set<Int32>()
            for key in ["archived","restored","deleted","stopped","done","error","compacting","push"] {
                guard let v = pack.variants(path: "burst." + key) else { XCTFail("missing \(name).\(key)"); continue }
                let id = PackMath.pick(v, in: pack, roomL: 16, roomR: 16, allowed: [.collapsed,.solo,.any], rotate: 0)
                XCTAssertTrue(ids.insert(id).inserted, "\(name) reuses another ending for \(key)")
                let clip = pack.clips[Int(id)]
                XCTAssertFalse(clip.loop)
                XCTAssertGreaterThan(clip.frames.count, 6)
                XCTAssertGreaterThanOrEqual(clip.extent.min, -16)
                XCTAssertLessThanOrEqual(clip.extent.max, 16)
            }
        }
    }
}
