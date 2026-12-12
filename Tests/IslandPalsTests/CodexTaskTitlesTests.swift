import XCTest
import SQLite3
import PalsCore
@testable import IslandPals

final class CodexTaskTitlesTests: XCTestCase {
    func testLastIndexEntryWinsEvenWhenTheNextWriteIsIncomplete() throws {
        let index = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: index) }
        try Data("""
            {"id":"target","thread_name":"旧名字"}
            {"id":"other","thread_name":"另一个会话"}
            {"id":"target","thread_name":"完整的新名字"}
            {"id":
            """.utf8).write(to: index)
        XCTAssertEqual(CodexSidebarTitles.readIndex(index), ["target": "完整的新名字", "other": "另一个会话"])
    }

    func testCatalogRefreshUpdatesBothActiveAndFinishedCardsByExactID() throws {
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dbURL) }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let create = """
            CREATE TABLE local_thread_catalog
                (thread_id TEXT, host_id TEXT, display_title TEXT, missing_candidate INTEGER, source_updated_at REAL);
            INSERT INTO local_thread_catalog VALUES ('busy', 'local', '查看测试状态', 0, 1),
                ('done', 'local', '上一次的测试', 0, 1), ('elsewhere', 'local', '另一个会话', 0, 99);
            """
        XCTAssertEqual(sqlite3_exec(db, create, nil, nil, nil), SQLITE_OK)
        let store = SessionStore()
        var titles: [String: String] = [:]
        store.titleLookup = { agent, id in agent == .codex ? titles[id] : nil }
        for id in ["busy", "done"] {
            store.handle(["event": "UserPromptSubmit", "agent": "codex", "session": id, "snippet": "test"])
        }
        store.handle(["event": "Stop", "agent": "codex", "session": "done"])
        titles = CodexSidebarTitles.read(["busy", "done"], database: dbURL)
        store.refreshCodexTitles()
        XCTAssertEqual(store.sessions.first?.title, "查看测试状态")
        XCTAssertEqual(store.finished.first?.title, "上一次的测试")
        XCTAssertEqual(store.finished.first?.session.title, "上一次的测试")
        XCTAssertNil(titles["elsewhere"])

        let longTitle = String(repeating: "长标题", count: 50)
        XCTAssertEqual(sqlite3_exec(db, "UPDATE local_thread_catalog SET display_title = '\(longTitle)' WHERE thread_id = 'busy'",
                                    nil, nil, nil), SQLITE_OK)
        titles = CodexSidebarTitles.read(["busy", "done"], database: dbURL)
        store.refreshCodexTitles()
        XCTAssertEqual(store.sessions.first?.title, longTitle)
    }

    func testOnlyTransientAppRequestsAreSkippedAndAttachmentPreviewUsesTheRequest() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let prompt = "This is an app-generated request for a background operation."
        XCTAssertTrue(CodexCardPrompt.isEphemeralRequest(prompt, transcript: path.path))
        XCTAssertFalse(CodexCardPrompt.isEphemeralRequest("A normal prompt", transcript: nil))
        try Data().write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        XCTAssertFalse(CodexCardPrompt.isEphemeralRequest(prompt, transcript: path.path))
        XCTAssertEqual(CodexCardPrompt.preview("# Files mentioned by the user:\n## image.png\n## My request:\n看一下这张图"),
                       "看一下这张图")
    }

    func testAttachmentBoilerplateNeverBecomesTheTitle() {
        let store = SessionStore()
        store.handle(["event": "UserPromptSubmit", "agent": "codex", "session": UUID().uuidString,
                      "snippet": "# Files mentioned by the use"])
        XCTAssertFalse(store.sessions.first?.title.hasPrefix("# Files mentioned") ?? true)
    }

    func testCodexCompletionUsesTheTitleAssignedAfterTheFirstHook() {
        let store = SessionStore()
        let thread = UUID().uuidString
        let event = ["agent": "codex", "session": thread]
        store.handle(event.merging(["event": "UserPromptSubmit", "snippet": "11"]) { $1 })
        store.titleLookup = { agent, id in agent == .codex && id == thread ? "Clarify the request" : nil }
        store.handle(event.merging(["event": "Stop"]) { $1 })
        XCTAssertEqual(store.finished.first?.title, "Clarify the request")
    }

    func testFollowUpWorkCardKeepsTheSidebarIDAfterTheFirstTurnEnds() {
        let sidebar = UUID().uuidString, executor = UUID().uuidString
        var work = CodexWorkTurns()
        let events = [
            "[browser-session-registry] IAB_LIFECYCLE prepared local Work session route conversationId=\(sidebar)",
            "[browser-session-registry] IAB_LIFECYCLE bound local Work Codex session route browserConversationId=\(sidebar) conversationId=\(executor)",
            "[electron-message-handler] [desktop-notifications] received turn-complete conversationId=\(executor) rendererWebContentsId=1",
            "[AppServerConnection] response_routed method=turn/addUserMessage errorCode=null conversationId=\(executor)",
        ]
        for (i, event) in events.enumerated() {
            let line = "2025-01-01T00:00:0\(i).000Z info " + event
            work.consume(line[...], since: .distantPast)
        }
        let store = SessionStore()
        store.titleLookup = { _, id in id == sidebar ? "接着上次的会话" : nil }
        store.updateWorkTurns(work.turns, completed: [], now: work.turns[executor]!.started)
        XCTAssertEqual(store.sessions.first?.title, "接着上次的会话")
    }

    func testLostCompletionNeverResurrectsOrCountsAsFinished() {
        let store = SessionStore()
        let thread = UUID().uuidString
        let start = Date().addingTimeInterval(-1967)
        var turn = CodexWorkTurns.Turn(started:start, ids:[thread], renderer:nil)
        turn.latestSignal = start.addingTimeInterval(472)
        let old = [thread:turn]
        store.updateWorkTurns(old,completed:[])
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.finished.isEmpty)
        XCTAssertNil(store.burst)
        store.updateWorkTurns(old,completed:[],now:start.addingTimeInterval(580))
        XCTAssertEqual(store.sessions.count,1)
        store.updateWorkTurns(old,completed:[])
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.finished.isEmpty)
        XCTAssertNil(store.burst)
        turn.latestSignal = Date()
        store.updateWorkTurns([thread:turn],completed:[])
        XCTAssertEqual(store.sessions.first?.startedAt,start)
        XCTAssertNil(store.burst)
        store.archiveCard("codex:work-mode:" + thread)
        store.updateWorkTurns(old,completed:[])
        store.updateWorkTurns([thread:turn],completed:[])
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func testWorkCardUsesBoundSidebarTitleInsteadOfGenericLabel() {
        let route = "client-new-thread:" + UUID().uuidString
        let thread = UUID().uuidString
        let title = "核对今天的运行记录以及前一次任务留下的输出"
        let store = SessionStore()
        store.titleLookup = { agent, id in agent == .codex && id == thread ? title : nil }
        let turn = CodexWorkTurns.Turn(started: Date(), ids: [route, thread], renderer: nil)
        store.updateWorkTurns([route: turn], completed: [])
        XCTAssertEqual(store.sessions.first?.title, title)
    }
}
