import SwiftUI

// 这个文件是「岛」和「监控」两边共用的约定。
// Island / Mascot / Sessions / Bridge 归灵动岛会话；Monitor 文件夹归监控会话。
// 改这里的类型前先跟对方说一声。

/// 三家 agent。
enum AgentKind: String, CaseIterable, Codable, Hashable {
    case claude, codex, antigravity

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    /// 小圆点、进度环用的颜色。
    var accent: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: return Color(red: 0x38 / 255.0, green: 0xA8 / 255.0, blue: 0xFF / 255.0)   // #38A8FF 蓝色小机器人
        case .antigravity: return Color(red: 0.61, green: 0.45, blue: 0.80)
        }
    }

    init?(loose: String) {
        switch loose.lowercased() {
        case "claude", "claude-code", "cc": self = .claude
        case "codex", "chatgpt", "openai": self = .codex
        case "antigravity", "agy", "gemini": self = .antigravity
        default: return nil
        }
    }
}

/// 额度带来的情绪。监控那边按阈值算好，岛这边只管演。
enum PalMood: String, Codable {
    case normal      // 正常
    case tired       // 额度偏低：眼睛半闭、冒汗
    case exhausted   // 快用完：趴下、打呼
    case refreshed   // 刚重置：蹦一下、冒星星
}

enum QuotaOutlook: Equatable {
    case collecting, stale, unknownReset, empty, flat
    case projection(emptyAt: Date, pointsPerHour: Double, observedMinutes: Int)
}

/// 仅向视图发布类别，不把服务端回复或本机路径带入提示。
enum QuotaIssue: Equatable {
    case offline, disabled, signIn, busy, failed
}

/// 一个额度窗口（比如 Claude 的 5 小时、每周）。
struct AgentQuota: Identifiable, Equatable {
    var agent: AgentKind
    var window: String            // 显示用的名字，比如「5 小时」「每周」
    var remainingPercent: Double  // 0...100
    var resetsAt: Date?
    var source: String            // 数据从哪来，比如 cross-ai 缓存、agy usage
    var fetchedAt: Date
    var outlook: QuotaOutlook = .collecting
    /// 等待期间 remainingPercent 是上一周期的读数，只供核对，不能当作当前余额。
    var isAwaitingRefresh = false
    var issue: QuotaIssue? = nil
    var id: String { agent.rawValue + ":" + window }
}

/// 一家账号里还没用的重置卡。只有能从官方客户端查到的才有（目前是 Codex）。
struct ResetCard: Equatable {
    var count: Int
    var expiresAt: Date?          // 最早到期的那张；查不到明细或不会到期时为 nil
}

/// 监控那边往这里写，岛这边只读。
/// 没有数据时 quotas 为空、moods 为空（都当 normal），岛照常工作。
final class MonitorHub: ObservableObject {
    static let shared = MonitorHub()
    @Published var quotas: [AgentQuota] = []
    @Published var moods: [AgentKind: PalMood] = [:]
    /// 决定这家心情的那个窗口（监控那边填；比如反重力只看 Gemini 组）。没填就按剩得最少的算。
    @Published var primaryQuota: [AgentKind: AgentQuota] = [:]
    /// 每家还剩几张重置卡。没有这一家表示查不到，不表示没有。
    @Published var resetCards: [AgentKind: ResetCard] = [:]

    func mood(for agent: AgentKind) -> PalMood { moods[agent] ?? .normal }

    /// 某家剩得最少的那个窗口。
    func tightestQuota(for agent: AgentKind) -> AgentQuota? {
        quotas.filter { $0.agent == agent && !$0.isAwaitingRefresh }.min { $0.remainingPercent < $1.remainingPercent }
    }

    /// 收起状态右边的小环用的窗口：先用决定心情的那个，和吉祥物的表情对得上；没有再用剩得最少的。
    func ringQuota(for agent: AgentKind) -> AgentQuota? {
        if let current = primaryQuota[agent], !current.isAwaitingRefresh { return current }
        return tightestQuota(for: agent)
    }
}
