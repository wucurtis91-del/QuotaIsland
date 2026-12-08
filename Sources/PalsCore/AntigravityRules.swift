import Foundation

/// Antigravity 的两条规矩，钩子小工具和主 App 共用。
public enum AntigravityRules {
    /// 按 Antigravity 自己的设置，它每条命令执行前本来就要问你吗？
    /// 只有权限预设是「需要审核」、或命令自动执行是「关闭」时才算；Turbo、急切自动执行优先，算不问。
    /// 其余设置（自动、沙盒里执行…）由它自己逐条判断，岛上不插手。
    public static func asksBeforeEveryCommand(preset: String?, policy: String?) -> Bool {
        let preset = preset ?? "", policy = policy ?? ""
        if preset.hasSuffix("_TURBO") || policy.hasSuffix("_EAGER") { return false }
        return preset.hasSuffix("_REQUEST_REVIEW") || policy.hasSuffix("_OFF")
    }

    /// 这次钩子是不是 Antigravity 命令行（agy）发的：它的对话和产物都在 ~/.gemini/antigravity-cli/ 下，桌面版在 ~/.gemini/antigravity/。
    /// 命令行不看桌面版的权限设置（它的日志写着 no shared config permissions from config.json，固定 request-review），
    /// 要问就在它自己的终端里问，--print 时没放行的命令直接拒；所以上面那条规则只管桌面版，命令行的命令岛上不等。
    public static func isCLISession(transcriptPath: String?, artifactDirectoryPath: String?) -> Bool {
        [transcriptPath, artifactDirectoryPath].contains { ($0 ?? "").contains("/.gemini/antigravity-cli/") }
    }

    public static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config/config.json")
    }

    /// ~/.gemini/config/config.json 里 userSettings 的权限预设和命令自动执行设置。读不到就是 nil。
    public static func readPermissionSettings(at url: URL = configURL) -> (preset: String?, policy: String?) {
        guard let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let us = obj["userSettings"] as? [String: Any] else { return (nil, nil) }
        return (us["permissionPreset"] as? String, us["autoExecutionPolicy"] as? String)
    }

    /// PreToolUse 钩子的输出。Antigravity 规定 decision 必填：打印 {}（没有 decision）会被当成拒绝，
    /// 它会报「tool call denied by pre-tool hook: 」。所以不插手时什么都不打印，它就照自己的设置走
    ///（2.37 实测：不打印、非 0 退出都照常执行；配了要问的规则时照样问）。
    /// - Returns: 要打印的一行 JSON；nil 表示什么都不打印。
    public static func preToolUseOutput(decision: String?, reason: String? = nil) -> String? {
        guard let decision, ["allow", "deny", "ask", "force_ask"].contains(decision) else { return nil }
        var obj: [String: Any] = ["decision": decision]
        if let reason, !reason.isEmpty { obj["reason"] = reason }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
