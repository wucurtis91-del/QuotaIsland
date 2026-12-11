import AppKit

// The parser and observer are compiled together, without starting any observation.
enum CodexWorkWatcher { static func desktopPID() -> pid_t? { nil } }

let title = "允许 ChatGPT 使用 GitHub 吗？"
let detail = "ChatGPT 将调用 GitHub 的 Create Tree 工具。"
let buttons = ["始终允许", "拒绝 Esc", "允许一次 ↵"]
let expected = WorkConsentNotice(connector: "GitHub", tool: "Create Tree")
precondition(WorkConsentMatch.notice(labels: [title, detail], buttons: buttons) == expected)
precondition(WorkConsentMatch.notice(labels: ["Allow ChatGPT to use GitHub?", "ChatGPT will call GitHub’s Create Tree tool."],
                                     buttons: ["Deny", "Allow once"]) == expected)
precondition(WorkConsentMatch.notice(labels: ["允許 ChatGPT 使用 GitHub 嗎？", "ChatGPT 將呼叫 GitHub 的 Create Tree 工具。"],
                                     buttons: ["拒絕", "允許一次"]) == expected)
precondition(WorkConsentMatch.notice(labels: [title], buttons: buttons)?.tool == nil)
precondition(WorkConsentMatch.notice(labels: [title, detail], buttons: []) == nil)
precondition(WorkConsentMatch.notice(labels: [title], buttons: ["始终允许", "拒绝"]) == nil)
precondition(WorkConsentMatch.notice(labels: ["A message quoting: " + title], buttons: buttons) == nil)
precondition(WorkConsentMatch.notice(labels: [title, detail.replacingOccurrences(of: "GitHub", with: "Slack")], buttons: buttons)?.tool == nil)
print("Work consent card checks passed")
