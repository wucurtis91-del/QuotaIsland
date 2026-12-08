import Foundation

// 回合结束判定的检查：阶段做完不算做完。
// 用法：sh Tools/turn-check/run.sh      全部通过时最后一行是 ALL PASS
// 编进来的只有 Sources/PalsCore/TurnSignals.swift 和 Sources/IslandPals/Sessions/TurnEnd.swift，不碰真实配置。

var failures = 0
func check(_ ok: Bool, _ what: String) {
    if ok { print("ok: \(what)") } else { failures += 1; print("FAIL: \(what)") }
}

func op(_ tool: String, _ json: String) -> [String: Any]? {
    let input = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    // 走一遍 JSON 编解码，和钩子经 socket 送到 App 时的类型一致（NSNumber、NSArray）
    guard let o = TurnSignals.planOp(tool: tool, input: input),
          let d = try? JSONSerialization.data(withJSONObject: o),
          let back = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
    return back
}

func plan(_ ops: [(String, String)]) -> PlanTrack {
    var p = PlanTrack()
    for (tool, json) in ops { if let o = op(tool, json) { p.apply(o) } }
    return p
}

let up = "mcp__ccd_turn__update_plan"

// MARK: 1. 系统叫醒 vs 你发的消息
check(TurnSignals.isAutoWake(prompt: "<task-notification>\n<task-id>b3q</task-id>"), "后台任务通知算系统叫醒")
check(TurnSignals.isAutoWake(prompt: "Another Claude session sent a message: <cross-session-message from=\"x\">"), "别的会话发来的消息算系统叫醒")
check(TurnSignals.isAutoWake(prompt: "  <side-sessions-event>…"), "side-sessions 事件算系统叫醒")
check(TurnSignals.isAutoWake(prompt: "[SYSTEM NOTIFICATION - NOT USER INPUT]"), "系统通知算系统叫醒")
check(TurnSignals.isAutoWake(prompt: "[Cross-session idle notice] \"QuotaIsland\", which you asked to be notified about, is idle now"), "别的会话空闲通知算系统叫醒")
check(TurnSignals.isAutoWake(prompt: "[auto-continue] The usage limit that stopped your last turn has reset."), "额度恢复后自动接着干算系统叫醒")
check(!TurnSignals.isAutoWake(prompt: "<scheduled-task name=\"daily-practice-paper\">"), "定时任务是新的活，不算叫醒")
check(!TurnSignals.isAutoWake(prompt: "三家ai那种分阶段完成的任务"), "你自己发的话不算")
check(!TurnSignals.isAutoWake(prompt: "看看 <task-notification> 是什么"), "话里提到标记但不是开头，不算")

// MARK: 2. 计划工具识别
check(op("Bash", "{\"command\":\"ls\"}") == nil, "普通工具不是计划")
check(op(up, "{\"advance\":true}")?["advance"] as? Bool == true, "桌面版 advance")
check((op("update_steps", "{\"steps\":\"[{\\\"status\\\":\\\"done\\\",\\\"title\\\":\\\"a\\\"},{\\\"status\\\":\\\"in_progress\\\",\\\"title\\\":\\\"b\\\"}]\"}")?["items"] as? [String]) == ["done", "active"],
      "Antigravity update_steps 的 JSON 字符串参数能解开")
check((op("update_plan", "{\"plan\":[{\"step\":\"a\",\"status\":\"completed\"},{\"step\":\"b\",\"status\":\"pending\"}]}")?["items"] as? [String]) == ["done", "pending"],
      "Codex update_plan")
check((op("TodoWrite", "{\"todos\":[{\"content\":\"a\",\"status\":\"completed\",\"activeForm\":\"A\"}]}")?["items"] as? [String]) == ["done"],
      "Claude Code TodoWrite")

// MARK: 3. 计划记账
var p = plan([(up, "{\"items\":[{\"content\":\"a\",\"status\":\"completed\"},{\"content\":\"b\",\"status\":\"completed\"},{\"content\":\"c\",\"status\":\"in_progress\"},{\"content\":\"d\",\"status\":\"pending\"},{\"content\":\"e\",\"status\":\"pending\"}]}")])
check(p.total == 5 && p.doneCount == 2 && p.unfinished, "items 建计划：2/5")
p.apply(op(up, "{\"done\":[3],\"start\":4}")!)
check(p.doneCount == 3 && p.steps[3] == .active, "done/start：3/5，第 4 步进行中")
p.apply(op(up, "{\"advance\":true}")!)
check(p.doneCount == 4 && p.steps[4] == .active, "advance：4/5，第 5 步进行中")
p.apply(op(up, "{\"advance\":true}")!)
check(p.doneCount == 5 && !p.unfinished, "最后一次 advance：全部做完")

var w = plan([(up, "{\"items\":[{\"content\":\"a\",\"status\":\"in_progress\"},{\"content\":\"b\",\"status\":\"pending\"}]}")])
w.completeAll()
check(!w.unfinished, "wrap_up 把清单全部勾掉")

var t = plan([("TaskCreate", "{\"subject\":\"a\"}"), ("TaskCreate", "{\"subject\":\"b\"}"), ("TaskCreate", "{\"subject\":\"c\"}"),
              ("TaskUpdate", "{\"taskId\":\"1\",\"status\":\"completed\"}"), ("TaskUpdate", "{\"taskId\":\"2\",\"status\":\"in_progress\"}")])
check(t.total == 3 && t.doneCount == 1 && t.unfinished, "TaskCreate×3 + TaskUpdate：1/3")
t.apply(op("TaskUpdate", "{\"taskId\":\"3\",\"status\":\"deleted\"}")!)
t.apply(op("TaskUpdate", "{\"taskId\":\"2\",\"status\":\"completed\"}")!)
check(t.total == 2 && !t.unfinished, "删掉一条、做完其余：做完")

// MARK: 4. 回合结束怎么报
func v(_ f: (inout TurnEndInput) -> Void) -> TurnEndVerdict { var i = TurnEndInput(); f(&i); return i.verdict() }
let half = PlanTrack(statuses: ["done", "done", "active", "pending"])
let full = PlanTrack(statuses: ["done", "done"])
check(v { _ in } == .celebrate, "没计划、没后台：完成")
check(v { $0.plan = full } == .celebrate, "计划全做完：完成")
check(v { $0.backgroundTasks = 2 } == .background(tasks: 2, wakeups: 0), "后台工作流还在跑：不报完成")
check(v { $0.wakeups = 1 } == .background(tasks: 0, wakeups: 1), "定好了待会儿叫醒：不报完成")
check(v { $0.plan = half } == .stoppedMidPlan(done: 2, total: 4), "计划做到 2/4 就停：停下等你，不报完成")
check(v { $0.plan = half; $0.backgroundTasks = 1 } == .background(tasks: 1, wakeups: 0), "计划没完、后台在跑：后台在跑")
check(v { $0.wrappedUp = true; $0.backgroundTasks = 1 } == .celebrate, "桌面版 wrap_up 了就是这回合做完（哪怕留着后台服务）")
check(v { $0.alreadyCelebrated = true } == .quiet, "报过完成后被系统叫醒回两句：不再报")
check(v { $0.alreadyCelebrated = true; $0.wrappedUp = true } == .quiet, "报过完成后又 wrap_up：也不再报")
check(v { $0.alreadyCelebrated = true; $0.backgroundTasks = 1 } == .background(tasks: 1, wakeups: 0), "报过完成后又开了后台活：只留在列表里")
check(v { $0.stopReason = "USER_CANCELED"; $0.plan = full } == .canceled, "你自己停掉：不报完成")
check(v { $0.stopReason = "ERROR" } == .failed, "出错停下：报出错")
check(v { $0.stopReason = "NO_TOOL_CALL" } == .celebrate, "正常结束：完成")

// MARK: 5. Antigravity 对话记录
func call(_ name: String, _ args: [String: String]) -> String {
    let a = args.map { "\"\($0.key)\":\(String(data: try! JSONSerialization.data(withJSONObject: $0.value, options: [.fragmentsAllowed]), encoding: .utf8)!)" }.joined(separator: ",")
    return "{\"type\":\"PLANNER_RESPONSE\",\"tool_calls\":[{\"name\":\"\(name)\",\"args\":{\(a)}}]}"
}
let oldTurn = [
    "{\"type\":\"USER_INPUT\",\"content\":\"第一件事\"}",
    call("update_steps", ["steps": "[{\"status\":\"in_progress\",\"title\":\"a\"},{\"status\":\"pending\",\"title\":\"b\"}]"]),
]
let newTurn = [
    "{\"type\":\"USER_INPUT\",\"content\":\"第二件事\"}",
    call("update_steps", ["steps": "[{\"status\":\"done\",\"title\":\"a\"},{\"status\":\"in_progress\",\"title\":\"b\"},{\"status\":\"pending\",\"title\":\"c\"}]"]),
    call("run_command", ["CommandLine": "\"swift build\""]),
    "{\"type\":\"GENERIC\",\"content\":\"x\"}",
]
let a1 = TurnSignals.antigravityTurn(transcript: (oldTurn + newTurn).joined(separator: "\n"))
check(a1.steps == ["done", "active", "pending"] && a1.lastTool == "run_command", "只看你最后一条消息之后：1/3，最后一个工具 run_command")
let a2 = TurnSignals.antigravityTurn(transcript: (oldTurn + newTurn + [call("exit_plan_mode", ["plan": "\"# 计划\""])]).joined(separator: "\n"))
check(a2.lastTool == "exit_plan_mode", "停在 exit_plan_mode：等你看计划")
let a3 = TurnSignals.antigravityTurn(transcript: (oldTurn + ["{\"type\":\"USER_INPUT\",\"content\":\"问个问题\"}", "{\"type\":\"PLANNER_RESPONSE\",\"content\":\"答\"}"]).joined(separator: "\n"))
check(a3.steps == nil, "这一回合没排计划：不拿上一件事的旧计划")

// MARK: 6. 本机真实记录（有就跑，没有就跳过）
let args = CommandLine.arguments.dropFirst()
for path in args where path.hasSuffix(".jsonl") {
    let r = TurnSignals.antigravityTurn(transcriptAt: path)
    print("info: \((path as NSString).lastPathComponent.prefix(60)) → steps \(r.steps.map { "\($0)" } ?? "无") lastTool \(r.lastTool ?? "无")")
}

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
