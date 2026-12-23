import Foundation

// MARK: - 重置卡（官方叫 limit reset / reset credit）：用掉一张，额度马上回满

/// 哪家怎么用：
/// - Codex：官方客户端接口（codex app-server 的 account/rateLimitResetCredit/consume）能直接用，一键和自动都由 App 完成。
/// - Claude：官方只开放给本人在 claude.ai 的 设置 › Usage 里点「Reset for free」，没有给别的软件用的公开接口，
///   消费者条款也不许用脚本代点。所以 App 只负责打开那一页，最后一下由用户自己点。
/// - Antigravity：没有这种卡。
enum ResetCardRoute: Equatable {
    case direct
    case page(URL)

    static let claudePage = URL(string: "https://claude.ai/settings/usage")!

    static func of(_ agent: AgentKind) -> ResetCardRoute? {
        switch agent {
        case .codex: return .direct
        case .claude: return .page(claudePage)
        case .antigravity: return nil
        }
    }
}

enum ResetCardOutcome: String, Codable {
    case reset            // 用掉一张，额度回满了
    case nothingToReset   // 服务器说现在没有能重置的窗口，卡没用掉
    case noCard           // 账号里没有卡
    case notExhausted     // 自动使用前再核对一次，额度其实没用完，没动卡
    case failed           // 还没发出使用请求就出错了，卡没动
    case unconfirmed      // 请求发出去了但没收到明确答复：可能用了也可能没用
    case openedPage       // 打开了官方页面，等用户自己点
}

struct ResetCardUse: Codable, Equatable {
    var at: Date
    var automatic: Bool
    var outcome: ResetCardOutcome
}

/// 「额度用完」指算总账的长窗口（每周；免费版 Codex 是 30 天）到 0。
/// 5 小时窗口和只算某个模型的窗口（比如 Fable）用完不算：过一会儿就回来，或者换个模型就能接着用，不值得花掉一张卡。
enum ResetCardRule {
    static let mainWindows: Set<String> = ["weekly", "30d"]
    /// 马上就要自然重置的不用卡。
    static let nearReset: TimeInterval = 3600
    static let maxAge: TimeInterval = 15 * 60

    private static func main(_ agent: AgentKind, _ readings: [QuotaReading], now: Date) -> [QuotaReading] {
        readings.filter { r in
            r.agent == agent && r.group == nil && mainWindows.contains(r.windowKey)
                && !r.unused && !r.isAwaitingRefresh
                && (-60...maxAge).contains(now.timeIntervalSince(r.fetchedAt))
        }
    }

    static func isExhausted(_ agent: AgentKind, _ readings: [QuotaReading], now: Date) -> Bool {
        main(agent, readings, now: now).contains { r in
            r.remainingPercent < 0.05 && (r.resetsAt.map { $0.timeIntervalSince(now) > nearReset } ?? false)
        }
    }

    /// 总账窗口确实还有余量时，返回这条读数的时间。
    static func hasQuota(_ agent: AgentKind, _ readings: [QuotaReading], now: Date) -> Date? {
        let rows = main(agent, readings, now: now)
        guard rows.allSatisfy({ $0.remainingPercent >= 0.05 }) else { return nil }
        return rows.map(\.fetchedAt).min()
    }
}

/// 界面和自动使用共用的状态。只在主线程上用。
final class ResetCardCenter: ObservableObject {
    static let shared = ResetCardCenter()

    /// 开了「用完时自动使用」的那几家。只管一次：用掉（或打开页面）后自动关上。
    @Published private(set) var armed: Set<AgentKind>
    @Published private(set) var busy: Set<AgentKind> = []
    @Published private(set) var lastUse: [AgentKind: ResetCardUse]

    /// 直接用一张卡：(只在确实用完时才用, 防重复的编号, 回调)。由 QuotaMonitor 接上。
    var redeem: ((_ onlyIfExhausted: Bool, _ key: String, _ done: @escaping (ResetCardOutcome) -> Void) -> Void)?
    /// 打开官方页面；inFront 为 false 时在后台开，不抢当前窗口。由 AppDelegate 接上。
    var openPage: ((_ url: URL, _ inFront: Bool) -> Void)?
    /// 用户在设置里关掉的 AI 不替它用卡。由 AppDelegate 接上。
    var isEnabled: (AgentKind) -> Bool = { _ in true }
    /// 自动使用有了结果（用掉了、打开了页面、第一次没成）时在岛上说一声。由 AppDelegate 接上。
    var notify: ((AgentKind, ResetCardUse) -> Void)?

    private let defaults: UserDefaults
    private var failures: [AgentKind: Int] = [:]
    private var retryAfter: [AgentKind: Date] = [:]
    static let armedKey = "resetCard.armed"
    static let lastUseKey = "resetCard.lastUse"
    static let pendingKey = "resetCard.pendingRequest"
    /// 没收到答复的那次请求，这段时间内再试都用同一个编号，服务器不会重复扣卡。
    static let pendingLife: TimeInterval = 3600

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        armed = Set((defaults.stringArray(forKey: Self.armedKey) ?? []).compactMap(AgentKind.init(rawValue:)))
        let saved = defaults.data(forKey: Self.lastUseKey).flatMap { try? JSONDecoder().decode([String: ResetCardUse].self, from: $0) } ?? [:]
        lastUse = Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in AgentKind(rawValue: k).map { ($0, v) } })
    }

    func setArmed(_ on: Bool, for agent: AgentKind) {
        guard ResetCardRoute.of(agent) != nil else { return }
        if on { armed.insert(agent) } else { armed.remove(agent) }
        failures[agent] = nil
        retryAfter[agent] = nil
        defaults.set(armed.map(\.rawValue).sorted(), forKey: Self.armedKey)
    }

    /// 用户自己点了按钮。
    func use(_ agent: AgentKind, now: Date = Date()) {
        start(agent, automatic: false, now: now)
    }

    /// 每次额度刷新后调用：开着自动、确实用完、没在等上一次的结果，就用一次。
    /// cards 里写明是 0 张的不用试；还不知道有几张的交给使用前的核对。
    /// recovered：总账窗口还有余量的那几家，和读数的时间。
    func quotasUpdated(exhausted: Set<AgentKind>, recovered: [AgentKind: Date] = [:],
                       cards: [AgentKind: ResetCard], now: Date) {
        // 上次自动使用没收到答复，之后的新读数显示额度回来了：那次其实成了。算用过一次，关掉开关，不能再用第二张。
        for (agent, readAt) in recovered where armed.contains(agent) && !busy.contains(agent) {
            if let last = lastUse[agent], last.automatic, last.outcome == .unconfirmed, readAt > last.at {
                finish(agent, automatic: true, outcome: .reset, at: now)
            }
        }
        for agent in armed where exhausted.contains(agent) && !busy.contains(agent) && isEnabled(agent) {
            if let wait = retryAfter[agent], now < wait { continue }
            if ResetCardRoute.of(agent) == .direct, cards[agent]?.count == 0 { continue }
            start(agent, automatic: true, now: now)
        }
    }

    private func start(_ agent: AgentKind, automatic: Bool, now: Date) {
        guard !busy.contains(agent), let route = ResetCardRoute.of(agent) else { return }
        switch route {
        case .page(let url):
            openPage?(url, !automatic)
            finish(agent, automatic: automatic, outcome: .openedPage, at: now)
        case .direct:
            guard let redeem else { return }
            busy.insert(agent)
            redeem(automatic, requestKey(now: now)) { [weak self] outcome in
                guard let self else { return }
                self.busy.remove(agent)
                if outcome != .unconfirmed { self.defaults.removeObject(forKey: Self.pendingKey) }
                self.finish(agent, automatic: automatic, outcome: outcome, at: Date())
            }
        }
    }

    private func finish(_ agent: AgentKind, automatic: Bool, outcome: ResetCardOutcome, at time: Date) {
        let use = ResetCardUse(at: time, automatic: automatic, outcome: outcome)
        if outcome != .notExhausted {
            lastUse[agent] = use
            let raw = Dictionary(uniqueKeysWithValues: lastUse.map { ($0.key.rawValue, $0.value) })
            if let data = try? JSONEncoder().encode(raw) { defaults.set(data, forKey: Self.lastUseKey) }
        }
        guard automatic else { return }
        switch outcome {
        case .reset, .openedPage:
            setArmed(false, for: agent)
            notify?(agent, use)
        case .nothingToReset, .noCard, .notExhausted:
            retryAfter[agent] = time.addingTimeInterval(600)
        case .failed, .unconfirmed:
            let n = (failures[agent] ?? 0) + 1
            failures[agent] = n
            retryAfter[agent] = time.addingTimeInterval(QuotaBackoff.delay(base: 300, failures: n, cap: 3600))
            if n == 1 { notify?(agent, use) }
        }
    }

    /// 上一次没收到答复的编号还在有效期内就沿用，否则发新的。先存盘再发请求，中途退出也不会重复用卡。
    private func requestKey(now: Date) -> String {
        if let saved = defaults.dictionary(forKey: Self.pendingKey), let key = saved["key"] as? String,
           let at = saved["at"] as? Date, (0..<Self.pendingLife).contains(now.timeIntervalSince(at)) {
            return key
        }
        let key = UUID().uuidString.lowercased()
        defaults.set(["key": key, "at": now], forKey: Self.pendingKey)
        return key
    }
}
