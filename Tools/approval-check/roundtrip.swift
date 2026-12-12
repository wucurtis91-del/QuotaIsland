import Foundation

// 真钩子程序 ↔ App 的事件通道（EventServer）来回一趟：三家各自的允许 / 总是允许 / 拒绝 / 放行，
// 以及钩子中途被取消时 App 能不能马上知道。跑在临时的家目录里（CFFIXED_USER_HOME），不碰正在运行的 App。

let hookBin = CommandLine.arguments[1]
var failures = 0
func check(_ ok: Bool, _ name: String) {
    print((ok ? "ok: " : "FAIL: ") + name)
    if !ok { failures += 1 }
}

final class Box: @unchecked Sendable {
    let lock = NSLock()
    var events: [[String: Any]] = []
    var expired: [String] = []
    let sem = DispatchSemaphore(value: 0)
    let expSem = DispatchSemaphore(value: 0)
}
let box = Box()
let server = EventServer()
server.onEvent = { e in box.lock.lock(); box.events.append(e); box.lock.unlock(); box.sem.signal() }
server.onExpire = { id, _ in box.lock.lock(); box.expired.append(id); box.lock.unlock(); box.expSem.signal() }
// A duplicate launch exits before it ever starts an EventServer.
let socketMarker = Data("primary instance".utf8)
let socketURL = URL(fileURLWithPath: PalsPaths.socketPath)
guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
      socketURL.path.hasPrefix(home + "/"), !FileManager.default.fileExists(atPath: socketURL.path) else {
    fatalError("Expected an isolated test home")
}
try socketMarker.write(to: socketURL)
EventServer().stop()
check((try? Data(contentsOf: socketURL)) == socketMarker, "secondary shutdown preserves the primary socket path")
try? FileManager.default.removeItem(at: socketURL)
guard server.start() else { print("FAIL: server start"); exit(1) }

func nextEvent(_ timeout: Double = 5) -> [String: Any]? {
    guard box.sem.wait(timeout: .now() + timeout) == .success else { return nil }
    box.lock.lock(); defer { box.lock.unlock() }
    return box.events.removeFirst()
}

struct Run { let proc: Process; let out: Pipe }
func startHook(_ args: [String], _ payload: [String: Any], env: [String: String] = [:]) -> Run {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: hookBin)
    p.arguments = args
    p.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
    let inp = Pipe(), out = Pipe()
    p.standardInput = inp; p.standardOutput = out; p.standardError = FileHandle.nullDevice
    try! p.run()
    inp.fileHandleForWriting.write(try! JSONSerialization.data(withJSONObject: payload))
    try? inp.fileHandleForWriting.close()
    return Run(proc: p, out: out)
}
func finish(_ r: Run) -> String {
    let data = r.out.fileHandleForReading.readDataToEndOfFile()
    r.proc.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
func json(_ s: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
}
func decision(_ s: String) -> [String: Any]? {
    ((json(s)?["hookSpecificOutput"] as? [String: Any])?["decision"]) as? [String: Any]
}

// 一次完整的批准：起钩子 → 等 App 收到 → 回话 → 看钩子打印了什么
func roundTrip(_ args: [String], _ payload: [String: Any], reply: [String: Any]?) -> (event: [String: Any]?, out: String) {
    let r = startHook(args, payload)
    let e = nextEvent()
    if let id = e?["requestId"] as? String, let reply {
        // 在主线程回话，跟 App 一样
        let s = DispatchSemaphore(value: 0)
        var ok = false
        DispatchQueue.main.async { ok = server.sendReply(requestId: id, payload: reply); s.signal() }
        s.wait()
        if !ok { print("  (sendReply 没送到)") }
    }
    return (e, finish(r))
}

let bashInput: [String: Any] = ["command": "npm test", "description": "跑测试"]
let claudePR: [String: Any] = ["session_id": "rt-claude", "hook_event_name": "PermissionRequest", "tool_name": "Bash",
                               "tool_input": bashInput, "cwd": "/tmp/proj",
                               "permission_suggestions": [["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "npm test:*"]],
                                                           "behavior": "allow", "destination": "localSettings"]]]
let claudeArgs = ["claude", "PermissionRequest", "--interactive"]

DispatchQueue.global().async {
    // Claude：允许本次
    var t = roundTrip(claudeArgs, claudePR, reply: ["action": "allow"])
    let ap = t.event?["approval"] as? [String: Any]
    check(t.event?["expectReply"] as? Bool == true, "Claude：App 收到要回话的请求")
    check(ap?["command"] as? String == "npm test" && ap?["description"] as? String == "跑测试" && ap?["cwd"] as? String == "/tmp/proj",
          "Claude：带上了命令、说明、目录")
    check((ap?["suggestions"] as? [Any])?.count == 1, "Claude：带上了权限建议")
    check(decision(t.out)?["behavior"] as? String == "allow" && decision(t.out)?.count == 1, "Claude 允许本次 → behavior allow，别的不带")
    check((json(t.out)?["hookSpecificOutput"] as? [String: Any])?["hookEventName"] as? String == "PermissionRequest", "Claude：hookEventName 对")

    // Claude：总是允许（原样带回 updatedPermissions）
    let upd: [String: Any] = ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "npm test:*"]], "behavior": "allow", "destination": "localSettings"]
    t = roundTrip(claudeArgs, claudePR, reply: ["action": "allowAlways", "updatedPermissions": [upd]])
    let ups = decision(t.out)?["updatedPermissions"] as? [[String: Any]]
    check(decision(t.out)?["behavior"] as? String == "allow" && ups?.first?["destination"] as? String == "localSettings", "Claude 总是允许 → 带回 updatedPermissions")

    // Claude：拒绝并附话
    t = roundTrip(claudeArgs, claudePR, reply: ["action": "deny", "message": "先别跑，改用 swift test"])
    check(decision(t.out)?["behavior"] as? String == "deny" && (decision(t.out)?["message"] as? String ?? "").contains("改用 swift test"),
          "Claude 拒绝 → behavior deny，附话带到")

    // Claude：放行（交回终端）→ 什么都不打印
    t = roundTrip(claudeArgs, claudePR, reply: ["action": "passthrough"])
    check(t.out.isEmpty, "Claude 放行 → 不打印，交回它自己的对话框")

    // Claude「使用软件」授权：软件名单独带到岛上（不压成 JSON）；去 Claude 里批准时钩子不打印，岛上拒绝照样能拒
    let cuPR: [String: Any] = ["session_id": "rt-claude", "hook_event_name": "PermissionRequest",
                               "tool_name": "mcp__computer-use__request_access",
                               "tool_input": ["apps": ["ChatGPT", "Finder"], "reason": "点检查更新"], "cwd": "/tmp/proj"]
    t = roundTrip(claudeArgs, cuPR, reply: ["action": "passthrough"])
    let cuApproval = t.event?["approval"] as? [String: Any]
    check(cuApproval?["apps"] as? [String] == ["ChatGPT", "Finder"] && cuApproval?["args"] == nil
          && cuApproval?["description"] as? String == "点检查更新", "使用软件授权 → 软件名和理由带到岛上")
    check(t.out.isEmpty, "使用软件授权去 Claude 里批准 → 钩子不打印，Claude 自己的框照常等你")
    t = roundTrip(claudeArgs, cuPR, reply: ["action": "deny"])
    check(decision(t.out)?["behavior"] as? String == "deny", "使用软件授权在岛上拒绝 → behavior deny")

    // Claude：AskUserQuestion 走 PermissionRequest，在岛上答了 → allow + updatedInput（原样带 questions，answers 用原文）
    let longLabel = "选这个：" + String(repeating: "很长的选项说明", count: 12)
    let askInput: [String: Any] = ["questions": [
        ["question": "用哪套快捷键？", "header": "快捷键", "multiSelect": false,
         "options": [["label": "⌥⌘↩ / ⌥⌘−", "description": "不抢别的应用"], ["label": longLabel]]],
        ["question": "顺便改哪些？", "header": "范围", "multiSelect": true,
         "options": [["label": "README"], ["label": "发布说明"], ["label": "海报"]]],
    ]]
    let askPR: [String: Any] = ["session_id": "rt-claude", "hook_event_name": "PermissionRequest", "tool_name": "AskUserQuestion",
                                "tool_input": askInput, "cwd": "/tmp/proj"]
    do {
        let r = startHook(claudeArgs, askPR)
        let e = nextEvent()
        let qs = e?["questions"] as? [[String: Any]]
        check(qs?.count == 2, "Claude 提问（PermissionRequest）：App 收到两道题")
        // 岛上回的是它看到的（截短过的）题目和选项
        let shownQ1 = qs?.first?["question"] as? String ?? ""
        let shownLong = ((qs?.first?["options"] as? [[String: Any]])?.last?["label"] as? String) ?? ""
        check(shownLong != longLabel, "Claude 提问：太长的选项在岛上是截短的")
        let shownQ2 = qs?.last?["question"] as? String ?? ""
        if let id = e?["requestId"] as? String {
            let reply: [String: Any] = ["action": "answer", "answer": "x",
                                        "answers": [shownQ1: shownLong, shownQ2: ["README", "海报"]]]
            let sem = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { _ = server.sendReply(requestId: id, payload: reply); sem.signal() }
            sem.wait()
        }
        let out = finish(r)
        let d = decision(out)
        let upd = d?["updatedInput"] as? [String: Any]
        let answers = upd?["answers"] as? [String: Any]
        check(d?["behavior"] as? String == "allow", "Claude 提问答了 → behavior allow")
        check((upd?["questions"] as? [Any])?.count == 2, "Claude 提问答了 → 原样带回 questions")
        check(answers?["用哪套快捷键？"] as? String == longLabel, "Claude 提问答了 → 截短的选项对回原文")
        check(answers?["顺便改哪些？"] as? [String] == ["README", "海报"], "Claude 提问答了 → 多选给数组")
    }
    // 只打了字、没有逐题的答案 → 算第一题的答案
    do {
        let r = startHook(claudeArgs, askPR)
        if let id = nextEvent()?["requestId"] as? String {
            let sem = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { _ = server.sendReply(requestId: id, payload: ["action": "answer", "answer": "都不要，先发布"]); sem.signal() }
            sem.wait()
        }
        let upd = decision(finish(r))?["updatedInput"] as? [String: Any]
        check((upd?["answers"] as? [String: Any])?["用哪套快捷键？"] as? String == "都不要，先发布", "Claude 提问只打了字 → 当第一题的答案")
    }
    // 放行 → 不打印，交回它自己的提问框
    t = roundTrip(claudeArgs, askPR, reply: ["action": "passthrough"])
    check(t.out.isEmpty, "Claude 提问放行 → 不打印")
    // 跳过 → deny + 说明（和 Claude 提问框里的「跳过」一样，让它自己判断着继续）
    t = roundTrip(claudeArgs, askPR, reply: ["action": "skip"])
    check(decision(t.out)?["behavior"] as? String == "deny" && (decision(t.out)?["message"] as? String ?? "").contains("跳过"),
          "Claude 提问跳过 → deny + 说明")

    // Codex：只能 behavior + message
    let codexPR: [String: Any] = ["session_id": "rt-codex", "hook_event_name": "PermissionRequest", "tool_name": "shell",
                                  "tool_input": ["command": ["bash", "-lc", "swift build"], "workdir": "/tmp/p"], "cwd": "/tmp/p",
                                  "turn_id": "1", "model": "x", "permission_mode": "default", "transcript_path": "/tmp/x"]
    let codexArgs = ["codex", "PermissionRequest", "--interactive"]
    t = roundTrip(codexArgs, codexPR, reply: ["action": "allowAlways", "updatedPermissions": [upd]])
    check((t.event?["approval"] as? [String: Any])?["command"] as? String == "swift build", "Codex：bash -lc 数组拆成命令")
    check(decision(t.out)?["behavior"] as? String == "allow" && decision(t.out)?.count == 1, "Codex 允许 → 只有 behavior，不带 updatedPermissions")
    t = roundTrip(codexArgs, codexPR, reply: ["action": "deny", "message": "不要"])
    let cd = decision(t.out)
    check(cd?["behavior"] as? String == "deny" && cd?["message"] != nil && cd?.count == 2, "Codex 拒绝 → behavior + message，没有别的键")

    // Codex 的 apply_patch：当补丁，不当命令
    let patch = "*** Begin Patch\n*** Update File: a.swift\n@@\n-\trm -rf build\n+\tx\n*** End Patch"
    var patchPR = codexPR; patchPR["tool_name"] = "apply_patch"; patchPR["tool_input"] = ["command": patch]
    t = roundTrip(codexArgs, patchPR, reply: ["action": "passthrough"])
    let pa = t.event?["approval"] as? [String: Any]
    check(pa?["patch"] != nil && pa?["command"] == nil, "Codex apply_patch → 当补丁展示")
    check(t.out.isEmpty, "Codex 放行 → 不打印")

    let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try! FileManager.default.createDirectory(at:project.appendingPathComponent("outputs"),withIntermediateDirectories:true)
    let output = project.appendingPathComponent("outputs/handout.pdf")
    try! Data([37]).write(to:output)
    let savedPath = output.resolvingSymlinksInPath().path
    for (app,name,input) in [("claude","Edit",["file_path":"outputs/handout.pdf"]),
                             ("codex","apply_patch",["input":"*** Begin Patch\n*** Update File: outputs/handout.pdf\n*** End Patch"]),
                             ("antigravity","write_to_file",["TargetFile":output.path])] {
        let payload:[String:Any] = ["tool_name":name, "tool_input":input, "cwd":project.path,
                                    "session_id":"work","contextWindow":["usedTokens":830,"maxTokens":1000]]
        t = roundTrip([app,"PreToolUse"],payload,reply:nil)
        let writes = t.event?["writeCandidates"] as? [String:String]
        check(writes?[savedPath] != nil && t.event?["contextUsed"] as? Int == 830 && t.event?["projectPath"] != nil,
              "\(app) 文件指纹、工作目录、上下文占用到达应用")
        t = roundTrip([app,"Stop"],["last_assistant_message":"[Handout](\(output.path))","cwd":project.path],reply:nil)
        check(t.event?["outputs"] as? [String] == [savedPath] && t.event?["last_assistant_message"] == nil,
              "\(app) 仅送出明确交付文件，不传最终回复全文")
    }
    try? FileManager.default.removeItem(at:project)

    // Codex 的 request_user_input（Plan 模式里问你）：PreToolUse 只能拦下，回答写在理由里
    let codexQ: [String: Any] = ["session_id": "rt-codex", "hook_event_name": "PreToolUse", "tool_name": "request_user_input",
                                 "tool_input": ["questions": [["id": "keys", "header": "快捷键", "question": "用哪套快捷键？",
                                                               "options": [["label": "⌥⌘ 系列", "description": "推荐"],
                                                                           ["label": "⌃⌘ 系列", "description": "备选"]]]]],
                                 "cwd": "/tmp/p", "turn_id": "1"]
    let codexQArgs = ["codex", "PreToolUse", "--interactive"]
    t = roundTrip(codexQArgs, codexQ, reply: ["action": "answer", "answer": "", "answers": ["用哪套快捷键？": "⌃⌘ 系列"]])
    let cqs = t.event?["questions"] as? [[String: Any]]
    check(t.event?["expectReply"] as? Bool == true && cqs?.count == 1 && (cqs?.first?["options"] as? [Any])?.count == 2,
          "Codex 提问：等回话，题目和两个选项都到岛上")
    check(t.event?["approval"] == nil, "Codex 提问：不当批准")
    var hs = json(t.out)?["hookSpecificOutput"] as? [String: Any]
    check(hs?["hookEventName"] as? String == "PreToolUse" && hs?["permissionDecision"] as? String == "deny"
          && (hs?["permissionDecisionReason"] as? String ?? "").contains("⌃⌘ 系列"),
          "Codex 提问答了 → PreToolUse deny，理由里带你的回答")
    t = roundTrip(codexQArgs, codexQ, reply: ["action": "skip"])
    hs = json(t.out)?["hookSpecificOutput"] as? [String: Any]
    check(hs?["permissionDecision"] as? String == "deny" && (hs?["permissionDecisionReason"] as? String ?? "").contains("跳过"),
          "Codex 提问跳过 → deny + 说明")
    t = roundTrip(codexQArgs, codexQ, reply: ["action": "passthrough"])
    check(t.out.isEmpty, "Codex 提问放行 → 不打印，它自己的提问框出来")
    // 同一次提问，不带 --interactive 的那组钩子也会跑：它不报事件，免得岛上算两次
    do {
        let r = startHook(["codex", "PreToolUse"], codexQ)
        let out = finish(r)
        let got = box.sem.wait(timeout: .now() + 1) == .success
        if got { box.lock.lock(); box.events.removeFirst(); box.lock.unlock() }
        check(!got && out.isEmpty, "Codex 提问的普通那组钩子：不报事件、不打印")
    }

    var asyncQ = codexQ
    asyncQ["tool_name"] = "request_user_input_async"
    asyncQ["tool_input"] = ["questions":[["title":"选择布局", "options":["A","B","C","D"]], ["title":"备注"]]]
    t = roundTrip(codexQArgs, asyncQ, reply: ["action":"answer","answers":["选择布局":"D", "备注":"可以"]])
    let asyncQs = t.event?["questions"] as? [[String:Any]]
    check(t.event?["expectReply"] as? Bool == true && asyncQs?.count == 2
          && (asyncQs?.first?["options"] as? [Any])?.count == 4 && t.event?["question"] as? String == "选择布局",
          "Codex 桌面异步提问 title + 四个字符串选项 + 自填题")
    let reason = (json(t.out)?["hookSpecificOutput"] as? [String:Any])?["permissionDecisionReason"] as? String
    check(reason?.contains("D") == true && reason?.contains("可以") == true, "Codex 桌面多题答案回传")
    t = roundTrip(codexQArgs, asyncQ, reply: ["action":"passthrough"])
    check(t.out.isEmpty, "Codex 交回桌面时不吞原问题")
    asyncQ["tool_input"] = ["questions":[["title":"完整性","options":["一","二","三","四","五"]]]]
    t = roundTrip(codexQArgs, asyncQ, reply: ["action":"answer", "answer":"一"])
    check(t.event?["expectReply"] as? Bool != true && t.out.isEmpty, "不能完整呈现的选项不截断后代答")

    // Antigravity：PreToolUse run_command。它自己的权限设置决定钩子等不等岛上回话（~/.gemini/config/config.json）。
    let agyConfigDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config")
    try? FileManager.default.createDirectory(at: agyConfigDir, withIntermediateDirectories: true)
    func agySettings(_ preset: String, _ policy: String) {
        let obj: [String: Any] = ["userSettings": ["permissionPreset": preset, "autoExecutionPolicy": policy]]
        try! JSONSerialization.data(withJSONObject: obj).write(to: agyConfigDir.appendingPathComponent("config.json"))
    }
    let agyPre: [String: Any] = ["conversationId": "rt-agy", "hookEventName": "PreToolUse", "cwd": "/tmp/a",
                                 "toolCall": ["id": "1", "name": "run_command", "args": ["CommandLine": "npm run build", "Cwd": "/tmp/a"]]]
    let agyArgs = ["antigravity", "PreToolUse", "--interactive"]

    // Turbo / 急切自动执行 / 没有设置文件：Antigravity 自己不问，钩子只是通知——不等回话、什么都不打印
    //（打印 {} 会被 Antigravity 当成拒绝：「tool call denied by pre-tool hook: 」）
    for (label, write) in [("Turbo", { agySettings("AGENT_PERMISSION_PRESET_TURBO", "CASCADE_COMMANDS_AUTO_EXECUTION_OFF") }),
                           ("急切自动执行", { agySettings("AGENT_PERMISSION_PRESET_DEFAULT", "CASCADE_COMMANDS_AUTO_EXECUTION_EAGER") }),
                           ("没有设置文件", { try? FileManager.default.removeItem(at: agyConfigDir.appendingPathComponent("config.json")) })] {
        write()
        let started = Date()
        t = roundTrip(agyArgs, agyPre, reply: nil)
        check(t.event?["expectReply"] == nil && t.event?["approval"] == nil && t.event?["tool"] as? String == "run_command",
              "Antigravity \(label)：命令只发通知，不等岛上回话")
        check(t.out.isEmpty && Date().timeIntervalSince(started) < 3, "Antigravity \(label)：立刻返回、什么都不打印（不拦）")
    }

    // 需要审核：Antigravity 自己本来就要问 → 等岛上回话
    agySettings("AGENT_PERMISSION_PRESET_REQUEST_REVIEW", "CASCADE_COMMANDS_AUTO_EXECUTION_OFF")
    t = roundTrip(agyArgs, agyPre, reply: ["action": "allow"])
    check(t.event?["expectReply"] as? Bool == true, "Antigravity 需要审核：等岛上回话")
    check((t.event?["approval"] as? [String: Any])?["command"] as? String == "npm run build", "Antigravity：读到 CommandLine")
    check(t.out == #"{"decision":"allow"}"#, "Antigravity 允许 → {\"decision\":\"allow\"}")
    t = roundTrip(agyArgs, agyPre, reply: ["action": "deny", "message": "换个命令"])
    check(json(t.out)?["decision"] as? String == "deny" && (json(t.out)?["reason"] as? String ?? "").contains("换个命令"), "Antigravity 拒绝 → deny + reason")
    t = roundTrip(agyArgs, agyPre, reply: ["action": "passthrough"])
    check(t.out.isEmpty, "Antigravity 放行 → 什么都不打印（交回它自己判断；打印 {} 会被当成拒绝）")

    // A catch-all matcher must never turn a read/edit into command approval.
    for name in ["read_file", "edit_file", "update_steps", "invoke_subagent", "call_mcp_tool"] {
        var passive = agyPre
        passive["toolCall"] = ["name": name, "args": ["command":"git push"]]
        t = roundTrip(agyArgs, passive, reply: ["action":"passthrough"])
        check(t.out.isEmpty && t.event?["expectReply"] == nil && t.event?["approval"] == nil &&
              t.event?["kind"] == nil, "\(name) 只通知，不拦截，不误报推送")
    }

    // 那份设置只管桌面版：命令行（agy）的对话在 ~/.gemini/antigravity-cli/ 下，它自己在终端里问，岛上不等
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    var cliPre = agyPre
    cliPre["transcriptPath"] = home + "/.gemini/antigravity-cli/brain/rt-agy/transcript.jsonl"
    cliPre["artifactDirectoryPath"] = home + "/.gemini/antigravity-cli/brain/rt-agy"
    do {
        let started = Date()
        t = roundTrip(agyArgs, cliPre, reply: nil)
        check(t.event?["expectReply"] == nil && t.event?["approval"] == nil && t.out.isEmpty
              && Date().timeIntervalSince(started) < 3,
              "Antigravity 命令行（需要审核）：命令只通知、不等、不打印，交给它自己的终端")
    }
    var appPre = agyPre
    appPre["transcriptPath"] = home + "/.gemini/antigravity/brain/rt-agy/transcript.jsonl"
    appPre["artifactDirectoryPath"] = home + "/.gemini/antigravity/brain/rt-agy"
    t = roundTrip(agyArgs, appPre, reply: ["action": "allow"])
    check(t.event?["expectReply"] as? Bool == true && t.out == #"{"decision":"allow"}"#,
          "Antigravity 桌面版（需要审核，带对话路径）：照样等岛上回话")

    // Antigravity 的 ask_question：questions 是一段 JSON 字符串，选项是纯文字
    var agyQ = agyPre
    agyQ["toolCall"] = ["id": "5", "name": "ask_question",
                        "args": ["questions": #"[{"question":"先做哪个？","options":["A 方案","B 方案"],"is_multi_select":false},{"question":"顺便改哪些？","options":["README","海报"],"is_multi_select":true}]"#]]
    t = roundTrip(agyArgs, agyQ, reply: ["action": "answer", "answer": "",
                                         "answers": ["先做哪个？": "B 方案", "顺便改哪些？": ["README", "海报"]]])
    let aqs = t.event?["questions"] as? [[String: Any]]
    check(aqs?.count == 2 && aqs?.last?["multiSelect"] as? Bool == true && t.event?["approval"] == nil,
          "Antigravity 提问：两道题、多选标记到岛上，不当批准")
    let ar = json(t.out)?["reason"] as? String ?? ""
    check(json(t.out)?["decision"] as? String == "deny" && ar.contains("A1: B 方案") && ar.contains("A2: README、海报"),
          "Antigravity 提问答了 → deny，reason 里按 A1/A2 带回答")
    t = roundTrip(agyArgs, agyQ, reply: ["action": "skip"])
    check(json(t.out)?["decision"] as? String == "deny" && (json(t.out)?["reason"] as? String ?? "").contains("跳过"),
          "Antigravity 提问跳过 → deny + 说明")
    t = roundTrip(agyArgs, agyQ, reply: ["action": "passthrough"])
    check(t.out.isEmpty, "Antigravity 提问放行 → 什么都不打印（它自己的提问框出来）")
    t = roundTrip(agyArgs, agyQ, reply: ["action": "answer", "answer": "", "answers": [:]])
    check(t.out.isEmpty, "Antigravity 提问回了空答案 → 什么都不打印")
    var agyArray = agyQ
    agyArray["toolCall"] = ["name":"ask_question","args":["questions":[["title":"挑颜色","options":["红","黑"],"isMultiSelect":true]]]]
    t = roundTrip(agyArgs, agyArray, reply:["action":"answer","answers":["挑颜色":["红","黑"]]])
    check((t.event?["questions"] as? [[String:Any]])?.first?["multiSelect"] as? Bool == true
        && (json(t.out)?["reason"] as? String)?.contains("红、黑") == true, "Antigravity 数组题和多选回传")
    // Turbo 下提问照样等岛上回答（提问和权限设置无关）
    agySettings("AGENT_PERMISSION_PRESET_TURBO", "CASCADE_COMMANDS_AUTO_EXECUTION_EAGER")
    t = roundTrip(agyArgs, agyQ, reply: ["action": "skip"])
    check(t.event?["expectReply"] as? Bool == true && json(t.out)?["decision"] as? String == "deny",
          "Antigravity Turbo 下的提问：照样等岛上回答")
    agySettings("AGENT_PERMISSION_PRESET_REQUEST_REVIEW", "CASCADE_COMMANDS_AUTO_EXECUTION_OFF")

    // App 没开（换一个没有事件通道的家目录）：命令和提问都立刻返回、什么都不打印
    let noApp = FileManager.default.temporaryDirectory.appendingPathComponent("ipals-noapp-\(getpid())")
    try? FileManager.default.createDirectory(at: noApp.appendingPathComponent(".gemini/config"), withIntermediateDirectories: true)
    try? JSONSerialization.data(withJSONObject: ["userSettings": ["permissionPreset": "AGENT_PERMISSION_PRESET_REQUEST_REVIEW"]])
        .write(to: noApp.appendingPathComponent(".gemini/config/config.json"))
    for (label, payload) in [("命令", agyPre), ("提问", agyQ)] {
        let started = Date()
        let out = finish(startHook(agyArgs, payload, env: ["CFFIXED_USER_HOME": noApp.path]))
        check(out.isEmpty && Date().timeIntervalSince(started) < 3, "Antigravity App 没开时的\(label)：立刻返回、什么都不打印")
    }
    try? FileManager.default.removeItem(at: noApp)

    // 别的 Antigravity 事件：没带 --interactive 的 PreToolUse 不打印；PreInvocation 回 {}；Stop 回 allow
    t = roundTrip(["antigravity", "PreToolUse"], agyPre, reply: nil)
    check(t.event?["expectReply"] == nil && t.out.isEmpty, "Antigravity 普通 PreToolUse：不等回话、什么都不打印")
    t = roundTrip(["antigravity", "PreInvocation"], ["conversationId": "rt-agy", "hookEventName": "PreInvocation"], reply: nil)
    check(t.out == "{}", "Antigravity PreInvocation → {}")
    t = roundTrip(["antigravity", "Stop"], ["conversationId": "rt-agy", "hookEventName": "Stop", "fullyIdle": true], reply: nil)
    check(t.out == #"{"decision":"allow"}"#, "Antigravity Stop → {\"decision\":\"allow\"}")

    // 超长命令：标记被截断
    var longPre = agyPre
    longPre["toolCall"] = ["id": "2", "name": "run_command", "args": ["CommandLine": "npm test " + String(repeating: "a", count: 4100) + " ; rm -r ~"]]
    t = roundTrip(agyArgs, longPre, reply: ["action": "passthrough"])
    check((t.event?["approval"] as? [String: Any])?["commandTruncated"] as? Bool == true, "超过 4000 字的命令 → commandTruncated")

    // git push 只认真的在跑
    var grepPre = agyPre
    grepPre["toolCall"] = ["id": "3", "name": "run_command", "args": ["CommandLine": "grep -rn \"git push\" docs"]]
    t = roundTrip(agyArgs, grepPre, reply: ["action": "passthrough"])
    check(t.event?["kind"] == nil, "grep \"git push\" 不算 push")
    var pushPre = agyPre
    pushPre["toolCall"] = ["id": "4", "name": "run_command", "args": ["CommandLine": "cd x && git -C y push origin main"]]
    t = roundTrip(agyArgs, pushPre, reply: ["action": "passthrough"])
    check(t.event?["kind"] as? String == "push", "cd x && git -C y push → 算 push")

    for (input, kind) in [
        (["cmd": "git push origin main"] as [String: Any], "push"),
        (["command": ["bash","-lc","git -C 'My project' commit -m ok"]], "commit"),
        (["cmd": "git commit -m m && git push"], "push"),
        (["cmd": "rg 'foo; git push' source"], ""),
        (["cmd": "cat <<'END'\ngit push origin main\nEND"], ""),
        (["cmd": "git push --dry-run"], ""),
        (["cmd": "git pushy"], ""),
        (["cmd": "git config --get user.name"], "")
    ] {
        let event: [String: Any] = ["hook_event_name": "PreToolUse", "session_id":"rt-codex", "turn_id":"turn-A",
                                    "tool_name": "exec_command", "tool_input": input]
        t = roundTrip(["codex"], event, reply: nil)
        check((t.event?["kind"] as? String ?? "") == kind, "Codex 正确识别 \(input)")
        check(t.event?["turnID"] as? String == "turn-A", "保留回合编号以合并补充事件")
    }

    // 钩子被它那家 AI 取消（进程没了）：App 马上知道，之后的回话送不到
    let r = startHook(claudeArgs, claudePR)
    let e = nextEvent()
    let id = e?["requestId"] as? String ?? ""
    r.proc.terminate()
    _ = finish(r)
    let gotExpire = box.expSem.wait(timeout: .now() + 3) == .success
    box.lock.lock(); let exp = box.expired; box.lock.unlock()
    check(gotExpire && exp.contains(id), "钩子被取消 → App 在 3 秒内收到 onExpire")
    let s = DispatchSemaphore(value: 0)
    var late = true
    DispatchQueue.main.async { late = server.sendReply(requestId: id, payload: ["action": "allow"]); s.signal() }
    s.wait()
    check(!late, "钩子没了之后再回话 → 返回 false（App 不会谎报「已允许」）")

    // 不带 --interactive 的普通事件：不等回话、不打印
    t = roundTrip(["claude", "PreToolUse"], ["session_id": "rt-claude", "tool_name": "Bash", "tool_input": bashInput], reply: nil)
    check(t.event?["expectReply"] == nil && t.out.isEmpty, "普通事件：不等回话、不打印")

    server.stop()
    print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}
dispatchMain()
