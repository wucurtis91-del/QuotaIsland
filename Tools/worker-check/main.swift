import Foundation
import SQLite3

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("quota-workers-" + UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
defer { try? fm.removeItem(at: root) }
let parent = UUID().uuidString.lowercased(), child = UUID().uuidString.lowercased()
let now = Date()
let stamp = now.timeIntervalSince1970
let shared = root.appendingPathComponent("reports")
try fm.createDirectory(at: shared, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
func report(_ time: Double, ended: Bool = false) throws {
    let value: [String: Any] = ["parent": parent, "version": 1, "run": 1, "revision": 2, "started": time - 10,
                                "updated": time, "end": ended, "children": ["verify":"done","build":"running"]]
    let file = shared.appendingPathComponent(parent + ".json")
    try JSONSerialization.data(withJSONObject: value).write(to: file, options: .atomic)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
}
try report(stamp)
precondition(WorkReports.read(at: shared, now: now)[parent]?.running == 1)
precondition(WorkReports.read(at: shared, now: now)[parent]?.workers.count == 2)
precondition(WorkReports.read(at: shared, now: now.addingTimeInterval(901)).isEmpty)
try report(stamp, ended: true)
precondition(WorkReports.read(at: shared, now: now).isEmpty)
try report(stamp)
try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shared.path)
precondition(WorkReports.read(at: shared, now: now).isEmpty)

var db: OpaquePointer?
precondition(sqlite3_open(root.appendingPathComponent("state_5.sqlite").path, &db) == SQLITE_OK)
let directory = root.appendingPathComponent("sessions")
try fm.createDirectory(at: directory, withIntermediateDirectories: true)
let file = directory.appendingPathComponent("test.jsonl")
let sql = """
CREATE TABLE threads(id TEXT PRIMARY KEY, agent_path TEXT, agent_nickname TEXT, rollout_path TEXT,updated_at INTEGER);
CREATE TABLE thread_spawn_edges(parent_thread_id TEXT,child_thread_id TEXT,status TEXT);
INSERT INTO threads VALUES ('\(child)','/root/build','worker','\(file.path)',\(Int(stamp)));
INSERT INTO thread_spawn_edges VALUES ('\(parent)','\(child)','open');
"""
precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
defer { sqlite3_close(db) }
let reader = CodexWorkerReader(home: root.resolvingSymlinksInPath())
func group() -> CodexWorkerGroup? { reader.groups(parents: [parent: now.addingTimeInterval(-5)])[parent] }
precondition(group()?.workers.first?.state == .unknown)
let started = #"{"type":"event_msg","payload":{"type":"task_started"}}"#+"\n"
let done = #"{"type":"event_msg","payload":{"type":"task_complete"}}"#+"\n"
try Data(started.utf8).write(to: file)
precondition(group()?.running == 1 && group()?.workers.first?.name == "build")
try Data((started + done).utf8).write(to: file)
precondition(group()?.running == 0 && group()?.workers.first?.state == .done)
precondition(reader.groups(parents: [parent: now.addingTimeInterval(60)])[parent] == nil)
precondition(CodexWorkerReader.lastLifecycle(in: Data(#"{"type":"response_item","payload":{"type":"task_started"}}"#.utf8)) == .unknown)
print("Worker checks passed: exact parent, lifecycle, open/unknown, unrelated turn, bridge counts, expiry, close, ownership mode")
