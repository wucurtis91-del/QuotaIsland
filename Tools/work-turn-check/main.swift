import Foundation
import SQLite3

let sample = "2000-01-01T00:00:00.000Z info "
let route = sample + "[browser-session-registry] IAB_LIFECYCLE "
let first = "local-chatgpt:" + UUID().uuidString
let second = "local-chatgpt:" + UUID().uuidString
let interim = "client-new-thread:" + UUID().uuidString
let thread = UUID().uuidString
var state = CodexWorkTurns()
func event(_ text: String) { state.consume(text[...], since: .distantPast) }
func start(_ id: String) { event(route + "prepared local Work session route conversationId=" + id) }
start(first)
start(second)
start(first)
precondition(state.turns.count == 2)
event(route + "reassigned browser use route sourceConversationId=" + first + " targetConversationId=" + interim)
event(route + "bound local Work Codex session route browserConversationId=" + interim + " conversationId=" + thread)
precondition(state.turns[first]?.ids.contains(thread) == true)
event(sample + "[electron-message-handler] [desktop-notifications] received turn-complete conversationId=" + thread)
precondition(state.turns.count == 1 && state.turns[second] != nil)
precondition(state.drainCompletions().map(\.key) == [first])
event(route + "canceled local Work session route conversationId=" + second)
precondition(state.turns.isEmpty)
start("unrecognized")
event(route + "captured session route conversationId=" + first)
precondition(state.turns.isEmpty)
start(first)
let longTurn = state.turns[first]!
let later = longTurn.started.addingTimeInterval(4 * 3600)
precondition(longTurn.isUnconfirmed(at: later))
event((route + "prepared local Work session route conversationId=" + first).replacingOccurrences(of: "T00:", with: "T04:"))
precondition(state.turns[first]?.isUnconfirmed(at: later) == false)
precondition(state.turns[first]?.started == longTurn.started)
event(route + "canceled local Work session route conversationId=" + first)
precondition(state.turns.isEmpty)
precondition(state.drainCompletions().isEmpty)
let completion = sample + "[electron-message-handler] [desktop-notifications] received turn-complete conversationId=" + thread
let cancel = route + "canceled local Work session route conversationId="
func prepare(_ id: String) { event(route + "prepared local Work session route conversationId=" + id + " ownerWebContentsId=1") }
prepare(first)
event(completion + " rendererWebContentsId=1")
event(cancel + first)
precondition(state.drainCompletions().map(\.key) == [first])
precondition(state.drainCompletions().isEmpty)
prepare(first)
event(completion + " rendererWebContentsId=2")
event(cancel + first)
precondition(state.drainCompletions().isEmpty)
prepare(first)
prepare(second)
event(completion + " rendererWebContentsId=1")
event(cancel + first)
precondition(state.drainCompletions().isEmpty && state.turns[second] != nil)
event(completion + " rendererWebContentsId=1")
event((cancel + second).replacingOccurrences(of: "00:00:00", with: "00:00:05"))
precondition(state.drainCompletions().isEmpty)
// Exact ID matching even when a different project is the most recent one.
let database = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
defer { try? FileManager.default.removeItem(at: database) }
var db: OpaquePointer?
precondition(sqlite3_open(database.path, &db) == SQLITE_OK)
let threadID = UUID().uuidString
let sql = "CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, cwd TEXT); " +
    "INSERT INTO threads VALUES ('\(threadID)', 'Test title', '/tmp/My Project'); " +
    "INSERT INTO threads VALUES ('\(UUID().uuidString)', 'Other title', '/tmp/Other');"
precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
sqlite3_close(db)
let meta = CodexThreadMetadata.lookup(ids: [threadID], database: database)
precondition(meta?.project == "My Project" && meta?.title == "Test title")
precondition(CodexThreadMetadata.lookup(ids: [UUID().uuidString], database: database) == nil)
let launch = "codex-desktop-" + UUID().uuidString
precondition(CodexWorkWatcher.familyPrefix(launch + "-123-t0-i1-000000-0.log", pid: 123) == launch + "-")
precondition(CodexWorkWatcher.familyPrefix(launch + "-321-t0-i1-000000-0.log", pid: 123) == nil)
let rpc = "[AppServerConnection] response_routed conversationId=" + thread
func acknowledge(_ second: Int, method: String = "turn/addUserMessage", error: String = "null") {
    let stamp = sample.replacingOccurrences(of: "00:00:00", with: String(format: "00:01:%02d", second))
    event(stamp + rpc + " errorCode=" + error + " method=" + method + " hadPending=true")
}
acknowledge(0, error: "-32601")
acknowledge(0, method: "thread/items/list")
precondition(state.turns.isEmpty)
acknowledge(1)
let began = state.turns[thread]?.started
acknowledge(2)
precondition(began != nil && state.turns.count == 1 && state.turns[thread]?.started == began)
event(completion.replacingOccurrences(of: "00:00:00", with: "00:01:03"))
acknowledge(2)
precondition(state.turns.isEmpty && state.drainCompletions().map(\.key) == [thread])
acknowledge(4)
precondition(state.turns.count == 1 && state.turns[thread]?.started != began)
print("Work turn checks passed")

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--live" {
    guard args.count == 3 else { fatalError("--live expects a conversation ID and installed hook path") }
    let hooks = HookInstaller(hookBinary: args[2])
    precondition(hooks.status(.codex).state == .current, "Installed Codex hook is not current")
    precondition(CodexWorkWatcher.desktopPID() != nil, "ChatGPT desktop is not running")
    let watcher = CodexWorkWatcher(hooks: hooks)
    var observed = false
    watcher.onUpdate = { active, _ in observed = active.values.contains { $0.ids.contains(args[1]) } }
    watcher.start()
    let deadline = Date().addingTimeInterval(12)
    while !observed && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    precondition(observed, "Expected live conversation absent from snapshot")
    print("Live installed-hook check passed: active conversation surfaced")
} else if !args.isEmpty {
    var replay = CodexWorkTurns()
    var peak = 0
    var completed = 0
    let lines = try args.flatMap { try String(contentsOfFile: $0, encoding: .utf8).split(separator: "\n") }.sorted()
    for line in lines {
        replay.consume(line, since: .distantPast)
        completed += replay.drainCompletions().count
        peak = max(peak, replay.turns.count)
    }
    print("Replay peak: \(peak), confirmed completions: \(completed), active at end: \(replay.turns.count)")
}
