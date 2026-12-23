import Foundation

// MARK: - Codex：rate_limits 快照 → 读数（对话记录和 app-server 共用）

/// Codex 的额度快照有两种写法：对话记录里是 snake_case（used_percent、window_minutes、resets_at），
/// app-server 返回的是 camelCase（usedPercent、windowDurationMins、resetsAt）。两种都认。
enum CodexRateLimits {
    /// 一个快照（一个 limit_id）里的 primary / secondary 两个窗口。
    /// limit_id 是 "codex"（或没有）的是主额度；别的（比如某个模型单独的额度）用 limit_name 或 limit_id 当范围，免得和主额度撞键。
    static func readings(_ snapshot: [String: Any], fetchedAt: Date, source: String) -> [QuotaReading] {
        let limitID = (snapshot["limit_id"] ?? snapshot["limitId"]) as? String
        let limitName = (snapshot["limit_name"] ?? snapshot["limitName"]) as? String
        var scope: String?
        if let limitID, !limitID.isEmpty, limitID != "codex" {
            scope = (limitName?.isEmpty == false) ? limitName : limitID
        }
        var out: [QuotaReading] = []
        for slot in ["primary", "secondary"] {
            guard let w = snapshot[slot] as? [String: Any],
                  let used = QuotaValue.number(w["used_percent"] ?? w["usedPercent"]) else { continue }
            let minutes = QuotaValue.number(w["window_minutes"] ?? w["windowDurationMins"])
            var reset = QuotaDates.meaningful(QuotaDates.parse(w["resets_at"] ?? w["resetsAt"]))
            // 老版本 Codex 只写「还有多少秒重置」。
            if reset == nil, let secs = QuotaValue.number(w["resets_in_seconds"] ?? w["resetsInSeconds"]), secs >= 0 {
                reset = fetchedAt.addingTimeInterval(secs)
            }
            out.append(QuotaReading(
                agent: .codex,
                windowKey: QuotaNaming.windowKey(name: minutes == nil ? slot : nil, minutes: minutes, scope: scope),
                group: nil,
                remainingPercent: QuotaValue.clampPercent(100 - used),
                resetsAt: reset,
                source: source,
                fetchedAt: fetchedAt))
        }
        return QuotaNaming.uniquified(out)
    }
}

// MARK: - Codex：自己的对话记录 ~/.codex/sessions/**/rollout-*.jsonl

/// Codex 每轮对话后都会往对话记录里写一条 token_count 事件，里面带着那一刻的 rate_limits。
/// 只看最近改过的几个 .jsonl（压缩存档 .jsonl.zst 是关掉的旧会话，不看），每个只读末尾一段，取最新的快照，
/// 用那一行的 timestamp 当数据时间。只读文件，不起进程，不碰 auth.json。
final class CodexSessionLogSource: QuotaSource {
    static let sourceLabel = "Codex 对话记录"
    let name = "Codex 对话记录"
    private(set) var lastProblem: String?

    /// 最多看几个最近改过的文件。
    var maxFiles = 3
    /// 每个文件从末尾读多少：先读小的，找不到再读大的。
    var tailCaps = [64 * 1024, 512 * 1024]

    /// 主额度（limit_id 为 "codex"）的快照键。
    static let mainLimit = "codex"

    /// 最近读到的主额度快照的时间；只读到别的（scoped）额度时为 nil。决定要不要起 app-server 只看它。
    private(set) var newestMain: Date?

    private let sessionsDir: URL
    private var cacheKey: String?
    private var cached: [QuotaReading] = []

    struct Snapshot {
        var limitKey: String
        var timestamp: Date
        var readings: [QuotaReading]
    }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        sessionsDir = CodexPaths.home(home: home, environment: environment).appendingPathComponent("sessions")
    }

    func read(now: Date) -> [QuotaReading] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sessionsDir.path, isDirectory: &isDir), isDir.boolValue else {
            lastProblem = "没有 Codex 对话记录目录"
            newestMain = nil
            return []
        }
        let files = Self.newestRolloutFiles(in: sessionsDir, limit: maxFiles)
        guard !files.isEmpty else {
            lastProblem = "没有 Codex 对话记录"
            newestMain = nil
            return []
        }
        let key = files.map { "\($0.url.path)|\($0.mtime.timeIntervalSince1970)|\($0.size)" }.joined(separator: ";")
        if key == cacheKey { return cached }

        var best: [String: Snapshot] = [:]
        for f in files {
            // 主额度已经找到，而且比这个文件最后一次改动还新：剩下的文件里不可能有更新的主额度，不用再看。
            // 只找到别的（scoped）额度时接着往下找，免得主额度的 5 小时 / 每周窗口被藏起来。
            if let main = best[Self.mainLimit], main.timestamp >= f.mtime { break }
            for s in Self.latestSnapshots(in: f.url, size: f.size, caps: tailCaps) {
                if let cur = best[s.limitKey], cur.timestamp >= s.timestamp { continue }
                best[s.limitKey] = s
            }
        }
        let readings = QuotaNaming.uniquified(best.keys.sorted().flatMap { best[$0]!.readings })
        cacheKey = key
        cached = readings
        newestMain = best[Self.mainLimit]?.timestamp
        lastProblem = readings.isEmpty ? "最近的 Codex 对话记录里没有额度数据" : nil
        return readings
    }

    struct FileInfo {
        var url: URL
        var mtime: Date
        var size: Int
    }

    /// 按修改时间从新到旧排的 rollout-*.jsonl。续上的老会话会写回原来日期的目录，所以要全部看一遍修改时间（只看属性，不读内容）。
    static func newestRolloutFiles(in dir: URL, limit: Int) -> [FileInfo] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var all: [FileInfo] = []
        for case let url as URL in e {
            let n = url.lastPathComponent
            guard n.hasPrefix("rollout-"), n.hasSuffix(".jsonl"),
                  let v = try? url.resourceValues(forKeys: Set(keys)),
                  v.isRegularFile == true, let m = v.contentModificationDate else { continue }
            all.append(FileInfo(url: url, mtime: m, size: v.fileSize ?? 0))
        }
        return Array(all.sorted { $0.mtime > $1.mtime }.prefix(limit))
    }

    /// 从文件末尾读一段，找最新的快照（每个 limit_id 一个）。读不到就再多读一些，最多读到 caps 的最后一档。
    static func latestSnapshots(in url: URL, size: Int, caps: [Int]) -> [Snapshot] {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        for cap in caps {
            let offset = max(0, size - cap)
            do {
                try fh.seek(toOffset: UInt64(offset))
                guard let data = try fh.read(upToCount: size - offset) else { break }
                let found = snapshots(fromJSONLines: data, startsMidLine: offset > 0)
                if !found.isEmpty || offset == 0 { return found }
            } catch {
                return []
            }
        }
        return []
    }

    /// 一段 JSONL 文本 → 每个 limit_id 最新的那个快照。startsMidLine 时丢掉第一行（多半是半行）。
    static func snapshots(fromJSONLines data: Data, startsMidLine: Bool) -> [Snapshot] {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if startsMidLine, !lines.isEmpty { lines.removeFirst() }
        let marker = Data("token_count".utf8)
        var out: [String: Snapshot] = [:]
        for line in lines.reversed() {
            guard line.range(of: marker) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  obj["type"] as? String == "event_msg",
                  let payload = obj["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let limits = payload["rate_limits"] as? [String: Any],
                  let timestamp = QuotaDates.parse(obj["timestamp"]) else { continue }
            // 没有 limit_id（或是空的）也是主额度，和 CodexRateLimits.readings 的判断一样。
            let limitID = limits["limit_id"] as? String
            let limitKey = (limitID?.isEmpty == false) ? limitID! : CodexSessionLogSource.mainLimit
            if out[limitKey] != nil { continue }   // 倒着看，先见到的就是最新的
            let r = CodexRateLimits.readings(limits, fetchedAt: timestamp, source: CodexSessionLogSource.sourceLabel)
            if r.isEmpty { continue }
            out[limitKey] = Snapshot(limitKey: limitKey, timestamp: timestamp, readings: r)
        }
        return Array(out.values)
    }
}

enum CodexPaths {
    /// CODEX_HOME，没设就是 ~/.codex。
    static func home(home: URL, environment: [String: String]) -> URL {
        if let custom = environment["CODEX_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return home.appendingPathComponent(".codex")
    }
}

// MARK: - Codex：定时问一次 codex app-server（Codex 闲着时也保持新鲜）

/// 起一个 `codex app-server`（官方客户端自己的 stdio JSON-RPC），发 initialize → initialized →
/// account/rateLimits/read，拿到回应就关掉。登录由 Codex 自己处理，这里不读也不发 auth.json。
/// 最近的 Codex 主额度数据（对话记录）已经够新就不起进程；超时就杀掉；出错就隔一阵再试，
/// 没登录 / 用 API key 这种等也没用的错连着发生时间隔翻倍（最长 6 小时，成功一次或手动刷新就恢复）。
final class CodexAppServerSource: QuotaSource {
    static let sourceLabel = "Codex app-server"
    let name = "Codex app-server"
    private(set) var lastProblem: String?

    /// 关掉的话（defaults 里 monitor.codexAppServer = false）什么都不做。
    var enabled = true
    var minInterval: TimeInterval = 5 * 60
    /// 出错后等多久再试。没登录 / 用的是 API key 这种等也没用的错连着发生时，从这里开始翻倍。
    var backoff: TimeInterval = 15 * 60
    /// 翻倍的上限。
    var maxBackoff: TimeInterval = 6 * 3600
    /// 整个来回（起进程到拿到回应）最多等多久。
    var timeout: TimeInterval = 15
    /// 别的来源里 Codex 最新数据的时间。
    var newestKnown: Date?
    var networkUp: Bool?
    var stateQueue: DispatchQueue = .main
    var onFinished: (() -> Void)?

    let codexPath: String?
    private let codexHome: URL
    private var lastReadings: [QuotaReading] = []
    /// 上次问到的重置卡；老版本 codex 或服务器没给时为 nil。
    private(set) var card: ResetCard?
    /// 上次问成功的时间。对话记录里没有重置卡，所以对话记录够新时也要隔一阵问一次。
    private(set) var cardCheckedAt: Date?
    private var lastAttempt: Date?
    /// 出错后最早什么时候再问。
    private(set) var notBefore: Date?
    /// notBefore 是不是连续出错的翻倍等待（手动刷新会清掉这种）。
    private var notBeforeIsPersistent = false
    /// 连着几次「没登录 / 用的是 API key」。
    private(set) var persistentFailures = 0
    /// 这个 codex 是老版本：account/rateLimits/read 不收参数（发了会报 serde 的 "invalid type: map, expected unit"）。
    /// 遇到一次就记住，以后都不带参数。
    private(set) var legacyRateLimitParams = false
    private var inFlight = false
    private var forceNext = false
    private let runner = DispatchQueue(label: "IslandPals.Monitor.codex-app-server", qos: .utility)

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        codexHome = CodexPaths.home(home: home, environment: environment)
        let candidates = [
            home.appendingPathComponent(".local/bin/codex").path,
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
        ]
        codexPath = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 用户手动点了刷新：下一次 read 不管 minInterval，连续出错的翻倍等待也清掉。在 stateQueue 上调用。
    func requestSoon() {
        forceNext = true
        persistentFailures = 0
        if notBeforeIsPersistent {
            notBefore = nil
            notBeforeIsPersistent = false
        }
    }

    /// 在 stateQueue 上调用。马上返回手上已有的读数；该问的话在后台起进程，问完调 onFinished。
    func read(now: Date) -> [QuotaReading] {
        let force = forceNext
        forceNext = false
        guard enabled else {
            lastProblem = "已关闭（monitor.codexAppServer）"
            lastReadings = []
            return []
        }
        guard let codexPath else { lastProblem = "没装 codex 命令行"; return [] }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: codexHome.path, isDirectory: &isDir), isDir.boolValue else {
            lastProblem = "没用过 Codex（没有 ~/.codex）"
            return []
        }
        if inFlight { return lastReadings }
        if let notBefore, now < notBefore { return lastReadings }
        if force {
            if let lastAttempt, now.timeIntervalSince(lastAttempt) < 20 { return lastReadings }
        } else {
            if let newestKnown, now.timeIntervalSince(newestKnown) < minInterval - 15 {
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
        let timeout = self.timeout
        let legacy = legacyRateLimitParams
        let hadCards = (card?.count ?? 0) > 0
        let back = stateQueue
        runner.async { [weak self] in
            let (outcome, isLegacy) = Self.queryWithCards(codexPath, timeout: timeout, legacy: legacy, hadCards: hadCards)
            let fetchedAt = Date()
            back.async {
                if isLegacy { self?.legacyRateLimitParams = true }
                self?.finish(outcome, fetchedAt: fetchedAt)
            }
        }
        return lastReadings
    }

    private func finish(_ outcome: QueryOutcome, fetchedAt: Date) {
        inFlight = false
        defer { onFinished?() }
        let anchor = lastAttempt ?? fetchedAt
        switch outcome {
        case .result(let result):
            persistentFailures = 0
            notBeforeIsPersistent = false
            card = Self.resetCard(result)
            cardCheckedAt = fetchedAt
            let r = Self.parse(result, fetchedAt: fetchedAt)
            if r.isEmpty {
                lastProblem = "app-server 的回应里没有额度数据"
                notBefore = anchor.addingTimeInterval(backoff)
                return
            }
            lastProblem = nil
            lastReadings = r
        case .paramsRejected(let why):
            // queryRateLimits 已经不带参数重试过，这里只在直接调用 query 时才会遇到。
            lastProblem = why
            notBefore = anchor.addingTimeInterval(backoff)
            notBeforeIsPersistent = false
        case .failed(let why, let persistent):
            if persistent {
                persistentFailures += 1
                let wait = QuotaBackoff.delay(base: backoff, failures: persistentFailures, cap: maxBackoff)
                lastProblem = why + "（" + QuotaBackoff.text(wait) + "后再试）"
                notBefore = anchor.addingTimeInterval(wait)
                notBeforeIsPersistent = true
            } else {
                lastProblem = why
                notBefore = anchor.addingTimeInterval(backoff)
                notBeforeIsPersistent = false
            }
        }
    }

    /// app-server 报的错是不是「等也没用」的：没登录、登录失效、用的是 API key（读额度要 ChatGPT 登录）。
    /// 实际报错比如 "chatgpt authentication required to read rate limits"。
    static func isPersistentError(_ message: String) -> Bool {
        let m = message.lowercased()
        return ["authentication", "not logged in", "logged out", "log in", "login", "api key", "apikey",
                "unauthorized"].contains { m.contains($0) }
    }

    /// account/rateLimits/read 的 result → 读数。优先用按 limit_id 分好的 rateLimitsByLimitId，没有就用 rateLimits。
    static func parse(_ result: [String: Any], fetchedAt: Date) -> [QuotaReading] {
        var snapshots: [[String: Any]] = []
        if let byID = result["rateLimitsByLimitId"] as? [String: Any], !byID.isEmpty {
            for key in byID.keys.sorted() {
                guard var s = byID[key] as? [String: Any] else { continue }
                if s["limitId"] == nil || s["limitId"] is NSNull { s["limitId"] = key }
                snapshots.append(s)
            }
        } else if let single = result["rateLimits"] as? [String: Any] {
            snapshots.append(single)
        }
        return QuotaNaming.uniquified(snapshots.flatMap {
            CodexRateLimits.readings($0, fetchedAt: fetchedAt, source: sourceLabel)
        })
    }

    // MARK: 重置卡

    /// account/rateLimits/read 的 result → 重置卡。没有这一项（老版本、服务器没给）时为 nil。
    static func resetCard(_ result: [String: Any]) -> ResetCard? {
        guard let summary = result["rateLimitResetCredits"] as? [String: Any],
              let count = QuotaValue.number(summary["availableCount"]) else { return nil }
        let rows = (summary["credits"] as? [[String: Any]] ?? []).filter { ($0["status"] as? String) == "available" }
        return ResetCard(count: max(0, Int(count)),
                         expiresAt: rows.compactMap { QuotaDates.meaningful(QuotaDates.parse($0["expiresAt"])) }.min())
    }

    /// 平时不查明细（到期时间要服务器另查一次）；账号里有卡时才带上明细。
    static func queryWithCards(_ path: String, timeout: TimeInterval, legacy: Bool, hadCards: Bool) -> (QueryOutcome, legacy: Bool) {
        let first = queryRateLimits(path, timeout: timeout, legacy: legacy, cardDetails: hadCards)
        guard !hadCards, !first.legacy, case .result(let r) = first.0, (resetCard(r)?.count ?? 0) > 0 else { return first }
        let second = queryRateLimits(path, timeout: timeout, legacy: false, cardDetails: true)
        if case .result = second.0 { return second }
        return first
    }

    /// 用掉一张卡，额度马上回满，不能撤回。先现问一次确认有卡（自动使用时还要确认额度真的用完了），再发使用请求。
    /// key 是这次使用的编号：没收到答复时拿同一个编号再试，服务器不会重复扣卡。会阻塞，只在后台队列上调用。
    static func redeem(_ path: String, timeout: TimeInterval, key: String, onlyIfExhausted: Bool) -> ResetCardOutcome {
        guard case .result(let current) = queryRateLimits(path, timeout: timeout, legacy: false).0 else { return .failed }
        guard let card = resetCard(current), card.count > 0 else { return .noCard }
        let now = Date()
        if onlyIfExhausted, !ResetCardRule.isExhausted(.codex, parse(current, fetchedAt: now), now: now) { return .notExhausted }
        switch request(path, method: "account/rateLimitResetCredit/consume", params: ["idempotencyKey": key], timeout: timeout) {
        case .result(let r):
            switch r["outcome"] as? String {
            case "reset", "alreadyRedeemed": return .reset
            case "nothingToReset": return .nothingToReset
            case "noCredit": return .noCard
            default: return .unconfirmed
            }
        case .failed, .paramsRejected:
            // 请求已经发出去了，报错或超时都说不准服务器做没做。
            return .unconfirmed
        }
    }

    /// 在后台用一张卡，结果回到 stateQueue。用成功后下一次 read 马上重新问额度。
    func redeem(key: String, onlyIfExhausted: Bool, done: @escaping (ResetCardOutcome) -> Void) {
        guard enabled, networkUp != false, let codexPath else { done(.failed); return }
        let timeout = self.timeout
        let back = stateQueue
        runner.async { [weak self] in
            let outcome = Self.redeem(codexPath, timeout: timeout, key: key, onlyIfExhausted: onlyIfExhausted)
            back.async {
                if let self, outcome != .failed {
                    self.requestSoon()
                    self.lastAttempt = nil
                }
                done(outcome)
            }
        }
    }

    // MARK: 问 app-server

    enum QueryOutcome {
        case result([String: Any])
        /// persistent：等也没用的错（没登录 / API key），间隔按 2 的倍数拉长。
        case failed(String, persistent: Bool)
        /// 老版本 codex 不收 account/rateLimits/read 的参数（只在带参数问时出现）。
        case paramsRejected(String)
    }

    /// serde 拒绝参数时的报错，比如 "Invalid request: invalid type: map, expected unit"。
    /// 按报错文字判断，不按错误码：没登录之类的错也可能是 -32600。
    static func isRejectedParams(_ message: String) -> Bool {
        let m = message.lowercased()
        return m.contains("invalid type") || m.contains("expected unit")
    }

    /// 问一次额度。新版本带上 excludeResetCreditDetails；老版本不收参数时马上不带参数再问一次。
    /// legacy：已经知道是老版本，直接不带参数。返回结果，和问完之后是不是确定是老版本。
    /// cardDetails：要不要连重置卡的到期时间一起查。
    static func queryRateLimits(_ path: String, timeout: TimeInterval, legacy: Bool,
                                cardDetails: Bool = false) -> (QueryOutcome, legacy: Bool) {
        if legacy { return (query(path, timeout: timeout, withParams: false), true) }
        let first = query(path, timeout: timeout, withParams: true, cardDetails: cardDetails)
        guard case .paramsRejected = first else { return (first, false) }
        return (query(path, timeout: timeout, withParams: false), true)
    }

    /// 线程间传一行回应用。
    private final class Box {
        private let lock = NSLock()
        private var value: [String: Any]?
        func set(_ v: [String: Any]) { lock.lock(); value = v; lock.unlock() }
        func get() -> [String: Any]? { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// 起 codex 时用的 PATH。npm 装的 codex 是 `#!/usr/bin/env node` 脚本，从访达打开的 App 只有 launchd 那条很短的 PATH，
    /// 找不到 node。按顺序：codex 所在的文件夹、它（符号链接）最终指向的文件所在的文件夹、Homebrew 的两个文件夹、系统文件夹。
    /// 只要绝对路径，不要 "."、空项和相对路径，重复的去掉。
    static func searchPath(forCodexAt path: String) -> String {
        var dirs: [String] = []
        func add(_ dir: String) {
            guard dir.hasPrefix("/"), !dir.contains(":"), !dirs.contains(dir) else { return }
            dirs.append(dir)
        }
        let url = URL(fileURLWithPath: path)
        add(url.deletingLastPathComponent().path)
        add(url.resolvingSymlinksInPath().deletingLastPathComponent().path)
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"] { add(dir) }
        return dirs.joined(separator: ":")
    }

    /// excludeResetCreditDetails 是 account/rateLimits/read 自己的参数（GetAccountRateLimitsParams：后台轮询时
    /// 不另查重置券明细，张数照样会给），不是 initialize 的 capabilities。
    /// 老版本 codex 的这个请求不收参数：withParams = false 时整个 params 都不发。
    static func query(_ path: String, timeout: TimeInterval, withParams: Bool = true, cardDetails: Bool = false) -> QueryOutcome {
        request(path, method: "account/rateLimits/read",
                params: withParams ? ["excludeResetCreditDetails": !cardDetails] : nil, timeout: timeout)
    }

    /// 起 `codex app-server`，按顺序发三条消息，等 id 为 2 的回应。stdin 要一直开着到拿到回应为止
    /// （一关 stdin 它就退出，没做完的请求也不回了）。拿到后关 stdin，它自己退；不退就 terminate，再不退就 SIGKILL。
    static func request(_ path: String, method: String, params: [String: Any]?, timeout: TimeInterval) -> QueryOutcome {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["app-server"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath(forCodexAt: path)
        env["BROWSER"] = "/usr/bin/false"
        env["NO_COLOR"] = "1"
        p.environment = env
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        // 它要是先退了，往管道里写不能把我们自己的进程用 SIGPIPE 带走。
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { return .failed("codex 起不来", persistent: false) }

        let box = Box()
        let got = DispatchSemaphore(value: 0)
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            var buffer = Data()
            defer { got.signal() }
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { return }          // 对方关了输出
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex..<nl])
                    buffer = Data(buffer[buffer.index(after: nl)...])
                    guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    if let id = obj["id"] as? NSNumber, id.intValue == 2 { box.set(obj); return }
                    if let id = obj["id"] as? String, id == "2" { box.set(obj); return }
                }
                if buffer.count > 4 * 1024 * 1024 { return }   // 一行大得离谱：不要了
            }
        }

        // initialize 只带必填的 clientInfo。
        var call: [String: Any] = ["id": 2, "method": method]
        if let params { call["params"] = params }
        let messages: [[String: Any]] = [
            ["id": 1, "method": "initialize",
             "params": ["clientInfo": ["name": "quotaisland", "title": "QuotaIsland", "version": "1"]]],
            ["method": "initialized"],
            call,
        ]
        var payload = Data()
        for m in messages {
            if let d = try? JSONSerialization.data(withJSONObject: m, options: [.withoutEscapingSlashes, .sortedKeys]) {
                payload.append(d)
                payload.append(0x0A)
            }
        }
        let writeOK = payload.withUnsafeBytes { raw -> Bool in
            var off = 0
            let fd = input.fileHandleForWriting.fileDescriptor
            while off < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: off), raw.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }

        let timedOut = writeOK ? got.wait(timeout: .now() + timeout) == .timedOut : false
        try? input.fileHandleForWriting.close()
        var endedByUs = false
        if exited.wait(timeout: .now() + 2) == .timedOut {
            endedByUs = true
            p.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(p.processIdentifier, SIGKILL) }
        }

        if timedOut { return .failed("codex app-server \(Int(timeout)) 秒内没回应，已结束它", persistent: false) }
        guard let response = box.get() else {
            // 没回应就自己退了：多半是 npm 装的 codex 找不到 node（/usr/bin/env 退出码 127）。
            // 只在它自己退出时读退出码（被我们结束的不读）。
            if !endedByUs, p.terminationReason == .exit {
                let code = p.terminationStatus
                return .failed(code == 127 ? "codex 起不来（可能找不到 node）" : "codex 起不来（退出码 \(code)）", persistent: false)
            }
            return .failed(writeOK ? "codex app-server 没给回应" : "codex app-server 提前退出了", persistent: false)
        }
        if let err = response["error"] as? [String: Any] {
            let message = err["message"] as? String ?? ""
            let msg = message.isEmpty ? "" : "：" + message.prefix(80)
            if params != nil, isRejectedParams(message) { return .paramsRejected("codex app-server 不收参数" + msg) }
            return .failed("codex app-server 报错" + msg, persistent: isPersistentError(message))
        }
        guard let result = response["result"] as? [String: Any] else {
            return .failed("codex app-server 的回应认不出", persistent: false)
        }
        return .result(result)
    }
}
