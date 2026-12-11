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
print("Work turn checks passed")

// Optional local replay. Report only counts, never identifiers or chat content.
for path in CommandLine.arguments.dropFirst() {
    var replay = CodexWorkTurns()
    var peak = 0
    var completed = 0
    for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
        replay.consume(line, since: .distantPast)
        completed += replay.drainCompletions().count
        peak = max(peak, replay.turns.count)
    }
    print("Replay peak: \(peak), confirmed completions: \(completed), active at end: \(replay.turns.count)")
}
