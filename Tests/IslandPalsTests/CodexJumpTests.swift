import XCTest
import SQLite3
@testable import IslandPals

final class CodexJumpTests: XCTestCase {
    func testDuplicateTitleCannotConfirmTheWrongConversation() {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let seed = """
            CREATE TABLE local_thread_catalog(thread_id TEXT, display_title TEXT, missing_candidate INTEGER);
            INSERT INTO local_thread_catalog VALUES ('one', 'Shared title', 0), ('two', 'Shared title', 0);
            """
        XCTAssertEqual(sqlite3_exec(db, seed, nil, nil, nil), SQLITE_OK)
        XCTAssertFalse(CodexSidebarTitles.identifies(["one"], title: "Shared title", database: path))
        XCTAssertFalse(CodexSidebarTitles.identifies(["one"], title: "Missing title", database: path))
        XCTAssertEqual(sqlite3_exec(db, "UPDATE local_thread_catalog SET missing_candidate = 1 WHERE thread_id = 'two'", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(CodexSidebarTitles.identifies(["one"], title: "Shared title", database: path))
    }

    // Opt in on a Mac with the chosen thread visible. Exercise the same jump as a task card.
    func testVisibleCodexThreadIsRecognizedAfterOpeningItsLink() throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["QUOTAISLAND_TEST_THREAD"] else { throw XCTSkip("Requires a running Codex desktop thread") }
        let title = try XCTUnwrap(env["QUOTAISLAND_TEST_TITLE"])
        let now = Date()
        let card = PalSession(key: "codex:" + id, agent: .codex, sessionId: id, title: title,
                              startedAt: now, enteredAt: now, lastEventAt: now, activity: .thinking, activityAt: now)
        let delivered = expectation(description: "Jump result")
        SessionJumper.jump(to: card) { result in
            XCTAssertEqual(result, .exact("Codex"))
            delivered.fulfill()
        }
        wait(for: [delivered], timeout: 8)

        var unknown = card
        unknown.title = "Uncatalogued " + UUID().uuidString
        let submitted = expectation(description: "Unconfirmed accepted link")
        SessionJumper.jump(to: unknown) { result in
            XCTAssertEqual(result, .linkSubmitted("Codex"))
            submitted.fulfill()
        }
        wait(for: [submitted], timeout: 8)

        let placeholderID = "?"
        let unrouteable = PalSession(key: "codex:" + placeholderID, agent: .codex, sessionId: placeholderID,
                                    title: unknown.title, startedAt: now, enteredAt: now,
                                    lastEventAt: now, activity: .thinking, activityAt: now)
        let activated = expectation(description: "Application-only fallback")
        SessionJumper.jump(to: unrouteable) { result in
            XCTAssertEqual(result, .appOnly("Codex"))
            activated.fulfill()
        }
        wait(for: [activated], timeout: 8)
    }
}
