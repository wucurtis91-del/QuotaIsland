import Foundation
import PalsCore

// 用法：
//   islandpals-hook <agent> [event]        钩子调用：从标准输入读那家的钩子 JSON
//   islandpals-hook demo <kind> [agent]    手动演示：名字见下面的 demoKinds；不认识的名字 App 不做任何事
// 任何情况下都 0 退出，绝不让 agent 报错或被挡住。

let args = CommandLine.arguments
let interactiveFlag = args.contains("--interactive")
let positional = args.dropFirst().filter { $0 != "--interactive" }
let first = positional.first?.lowercased() ?? "claude"
let secondArg = positional.dropFirst().first
let token = PalsWire.readToken()

// App 里 SessionStore.demo 认的演示名（和它保持一致）。不在这里的名字 App 会忽略，这里先在终端说一声。
let demoKinds: Set<String> = [
    "all", "hello", "start", "three", "grill", "approval", "approval-risk", "approval-edit",
    "tools", "play", "done", "archive", "restore", "delete", "stop", "step", "wait", "error", "compact", "push", "commit", "clear",
    "egg-birthday", "egg-safe", "briefing", "collision", "ensemble", "context", "quota", "egg-geminids", "egg-eclipse", "egg-saver", "outing-perimeter", "outing-fullscreen",
]

if first == "demo" {
    if let k = secondArg, !demoKinds.contains(k) {
        FileHandle.standardError.write("不认识的演示名：\(k)。可用：\(demoKinds.sorted().joined(separator: " "))\n".data(using: .utf8)!)
        exit(0)
    }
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
// Antigravity 的 PreToolUse 把工具放在 toolCall { name, args } 里。
let agyToolCall = payload["toolCall"] as? [String: Any]
let toolName = str("tool_name", "toolName") ?? (agyToolCall?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
if let t = toolName { out["tool"] = t }
if let id = str("turn_id", "turnId") { out["turnID"] = id }
if event == "Interrupt", let reason = str("reason") { out["interruptReason"] = reason }
if let id = str("tool_use_id", "toolUseId") ?? (agyToolCall?["id"] as? String) { out["toolID"] = id }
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
let workspace = str("cwd","workspaceRoot","workspace_root","projectPath","workingDirectory")
    ?? (payload["workspacePaths"] as? [String])?.first
if let cwd = workspace {
    out["cwd"] = cwd
    if let project = ProjectSignals.project(cwd) {
        out["projectPath"] = project.folder
        out["branch"] = project.branch
    }
}
let context = ProjectSignals.context(fields:payload) ?? {
    guard event != "PreCompact", let file = str("transcript_path","transcriptPath") else { return nil }
    if agent == "codex" { return ProjectSignals.codexContext(file) }
    if agent == "claude", let limit = payload["context_window"] as? Int, limit > 0 {
        return ProjectSignals.claudeContext(file,limit:limit)
    }
    return nil
}()
if let context {
    out["contextUsed"] = context.used
    out["contextLimit"] = context.limit
}
// 会话记录的路径：App 读它算输出速度（只读计时和 token 数）。Antigravity 按会话号找对话库，不用带。
if agent != "antigravity", let file = str("transcript_path", "transcriptPath"), file.hasPrefix("/") {
    out["transcript"] = file
}
if let n = str("notification_type", "notificationType") { out["ntype"] = n }
if let m = str("message") { out["message"] = oneLine(m, 140) }
if let prompt = str("prompt", "lastUserInput", "last_user_input") {
    if agent == "codex" {
        if event == "UserPromptSubmit",
           CodexCardPrompt.isEphemeralRequest(prompt, transcript: str("transcript_path", "transcriptPath")) {
            exit(0)
        }
        if let preview = CodexCardPrompt.preview(prompt) { out["snippet"] = oneLine(preview, 28) }
    } else {
        out["snippet"] = oneLine(prompt, 28)
    }
}
if let tp = env["TERM_PROGRAM"], !tp.isEmpty { out["termProgram"] = tp }
if let probed = HostProbe.controllingTTY() {
    out["tty"] = probed.tty
    if probed.pid > 1 { out["hostPid"] = Int(probed.pid) }
}
if let v = env["CLAUDE_CODE_HOST_SESSION_ID"], !v.isEmpty { out["hostSession"] = v }
if let v = env["CLAUDE_CODE_ENTRYPOINT"], !v.isEmpty { out["entrypoint"] = v }
if let v = env["__CFBundleIdentifier"], !v.isEmpty { out["hostBundle"] = v }
if let v = env["ITERM_SESSION_ID"], !v.isEmpty { out["itermSession"] = v }
if let v = str("rootConversationId", "root_conversation_id", "parent_session_id", "parentConversationId", "parent_thread_id") { out["rootSession"] = v }

// 系统自己把会话叫醒（后台任务做完、别的会话发来消息……），不是你发的新消息。
if event == "UserPromptSubmit", let p = payload["prompt"] as? String, TurnSignals.isAutoWake(prompt: p) {
    out["autoWake"] = true
}

// 回合结束：带上「活其实还没干完」的信号，App 据此决定报不报完成。
//   Claude Code：background_tasks（还在跑的后台活）、session_crons（定好了待会儿叫醒它）
//   Antigravity：fullyIdle 为 false = 后台还有活；terminationReason；计划状态从对话记录里读
if event == "Stop" {
    var final = str("last_assistant_message","lastAssistantMessage","finalResponse")
    if let bg = payload["background_tasks"] as? [Any] { out["bgTasks"] = bg.count }
    if let cr = payload["session_crons"] as? [Any] { out["wakeups"] = cr.count }
    if agent == "antigravity" {
        if let idle = payload["fullyIdle"] as? Bool, !idle { out["bgTasks"] = 1 }
        if let r = str("terminationReason") { out["stopReason"] = r }
        if let tp = str("transcriptPath") {
            let turn = TurnSignals.antigravityTurn(transcriptAt: tp)
            if let s = turn.steps { out["planSteps"] = s }
            if let t = turn.lastTool { out["lastTool"] = t }
            final = final ?? turn.finalResponse
        }
    }
    if let final {
        let files = ProjectSignals.deliverables(text:final,paths:[],cwd:workspace)
        if !files.isEmpty { out["outputs"] = files }
    }
}

// 三家的提问工具：Claude 的 AskUserQuestion、Codex 的 request_user_input（Plan 模式）和 request_user_input_async（桌面版）、Antigravity 的 ask_question。
let codexQuestions: Set<String> = ["request_user_input", "request_user_input_async"]
let questionTools: Set<String> = codexQuestions.union(["askuserquestion", "ask_question"])

struct AskQ {
    let text: String
    let header: String
    let multi: Bool
    let options: [(label: String, desc: String?)]
}

/// 把三家提问的参数统一成题目列表：
///   Claude / Codex：questions 是数组，选项是 {label, description}，多选叫 multiSelect（Codex 没有多选）；
///   Codex 桌面异步提问也会用 title 作为题目，选项直接是字符串。
///   Antigravity：questions 是一段 JSON 文字，选项是字符串数组，多选叫 is_multi_select。
func askQuestions(_ input: [String: Any]?) -> [AskQ] {
    guard let input else { return [] }
    var raw: [[String: Any]] = []
    if let arr = input["questions"] as? [[String: Any]] {
        raw = arr
    } else if let s = input["questions"] as? String, let d = s.data(using: .utf8),
              let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] {
        raw = arr
    }
    // Never silently discard part of a form or return the wrong choice when
    // two labels would look identical on the island. Leave it to the client.
    guard (1...4).contains(raw.count) else { return [] }
    var result: [AskQ] = []
    var seen = Set<String>()
    for q in raw {
        guard let text = (q["question"] ?? q["title"]) as? String, !oneLine(text, 180).isEmpty,
              seen.insert(oneLine(text, 180)).inserted else { return [] }
        var opts: [(label: String, desc: String?)] = []
        if let os = q["options"] as? [[String: Any]] {
            for o in os { if let l = o["label"] as? String, !l.isEmpty { opts.append((l, o["description"] as? String)) } }
        } else if let os = q["options"] as? [String] {
            for l in os where !l.isEmpty { opts.append((l, nil)) }
        }
        if let options = q["options"], !(options is NSNull) {
            guard let array = options as? [Any], array.count == opts.count, opts.count <= 4,
                  Set(opts.map { oneLine($0.label, 64) }).count == opts.count,
                  opts.allSatisfy({ !oneLine($0.label, 64).isEmpty }) else { return [] }
        }
        let multi = (q["multiSelect"] as? Bool) ?? (q["is_multi_select"] as? Bool) ?? (q["isMultiSelect"] as? Bool) ?? false
        result.append(AskQ(text: text, header: (q["header"] as? String) ?? "", multi: multi, options: opts))
    }
    return result
}

/// 岛上的回答（选项是截短过的）对回题目和选项原文；只打了字没逐题答的，算第一题的答案。
func islandAnswers(_ resp: [String: Any], _ qs: [AskQ]) -> [(q: AskQ, picks: [String], many: Bool)] {
    let picked = (resp["answers"] as? [String: Any]) ?? [:]
    func original(_ label: String, in q: AskQ) -> String {
        q.options.first { $0.label == label || oneLine($0.label, 64) == label }?.label ?? label
    }
    var out: [(q: AskQ, picks: [String], many: Bool)] = []
    for q in qs.prefix(4) {
        guard let v = picked[oneLine(q.text, 180)] ?? picked[q.text] else { continue }
        if let arr = v as? [String], !arr.isEmpty {
            out.append((q, arr.map { original($0, in: q) }, true))
        } else if let one = v as? String, !one.isEmpty {
            out.append((q, [original(one, in: q)], false))
        }
    }
    let typed = ((resp["answer"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if out.isEmpty, !typed.isEmpty, let first = qs.first { out.append((first, [typed], false)) }
    return out
}

/// 不能直接回答提问的钩子（Codex、Antigravity 的 PreToolUse 只能拦下）：拦下时说明的话，让它照你的回答接着做。
func answeredReason(_ answers: [(q: AskQ, picks: [String], many: Bool)], agyStyle: Bool) -> String {
    let lines = answers.enumerated().map { i, a -> String in
        let picks = a.picks.joined(separator: "、")
        return agyStyle ? "Q\(i + 1)「\(oneLine(a.q.text, 120))」→ A\(i + 1): \(picks)"
                        : "「\(oneLine(a.q.text, 120))」→ \(picks)"
    }
    return "用户已在 QuotaIsland 灵动岛回答了你的提问（这次提问没在界面里显示）：" + lines.joined(separator: "；")
        + "。请直接按这个回答继续，不要再问一遍。"
}

let skippedReason = "用户在 QuotaIsland 灵动岛跳过了这个问题，没有选任何一项。请按你自己的判断继续，真要用户决定时再问。"

// 工具输入：摘取小信号，以及 AskUserQuestion / PermissionRequest 的展示信息。
let rawToolInput: [String: Any]? = {
    let value = payload["tool_input"] ?? payload["toolInput"] ?? agyToolCall?["args"]
    if let dict = value as? [String:Any] { return dict }
    guard let encoded = value as? String, encoded.utf8.count <= 262144 else { return nil }
    return try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String:Any]
}()
if event == "PreToolUse", let name = toolName {
    var candidates: [String:String] = [:]
    let input = rawToolInput ?? ["input":payload["tool_input"] as? String ?? ""]
    for path in ProjectSignals.writePaths(name,input) {
        guard let file = ProjectSignals.localFile(path,cwd:workspace) else { continue }
        candidates[file] = ProjectSignals.signature(file) ?? "absent"
    }
    if !candidates.isEmpty { out["writeCandidates"] = candidates }
}
if let input = rawToolInput {
    let cmd = ToolSignals.isCommandTool(toolName ?? "") ? ToolSignals.command(input) ?? "" : ""
    let git = ToolSignals.git(cmd)
    if let kind = git.kind { out["kind"] = kind }
    if git.commit && git.push { out["alsoCommit"] = true }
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

    // 提取提问工具的全部 1~4 道题、标题、选项、说明和多选标记（三家的格式见 askQuestions）
    if questionTools.contains(toolLower) {
        let questions = askQuestions(input)
        if !questions.isEmpty {
            var parsedQs: [[String: Any]] = []
            for q in questions.prefix(4) {
                var qObj: [String: Any] = [
                    "question": oneLine(q.text, 180),
                    "header": oneLine(q.header, 20),
                    "multiSelect": q.multi
                ]
                var parsedOpts: [[String: Any]] = []
                for o in q.options.prefix(4) {
                    var item: [String: Any] = ["label": oneLine(o.label, 64)]
                    if let desc = o.desc, !desc.isEmpty { item["description"] = oneLine(desc, 100) }
                    parsedOpts.append(item)
                }
                if !parsedOpts.isEmpty { qObj["options"] = parsedOpts }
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

// 审批详情：只在要你批准的那一刻带上，交给岛上的批准卡片展示（只走本机私有 socket，不落盘）。
//   Claude Code / Codex：PermissionRequest；Antigravity：带 --interactive 的 PreToolUse，且它自己本来就要问你（见 agyCommandWaits）。
func clip(_ s: String, _ n: Int) -> String {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.count > n ? String(t.prefix(n)) + "…" : t
}
// 顶层代码按顺序执行：toolLower 要在第一次用到之前算好
let toolLower = (toolName ?? "").lowercased()
// Antigravity 没有 PermissionRequest，命令批准只能挂在 PreToolUse（run_command）上。为了和 Claude 一样「只在它要你批准时才来」：
// 只有 Antigravity 按自己的设置本来就要问你（需要审核 / 自动执行关闭）时，才等岛上回话。
// Turbo、急切自动执行这些不问的设置下，这一下只是通知：不等 App、什么都不打印，App 卡住或没开也拦不住它。
// 那份设置只管桌面版：命令行（agy）不看它，自己在终端里问、--print 时直接拒，所以命令行的命令也只通知。
let agyCommandWaits: Bool = {
    guard agent == "antigravity", event == "PreToolUse", interactiveFlag, toolLower == "run_command",
          !AntigravityRules.isCLISession(transcriptPath: str("transcriptPath"),
                                         artifactDirectoryPath: str("artifactDirectoryPath")) else { return false }
    let s = AntigravityRules.readPermissionSettings()
    return AntigravityRules.asksBeforeEveryCommand(preset: s.preset, policy: s.policy)
}()
let isApprovalEvent = (event == "PermissionRequest" && !questionTools.contains(toolLower)) || agyCommandWaits
if isApprovalEvent {
    var d: [String: Any] = [:]
    let input = rawToolInput ?? [:]
    // 命令：字符串、数组（Codex 常见 ["bash", "-lc", "脚本"]），或 Antigravity 的 CommandLine
    var command = (input["command"] as? String) ?? (input["CommandLine"] as? String) ?? (input["cmd"] as? String) ?? ""
    if command.isEmpty, let arr = input["command"] as? [String] {
        if arr.count >= 3, ["bash", "sh", "zsh", "/bin/bash", "/bin/sh", "/bin/zsh"].contains(arr[0]),
           arr[1].hasPrefix("-"), arr[1].contains("c") {
            command = arr[2...].joined(separator: " ")
        } else {
            command = arr.joined(separator: " ")
        }
    }
    // Codex 的 apply_patch 把补丁放在 command 里：当补丁展示，不当命令
    let looksLikePatch = command.hasPrefix("*** Begin Patch") || (toolName ?? "").lowercased() == "apply_patch"
    if !command.isEmpty, looksLikePatch {
        d["patch"] = clip(command, 2400)
    } else if !command.isEmpty {
        d["command"] = clip(command, 4000)
        // 太长被截断了：App 不会自动放行，也不给「总是允许」
        if command.trimmingCharacters(in: .whitespacesAndNewlines).count > 4000 { d["commandTruncated"] = true }
    }
    for k in ["description", "justification", "reason", "Description", "Explanation"] {
        if let v = input[k] as? String, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            d["description"] = clip(v, 240); break
        }
    }
    for k in ["workdir", "cwd", "Cwd", "working_directory"] {
        if let v = input[k] as? String, !v.isEmpty { d["cwd"] = v; break }
    }
    if d["cwd"] == nil, let c = str("cwd") { d["cwd"] = c }
    for k in ["file_path", "path", "notebook_path", "TargetFile", "AbsolutePath"] {
        if let v = input[k] as? String, !v.isEmpty { d["path"] = v; break }
    }
    if let v = input["old_string"] as? String { d["oldText"] = clip(v, 1200) }
    if let v = input["new_string"] as? String { d["newText"] = clip(v, 1200) }
    if d["newText"] == nil, let v = (input["content"] ?? input["CodeContent"]) as? String { d["newText"] = clip(v, 1200) }
    if d["oldText"] == nil, let edits = input["edits"] as? [[String: Any]], let first = edits.first {
        if let v = first["old_string"] as? String { d["oldText"] = clip(v, 1200) }
        if let v = first["new_string"] as? String { d["newText"] = clip(v, 1200) }
        if edits.count > 1 { d["editCount"] = edits.count }
    }
    // Codex 的 apply_patch：补丁正文可能是 input / patch 字段，也可能 tool_input 本身就是字符串
    if d["patch"] != nil {
        // 上面已经从 command 里拿到补丁了
    } else if let v = (input["patch"] ?? input["input"]) as? String, v.contains("***") || v.contains("@@") {
        d["patch"] = clip(v, 2400)
    } else if let raw = (payload["tool_input"] ?? payload["toolInput"]) as? String, !raw.isEmpty {
        if raw.contains("*** Begin Patch") || raw.contains("@@") { d["patch"] = clip(raw, 2400) }
        else if d["command"] == nil {
            d["command"] = clip(raw, 4000)
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).count > 4000 { d["commandTruncated"] = true }
        }
    }
    if let v = input["url"] as? String, !v.isEmpty { d["url"] = clip(v, 400) }
    // Claude 的「使用软件」授权（computer-use 的 request_access）：要用哪些软件
    if let apps = input["apps"] as? [String] {
        let names = apps.map { oneLine($0, 40) }.filter { !$0.isEmpty }
        if !names.isEmpty { d["apps"] = Array(names.prefix(8)) }
    }
    // 别的工具（MCP 等）：把参数压成一行 JSON 给你看
    if d["command"] == nil && d["path"] == nil && d["patch"] == nil && d["url"] == nil && d["apps"] == nil && !input.isEmpty,
       let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        d["args"] = clip(text, 600)
    }
    // Claude Code 给的「以后都允许」建议（PermissionUpdate 对象），原样带回去用在 updatedPermissions 里
    if agent == "claude", let sugg = (payload["permission_suggestions"] ?? payload["permissionSuggestions"]) as? [[String: Any]],
       !sugg.isEmpty {
        d["suggestions"] = Array(sugg.prefix(3))
    }
    if let m = str("permission_mode") { d["permissionMode"] = m }
    if !d.isEmpty { out["approval"] = d }
}

// 避免 PreToolUse 的 "" 通配符和 AskUserQuestion 专用钩子重复触发两次
if agent == "claude" && event == "PreToolUse" && toolLower == "askuserquestion" && !interactiveFlag {
    exit(0)
}
// Codex 同理：两种提问工具各有一组带 --interactive 的 PreToolUse
if agent == "codex" && event == "PreToolUse" && codexQuestions.contains(toolLower) && !interactiveFlag {
    exit(0)
}

func emit(_ obj: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: obj),
       let json = String(data: data, encoding: .utf8) {
        print(json)
    }
}

// 要等你在岛上回复的钩子（装的时候带 --interactive，超时 300 秒）：
//   Claude Code：PermissionRequest、Elicitation、AskUserQuestion
//   Codex：PermissionRequest、request_user_input 和 request_user_input_async 的 PreToolUse
//   Antigravity：PreToolUse 的 ask_question；run_command 只在它自己本来就要问你时（agyCommandWaits）
let completeQuestion = !questionTools.contains(toolLower) || out["questions"] != nil
let isInteractive = interactiveFlag && completeQuestion && (
    (agent == "claude" && (event == "PermissionRequest" || event == "Elicitation"
                           || (event == "PreToolUse" && toolLower == "askuserquestion")))
    || (agent == "codex" && (event == "PermissionRequest" || (event == "PreToolUse" && codexQuestions.contains(toolLower))))
    || (agent == "antigravity" && event == "PreToolUse" && (toolLower == "ask_question" || agyCommandWaits))
)

if isInteractive {
    out["expectReply"] = true
    out["requestId"] = UUID().uuidString
    let resp = PalsWire.sendAndWait(out, timeoutSec: 270)
    let action = (resp?["action"] as? String) ?? "passthrough"
    let message = (resp?["message"] as? String).flatMap {
        let t = $0.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t
    }

    if agent == "antigravity" {
        // Antigravity：{"decision": "allow" | "deny", "reason": …}。decision 是必填的：打印 {} 会被它当成拒绝，
        // 所以没回答（App 没开、你在那个会话上、超时、点了关闭）时什么都不打印，交回它自己的规则处理。
        func agyOut(_ decision: String, _ reason: String? = nil) {
            if let line = AntigravityRules.preToolUseOutput(decision: decision, reason: reason) { print(line) }
        }
        // ask_question：钩子只能拦下，拦下时把你的回答写在 reason 里交给它
        if questionTools.contains(toolLower), action == "answer" || action == "skip", let resp {
            let answers = islandAnswers(resp, askQuestions(rawToolInput))
            if action == "skip" {
                agyOut("deny", skippedReason)
            } else if !answers.isEmpty {
                agyOut("deny", answeredReason(answers, agyStyle: true))
            }
            exit(0)
        }
        switch action {
        case "allow", "allowAlways":
            agyOut("allow")
        case "deny":
            agyOut("deny", message.map { "用户在 QuotaIsland 灵动岛拒绝了这条命令：\($0)" }
                    ?? "用户在 QuotaIsland 灵动岛拒绝了这条命令")
        default:
            break
        }
        exit(0)
    }

    // 岛上点了「跳过」：回一个拒绝，说明是你不想选，让它自己判断着继续（和 Claude 提问框里的「跳过」一样）。
    if agent == "claude", event == "PermissionRequest", toolLower == "askuserquestion", action == "skip" {
        emit(["hookSpecificOutput": ["hookEventName": "PermissionRequest",
                                     "decision": ["behavior": "deny",
                                                  "message": "用户在 QuotaIsland 灵动岛跳过了这个问题，没有选任何一项。请按你自己的判断继续，真要用户决定时再问。"]]])
        exit(0)
    }

    // Claude 的 AskUserQuestion 走 PermissionRequest 时，在岛上答了：按官方格式带回答案（allow + updatedInput，
    // 原样带上 questions，answers 用题目原文做键、选项原文做值，多选给数组）。岛上看到的题目和选项是截短过的，这里对回原文。
    if agent == "claude", event == "PermissionRequest", toolLower == "askuserquestion", action == "answer", let resp,
       var input = rawToolInput, let qs = input["questions"] as? [[String: Any]] {
        let picked = (resp["answers"] as? [String: Any]) ?? [:]
        func original(_ label: String, in q: [String: Any]) -> String {
            let opts = (q["options"] as? [[String: Any]]) ?? []
            for o in opts { if let l = o["label"] as? String, l == label || oneLine(l, 64) == label { return l } }
            return label
        }
        var answers: [String: Any] = [:]
        for q in qs.prefix(4) {
            guard let text = q["question"] as? String, !text.isEmpty,
                  let v = picked[oneLine(text, 180)] ?? picked[text] else { continue }
            if let arr = v as? [String] {
                answers[text] = arr.map { original($0, in: q) }
            } else if let one = v as? String {
                answers[text] = original(one, in: q)
            }
        }
        let typed = ((resp["answer"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if answers.isEmpty, !typed.isEmpty, let first = qs.first?["question"] as? String {
            answers[first] = typed
        }
        if !answers.isEmpty {
            input["answers"] = answers
            emit(["hookSpecificOutput": ["hookEventName": "PermissionRequest",
                                         "decision": ["behavior": "allow", "updatedInput": input]]])
        }
        exit(0)
    }

    if event == "PermissionRequest", action == "allow" || action == "allowAlways" || action == "deny" {
        let allow = action != "deny"
        var decision: [String: Any] = ["behavior": allow ? "allow" : "deny"]
        if !allow {
            decision["message"] = message.map { "用户在 QuotaIsland 灵动岛拒绝了这个操作，并说：\($0)" }
                ?? "用户在 QuotaIsland 灵动岛拒绝了这个操作"
        }
        // 「总是允许」只有 Claude Code 支持（Codex 带上 updatedPermissions 会直接判失败）。
        if allow, action == "allowAlways", agent == "claude",
           let perms = resp?["updatedPermissions"] as? [[String: Any]], !perms.isEmpty {
            decision["updatedPermissions"] = perms
        }
        emit(["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]])
        exit(0)
    }

    // Claude（旧版走 PreToolUse 时）、Codex 的 request_user_input：PreToolUse 只能拦下，拦下时把回答写在理由里。
    if agent == "claude" || agent == "codex", event == "PreToolUse", questionTools.contains(toolLower),
       action == "answer" || action == "skip", let resp {
        let answers = islandAnswers(resp, askQuestions(rawToolInput))
        let reason: String? = action == "skip" ? skippedReason
            : (answers.isEmpty ? nil : answeredReason(answers, agyStyle: false))
        if let reason {
            emit(["hookSpecificOutput": ["hookEventName": "PreToolUse",
                                         "permissionDecision": "deny",
                                         "permissionDecisionReason": reason]])
        }
    }
    exit(0)
}

PalsWire.send(out)

// 各家要的标准输出。Claude 的 UserPromptSubmit 会把标准输出当成上下文，所以 Claude 和 Codex 什么都不打印。
// Antigravity：Stop 回 allow（照常停下）；PreToolUse 什么都不打印（{} 没有 decision，会被当成拒绝）；
// 其余（PreInvocation 等）回 {}，表示没什么要加的。
if agent == "antigravity" {
    if event.lowercased() == "stop" {
        print("{\"decision\":\"allow\"}")
    } else if event != "PreToolUse" {
        print("{}")
    }
}
exit(0)
