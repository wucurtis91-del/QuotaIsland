import Foundation
import PalsCore

// 用法：
//   islandpals-hook <agent> [event]        钩子调用：从标准输入读那家的钩子 JSON
//   islandpals-hook demo <kind> [agent]    手动演示：start/done/archive/wait/grill/approval/error/compact/push/tools/all/hello/clear
// 任何情况下都 0 退出，绝不让 agent 报错或被挡住。

let args = CommandLine.arguments
let interactiveFlag = args.contains("--interactive")
let positional = args.dropFirst().filter { $0 != "--interactive" }
let first = positional.first?.lowercased() ?? "claude"
let secondArg = positional.dropFirst().first
let token = PalsWire.readToken()

if first == "demo" {
    var msg: [String: Any] = ["v": 1, "token": token, "event": "Demo",
                              "kind": secondArg ?? "all",
                              "ts": Date().timeIntervalSince1970]
    if let third = positional.dropFirst(2).first { msg["agent"] = third }
    if !PalsWire.send(msg) { FileHandle.standardError.write("QuotaIsland 没在运行\n".data(using: .utf8)!) }
    exit(0)
}

let agent: String = {
    switch first {
    case "agy", "gemini", "antigravity": return "antigravity"
    case "codex", "chatgpt": return "codex"
    default: return "claude"
    }
}()

var payload: [String: Any] = [:]
if isatty(0) == 0 {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { payload = obj }
}

func str(_ keys: String...) -> String? {
    for k in keys { if let v = payload[k] as? String, !v.isEmpty { return v } }
    return nil
}

func oneLine(_ s: String, _ n: Int) -> String {
    let flat = s
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return String(flat.prefix(n))
}

let event = secondArg ?? str("hook_event_name", "hookEventName") ?? "unknown"
let env = ProcessInfo.processInfo.environment

var out: [String: Any] = ["v": 1, "token": token, "agent": agent, "event": event,
                          "ts": Date().timeIntervalSince1970]
out["session"] = str("session_id", "sessionId", "conversationId", "conversation_id",
                     "cascadeId", "thread_id", "threadId") ?? "default"
let toolName = str("tool_name", "toolName")
if let t = toolName { out["tool"] = t }
// 子代理（Task、后台工作流）里触发的钩子带 agent_id；主线程没有。App 靠它区分「主线程在等你」和「后台还在跑」。
if let v = str("agent_id", "agentId") { out["subagentId"] = v }
if let v = str("agent_type", "agentType") { out["subagentType"] = v }

// 排查用：存在 hook-debug.on 这个空文件时，把每次钩子收到的字段名记一行（只记键名和少数无内容的字段，不记提示词和工具输入）。
do {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/IslandPals")
    if FileManager.default.fileExists(atPath: dir.appendingPathComponent("hook-debug.on").path) {
        let logURL = dir.appendingPathComponent("hook-debug.log")
        var rec: [String: Any] = ["t": Date().timeIntervalSince1970, "event": event, "agent": agent,
                                  "keys": payload.keys.sorted()]
        if let t = toolName { rec["tool"] = t }
        for k in ["agent_id", "agent_type", "permission_mode", "stop_hook_active", "fullyIdle", "terminationReason", "continuationActive"] {
            if let v = payload[k] { rec[k] = "\(v)" }
        }
        // 回合结束时后台还剩几件活（只记数量和种类，不记命令内容）
        if let bg = payload["background_tasks"] as? [[String: Any]] {
            rec["bg"] = bg.map { "\($0["type"] ?? "?")/\($0["status"] ?? "?")" }
        }
        if let cr = payload["session_crons"] as? [Any] { rec["crons"] = cr.count }
        if event == "UserPromptSubmit", let p = payload["prompt"] as? String { rec["autoWake"] = TurnSignals.isAutoWake(prompt: p) }
        if let sid = out["session"] as? String { rec["session8"] = String(sid.prefix(8)) }
        if let d = try? JSONSerialization.data(withJSONObject: rec, options: [.sortedKeys]),
           var line = String(data: d, encoding: .utf8) {
            line += "\n"
            if let size = (try? FileManager.default.attributesOfItem(atPath: logURL.path))?[.size] as? NSNumber,
               size.intValue > 1_000_000 {
                try? FileManager.default.removeItem(at: logURL)
            }
            if let h = try? FileHandle(forWritingTo: logURL) {
                h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
            } else {
                try? line.data(using: .utf8)!.write(to: logURL)
            }
        }
    }
}
if let c = str("cwd") { out["cwd"] = c }
if let n = str("notification_type", "notificationType") { out["ntype"] = n }
if let m = str("message") { out["message"] = oneLine(m, 140) }
if let p = str("prompt", "lastUserInput", "last_user_input") { out["snippet"] = oneLine(p, 28) }
if let tp = env["TERM_PROGRAM"], !tp.isEmpty { out["termProgram"] = tp }
if let probed = HostProbe.controllingTTY() {
    out["tty"] = probed.tty
    if probed.pid > 1 { out["hostPid"] = Int(probed.pid) }
}
if let v = env["CLAUDE_CODE_HOST_SESSION_ID"], !v.isEmpty { out["hostSession"] = v }
if let v = env["CLAUDE_CODE_ENTRYPOINT"], !v.isEmpty { out["entrypoint"] = v }
if let v = env["__CFBundleIdentifier"], !v.isEmpty { out["hostBundle"] = v }
if let v = env["ITERM_SESSION_ID"], !v.isEmpty { out["itermSession"] = v }
if let v = str("rootConversationId", "root_conversation_id") { out["rootSession"] = v }

// 系统自己把会话叫醒（后台任务做完、别的会话发来消息……），不是你发的新消息。
if event == "UserPromptSubmit", let p = payload["prompt"] as? String, TurnSignals.isAutoWake(prompt: p) {
    out["autoWake"] = true
}

// 回合结束：带上「活其实还没干完」的信号，App 据此决定报不报完成。
//   Claude Code：background_tasks（还在跑的后台活）、session_crons（定好了待会儿叫醒它）
//   Antigravity：fullyIdle 为 false = 后台还有活；terminationReason；计划状态从对话记录里读
if event == "Stop" {
    if let bg = payload["background_tasks"] as? [Any] { out["bgTasks"] = bg.count }
    if let cr = payload["session_crons"] as? [Any] { out["wakeups"] = cr.count }
    if agent == "antigravity" {
        if let idle = payload["fullyIdle"] as? Bool, !idle { out["bgTasks"] = 1 }
        if let r = str("terminationReason") { out["stopReason"] = r }
        if let tp = str("transcriptPath") {
            let turn = TurnSignals.antigravityTurn(transcriptAt: tp)
            if let s = turn.steps { out["planSteps"] = s }
            if let t = turn.lastTool { out["lastTool"] = t }
        }
    }
}

// 工具输入：摘取小信号，以及 AskUserQuestion / PermissionRequest 的展示信息。
let rawToolInput = (payload["tool_input"] ?? payload["toolInput"]) as? [String: Any]
if let input = rawToolInput {
    var cmd = input["command"] as? String ?? ""
    if cmd.isEmpty, let arr = input["command"] as? [String] { cmd = arr.joined(separator: " ") }
    let c = cmd.lowercased()
    if c.contains("git push") { out["kind"] = "push" }
    else if c.contains("git commit") { out["kind"] = "commit" }
    if !cmd.isEmpty { out["summary"] = "\(toolName ?? "Command"): \(oneLine(cmd, 110))" }
    else if let fp = (input["file_path"] ?? input["path"]) as? String, !fp.isEmpty {
        out["summary"] = "\(toolName ?? "File"): \((fp as NSString).lastPathComponent)"
    }

    let toolLower = (toolName ?? "").lowercased()
    if toolLower.hasSuffix("update_plan") || toolLower == "todowrite" || toolLower == "taskupdate" {
        if (input["advance"] as? Bool) == true || input["done"] != nil { out["kind"] = "step" }
    }
    // 计划的变化交给 App 记账：回合停下时计划没走完，就不报「完成啦」。
    if let op = TurnSignals.planOp(tool: toolLower, input: input) { out["plan"] = op }

    // Claude 桌面版回合结束 wrap_up：提取提问、选项预览与小结（不阻塞、不走 expectReply）
    if agent == "claude" && event == "PreToolUse" && toolLower.hasPrefix("mcp__ccd_turn__") && toolLower.hasSuffix("wrap_up") {
        if let rawAsk = input["ask"] as? String {
            let ask = oneLine(rawAsk, 180)
            if !ask.isEmpty { out["turnAsk"] = ask }
        }
        if let actions = input["actions"] as? [[String: Any]], !actions.isEmpty {
            let actionLabels: [String: String] = [
                "commit": "提交",
                "create_pr": "创建 PR",
                "merge": "合并",
                "fix_ci": "修 CI",
                "address_comments": "处理评论",
                "resolve_conflicts": "解决冲突",
                "verify": "验证",
                "archive": "归档",
                "new_session": "新会话",
            ]
            var opts: [String] = []
            for item in actions {
                if opts.count >= 3 { break }
                if let lbl = item["label"] as? String {
                    let clean = oneLine(lbl, 24)
                    if !clean.isEmpty { opts.append(clean) }
                } else if let act = item["action"] as? String {
                    let clean = actionLabels[act] ?? oneLine(act, 24)
                    if !clean.isEmpty { opts.append(clean) }
                }
            }
            if !opts.isEmpty { out["turnAskOptions"] = opts }
        }
        if let rawRecap = input["recap"] as? String {
            let recap = oneLine(rawRecap, 160)
            if !recap.isEmpty { out["turnRecap"] = recap }
        }
    }

    // 提取 AskUserQuestion 的全部 1~4 道题、标题、选项、说明和多选标记（对齐 Coucou AskQuestion.swift）
    if toolLower == "askuserquestion" || toolLower == "ask_question" {
        if let questions = input["questions"] as? [[String: Any]], !questions.isEmpty {
            var parsedQs: [[String: Any]] = []
            for q in questions.prefix(4) {
                guard let qText = q["question"] as? String, !qText.isEmpty else { continue }
                var qObj: [String: Any] = [
                    "question": oneLine(qText, 180),
                    "header": oneLine((q["header"] as? String) ?? "", 20),
                    "multiSelect": (q["multiSelect"] as? Bool) ?? false
                ]
                if let opts = q["options"] as? [[String: Any]] {
                    var parsedOpts: [[String: Any]] = []
                    for o in opts.prefix(4) {
                        if let lbl = o["label"] as? String, !lbl.isEmpty {
                            var item: [String: Any] = ["label": oneLine(lbl, 64)]
                            if let desc = o["description"] as? String, !desc.isEmpty {
                                item["description"] = oneLine(desc, 100)
                            }
                            parsedOpts.append(item)
                        }
                    }
                    if !parsedOpts.isEmpty { qObj["options"] = parsedOpts }
                }
                parsedQs.append(qObj)
            }
            if !parsedQs.isEmpty {
                out["questions"] = parsedQs
                if let firstQ = parsedQs.first {
                    if let qt = firstQ["question"] as? String { out["question"] = qt }
                    if let opts = firstQ["options"] as? [[String: Any]] { out["options"] = opts }
                }
            }
        }
    }
}

// 避免 PreToolUse 的 "" 通配符和 AskUserQuestion 专用钩子重复触发两次
let toolLower = (toolName ?? "").lowercased()
if agent == "claude" && event == "PreToolUse" && toolLower == "askuserquestion" && !interactiveFlag {
    exit(0)
}

// 决定是否启用跨桌面同步快捷回复通道（仅 Claude Code 的交互钩子）
let isClaudeInteractive = agent == "claude" && interactiveFlag && (
    event == "PermissionRequest" ||
    event == "Elicitation" ||
    (event == "PreToolUse" && toolLower == "askuserquestion")
)

if isClaudeInteractive {
    out["expectReply"] = true
    out["requestId"] = UUID().uuidString
    if let resp = PalsWire.sendAndWait(out, timeoutSec: 270),
       let action = resp["action"] as? String,
       action != "passthrough" {
        if event == "PermissionRequest" {
            let allow = action == "allow"
            var decision: [String: Any] = ["behavior": allow ? "allow" : "deny"]
            if !allow { decision["message"] = "用户在 QuotaIsland 灵动岛拒绝了该操作" }
            let hookOut: [String: Any] = [
                "hookSpecificOutput": [
                    "hookEventName": "PermissionRequest",
                    "decision": decision
                ]
            ]
            if let data = try? JSONSerialization.data(withJSONObject: hookOut),
               let json = String(data: data, encoding: .utf8) {
                print(json)
            }
            exit(0)
        } else if event == "PreToolUse" && toolLower == "askuserquestion" {
            let answer = (resp["answer"] as? String) ?? ""
            let answersMap = resp["answers"] as? [String: Any]
            if !answer.isEmpty || (answersMap?.isEmpty == false) {
                let summaryText: String
                if let map = answersMap, !map.isEmpty {
                    let parts = map.map { k, v -> String in
                        if let arr = v as? [String] { return "\(k) → \(arr.joined(separator: "、"))" }
                        return "\(k) → \(v)"
                    }
                    summaryText = parts.joined(separator: "；")
                } else {
                    summaryText = answer
                }
                let hookOut: [String: Any] = [
                    "hookSpecificOutput": [
                        "hookEventName": "PreToolUse",
                        "permissionDecision": "deny",
                        "permissionDecisionReason": "用户已在 QuotaIsland 跨桌面小窗直接完成回答：\(summaryText)。请直接采纳这些回答继续推进，不要重复提问。"
                    ]
                ]
                if let data = try? JSONSerialization.data(withJSONObject: hookOut),
                   let json = String(data: data, encoding: .utf8) {
                    print(json)
                }
                exit(0)
            }
        }
    }
    exit(0)
}

PalsWire.send(out)

// 各家要的标准输出。Claude 的 UserPromptSubmit 会把标准输出当成上下文，所以 Claude 和 Codex 什么都不打印。
if agent == "antigravity" {
    print(event.lowercased() == "stop" ? "{\"decision\":\"allow\"}" : "{}")
}
exit(0)
