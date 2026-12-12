import Foundation

/// Only inspect the command of an actual shell invocation. Never interpret a file's
/// contents, a search regex or a quoted argument as a new operation.
public enum ToolSignals {
    public static func command(_ input: [String: Any]) -> String? {
        for key in ["command", "cmd", "CommandLine", "command_line"] {
            if let text = input[key] as? String, !text.isEmpty { return text }
            if let argv = input[key] as? [String], let first = argv.first {
                let base = (first as NSString).lastPathComponent
                if ["bash", "zsh", "sh", "fish", "dash"].contains(base), argv.count >= 3,
                   argv[1].hasPrefix("-"), argv[1].contains("c") { return argv[2] }
                return argv.map { arg in
                    arg.rangeOfCharacter(from: .whitespacesAndNewlines) != nil || arg.contains(where: { ";&|()'\"\\".contains($0) })
                        ? "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'" : arg
                }.joined(separator: " ")
            }
        }
        return nil
    }

    public struct Actions: Equatable {
        public var commit = false
        public var push = false
        public var kind: String? { push ? "push" : (commit ? "commit" : nil) }
    }

    public static func git(_ command: String) -> Actions {
        var actions = Actions()
        guard command.contains("git") else { return actions }
        var quote: Character?, escaped = false, comment = false
        var word = "", words: [String] = []
        func finishWord() {
            if !word.isEmpty { words.append(word); word = "" }
        }
        func finishCommand() {
            finishWord()
            defer { words.removeAll(keepingCapacity: true) }
            var i = 0
            while i < words.count && (words[i] == "env" || words[i] == "command" ||
                words[i].range(of: #"^[A-Za-z_][A-Za-z_0-9]*="#, options: .regularExpression) != nil) { i += 1 }
            guard i < words.count, (words[i] as NSString).lastPathComponent == "git" else { return }
            i += 1
            while i < words.count {
                if ["-c", "-C", "--git-dir", "--work-tree", "--namespace"].contains(words[i]) { i += 2 }
                else if words[i].hasPrefix("-") { i += 1 }
                else { break }
            }
            guard i < words.count, !words.contains("--dry-run"), !words.contains("--help") else { return }
            if words[i] == "push", !words.contains("-n") { actions.push = true }
            if words[i] == "commit" { actions.commit = true }
        }
        var delimiter = "", heredoc = false
        for line in command.prefix(131072).split(separator: "\n", omittingEmptySubsequences: false) {
            if !delimiter.isEmpty {
                if line.trimmingCharacters(in: .whitespaces) == delimiter { delimiter = "" }
                continue
            }
            var priorLess = false
            for ch in line {
                if comment { break }
                if escaped { escaped = false; word.append(ch); continue }
                if ch == "\\", quote != "'" { escaped = true; continue }
                if let q = quote { if q == ch { quote = nil } else { word.append(ch) }; continue }
                if ch == "'" || ch == "\"" || ch == "\u{60}" { quote = ch; continue }
                if ch == "#" && word.isEmpty { comment = true; break }
                if priorLess && ch == "<" { heredoc = true; word = ""; priorLess = false; continue }
                priorLess = ch == "<"
                if ch.isWhitespace || ";&|()".contains(ch) {
                    if heredoc && !word.isEmpty {
                        delimiter = String(word.drop(while: { $0 == "-" })); heredoc = false; word = ""
                    }
                    if ch.isWhitespace { finishWord() } else { finishCommand() }
                } else { word.append(ch) }
            }
            if heredoc { delimiter = String(word.drop(while: { $0 == "-" })); heredoc = false; word = "" }
            comment = false
            if escaped { escaped = false; continue }
            if quote == nil { finishCommand() } else { word.append("\n") }
        }
        return actions
    }

    public static func isCommandTool(_ name: String) -> Bool {
        let t = name.lowercased()
        return ["bash", "run_command", "shell", "shell_command", "exec_command", "local_shell",
                "terminal", "execute_command", "run_terminal_cmd", "commandexecution"].contains(t) ||
            t.hasSuffix("__exec_command") || t.hasSuffix("__run_command")
    }
}
