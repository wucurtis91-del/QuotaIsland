import Foundation
import PalsCore

/// 岛上批准用到的规则：解析钩子带来的审批详情、看出高风险命令、给 Claude 的权限建议起名字、
/// 判断 Antigravity 的命令要不要拦到岛上，以及 Antigravity 的「总是允许」名单。
enum Approvals {

    // MARK: 解析

    static func detail(from e: [String: Any], agent: AgentKind) -> ApprovalDetail? {
        guard let a = e["approval"] as? [String: Any] else { return nil }
        func s(_ k: String) -> String? {
            guard let v = a[k] as? String else { return nil }
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        var d = ApprovalDetail(
            command: s("command"), description: s("description"), cwd: s("cwd"), path: s("path"),
            oldText: a["oldText"] as? String, newText: a["newText"] as? String,
            editCount: a["editCount"] as? Int, patch: s("patch"), url: s("url"), args: s("args"))
        if let apps = a["apps"] as? [String] {
            d.apps = apps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if agent == .claude, let raw = a["suggestions"] as? [[String: Any]] {
            d.suggestions = raw.compactMap { obj in
                guard let label = suggestionLabel(obj),
                      let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return nil }
                return PermissionSuggestion(label: label, raw: data)
            }
        }
        d.truncated = (a["commandTruncated"] as? Bool) == true
        // 只对真正要执行的命令看风险；补丁、文件内容里出现 rm -rf 这类字眼不算
        d.risk = risk(command: d.command, path: d.path)
        // 命令太长没显示完：后面那截谁也看不到，按高风险处理（标红、默认按钮换成拒绝、不给总是允许）
        if d.truncated, d.risk == nil { d.risk = L("命令太长，没有全部显示", "Command too long to show in full") }
        // 「总是允许」只给完整的、只有普通字符、不带危险参数的单条命令（不然点了也不会生效）
        if agent == .antigravity, let cmd = d.command, !d.truncated, isPlainCommand(cmd), !hasBlockedArg(words(cmd)) {
            d.agyAllowPrefix = commandPrefix(cmd)
        }
        return d.isEmpty && d.suggestions.isEmpty ? nil : d
    }

    // MARK: 只能在 Claude 自己框里批准的工具

    /// Claude Code 对标了「必须本人确认」（MCP 工具的 _meta 里 anthropic/requiresUserInteraction）的工具：
    /// PermissionRequest 钩子回「允许」它直接丢掉、照样等它自己的框（2.1.335 里 pqn / Xbt 遇到 GBo() 就不认钩子的允许），
    /// 只认「拒绝」。桌面版里这样标的、在本机会话里会弹框的有：computer-use 的 request_access（使用软件授权）、
    /// request_full_control（接管整个屏幕），内置浏览器的 request_access（让它用一个网站）。
    /// 钩子收到的内容里没有这个标记，只能按名字认。以后见到新的：绕过权限模式下 main.log 里还在
    /// 「Emitted tool permission request … for <工具>」、而且你在岛上点了允许还得回 Claude 点的，加到这里。
    /// 不算：request_directory（绕过权限模式下不问）、AskUserQuestion（带上答案的允许它认）。
    static let claudeHostOnlyTools: Set<String> = [
        "mcp__computer-use__request_access",
        "mcp__computer-use__request_full_control",
        "mcp__claude_browser__request_access",
    ]

    static func claudeNeedsHostApproval(tool: String?) -> Bool {
        guard let tool, !tool.isEmpty else { return false }
        return claudeHostOnlyTools.contains(tool.lowercased())
    }

    /// 卡片标题：说清楚它要干什么。
    static func title(agent: AgentKind, tool: String?, detail: ApprovalDetail?) -> String {
        let who = agent.displayName
        let t = (tool ?? "").lowercased()
        if agent == .claude, claudeNeedsHostApproval(tool: tool) {
            if t.hasSuffix("__request_full_control") { return L("\(who) 要接管整个屏幕", "\(who) wants full-screen control") }
            if t.hasPrefix("mcp__computer-use__") { return L("\(who) 要用软件", "\(who) wants to use apps") }
            return L("\(who) 要用这个网站", "\(who) wants to use this site")
        }
        if let d = detail {
            if d.patch != nil || d.oldText != nil || d.newText != nil
                || ["edit", "write", "multiedit", "notebookedit", "apply_patch"].contains(t) {
                return L("\(who) 要改文件", "\(who) wants to edit a file")
            }
            if d.command != nil { return L("\(who) 要运行命令", "\(who) wants to run a command") }
            if d.url != nil { return L("\(who) 要打开网页", "\(who) wants to open a web page") }
            if d.path != nil { return L("\(who) 要访问文件", "\(who) wants to access a file") }
        }
        if let tool, !tool.isEmpty { return L("\(who) 要用 \(tool)", "\(who) wants to use \(tool)") }
        return L("\(who) 等你批准", "\(who) needs approval")
    }

    // MARK: Claude 权限建议的名字

    /// 把 Claude Code 的 PermissionUpdate 写成一句人话。认不出的类型返回 nil（不给按钮，免得点了不知道会怎样）。
    static func suggestionLabel(_ obj: [String: Any]) -> String? {
        let type = obj["type"] as? String ?? ""
        let dest = destinationName(obj["destination"] as? String)
        switch type {
        case "addRules", "replaceRules":
            guard (obj["behavior"] as? String ?? "allow") == "allow",
                  let rules = obj["rules"] as? [[String: Any]], !rules.isEmpty else { return nil }
            let names = rules.prefix(2).map { r -> String in
                let tool = r["toolName"] as? String ?? "?"
                if let content = r["ruleContent"] as? String, !content.isEmpty { return "\(tool)(\(content))" }
                return tool
            }
            let more = rules.count > 2 ? L(" 等 \(rules.count) 条", " +\(rules.count - 2)") : ""
            return names.joined(separator: ", ") + more + " · " + dest
        case "setMode":
            switch obj["mode"] as? String {
            case "acceptEdits": return L("自动接受改文件", "Auto-accept edits") + " · " + dest
            case "bypassPermissions": return nil  // 不在岛上一键放开全部权限
            default: return nil
            }
        case "addDirectories":
            guard let dirs = obj["directories"] as? [String], let first = dirs.first else { return nil }
            return L("允许访问 ", "Allow access to ") + shortPath(first) + " · " + dest
        default:
            return nil
        }
    }

    private static func destinationName(_ d: String?) -> String {
        switch d {
        case "session": return L("本次会话", "this session")
        case "localSettings", "projectSettings": return L("本项目", "this project")
        case "userSettings": return L("所有项目", "all projects")
        default: return L("本次会话", "this session")
        }
    }

    static func shortPath(_ p: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }

    // MARK: 风险

    /// 看出明显危险的命令就给一句原因；看不出返回 nil。
    /// 按命令一段一段看（; && || | 换行等分开），只看每段真正要执行的程序和它的参数，
    /// 所以 `grep "rm -rf"`、`git log --grep=push` 这种只是提到危险字眼的不会误报。
    static func risk(command: String?, path: String?) -> String? {
        _ = path
        guard let raw = command, !raw.isEmpty else { return nil }
        return riskOf(raw, depth: 0)
    }

    private static func riskOf(_ raw: String, depth: Int) -> String? {
        let lower = raw.lowercased()
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        // 下载下来直接交给解释器跑：curl … | sh、sh -c "$(curl …)"、bash <(curl …)
        let interp = #"(sudo\s+)?(\S*/)?(ba|z|da|k|fi)?sh|(\S*/)?(python[0-9.]*|perl|ruby|node)"#
        if has(#"(curl|wget)\b[^|;&\n]*\|\s*"# + "(" + interp + #")\b"#)
            || has(#"(\$\(|<\(|`)\s*(curl|wget)\b"#) {
            return L("会从网上下载脚本并直接运行", "Downloads and runs a remote script")
        }
        if has(#"\b(drop\s+(table|database|schema)|truncate\s+table)\b"#) { return L("会删除数据库里的数据", "Drops database data") }
        if has(#">\s*/dev/r?(disk|sd)"#) { return L("会直接改写磁盘", "Writes directly to a disk") }
        for seg in segments(raw) {
            if let r = segmentRisk(seg, depth: depth) { return r }
        }
        return nil
    }

    /// 按 shell 的分隔符把命令切成几段（不管引号，宁可多切）。
    private static func segments(_ raw: String) -> [[String]] {
        var parts: [String] = []
        var cur = ""
        let it = Array(raw)
        var i = 0
        while i < it.count {
            let ch = it[i]
            if ch == ";" || ch == "|" || ch == "&" || ch == "\n" || ch == "\r" || ch == "(" || ch == ")" || ch == "`" || ch == "{" || ch == "}" {
                parts.append(cur); cur = ""
            } else if ch == "$" && i + 1 < it.count && it[i + 1] == "(" {
                parts.append(cur); cur = ""; i += 1
            } else {
                cur.append(ch)
            }
            i += 1
        }
        parts.append(cur)
        return parts.map { p in
            p.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { w in
                var t = String(w)
                while let f = t.first, f == "\"" || f == "'" { t.removeFirst() }
                while let l = t.last, l == "\"" || l == "'" { t.removeLast() }
                return t
            }.filter { !$0.isEmpty }
        }.filter { !$0.isEmpty }
    }

    /// 程序名：去掉路径和前面的反斜杠（/bin/rm、\rm 都算 rm），转小写。
    private static func progName(_ w: String) -> String {
        var t = w
        while t.hasPrefix("\\") { t.removeFirst() }
        if let slash = t.lastIndex(of: "/") { t = String(t[t.index(after: slash)...]) }
        return t.lowercased()
    }

    /// 短选项里有没有某个字母（-rf、-Rf、-fr 都算有 r 和 f）。
    private static func shortFlag(_ args: [String], _ letters: Set<Character>) -> Bool {
        args.contains { a in
            a.hasPrefix("-") && !a.hasPrefix("--") && a.count > 1 && a.dropFirst().contains { letters.contains($0) }
        }
    }

    private static let wrappers: Set<String> = ["env", "nohup", "time", "command", "exec", "nice", "caffeinate", "xargs", "builtin", "then", "do", "else", "!"]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]

    private static func segmentRisk(_ words0: [String], depth: Int) -> String? {
        var words = words0
        // 跳过前面的环境变量赋值和不改变语义的包装（env、nohup、xargs…）
        while let w = words.first {
            let n = progName(w)
            if w.contains("="), !w.hasPrefix("-"), w.first != "=" { words.removeFirst(); continue }
            if wrappers.contains(n) {
                words.removeFirst()
                while let f = words.first, f.hasPrefix("-") || (n == "env" && f.contains("=")) { words.removeFirst() }
                continue
            }
            break
        }
        guard let first = words.first else { return nil }
        let cmd = progName(first)
        let args = Array(words.dropFirst())
        let argsLower = args.map { $0.lowercased() }

        switch cmd {
        case "sudo", "doas", "su":
            return L("要用管理员权限", "Runs as administrator")
        case _ where shells.contains(cmd) || cmd == "eval":
            // sh -c "…"、eval "…"：把里面那段当命令再看一遍
            guard depth < 3 else { return nil }
            let inner: [String]
            if cmd == "eval" { inner = args } else if let c = args.firstIndex(of: "-c") { inner = Array(args[(c + 1)...]) } else { inner = [] }
            return inner.isEmpty ? nil : riskOf(inner.joined(separator: " "), depth: depth + 1)
        case "rm":
            let recursive = shortFlag(args, ["r", "R"]) || argsLower.contains("--recursive")
            let force = shortFlag(args, ["f"]) || argsLower.contains("--force")
            if recursive && force { return L("会强制删除整个目录", "Recursively force-deletes files") }
            if recursive { return L("会删除整个目录", "Recursively deletes files") }
            return nil
        case "shred", "srm":
            return L("会把文件粉碎删除", "Shreds files")
        case "truncate":
            return args.contains(where: { $0.hasPrefix("-s") || $0.hasPrefix("--size") }) ? L("会清空文件内容", "Empties files") : nil
        case "find":
            if argsLower.contains("-delete") { return L("会批量删除找到的文件", "Deletes every match") }
            if let i = argsLower.firstIndex(where: { ["-exec", "-execdir", "-ok", "-okdir"].contains($0) }), i + 1 < args.count,
               ["rm", "unlink", "shred", "mv", "rmdir", "srm"].contains(progName(args[i + 1])) {
                return L("会批量删除找到的文件", "Deletes every match")
            }
            return nil
        case "git":
            return gitRisk(args)
        case "dd":
            return argsLower.contains(where: { $0.hasPrefix("of=/dev/") }) ? L("会直接改写磁盘", "Writes directly to a disk") : nil
        case "diskutil":
            let destructive: Set<String> = ["erasedisk", "erasevolume", "zerodisk", "randomdisk", "securedisk", "partitiondisk", "reformat", "secureerase"]
            return argsLower.first.map { destructive.contains($0) } == true ? L("会直接改写磁盘", "Writes directly to a disk") : nil
        case "fdisk", "newfs", "gpt":
            return L("会直接改写磁盘", "Writes directly to a disk")
        case _ where cmd.hasPrefix("mkfs") || cmd.hasPrefix("newfs_"):
            return L("会直接改写磁盘", "Writes directly to a disk")
        case "chmod":
            if argsLower.contains(where: { ["777", "666", "a+w", "o+w", "a+rwx", "o+rwx"].contains($0) }) {
                return L("会大范围改文件权限", "Changes permissions broadly")
            }
            if shortFlag(args, ["R"]), args.contains(where: { ["/", "~", "~/", "$HOME"].contains($0) }) {
                return L("会大范围改文件权限", "Changes permissions broadly")
            }
            return nil
        case "chown", "chgrp":
            return shortFlag(args, ["R"]) ? L("会大范围改文件归属", "Changes ownership broadly") : nil
        case "gh":
            if argsLower.count >= 2, ["repo", "release", "secret", "variable"].contains(argsLower[0]), argsLower[1] == "delete" {
                return L("会删除线上的内容", "Deletes published content")
            }
            return nil
        case "npm", "pnpm", "yarn", "cargo", "gem", "twine", "poetry", "swift":
            let dry = argsLower.contains(where: { $0.hasPrefix("--dry-run") })
            if argsLower.first == "unpublish" { return L("会删除线上的内容", "Deletes published content") }
            if !dry, let a = argsLower.first, a == "publish" || (cmd == "gem" && a == "push") || (cmd == "twine" && a == "upload") {
                return L("会把包发布出去", "Publishes a package")
            }
            return nil
        case "kill", "killall", "pkill":
            return argsLower.contains(where: { $0 == "-9" || $0 == "-kill" || $0 == "-sigkill" }) ? L("会强行结束进程", "Force-kills processes") : nil
        case "shutdown", "reboot", "halt":
            return L("会关机或重启", "Shuts down or restarts")
        case "security":
            guard let sub = argsLower.first else { return nil }
            if sub.hasPrefix("delete-") || sub == "dump-keychain" { return L("会改动或导出钥匙串", "Modifies or exports the keychain") }
            if sub.hasPrefix("find-"), sub.hasSuffix("-password"), argsLower.contains(where: { $0 == "-w" || $0 == "-g" }) {
                return L("会读出钥匙串里的密码", "Reads a password from the keychain")
            }
            return nil
        case "defaults":
            return argsLower.first == "delete" ? L("会删除系统或软件的设置", "Deletes app or system settings") : nil
        case "launchctl":
            return argsLower.first.map { ["bootout", "unload", "remove", "disable"].contains($0) } == true ? L("会停掉系统服务", "Stops a system service") : nil
        case "crontab":
            return argsLower.contains("-r") ? L("会删掉全部定时任务", "Removes all cron jobs") : nil
        case "osascript":
            return args.joined(separator: " ").lowercased().contains("administrator privileges") ? L("要用管理员权限", "Runs as administrator") : nil
        default:
            return nil
        }
    }

    private static func gitRisk(_ args0: [String]) -> String? {
        // 跳过 git 自己的全局选项：-C 目录、-c k=v、--git-dir=… 等
        var args = args0
        while let a = args.first, a.hasPrefix("-") {
            args.removeFirst()
            if (a == "-C" || a == "-c" || a == "--git-dir" || a == "--work-tree" || a == "--namespace"), !args.isEmpty { args.removeFirst() }
        }
        guard let sub = args.first?.lowercased() else { return nil }
        let rest = Array(args.dropFirst())
        let lower = rest.map { $0.lowercased() }
        switch sub {
        case "push":
            if lower.contains(where: { $0 == "--force" || $0.hasPrefix("--force-with-lease") || $0 == "--force-if-includes" || $0 == "--mirror" })
                || shortFlag(rest, ["f"]) {
                return L("会强制改写远端的提交历史", "Force-pushes over remote history")
            }
            if rest.contains(where: { $0.hasPrefix("+") }) { return L("会强制改写远端的提交历史", "Force-pushes over remote history") }
            if lower.contains("--delete") || shortFlag(rest, ["d"]) || rest.contains(where: { $0.hasPrefix(":") && $0.count > 1 }) {
                return L("会删除远端的分支", "Deletes a remote branch")
            }
            return nil
        case "reset":
            return lower.contains("--hard") || lower.contains("--merge") ? L("会丢掉没提交的改动", "Discards uncommitted changes") : nil
        case "clean":
            return shortFlag(rest, ["f"]) || lower.contains("--force") ? L("会删掉没被 git 跟踪的文件", "Deletes untracked files") : nil
        case "checkout":
            if lower.contains("-f") || lower.contains("--force") || shortFlag(rest, ["f"]) { return L("会丢掉没提交的改动", "Discards uncommitted changes") }
            if let dd = rest.firstIndex(of: "--") { return rest[(dd + 1)...].isEmpty ? nil : L("会丢掉没提交的改动", "Discards uncommitted changes") }
            return rest.contains(".") ? L("会丢掉没提交的改动", "Discards uncommitted changes") : nil
        case "restore":
            let staged = lower.contains("--staged") || shortFlag(rest, ["S"])
            let worktree = lower.contains("--worktree") || shortFlag(rest, ["W"])
            if staged && !worktree { return nil }
            return rest.contains(where: { !$0.hasPrefix("-") }) ? L("会丢掉没提交的改动", "Discards uncommitted changes") : nil
        case "branch":
            return rest.contains("-D") || (lower.contains("--delete") && lower.contains("--force")) || rest.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("D") })
                ? L("会强制删除分支", "Force-deletes a branch") : nil
        case "stash":
            return lower.first == "clear" || lower.first == "drop" ? L("会丢掉暂存的改动", "Discards stashed changes") : nil
        case "filter-branch", "filter-repo":
            return L("会改写整个提交历史", "Rewrites the whole history")
        case "update-ref":
            return lower.contains("-d") ? L("会删除分支或标签", "Deletes a ref") : nil
        default:
            return nil
        }
    }

    // MARK: Antigravity

    private struct AgySettings { var preset: String?; var policy: String? }
    nonisolated(unsafe) private static var agyCache: (mtime: Date?, value: AgySettings)?
    private static let agyLock = NSLock()

    /// Antigravity 的权限设置（~/.gemini/config/config.json 的 userSettings）。只读，按修改时间缓存。
    private static func agySettings() -> AgySettings {
        let url = AntigravityRules.configURL
        let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        agyLock.lock(); defer { agyLock.unlock() }
        if let c = agyCache, c.mtime == m { return c.value }
        let r = AntigravityRules.readPermissionSettings(at: url)
        let v = AgySettings(preset: r.preset, policy: r.policy)
        agyCache = (m, v)
        return v
    }

    /// 这条 Antigravity 命令要不要拦到岛上让你批准：只有它按自己的设置本来就要问你时才拦
    ///（权限预设是「需要审核」，或命令自动执行是「关闭」）。
    /// 其余设置（Turbo、急切、自动、沙盒里执行、审核过的…）都交回给它自己判断，岛上不插手。
    /// 钩子程序那边用同一条规则（AntigravityRules），这种时候连等都不等。
    static func agyNeedsApproval() -> Bool {
        let s = agySettings()
        return AntigravityRules.asksBeforeEveryCommand(preset: s.preset, policy: s.policy)
    }

    /// 命令里只有普通字符：字母数字、空格和 _ . / : = @ % + , - ~ 以及成对用的引号。
    /// 没有任何能把一条命令变成好几条、或者把别的东西塞进来的符号（; & | < > ( ) { } $ ` \ ! * ? [ ] # 换行）。
    static func isPlainCommand(_ command: String) -> Bool {
        let t = command.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return false }
        let asciiOK = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 \t_./:=@%+,-~'\"".unicodeScalars)
        for u in t.unicodeScalars {
            if u.isASCII {
                if !asciiOK.contains(u) { return false }
            } else if !(CharacterSet.letters.contains(u) || CharacterSet.decimalDigits.contains(u)
                        || (CharacterSet.punctuationCharacters.contains(u) && u.value >= 0x3000)) {
                return false
            }
        }
        // 引号要成对，免得引号没关上把后面的内容吞进去
        return t.filter({ $0 == "'" }).count % 2 == 0 && t.filter({ $0 == "\"" }).count % 2 == 0
    }

    /// 程序本身就能干任何事，按开头记住等于什么都放行：这些不给「总是允许」。
    private static let broadPrograms: Set<String> = [
        "sudo", "doas", "su", "env", "xargs", "eval", "exec", "source", ".", "command", "builtin", "nohup", "time", "nice",
        "caffeinate", "sh", "bash", "zsh", "dash", "ksh", "fish", "osascript", "open", "launchctl", "defaults", "security",
        "rm", "rmdir", "dd", "chmod", "chown", "chgrp", "mv", "cp", "ln", "shred", "srm", "truncate", "find",
        "kill", "killall", "pkill", "curl", "wget", "ssh", "scp", "sftp", "rsync", "nc", "ncat", "telnet",
        "npx", "bunx", "pnpx", "uvx", "pipx", "crontab", "diskutil", "tee",
    ]
    private static let interpreters: Set<String> = ["python", "python2", "python3", "node", "deno", "bun", "ruby", "perl", "php", "lua", "osascript"]

    /// 「总是允许」记的前缀：命令名加子命令（npm test、git commit），解释器只记具体脚本（python3 scripts/x.py）。
    /// 记不出安全的前缀时返回 nil，卡片上就不给「总是允许」。
    static func commandPrefix(_ command: String) -> String? {
        let words = command.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init)
        guard words.count >= 2, let first = words.first else { return nil }
        let second = words[1]
        if first.contains("=") || first.contains("/") || first.hasPrefix("\\") { return nil }
        if second.hasPrefix("-") || second.hasPrefix("+") || second.contains("'") || second.contains("\"") { return nil }
        let name = first.lowercased()
        if broadPrograms.contains(name) { return nil }
        if second.contains("=") { return nil }
        // 「替你跑任意命令」的子命令：记住它等于什么都放行
        if let subs = runnerSubcommands[name], subs.contains(second.lowercased()) { return nil }
        if interpreters.contains(name) || name.hasPrefix("python") {
            // 只认具体的脚本文件
            guard second.contains("/") || second.range(of: #"\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil else { return nil }
        }
        return first + " " + second
    }

    /// 这些程序的这些子命令会把后面的参数当成一条新命令去跑（npm exec x、uv run x、bundle exec x…）。
    private static let runnerSubcommands: [String: Set<String>] = [
        "npm": ["exec", "x"], "pnpm": ["exec", "dlx", "x"], "yarn": ["exec", "dlx"], "bun": ["x", "exec"],
        "uv": ["run", "tool"], "bundle": ["exec"], "poetry": ["run"], "pipenv": ["run"], "pdm": ["run"],
        "hatch": ["run"], "rye": ["run"], "conda": ["run"], "mamba": ["run"], "pixi": ["run", "exec"],
        "git": ["submodule"], "cargo": ["run"], "go": ["run"], "deno": ["run", "task"], "docker": ["run", "exec"],
        "podman": ["run", "exec"], "kubectl": ["exec"], "mise": ["exec", "x"], "asdf": ["exec"],
        "nix": ["run", "shell", "develop"], "brew": ["bundle"],
    ]

    /// 就算开头对得上，也不自动放行的参数：强推、硬重置、删除、跳过检查等。
    private static let dangerousArgs: Set<String> = [
        "--force", "--force-with-lease", "--force-if-includes", "--mirror", "--hard", "--delete", "-D", "-delete",
        "-exec", "-execdir", "-ok", "-okdir", "--no-verify", "--recursive", "-rf", "-fr", "-Rf", "-fR", "--prune",
    ]
    /// git 等工具认长选项的缩写（--for 就是 --force），这些长选项的任何缩写也不放行。
    private static let dangerousLong = ["--force", "--delete", "--mirror", "--hard", "--prune", "--recursive", "--no-verify", "--exec"]

    private static func words(_ command: String) -> [String] {
        command.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    /// 带危险参数（或者它们的缩写、引号拼出来的写法）的命令不自动放行，也不给「总是允许」。
    static func hasBlockedArg(_ words: [String]) -> Bool {
        words.contains { raw in
            // 去掉两头的引号再看（"--force" 也是 --force）
            var w = raw
            while let f = w.first, f == "'" || f == "\"" { w.removeFirst() }
            while let l = w.last, l == "'" || l == "\"" { w.removeLast() }
            // 词中间还夹着引号（--for""ce、--fo"rce"）：shell 会把它拼回去，看不准就不放行
            if w.contains(where: { $0 == "'" || $0 == "\"" }) { return true }
            if dangerousArgs.contains(w) || w.hasPrefix("--force") || w.hasPrefix("+") { return true }
            let bare = w.split(separator: "=", maxSplits: 1).first.map(String.init) ?? w
            if bare.hasPrefix("--"), bare.count >= 4, dangerousLong.contains(where: { $0.hasPrefix(bare) }) { return true }
            return false
        }
    }

    private static let agyAllowKey = "agyAlwaysAllowPrefixes"

    /// 你在岛上点过「总是允许」的前缀能不能直接放行这条命令。
    /// 命令必须只有普通字符（isPlainCommand）、看不出风险、不带危险参数，而且正好以记住的前缀开头。
    static func agyAlwaysAllowed(_ command: String) -> String? {
        let t = command.trimmingCharacters(in: .whitespaces)
        guard isPlainCommand(t), risk(command: t, path: nil) == nil else { return nil }
        if hasBlockedArg(words(t)) { return nil }
        let list = UserDefaults.standard.stringArray(forKey: agyAllowKey) ?? []
        return list.first { p in t == p || t.hasPrefix(p + " ") }
    }

    static func rememberAgyAllow(_ prefix: String) {
        var list = UserDefaults.standard.stringArray(forKey: agyAllowKey) ?? []
        guard !list.contains(prefix) else { return }
        list.append(prefix)
        UserDefaults.standard.set(Array(list.suffix(200)), forKey: agyAllowKey)
    }

    /// 设置页里列出来、可以一条条删掉。
    static func agyAllowedPrefixes() -> [String] {
        UserDefaults.standard.stringArray(forKey: agyAllowKey) ?? []
    }

    static func forgetAgyAllow(_ prefix: String) {
        var list = UserDefaults.standard.stringArray(forKey: agyAllowKey) ?? []
        list.removeAll { $0 == prefix }
        UserDefaults.standard.set(list, forKey: agyAllowKey)
    }
}

extension PendingRequest {
    /// 「总是允许」按钮下面那行说明；nil 表示这条不能总是允许（Codex 的钩子不支持、高风险命令不给）。
    var alwaysAllowLabel: String? {
        guard kind == .permission, !hostOnly, let d = approval, d.risk == nil else { return nil }
        switch agent {
        case .claude:
            return d.suggestions.first?.label
        case .antigravity:
            return d.agyAllowPrefix.map { L("以 \($0) 开头的命令 · QuotaIsland 记住", "Commands starting with \($0)") }
        default:
            return nil
        }
    }
}
