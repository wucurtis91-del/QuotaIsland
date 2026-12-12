import Foundation

/// 「这一回合停了，但活没干完」要用的小信号。钩子程序和 App 共用，也方便 Tools/turn-check 单测。
///
/// 三家都会在回合结束时报一次 Stop，可回合结束不等于任务做完：
///   - AI 把活交给后台（工作流、子代理、后台命令），自己先停下等结果，结果回来会被叫醒接着干；
///   - 计划只走完一部分就停下（问你问题、等你看计划）；
///   - 已经报过完成以后，别的会话发来消息、后台通知把它叫醒，它回两句又停了。
/// 这些都不该报「完成啦」。
public enum TurnSignals {

    // MARK: 系统自己把会话叫醒的消息

    /// 不是你发的、是系统把会话叫醒的消息开头（后台任务做完、别的会话发来消息、CI 事件……）。
    /// "[cross-session" 是别的会话停下时发来的「它空闲了」通知（[Cross-session idle notice]）；
    /// "[auto-continue]" 是额度恢复后自动接着干上一件事。
    static let autoWakePrefixes = [
        "<task-notification", "<cross-session-message", "another claude session sent a message",
        "<side-sessions-event", "<ci-monitor-event", "[system notification",
        "[cross-session", "[auto-continue]",
    ]

    public static func isAutoWake(prompt: String) -> Bool {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return autoWakePrefixes.contains { p.hasPrefix($0) }
    }

    // MARK: 计划

    /// 计划里一步的状态，统一成 done / active / pending / removed。
    public static func normStatus(_ raw: String?) -> String {
        switch (raw ?? "").lowercased().replacingOccurrences(of: "-", with: "_") {
        case "completed", "complete", "done", "finished", "success", "succeeded": return "done"
        case "in_progress", "inprogress", "active", "running", "started": return "active"
        case "deleted", "removed", "cancelled", "canceled", "skipped": return "removed"
        default: return "pending"
        }
    }

    /// 从工具输入里摘出计划的变化，交给 App 记账。不是计划工具就返回 nil。
    ///   Claude 桌面版 mcp__ccd_turn__update_plan：{items:[{status}]} / {advance:true} / {done:[n], start:m}（从 1 数）
    ///   Codex update_plan：{plan:[{step, status}]}
    ///   Claude Code TodoWrite：{todos:[{status}]}
    ///   Claude Code TaskCreate / TaskUpdate：新建一条 / {taskId, status}
    ///   Antigravity update_steps：{steps: "[{status, title}]"}（参数是 JSON 字符串）
    public static func planOp(tool rawTool: String, input: [String: Any]) -> [String: Any]? {
        let tool = rawTool.lowercased()
        let isPlanTool = tool.hasSuffix("update_plan") || tool == "todowrite" || tool == "update_steps"
            || tool == "taskcreate" || tool == "taskupdate"
        guard isPlanTool else { return nil }
        var op: [String: Any] = [:]
        if let list = stepList(input["items"] ?? input["plan"] ?? input["todos"] ?? input["steps"]) {
            op["items"] = list.map { normStatus($0["status"] as? String) }
            if let row = list.first(where: { normStatus($0["status"] as? String) == "active" }),
               let title = (row["step"] ?? row["title"] ?? row["content"] ?? row["description"]) as? String {
                op["current"] = String(title.split(whereSeparator: \.isWhitespace).joined(separator:" ").prefix(80))
            }
        }
        if (input["advance"] as? Bool) == true { op["advance"] = true }
        if let d = input["done"] as? [Any] {
            let idx = d.compactMap { ($0 as? NSNumber)?.intValue }
            if !idx.isEmpty { op["done"] = idx }
        }
        if let s = input["start"] as? NSNumber { op["start"] = s.intValue }
        if tool == "taskcreate" { op["create"] = true }
        if tool == "taskupdate" {
            let id = (input["taskId"] as? String) ?? (input["taskId"] as? NSNumber)?.stringValue
                ?? (input["task_id"] as? String) ?? (input["id"] as? String)
            if let id, !id.isEmpty {
                op["taskId"] = id
                if let st = input["status"] as? String { op["taskStatus"] = normStatus(st) }
            }
        }
        return op.isEmpty ? nil : op
    }

    /// 计划列表：数组，或者装着数组的 JSON 字符串（Antigravity 的参数都是 JSON 编码过的字符串）。
    static func stepList(_ v: Any?) -> [[String: Any]]? {
        if let arr = v as? [[String: Any]] { return arr }
        guard var s = v as? String else { return nil }
        for _ in 0..<2 {
            guard let d = s.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) else { return nil }
            if let arr = obj as? [[String: Any]] { return arr }
            guard let inner = obj as? String else { return nil }
            s = inner
        }
        return nil
    }

    // MARK: Antigravity 对话记录

    public struct AgyTurn: Equatable {
        /// 这一回合（你最后一条消息之后）最后一次 update_steps 的各步状态；这一回合没排计划就是 nil。
        public var steps: [String]?
        /// 这一回合最后调用的工具（exit_plan_mode = 等你看计划，ask_question = 等你回答）。
        public var lastTool: String?
        /// Only the last completed public model reply. Consumed locally by the hook for links.
        public var finalResponse: String?
    }

    /// Antigravity 的 Stop 只带对话记录路径，计划状态要自己从记录里读。
    /// 从文件末尾往回找，碰到你最后一条消息（USER_INPUT）就停。记录一般不到 1 MB，太大只读最后 8 MB。
    public static func antigravityTurn(transcriptAt path: String) -> AgyTurn {
        guard let fh = FileHandle(forReadingAtPath: path) else { return AgyTurn() }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        let cap: UInt64 = 8 << 20
        try? fh.seek(toOffset: size > cap ? size - cap : 0)
        guard let data = try? fh.readToEnd(), let text = String(data: data, encoding: .utf8) else { return AgyTurn() }
        return antigravityTurn(transcript: text)
    }

    public static func antigravityTurn(transcript text: String) -> AgyTurn {
        var out = AgyTurn()
        var sawModel = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            guard line.contains("USER_INPUT") || line.contains("PLANNER_RESPONSE") ||
                  line.contains("\"tool_calls\"") || line.contains("\"toolCalls\""),
                  let d = line.data(using:.utf8),
                  let obj = (try? JSONSerialization.jsonObject(with:d)) as? [String:Any] else { continue }
            if obj["type"] as? String == "USER_INPUT" { break }
            let calls = (obj["tool_calls"] ?? obj["toolCalls"]) as? [[String:Any]] ?? []
            if !sawModel, obj["type"] as? String == "PLANNER_RESPONSE" {
                sawModel = true
                if calls.isEmpty, obj["source"] as? String == "MODEL", obj["status"] as? String == "DONE",
                   let text = obj["content"] as? String {
                    out.finalResponse = String(text.prefix(65536))
                }
            }
            for call in calls.reversed() {
                guard let name = (call["name"] as? String)?.lowercased(), !name.isEmpty else { continue }
                if out.lastTool == nil { out.lastTool = name }
                if out.steps == nil, name == "update_steps" {
                    var args = call["args"] as? [String:Any]
                    if args == nil, let str = call["args"] as? String {
                        args = try? JSONSerialization.jsonObject(with:Data(str.utf8)) as? [String:Any]
                    }
                    if let list = stepList(args?["steps"]) {
                        out.steps = list.map { normStatus($0["status"] as? String) }
                    }
                }
            }
            if out.lastTool != nil && out.steps != nil { break }
        }
        return out
    }
}
