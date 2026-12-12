import Foundation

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

// Only a successful response for the named conversation counts as a user action.
var lifecycle = CodexWorkTurns()
for (method,kind) in [("thread/archive","SessionArchived"),("thread/unarchive","SessionRestored"),
                      ("thread/delete","SessionDeleted"),("thread/compact/start","PreCompact"),("turn/interrupt","Interrupt")] {
    let line = sample + "[AppServerConnection] response_routed conversationId=\(thread) method=\(method) errorCode="
    lifecycle.consume((line + "failure")[...],since:.distantPast)
    precondition(lifecycle.drainNotices().isEmpty)
    lifecycle.consume((line + "null")[...],since:.distantPast)
    let notices = lifecycle.drainNotices()
    precondition(notices.count == 1 && notices[0].event == kind && notices[0].session == thread)
}
print("Work turn checks passed")

// A lost desktop notification must not turn into hours of live work on restart.
// Lack of evidence is not completion. A later signal can still prove the task is active.
var missingEnd = CodexWorkTurns()
let startStamp = "2026-01-01T07:06:30.000Z"
let endStamp = "2026-01-01T07:14:22.000Z"
let turnID = UUID().uuidString
let stampParser = ISO8601DateFormatter()
let restart = stampParser.date(from: "2026-01-01T07:39:17Z")!
func message(_ stamp: String) -> String {
    stamp + " info " + rpc + " method=turn/addUserMessage errorCode=null"
}
func pulse(_ stamp: String, _ id: String, _ turn: String) -> String {
    stamp + " info [host-app-server-manager] Reasoning summary item completed itemId=omitted summary=[] summaryPartCount=0 threadId=\(id) turnId=\(turn)"
}
func feed(_ text: String, to source: inout CodexWorkTurns) {
    source.consume(text[...], since:.distantPast)
}
feed(message(startStamp), to:&missingEnd)
feed(pulse(endStamp, thread, turnID), to:&missingEnd)
precondition(missingEnd.turns[thread]?.lastSignal == restart.addingTimeInterval(-1495))
precondition(missingEnd.turns[thread]?.isUnconfirmed(at:restart) == true)
precondition(missingEnd.completions.isEmpty)
var long = missingEnd
long.observeActive([UUID().uuidString:restart], at:restart)
precondition(long.turns[thread]?.isUnconfirmed(at:restart) == true)
long.observeActive([thread:restart], at:restart)
precondition(long.turns[thread]?.isUnconfirmed(at:restart) == false)
precondition(long.turns[thread]?.started == missingEnd.turns[thread]?.started)
let newStamp = "2026-01-01T07:39:18.000Z"
feed(message(newStamp), to:&missingEnd)
precondition(missingEnd.turns[thread]?.started == restart.addingTimeInterval(1))
precondition(missingEnd.completions.isEmpty)
let next = UUID().uuidString
feed(pulse("2026-01-01T07:39:19.000Z", thread, next), to:&missingEnd)
feed("2026-01-01T07:39:20.000Z info [electron-message-handler] [desktop-notifications] received turn-complete conversationId=\(thread) turnId=\(turnID)", to:&missingEnd)
precondition(missingEnd.turns.count == 1 && missingEnd.completions.isEmpty)
feed("2026-01-01T07:39:21.000Z info [electron-message-handler] [desktop-notifications] received turn-complete conversationId=\(thread) turnId=\(next)", to:&missingEnd)
precondition(missingEnd.turns.isEmpty && missingEnd.completions.count == 1)
feed(message(newStamp), to:&long)
feed(pulse("2026-01-01T07:39:19.000Z",thread,turnID), to:&long)
precondition(long.turns[thread]?.started == restart.addingTimeInterval(-1967))
feed(message("2026-01-01T07:39:20.000Z"), to:&long)
feed(pulse("2026-01-01T07:39:22.000Z",thread,next), to:&long)
precondition(long.turns[thread]?.started == restart.addingTimeInterval(3))
precondition(long.turns.count == 1 && long.completions.isEmpty)
print("Work recovery, heartbeat, steering and delayed completion checks passed")
