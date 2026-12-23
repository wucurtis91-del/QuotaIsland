import Foundation

/// 吉祥物此刻在演什么。
enum Activity: String, CaseIterable {
    // 干活（按工具定）
    case thinking, typing, reading, writing, searching, browsing, planning, tinkering, subagent
    // 玩耍（一阵子没有新事件时轮着来）
    case walk, ball, dance, signature
    // 状态
    case waiting, dizzy, squish

    static let play: [Activity] = [.walk, .ball, .dance, .signature]
    static let demoTour: [Activity] = [.thinking, .typing, .reading, .writing, .searching,
                                       .browsing, .planning, .tinkering, .subagent,
                                       .walk, .ball, .dance, .signature]

    var label: String {
        switch self {
        case .thinking: return L("在想事情", "Thinking")
        case .typing: return L("在敲命令", "Running command")
        case .reading: return L("在看文件", "Reading")
        case .writing: return L("在改代码", "Editing")
        case .searching: return L("在搜东西", "Searching")
        case .browsing: return L("在用浏览器", "Browsing")
        case .planning: return L("在排计划", "Planning")
        case .tinkering: return L("在捣鼓工具", "Using tool")
        case .subagent: return L("叫了帮手", "Subagent")
        case .walk: return L("边干边散步", "Strolling")
        case .ball: return L("边干边玩球", "Playing")
        case .dance: return L("边干边跳舞", "Dancing")
        case .signature: return L("边干边玩", "Vibing")
        case .waiting: return L("等你确认", "Waiting")
        case .dizzy: return L("出错了", "Failed")
        case .squish: return L("在整理记忆", "Compacting")
        }
    }

    /// 工具名 → 动画。
    static func forTool(_ raw: String) -> Activity {
        let t = raw.lowercased()
        if ["askuserquestion", "ask_question", "request_user_input", "request_user_input_async", "exitplanmode", "exit_plan_mode"].contains(t) { return .waiting }
        if t.contains("cua_repl") || t.contains("computer_use") || t.contains("browser") { return .browsing }
        if ["update_steps", "update_focus", "manage_task", "enter_plan_mode", "enterplanmode"].contains(t) { return .planning }
        if ["webrun", "web_run", "web.run"].contains(t) { return .searching }
        if t.contains("wait_agent") || t.contains("send_input") || t.contains("list_agents") ||
            t.contains("close_agent") || t.contains("resume_agent") || t.hasPrefix("collaboration") { return .subagent }
        if t == "task" || t == "agent" || t.contains("spawn") || t.contains("subagent") { return .subagent }
        if t.contains("claude-in-chrome") || t.contains("claude_browser") || t.contains("computer-use")
            || t.contains("playwright") { return .browsing }
        if t.contains("update_plan") || t.contains("todo") || t.hasPrefix("task") { return .planning }
        if t == "bash" || t.contains("shell") || t.contains("exec") || t.contains("command")
            || t.contains("terminal") || t == "killshell" || t == "bashoutput" { return .typing }
        if t == "edit" || t == "write" || t == "multiedit" || t.contains("notebookedit")
            || t.contains("patch") || t.contains("write") || t.contains("edit") || t.contains("replace") { return .writing }
        if t == "grep" || t == "glob" || t.contains("search") || t.contains("find") || t.contains("grep") { return .searching }
        if t == "read" || t.contains("read") || t.contains("fetch") || t.contains("view")
            || t.contains("get_") || t.contains("list") || t == "ls" { return .reading }
        if t.hasPrefix("mcp__") { return .tinkering }
        return .tinkering
    }
}

struct PalSession: Identifiable, Equatable {
    let key: String
    let agent: AgentKind
    let sessionId: String
    var title: String
    var startedAt: Date
    var enteredAt: Date
    var lastEventAt: Date
    var activity: Activity
    var activityAt: Date
    var waiting: Bool = false
    var waitingReason: String = ""
    var subagents: Int = 0
    /// 用于一键大图标跳转回对应软件/终端标签页的路由线索。
    var cwd: String? = nil
    var termProgram: String? = nil
    var tty: String? = nil
    var hostPid: Int32? = nil          // 控制终端所属宿主进程 pid（防 tty 回收误跳）
    var hostSessionId: String? = nil   // Claude 桌面版的 local_… 会话 id
    var entrypoint: String? = nil      // CLAUDE_CODE_ENTRYPOINT
    var hostBundleId: String? = nil    // 承载会话的 App
    var itermSessionId: String? = nil
    var rootSessionId: String? = nil   // 子代理所属的根会话
    var turnAsk: String? = nil         // 回合结束 wrap_up 的提问（等你决定）
    var turnAskOptions: [String] = []  // wrap_up 的选项预览（仅展示，不可点）
    var turnAskNotified: String? = nil // 已弹过卡片的 turnAsk，避免重复发卡
    /// AI 排的计划（各家的计划工具记账而来）。
    var plan: PlanTrack? = nil
    /// 计划自你上次发消息以来动过（旧的半截计划不算数）。
    var planInTask: Bool = false
    /// 这一回合调过桌面版的 wrap_up。
    var wrappedUp: Bool = false
    /// 回合停了但事没做完时的一句话（「后台还在跑」「停在 2/5 步，等你」），列表里替代动作文字；有新动作就清掉。
    var statusNote: String? = nil
    var isDemo: Bool = false
    /// 卡片没带原会话时临时拼出来的占位会话（sessionId "default"），没有可定位的目标，只叫软件到前台。
    var isPlaceholder: Bool = false
    var id: String { key }
    var workTitleIDs: [String] = []
    var turnID: String? = nil
    var projectPath: String? = nil
    var branch: String? = nil
    var stepTitle: String? = nil
    var subtaskNames: [String:String] = [:]
    var contextUsed: Int? = nil
    var contextLimit: Int? = nil
    var outputs: [String] = []
    var contextFraction: Double? {
        guard let used = contextUsed, let limit = contextLimit, limit > 0, (0...limit).contains(used) else { return nil }
        return Double(used) / Double(limit)
    }
    var rootKey: String {
        guard let id = rootSessionId, !id.isEmpty else { return key }
        return agent.rawValue + ":" + id
    }
    var codexTitleIDs: [String] {
        guard agent == .codex, !isDemo else { return [] }
        return isDesktopWorkTurn ? workTitleIDs : [sessionId]
    }
    var isDesktopWorkTurn: Bool { agent == .codex && sessionId.hasPrefix("work-mode:") }
}

/// 做完的会话在任务列表里保留的「已完成」卡片（跳转仍使用原会话的路由字段）。
struct FinishedCard: Identifiable, Equatable {
    var id: String { session.key }
    var session: PalSession
    var title: String
    var finishedAt: Date
    var elapsed: TimeInterval
    var failed: Bool
}

/// 跳转只激活了软件或失败时的轻量提示（不展示会话 id / 标题）。
struct JumpNotice: Identifiable, Equatable {
    let id = UUID()
    let agent: AgentKind
    let isFailure: Bool
    let text: String
}

enum BurstKind: String {
    case hello, started, done, archived, restored, deleted, stopped, waiting, error, compacting, push
}

enum IslandMoment: Equatable {
    case briefing([AgentKind]), collision([AgentKind]), ensemble([AgentKind])
    case context, quota, safeMode
    var opensPanel: Bool { self != .safeMode }
}

struct Burst: Identifiable, Equatable {
    let id = UUID()
    var kind: BurstKind
    var agent: AgentKind
    var title: String
    var subtitle: String
    var start: Date = Date()
    var duration: Double
    /// 触发此事件对应的原会话，点击完成/出错动画卡片可直接跳转回去。
    var sourceSession: PalSession? = nil
    /// 可选的选项预览（仅展示，不作为可点按钮），如 wrap_up 的候选操作。
    var optionsPreview: [String] = []
    /// 可选的卡片底部跳转文案覆盖（默认「点卡片跳回原会话」）。
    var jumpLabel: String? = nil
    /// 生日彩蛋卡片标记（复用 .hello 三只同台，不新增 BurstKind）。
    var isBirthday: Bool = false
    var animationVariant: Int = 0
    var isWorkConsent = false
    var moment: IslandMoment? = nil
    /// 已经在浏览器里打开的网页，点卡片把那个浏览器叫到前面。
    var openedPage: URL? = nil
    var preview = false
    var isPreview: Bool { preview || sourceSession?.isDemo == true }
    var canJump: Bool {
        !isPreview && ![.hello, .archived, .restored, .deleted].contains(kind) &&
            (isWorkConsent || sourceSession != nil || openedPage != nil || moment?.opensPanel == true)
    }
}

enum PopKind { case step, commit }

struct Pop: Identifiable, Equatable {
    let id = UUID()
    var sessionKey: String
    var kind: PopKind
    var start: Date = Date()
}

// MARK: - 跨桌面 Grill / 选择 / 审批 快捷回复请求

enum PendingRequestKind: String, Equatable {
    case question    // AskUserQuestion / grill-me / 多选提问
    case permission  // PermissionRequest（命令/文件审批）
    case elicitation // Elicitation（表单/输入）
}

struct QuickReplyOption: Identifiable, Equatable {
    let id: String
    let label: String
    let detail: String?
    let recommended: Bool
    /// Keep the original label for the reply, and show the recommendation only once.
    var displayLabel: String {
        guard recommended else { return label }
        for suffix in ["（推荐）","(推荐)","（推薦）","(推薦)","(recommended)","（recommended）"] where label.lowercased().hasSuffix(suffix) {
            let value = String(label.dropLast(suffix.count)).trimmingCharacters(in:.whitespaces)
            if !value.isEmpty { return value }
        }
        return label
    }
}

/// 单道 AskUserQuestion（参考 Coucou 的 AskQuestion.swift，支持 1-4 题、副标题说明与多选）。
struct AskQuestionItem: Identifiable, Equatable {
    let id: String
    let header: String
    let question: String
    let options: [QuickReplyOption]
    let multiSelect: Bool

    var hasDescriptions: Bool {
        options.contains { !($0.detail ?? "").isEmpty }
    }
}

struct PendingRequest: Identifiable, Equatable {
    let id: String              // requestId，用于回写 Unix socket
    let sessionKey: String
    let agent: AgentKind
    let kind: PendingRequestKind
    let title: String
    let prompt: String
    let toolName: String?
    let options: [QuickReplyOption]
    /// 多题/多选结构化问题（1-4 题）；为空时回退到单题 prompt + options。
    let questions: [AskQuestionItem]
    let canReplyDirectly: Bool  // true 表示可通过 hook 同步回写；false 表示演示或跳回原软件
    let createdAt: Date
    /// 发请求时的会话快照：会话已被移出列表时，「跳回原会话」仍有路由线索可用。
    var session: PalSession? = nil
    /// 审批详情（完整命令、目录、改动片段等），只有审批请求有。
    var approval: ApprovalDetail? = nil
    /// 子代理（Task、后台工作流）发来的请求：主线程回合结束不代表它已经处理掉了。
    var subagentId: String? = nil
    /// 允许之后才算数的小动画（Antigravity 的 git push / commit 在批准前就报上来了）。
    var onAllowKind: String? = nil
    /// 能在岛上「跳过」的提问（Claude 的 AskUserQuestion 走 PermissionRequest 时，回一个带说明的拒绝，和它自己的「跳过」一样）。
    var canSkip: Bool = false
    /// 你正看着那个会话时可以先收着不弹（那家 AI 自己的框和钩子同时在，哪边先答算哪边）；你回到那个会话时还能收回去。
    var holdable: Bool = false
    /// 钩子一直卡着那家 AI，它自己的框要等钩子回话才出来（Codex 的批准和提问、Antigravity、PreToolUse 拦下的提问）。
    /// 这种不能收着；卡片已经在岛上了，你又去看那个会话时就交回给它，让它自己的框出来（见 SessionStore.releaseBlockingInView）。
    var blocksHost: Bool = false
    /// 只能在那家 AI 自己的框里批准：钩子回「允许」它不认，只认「拒绝」（Claude 的「使用软件」授权这类，见 Approvals.claudeNeedsHostApproval）。
    /// 卡片上不给「允许」，给「去 Claude 里批准」（跳过去，卡片先收着）和「拒绝」。
    var hostOnly: Bool = false
}

/// 审批卡片上要给你看的东西。都来自钩子当场传来的工具参数，只在内存里。
struct ApprovalDetail: Equatable {
    var command: String?
    var description: String?
    var cwd: String?
    var path: String?
    var oldText: String?
    var newText: String?
    var editCount: Int?
    var patch: String?
    var url: String?
    var args: String?
    /// 要用哪些软件（Claude 的「使用软件」授权 request_access 带的 apps）。
    var apps: [String] = []
    /// Claude Code 给的「以后都允许」建议（原样带回 updatedPermissions）。
    var suggestions: [PermissionSuggestion] = []
    /// 高风险时的一句话原因（比如「会强制删除文件」）；nil 表示没看出风险。
    var risk: String?
    /// Antigravity 的「总是允许」记在 QuotaIsland 自己这里：这条命令的前缀。
    var agyAllowPrefix: String?
    /// 命令太长，钩子只带来了前面一部分：这种不自动放行、不给「总是允许」。
    var truncated: Bool = false

    var isEmpty: Bool {
        command == nil && path == nil && patch == nil && url == nil && args == nil && description == nil && apps.isEmpty
    }
}

/// Claude Code 的一条权限建议（PermissionUpdate）。raw 是原始 JSON，回写时原样带回。
struct PermissionSuggestion: Equatable {
    let label: String
    let raw: Data
}
