import Foundation
import Security

// MARK: - Claude：用 Claude Code 自己存的登录，直接问官方用量接口

/// Claude Code 登录后把 OAuth 登录存在钥匙串的「Claude Code-credentials」里（它自己就是用 /usr/bin/security 存的，
/// 所以用同一个 security 命令读不会弹钥匙串授权框）。这里只读、只拿 accessToken 和 expiresAt，
/// 只发给 https://api.anthropic.com/api/oauth/usage（GET，不跟随跳转）。
/// - 不自己续期（refresh token 会轮换，替它续可能把 Claude Code 登出）。令牌过期时请官方 `claude` 命令行自己续：
///   跑一次 `claude -p /cost`（本地命令，不调模型、不花额度），Claude Code 启动时用它自己的 refresh token 续好、
///   写回钥匙串，这里再读一次。CodexBar 也是让 claude 自己续（它跑 /status）。见 ClaudeCLILogin。
///   自动续失败时间隔从 10 分钟起每次翻倍，最长 6 小时；手动刷新马上再试。
/// - 不写钥匙串，不记日志，不打印，不存盘；每次要用时现读，用完就丢。
/// - 默认钥匙串锁着时这一轮不读（不起 security，免得弹解锁框）。
/// - 读钥匙串超时（多半是弹了授权框）或被拒绝 / 取消（security 退出码不是 0 也不是 44）就停用，
///   并记在 UserDefaults 里，重启 App 也不再读；只有手动刷新才清掉、再试一次。
/// - 登录被拒（401/403）或服务器出错（5xx）连着发生时，等待时间每次翻倍，最长 6 小时；成功一次或手动刷新就恢复。
/// - 返回的数据和 ~/.claude.json 缓存里的 utilization 同一个格式，用 ClaudeUsageParser 解析。
final class ClaudeOAuthUsageSource: QuotaSource {
    static let sourceLabel = "Claude 官方接口"
    static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let keychainService = "Claude Code-credentials"

    let name = "Claude 官方接口"
    private(set) var lastProblem: String?

    /// 读钥匙串的结果。token 只在内存里过一下。
    enum Credentials {
        case token(String)
        case expired
        case missing(String)
        /// security 命令超时没回：多半弹了钥匙串授权框。
        case prompted
        /// security 返回 0 和 44 以外的错误（128 点了取消、51 被拒绝…）：和 prompted 一样停用。
        case refused(Int32)
        /// 默认钥匙串锁着：这一轮不读，没起 security。
        case locked
    }

    /// 接口的回应：status 为 nil 表示连不上；retryAfter 是 Retry-After 头（秒）。
    struct Response {
        var status: Int?
        var body: Data?
        var retryAfter: TimeInterval?
    }

    /// 关掉的话（defaults 里 monitor.claudeLive = false）什么都不做。
    var enabled = true
    /// 两次请求之间至少隔多久。
    var minInterval: TimeInterval = 120
    /// 出错（429、5xx、连不上、登录被拒）后等多久再试。登录被拒和 5xx 连着发生时从这里开始翻倍。
    var backoff: TimeInterval = 10 * 60
    /// 翻倍的上限。
    var maxBackoff: TimeInterval = 6 * 3600
    /// 记「钥匙串被拒绝」的地方（测试时换成单独的一份）。
    var defaults: UserDefaults = .standard
    static let keychainRefusedKey = "monitor.claudeKeychainRefused"
    /// 钥匙串里没有 Claude Code 的登录时，多久再看一次。
    var missingRetry: TimeInterval = 30 * 60
    /// 别的来源（~/.claude.json 缓存、cross-ai）里 Claude 最新数据的时间。比 minInterval 还新就不用问。
    var newestKnown: Date?
    /// nil 表示还不知道网络通不通，先不问。
    var networkUp: Bool?
    var stateQueue: DispatchQueue = .main
    /// 请求结束、结果存好之后（在 stateQueue 上）调用。
    var onFinished: (() -> Void)?

    /// 测试时可以换掉：读登录、发请求。默认读钥匙串、走 URLSession。
    var readCredentials: (Date) -> Credentials = ClaudeOAuthUsageSource.keychainCredentials
    var fetch: (URLRequest, @escaping (Response) -> Void) -> Void = ClaudeOAuthUsageSource.urlSessionFetch
    /// 令牌过期时请 claude 命令行自己续。返回 nil 表示跑完了，否则是没续成的原因。在后台队列上调用。
    var renewLogin: () -> String? = ClaudeCLILogin.renew
    /// 自动续登录失败后，下一次自动续至少等多久；连着失败时从这里开始翻倍（最长 maxBackoff）。
    var renewBackoff: TimeInterval = 10 * 60
    /// 上次请 claude 续登录的时间、连着失败了几次。
    private var lastRenew: Date?
    private(set) var renewFailures = 0

    private var lastReadings: [QuotaReading] = []
    private var lastAttempt: Date?
    /// 出错后最早什么时候再问。
    private(set) var notBefore: Date?
    /// notBefore 是不是连续出错的翻倍等待（手动刷新会清掉这种）。
    private var notBeforeIsPersistent = false
    /// 连着几次登录被拒（401/403）或服务器出错（5xx）。
    private(set) var persistentFailures = 0
    private var inFlight = false
    private var forceNext = false
    /// 读钥匙串弹了框或被拒绝：不再读，直到手动刷新。
    private var stopped = false
    private let runner = DispatchQueue(label: "IslandPals.Monitor.claude-api", qos: .utility)

    init() {}

    /// 用户手动点了刷新：下一次 read 不管 minInterval；之前钥匙串被拒绝的记录、连续出错的翻倍等待都清掉，再试一次
    /// （429 和连不上的等待照旧）。在 stateQueue 上调用。
    func requestSoon() {
        forceNext = true
        if stopped || defaults.bool(forKey: Self.keychainRefusedKey) {
            defaults.removeObject(forKey: Self.keychainRefusedKey)
            stopped = false
        }
        persistentFailures = 0
        renewFailures = 0
        if notBeforeIsPersistent {
            notBefore = nil
            notBeforeIsPersistent = false
        }
    }

    /// 在 stateQueue 上调用。马上返回手上已有的读数；该问的话在后台问，问完调 onFinished。
    func read(now: Date) -> [QuotaReading] {
        let force = forceNext
        forceNext = false
        guard enabled else {
            lastProblem = "已关闭（monitor.claudeLive）"
            lastReadings = []
            return []
        }
        if !stopped, defaults.bool(forKey: Self.keychainRefusedKey) {
            // 上次运行时钥匙串拒绝过：重启后也不再读，免得又弹框。
            stopped = true
            lastProblem = "之前读钥匙串被拒绝或要点允许，不再读（点「刷新额度」再试）"
        }
        if stopped || inFlight { return lastReadings }
        if let notBefore, now < notBefore { return lastReadings }
        if force {
            if let lastAttempt, now.timeIntervalSince(lastAttempt) < 20 { return lastReadings }
        } else {
            if let newestKnown, now.timeIntervalSince(newestKnown) < minInterval - 15 {
                // Claude Code 自己刚问过：数据是新的，以前留下的提示（比如令牌过期）不用再挂着。
                lastProblem = nil
                return lastReadings
            }
            if let lastAttempt, now.timeIntervalSince(lastAttempt) < minInterval - 15 { return lastReadings }
        }
        guard networkUp == true else {
            lastProblem = networkUp == nil ? "还不知道网络通不通，先不问" : "网络没通，先不问"
            return lastReadings
        }
        lastAttempt = now
        inFlight = true
        // 令牌过期时能不能请 claude 续：手动刷新随时可以；自动的话上次续失败后要等够（成功过就不用等）。
        let mayRenew = force || renewFailures == 0
            || lastRenew.map { now.timeIntervalSince($0) >= QuotaBackoff.delay(base: renewBackoff, failures: renewFailures, cap: maxBackoff) } ?? true
        let readCredentials = self.readCredentials
        let fetch = self.fetch
        let renewLogin = self.renewLogin
        let back = stateQueue
        runner.async { [weak self] in
            var credentials = readCredentials(Date())
            // nil：这次没请 claude 续；.some(nil)：续好了；.some(原因)：没续成。
            var renewal: String?? = nil
            if case .expired = credentials, mayRenew {
                renewal = .some(renewLogin())
                credentials = readCredentials(Date())
            }
            if let renewal { back.async { self?.noteRenewal(renewal, credentials: credentials, at: now) } }
            switch credentials {
            case .token(let token):
                let request = Self.makeRequest(token: token)
                fetch(request) { response in
                    let fetchedAt = Date()
                    back.async { self?.finish(response, fetchedAt: fetchedAt) }
                }
            case let other:
                back.async { self?.finishWithoutRequest(other) }
            }
        }
        return lastReadings
    }

    /// 记下请 claude 续登录的结果。续完钥匙串里还是过期的，也算没续成。
    private func noteRenewal(_ problem: String?, credentials: Credentials, at time: Date) {
        lastRenew = time
        if problem == nil, case .token = credentials {
            renewFailures = 0
            renewProblem = nil
        } else {
            renewFailures += 1
            renewProblem = problem ?? "claude 跑完了，钥匙串里的登录还是过期的"
        }
    }

    /// 最近一次请 claude 续登录没成的原因。
    private var renewProblem: String?

    private func finishWithoutRequest(_ credentials: Credentials) {
        inFlight = false
        defer { onFinished?() }
        let anchor = lastAttempt ?? Date()
        switch credentials {
        case .token:
            break
        case .expired:
            // 没续成就等下一轮：自动续按翻倍的间隔再试；用户自己跑 claude 续上了，下一轮读钥匙串就能用。
            if let renewProblem {
                let wait = QuotaBackoff.delay(base: renewBackoff, failures: renewFailures, cap: maxBackoff)
                lastProblem = "Claude Code 的登录已过期，请 claude 续没成（\(renewProblem)），\(QuotaBackoff.text(wait))后再试"
            } else {
                lastProblem = "Claude Code 的登录已过期，等下一轮请 claude 续"
            }
        case .missing(let why):
            lastProblem = why
            notBefore = anchor.addingTimeInterval(missingRetry)
        case .prompted:
            lastProblem = "读钥匙串要用户点允许，不再读（点「刷新额度」再试）"
            stopKeychain()
        case .refused(let code):
            lastProblem = "读钥匙串被拒绝（\(code)），不再读（点「刷新额度」再试）"
            stopKeychain()
        case .locked:
            // 不起进程，等下一轮（minInterval 后）再看。
            lastProblem = "钥匙串锁着，这一轮不读"
        }
    }

    /// 停用并记下来：重启 App 也不再读，只有手动刷新清掉。
    private func stopKeychain() {
        stopped = true
        defaults.set(true, forKey: Self.keychainRefusedKey)
    }

    /// 普通出错：等 backoff。
    private func wait(_ problem: String, from anchor: Date, for seconds: TimeInterval) {
        lastProblem = problem
        notBefore = anchor.addingTimeInterval(seconds)
        notBeforeIsPersistent = false
    }

    /// 等也没用的错（登录被拒、服务器出错）连着发生：backoff × 2^(次数−1)，最长 maxBackoff。
    private func failPersistently(_ problem: String, from anchor: Date) {
        persistentFailures += 1
        let wait = QuotaBackoff.delay(base: backoff, failures: persistentFailures, cap: maxBackoff)
        lastProblem = problem + "，" + QuotaBackoff.text(wait) + "后再问"
        notBefore = anchor.addingTimeInterval(wait)
        notBeforeIsPersistent = true
    }

    private func finish(_ response: Response, fetchedAt: Date) {
        inFlight = false
        defer { onFinished?() }
        // 出错后的等待从这次开始问的时候算。
        let anchor = lastAttempt ?? fetchedAt
        guard let status = response.status else {
            wait("连不上 api.anthropic.com", from: anchor, for: backoff)
            return
        }
        switch status {
        case 200:
            persistentFailures = 0
            guard let body = response.body,
                  let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                wait("接口返回的内容认不出", from: anchor, for: backoff)
                return
            }
            let r = ClaudeUsageParser.parse(obj, fetchedAt: fetchedAt, source: Self.sourceLabel)
            if r.isEmpty {
                lastProblem = "接口返回里没有额度数据"
                return
            }
            lastProblem = nil
            lastReadings = r
        case 401, 403:
            failPersistently("接口不认这个登录（\(status)），等 Claude Code 自己续上", from: anchor)
        case 429:
            let w = min(3600, max(backoff, response.retryAfter ?? 0))
            wait("接口限流（429），\(Int(w / 60)) 分钟后再问", from: anchor, for: w)
        case 500...599:
            failPersistently("接口出错（\(status)）", from: anchor)
        default:
            wait("接口出错（\(status)）", from: anchor, for: backoff)
        }
    }

    // MARK: 钥匙串

    /// 用 /usr/bin/security 读 Claude Code 存的登录（和 Claude Code 自己存的方式一样，不会弹框）。
    /// 输出里也有 refresh token：只在这里解析，马上丢掉，不用它。
    static func keychainCredentials(now: Date) -> Credentials {
        credentials(now: now, keychainLocked: defaultKeychainLocked) {
            ProcessRunner.run("/usr/bin/security", args: ["find-generic-password", "-s", keychainService, "-w"], timeout: 10)
        }
    }

    /// 钥匙串锁着就不起 security（它会弹解锁框）。退出码：0 读到；44 没有这一项（没装或没登录 Claude Code）；
    /// 别的（128 点了取消、51 被拒绝…）都当被拒绝。测试时换掉两个参数。
    static func credentials(now: Date, keychainLocked: () -> Bool,
                            runSecurity: () -> ProcessRunner.Result?) -> Credentials {
        if keychainLocked() { return .locked }
        guard let r = runSecurity() else { return .missing("跑不了 /usr/bin/security") }
        if r.timedOut { return .prompted }
        switch r.status {
        case 0: return parseCredentials(r.output, now: now)
        case 44: return .missing("钥匙串里没有 Claude Code 的登录")
        default: return .refused(r.status)
        }
    }

    /// 默认钥匙串（通常是「登录」钥匙串）是不是锁着。只看状态，不会弹框；看不出来时当没锁（交给 security）。
    static func defaultKeychainLocked() -> Bool {
        var keychain: SecKeychain?
        guard SecKeychainCopyDefault(&keychain) == errSecSuccess, let keychain else { return false }
        var status: SecKeychainStatus = 0
        guard SecKeychainGetStatus(keychain, &status) == errSecSuccess else { return false }
        return status & SecKeychainStatus(kSecUnlockStateStatus) == 0
    }

    /// 只取 claudeAiOauth.accessToken 和 expiresAt（毫秒）。离过期不到 1 分钟也当过期。
    static func parseCredentials(_ data: Data, now: Date) -> Credentials {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = obj["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else {
            return .missing("钥匙串里的 Claude Code 登录认不出")
        }
        if let expires = QuotaDates.parse(oauth["expiresAt"]), expires.timeIntervalSince(now) < 60 {
            return .expired
        }
        return .token(token)
    }

    // MARK: 请求

    static func makeRequest(token: String) -> URLRequest {
        var r = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        r.httpMethod = "GET"
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        r.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("QuotaIsland", forHTTPHeaderField: "User-Agent")
        return r
    }

    /// 不跟随跳转：带着令牌的请求只能到 api.anthropic.com。
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// 不存 cookie、不缓存、不存凭据。
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 30
        c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func urlSessionFetch(_ request: URLRequest, _ done: @escaping (Response) -> Void) {
        session.dataTask(with: request) { data, response, error in
            guard error == nil, let http = response as? HTTPURLResponse else {
                done(Response(status: nil, body: nil, retryAfter: nil))
                return
            }
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            done(Response(status: http.statusCode, body: data, retryAfter: retryAfter))
        }.resume()
    }
}

/// 连续出错时的等待：base × 2^(failures−1)，最长 cap。Claude 接口和 Codex app-server 共用。
enum QuotaBackoff {
    static func delay(base: TimeInterval, failures: Int, cap: TimeInterval) -> TimeInterval {
        min(cap, base * pow(2, Double(min(max(failures - 1, 0), 30))))
    }

    /// 「25 分钟」「6 小时」这样的说法。
    static func text(_ seconds: TimeInterval) -> String {
        seconds >= 2 * 3600 ? "\(Int((seconds / 3600).rounded())) 小时" : "\(Int((seconds / 60).rounded())) 分钟"
    }
}

// MARK: - 请官方 claude 命令行自己续登录

/// Claude Code 的访问令牌大约 8 小时过期。只用桌面版 Claude（Code 标签页）时，钥匙串里命令行那份登录不会被续，
/// 岛就一直拿不到新数据。这里跑一次 `claude -p /cost`：
/// - /cost 是本地命令，不调模型、不花额度（输出 JSON 里 num_turns 是 0）；Claude Code 启动时自己检查令牌，
///   过期了就用它自己的 refresh token 续好、写回钥匙串（续期、轮换、加锁都是它自己的逻辑，App 不碰 refresh token）。
/// - 不让这次运行留下痕迹：关掉钩子（不会在岛上、cross-ai 里冒出一个假会话），不存对话，不连 MCP 服务器，
///   不自动更新；在家目录里跑（Claude Code 早就认识这个目录，不会新建项目记录）。
/// - 保险：万一哪个版本把 /cost 当成提问发给了模型，就用最便宜的模型，并且之后不再自动跑。
enum ClaudeCLILogin {
    static let args = ["-p", "/cost", "--output-format", "json", "--no-session-persistence",
                       "--strict-mcp-config", "--model", "haiku",
                       "--settings", #"{"disableAllHooks":true}"#]

    /// 发现 /cost 调了模型以后不再跑（重启 App 前有效）。
    private static var calledModel = false
    private static let lock = NSLock()

    /// 官方安装器、旧版本地安装、Homebrew、npm 全局。
    static func locate(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let candidates = [
            home.appendingPathComponent(".local/bin/claude").path,
            home.appendingPathComponent(".claude/local/claude").path,
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            home.appendingPathComponent(".npm-global/bin/claude").path,
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 返回 nil 表示跑完了（是否续上要再读钥匙串才知道），否则是原因。会阻塞几秒，只在后台队列上调用。
    static func renew() -> String? {
        lock.lock(); let stop = calledModel; lock.unlock()
        if stop { return "上次 claude -p /cost 调了模型，已停用自动续登录" }
        guard let path = locate() else { return "没找到 claude 命令行" }
        let home = FileManager.default.homeDirectoryForCurrentUser
        // 去掉别的客户端可能留下的 CLAUDE_* / ANTHROPIC_* 变量，免得被当成子会话或者连到别的服务上。
        guard let r = ProcessRunner.run(path, args: args,
                                        extraEnv: ["DISABLE_AUTOUPDATER": "1",
                                                   "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"],
                                        dropEnvPrefixes: ["CLAUDE", "ANTHROPIC_"], cwd: home, timeout: 45) else {
            return "claude 起不来"
        }
        if r.timedOut { return "claude 45 秒没跑完" }
        let obj = try? JSONSerialization.jsonObject(with: r.output) as? [String: Any]
        if let turns = obj.flatMap({ QuotaValue.number($0["num_turns"]) }), turns > 0 {
            lock.lock(); calledModel = true; lock.unlock()
            return "claude -p /cost 调了模型，已停用自动续登录"
        }
        if r.status != 0 { return "claude 退出码 \(r.status)" }
        return nil
    }
}
