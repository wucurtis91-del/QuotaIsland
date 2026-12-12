import XCTest
import SQLite3
@testable import IslandPals

final class ObservationTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let sid = UUID().uuidString
    let time = Date(timeIntervalSince1970: 1_700_000_000)
    override func setUpWithError() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func sql(_ file:String, _ statement: String) throws {
        var db:OpaquePointer?
        guard sqlite3_open(root.appendingPathComponent(file).path,&db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db,statement,nil,nil,nil), SQLITE_OK, String(cString:sqlite3_errmsg(db)))
    }
    func write(_ file: String, _ text: String) throws {
        let path = root.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to:path, options:.atomic)
    }

    func testHeartbeatMustBeRecentAndFromSameLaunch() throws {
        let launch = UUID()
        func read() -> [String:Date] { CodexActivityReader.activeWork(home:root, launch:launch, now:time) }
        XCTAssertTrue(read().isEmpty)
        try FileManager.default.createDirectory(at:root.appendingPathComponent("sqlite"),withIntermediateDirectories:true)
        try sql("sqlite/codex.db","""
            create table active_chat_turns(launch_id text, thread_id text, observed_at_ms integer);
            insert into active_chat_turns values
                ('\(launch.uuidString.lowercased())','\(sid)',1700000000000),
                ('\(launch.uuidString)','\(UUID().uuidString)',1699999800000),
                ('\(launch.uuidString)','\(UUID().uuidString)',1700000100000),
                ('\(UUID().uuidString)','\(UUID().uuidString)',1700000000000);
            """)
        XCTAssertEqual(read(), [sid:time])
    }

    func testCodexStateTransitionsIgnoreStartupAndUnreadableSnapshots() throws {
        let db = "state_5.sqlite"
        try sql(db, "create table threads(id text, archived int, name text, rollout_path text); insert into threads values('\(sid)',1,'Sample',null)")
        let reader = CodexActivityReader(home:root)
        func read() -> [String] { reader.scan(now:time).map(\.event) }
        XCTAssertEqual(read(),[])
        try sql(db, "update threads set archived=0")
        XCTAssertEqual(read(),["SessionRestored"])
        try sql(db, "update threads set archived=1")
        XCTAssertEqual(read(),["SessionArchived"])
        try sql(db, "alter table threads rename to updating")
        XCTAssertEqual(read(),[])
        XCTAssertEqual(read(),[])
        try sql(db, "alter table updating rename to threads; delete from threads")
        XCTAssertEqual(read(),[])
        try sql(db, "insert into threads values('\(sid)',1,'Title',null)")
        XCTAssertEqual(read(),[])
        try sql(db, "delete from threads")
        XCTAssertEqual(read(),[])
        XCTAssertEqual(read(),["SessionDeleted"])
        XCTAssertEqual(read(),[])
    }

    func testTurnHistoryIgnoresOldItemsAndDuplicatesAndObservesChangesInPlace() throws {
        let db = "thread_history_1.sqlite"
        try sql(db, """
            create table thread_turns(thread_id text,turn_id text,status text,started_at int, completed_at int);
            create table thread_items(thread_id text,turn_id text,item_id text,item_type text,created_at_ms int);
            insert into thread_items values('\(sid)','a','old','contextCompaction',1700000000000);
            insert into thread_turns values('\(sid)','a','inProgress',1699999950,null);
            insert into thread_turns values('\(sid)','old','failed',1699999950,1700000000);
        """)
        let reader = CodexActivityReader(home:root)
        XCTAssertTrue(reader.scan(now:time).isEmpty)
        try sql(db, """
            insert into thread_items values('\(sid)','a','1','contextCompaction',1700000000000);
            insert into thread_items values('\(sid)','a','1','contextCompaction',1700000000000);
            insert into thread_items values('\(sid)','a','2','webSearch',1700000000000);
            insert into thread_items values('\(sid)','b','3','contextCompaction',1600000000000);
        """)
        let batch = reader.scan(now:time)
        XCTAssertEqual(batch.map(\.event),["PreCompact","PreToolUse"])
        XCTAssertEqual(batch.last?.tool,"web_search")
        XCTAssertEqual(batch.first?.turn,"a")
        XCTAssertTrue(reader.scan(now:time).isEmpty)
        try sql(db, "update thread_turns set status='interrupted',completed_at=1700000000 where turn_id='a'")
        XCTAssertEqual(reader.scan(now:time).map(\.event),["Interrupt"])
        try sql(db, "insert into thread_turns values('\(sid)','b','failed',1699999999,1700000000)")
        XCTAssertEqual(reader.scan(now:time).map(\.event),["StopFailure"])
        XCTAssertTrue(reader.scan(now:time).isEmpty)
    }

    func testAntigravityArchivesRestoresAndDeletesOnlyConfirmedFiles() throws {
        let meta = "annotations/\(sid).pbtxt"
        let db = "conversations/\(sid).db"
        try write(meta,"title: \"archived: true\"\n")
        try write(db,"")
        let reader = AntigravityActivityReader(home:root)
        func read() -> [String] { reader.scan(now:time).map(\.event) }
        XCTAssertEqual(read(),[])
        try write(meta,"title: \"Sample\"\narchived: true\n")
        XCTAssertEqual(read(),["SessionArchived"])
        try write(meta,"")
        XCTAssertEqual(read(),[])
        try write(meta,"title: \"Sample\"\narchived: false\n")
        XCTAssertEqual(read(),["SessionRestored"])
        try FileManager.default.removeItem(at: root.appendingPathComponent(meta))
        XCTAssertEqual(read(),[])
        XCTAssertEqual(read(),[])
        try FileManager.default.removeItem(at: root.appendingPathComponent(db))
        XCTAssertEqual(read(),[])
        XCTAssertEqual(read(),["SessionDeleted"])
    }

    func testArchiveMoveIsNotAlsoADeletion() throws {
        let meta = "annotations/\(sid).pbtxt", file = "conversations/\(sid).db"
        try write(meta,"title: \"Sample\"\n")
        try write(file,"")
        let reader = AntigravityActivityReader(home:root)
        XCTAssertTrue(reader.scan(now:time).isEmpty)
        try write(meta,"archived: true\n")
        try FileManager.default.removeItem(at:root.appendingPathComponent(file))
        XCTAssertEqual(reader.scan(now:time).map(\.event),["SessionArchived"])
        XCTAssertTrue(reader.scan(now:time).isEmpty)
        try write(meta,"archived: false\n")
        try write(file,"")
        XCTAssertEqual(reader.scan(now:time).map(\.event),["SessionRestored"])
    }

    func testAntigravitySummaryFlagsMustAgree() throws {
        let db = "conversation_summaries.db"
        try sql(db,"create table conversations_fts(conversation_id text, archived integer); insert into conversations_fts values ('\(sid)',0),('\(sid)',0)")
        let reader = AntigravityActivityReader(home:root)
        func read() -> [String] { reader.scan(now:time).map(\.event) }
        XCTAssertEqual(read(),[])
        try sql(db,"update conversations_fts set archived=1 where rowid=2")
        XCTAssertEqual(read(),[])
        try sql(db,"update conversations_fts set archived=1")
        XCTAssertEqual(read(),["SessionArchived"])
        try sql(db,"update conversations_fts set archived=0")
        XCTAssertEqual(read(),["SessionRestored"])
    }

    func testAntigravityCheckpointAcrossWritesAndRotation() throws {
        let path = "brain/\(sid)/.system_generated/logs/transcript.jsonl"
        let line = #"{"type":"CHECKPOINT","source":"SYSTEM","status":"DONE","step_index":91,"created_at":"2023-11-14T22:13:20Z"}"#
        try write(path,line.replacingOccurrences(of:"91",with:"89")+"\n")
        let reader = AntigravityActivityReader(home:root)
        func read() -> [String] { reader.scan(now:time).map(\.event) }
        XCTAssertEqual(read(),[])
        let h = try FileHandle(forWritingTo:root.appendingPathComponent(path))
        try h.seekToEnd()
        try h.write(contentsOf:Data((line.replacingOccurrences(of:"DONE",with:"FAILED")+"\n"+line).utf8))
        XCTAssertEqual(read(),[])
        try h.write(contentsOf:Data("\n".utf8))
        try h.close()
        XCTAssertEqual(read(),["PreCompact"])
        try write(path,line+"\n")
        XCTAssertEqual(read(),[])
        try write(path,line.replacingOccurrences(of:"91",with:"92")+"\n")
        XCTAssertEqual(read(),["PreCompact"])
        try write(path,line.replacingOccurrences(of:"91",with:"93").replacingOccurrences(of:"2023-",with:"2022-")+"\n")
        XCTAssertEqual(read(),[])
    }

    func testClaudeDesktopCompactionRequiresFreshMainBoundaryInMatchingTranscript() throws {
        let file = "acct/org/local_\(sid).json"
        let log = "projects/-tmp-demo/\(sid).jsonl"
        let rootURL = root.appendingPathComponent("projects")
        let watcher = ClaudeDesktopWatcher(root:root)
        let meta = "{\"cliSessionId\":\"\(sid)\",\"cwd\":\"/tmp/demo\"}"
        let line = """
        {"type":"system","subtype":"compact_boundary","uuid":"\(UUID().uuidString)","timestamp":"2023-11-14T22:13:21.000Z","sessionId":"\(sid)","isSidechain":false}
        """
        try write(file,meta)
        XCTAssertTrue(watcher.scan(now:time,projects:rootURL).isEmpty)
        try write(log,[line.replacingOccurrences(of:"false",with:"true"),
                       line.replacingOccurrences(of:"2023-",with:"2022-"),
                       line.replacingOccurrences(of:sid,with:UUID().uuidString),line].joined(separator:"\n")+"\n")
        try write(file,meta+" ")
        let notices = watcher.scan(now:time.addingTimeInterval(2),projects:rootURL)
        XCTAssertEqual(notices.map(\.event),["PreCompact"])
        XCTAssertEqual(notices.first?.session,sid)
        XCTAssertEqual(notices.first?.message(.claude)["compactCompleted"] as? Bool,true)
        try write(file,meta+"  ")
        XCTAssertTrue(watcher.scan(now:time.addingTimeInterval(4),projects:rootURL).isEmpty)
    }

    func testClaudeLocalRecordsPreserveIdentityAcrossAtomicWrites() throws {
        let file = "acct/org/local_\(sid).json"
        func save(_ archived: Bool) throws { try write(file,"""
            {"cliSessionId":"cli","sessionId":"local_\(sid)","title":"Sample","isArchived":\(archived)}
        """) }
        try save(false)
        let reader = ClaudeDesktopWatcher(root:root)
        func read()->[String] {reader.scan().map(\.event)}
        XCTAssertEqual(read(),[])
        try save(true)
        XCTAssertEqual(read(),["SessionArchived"])
        try write(file,"{")
        XCTAssertEqual(read(),[])
        try save(false)
        XCTAssertEqual(read(),["SessionRestored"])
        XCTAssertEqual(reader.title(forCLISession:"cli"),"Sample")
        try FileManager.default.removeItem(at:root.appendingPathComponent(file))
        XCTAssertEqual(read(),[])
        XCTAssertEqual(read(),["SessionDeleted"])
        XCTAssertNil(reader.localId(forCLISession:"cli"))
    }

    func testOnlyExplicitParentIDsAreMapped() throws {
        let parent = UUID().uuidString
        try sql("state_5.sqlite","""
            create table threads(id text,archived int,source text);
            insert into threads values('plain',0,'desktop'),('bad',0,'{'),
              ('\(sid)',0,'{"subagent":{"thread_spawn":{"parent_thread_id":"\(parent)"}}}');
            """)
        let cx = CodexActivityReader(home:root)
        XCTAssertTrue(cx.scan(now:time).isEmpty)
        XCTAssertEqual(cx.parents,[sid:parent])
        try sql("conversation_summaries.db","""
            create table conversation_summaries(conversation_id text,parent_conversation_id text);
            insert into conversation_summaries values('\(sid)','\(parent)'), ('\(parent)','');
            """)
        let ag = AntigravityActivityReader(home:root)
        XCTAssertTrue(ag.scan(now:time).isEmpty)
        XCTAssertEqual(ag.parents,[sid:parent])
    }

    func testOnlyCompletedFileChangesEmitVerifiedPathsIncludingInPlaceCompletion() throws {
        let db = "thread_history_1.sqlite"
        try sql(db,"""
            create table thread_turns(thread_id text,turn_id text,status text,completed_at int);
            create table thread_items(thread_id text,turn_id text,item_id text,item_type text,created_at_ms int,item_json text);
            """)
        let reader = CodexActivityReader(home:root)
        XCTAssertTrue(reader.scan(now:time).isEmpty)
        try sql(db,"""
            insert into thread_items values
             ('\(sid)','t','a','fileChange',1700000000000,'{"status":"inProgress","changes":[{"path":"/repo/a"}]}'),
             ('\(sid)','t','b','fileChange',1700000000000,'{"status":"failed","changes":[{"path":"/repo/b"}]}'),
             ('\(sid)','t','c','fileChange',1700000000000,'{"status":"completed","changes":[{"path":"/repo/c"},{"path":"/repo/old","kind":{"type":"delete"}}]}');
            """)
        func paths() -> [String] {
            reader.scan(now:time).flatMap { $0.message(.codex)["verifiedWrites"] as? [String] ?? [] }
        }
        XCTAssertEqual(paths(),["/repo/c"])
        try sql(db, "update thread_items set item_json=replace(item_json,'inProgress','completed') where item_id='a'")
        XCTAssertEqual(paths(),["/repo/a"])
        XCTAssertTrue(paths().isEmpty)
    }
}
