import Foundation

/// 一个额度来源。read() 在后台队列上调用，只读文件、跑只读命令或发只读请求，不改任何东西；
/// 要联网或起进程的来源在自己的队列上做，read() 马上返回手上已有的读数。
protocol QuotaSource: AnyObject {
    var name: String { get }
    func read(now: Date) -> [QuotaReading]
    /// 最近一次读失败的原因（给调试输出看），没问题时为 nil。
    var lastProblem: String? { get }
}

// MARK: - 小工具

enum JSONFile {
    /// 读 JSON 文件。别的进程可能正在原子替换它，解析失败就稍等再试一次。
    static func load(_ url: URL, retries: Int = 2) -> Any? {
        for attempt in 0...retries {
            if let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                return obj
            }
            if attempt < retries { usleep(150_000) }
        }
        return nil
    }

    static func mtime(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}

/// 只在文件改过时才重新解析；没改就返回上次的结果。
final class MtimeCache<Value> {
    private var lastMtime: Date?
    private var lastValue: Value?

    func value(for url: URL, parse: () -> Value?) -> Value? {
        let m = JSONFile.mtime(url)
        if let m, m == lastMtime, let v = lastValue { return v }
        let v = parse()
        if v != nil { lastMtime = m; lastValue = v }
        return v ?? lastValue
    }
}

/// 几个来源共用的取数小工具。
enum QuotaValue {
    static func number(_ any: Any?) -> Double? {
        switch any {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    static func clampPercent(_ v: Double) -> Double { min(100, max(0, v)) }
}

private func number(_ any: Any?) -> Double? { QuotaValue.number(any) }
private func clampPercent(_ v: Double) -> Double { QuotaValue.clampPercent(v) }

/// 跑一个只读命令，带超时：stdin 接 /dev/null，stderr 丢掉，stdout 边跑边读（防止管道塞满）。
/// 超时先 terminate，3 秒还不退就 SIGKILL。启动失败返回 nil。
enum ProcessRunner {
    struct Result {
        var status: Int32
        var output: Data
        var timedOut: Bool
    }

    /// - dropEnvPrefixes: 从继承来的环境变量里去掉以这些开头的（比如别的客户端留下的 CLAUDE_、ANTHROPIC_）。
    /// - cwd: 在哪个文件夹里跑；nil 表示不指定。
    static func run(_ path: String, args: [String], extraEnv: [String: String] = [:],
                    dropEnvPrefixes: [String] = [], cwd: URL? = nil, timeout: TimeInterval) -> Result? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        for k in env.keys where dropEnvPrefixes.contains(where: { k.hasPrefix($0) }) { env[k] = nil }
        for (k, v) in extraEnv { env[k] = v }
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return nil }

        var collected = Data()
        let reader = DispatchQueue(label: "IslandPals.Monitor.process-read")
        let readDone = DispatchSemaphore(value: 0)
        reader.async {
            collected = out.fileHandleForReading.readDataToEndOfFile()
            readDone.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            if done.wait(timeout: .now() + 3) == .timedOut { kill(p.processIdentifier, SIGKILL) }
            _ = readDone.wait(timeout: .now() + 2)
            return Result(status: -1, output: Data(), timedOut: true)
        }
        // 进程退了但输出还没读完（比如有子进程还拿着管道）：不碰 collected，免得和读线程抢。
        guard readDone.wait(timeout: .now() + 5) == .success else {
            return Result(status: p.terminationStatus, output: Data(), timedOut: false)
        }
        return Result(status: p.terminationStatus, output: collected, timedOut: false)
    }
}

// MARK: - Claude：Claude Code 自己缓存在 ~/.claude.json 里的官方额度

/// Claude Code 每次成功请求 /api/oauth/usage 后，会把结果写进 ~/.claude.json 的 cachedUsageUtilization。
/// 桌面版 Code 标签页里跑的 Claude Code 也会写，所以不需要状态栏，也不需要 CodexBar。
/// 这是 Claude Code 的内部缓存，格式可能会变：认不出就返回空，交给后备来源。
/// 只读这一个键，账号相关的字段一概不碰。
final class ClaudeUsageCacheSource: QuotaSource {
    let name = "Claude Code 缓存"
    private(set) var lastProblem: String?
    private let url: URL
    private let cache = MtimeCache<[QuotaReading]>()

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        url = home.appendingPathComponent(".claude.json")
    }

    func read(now: Date) -> [QuotaReading] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            lastProblem = "没有 ~/.claude.json"
            return []
        }
        let readings = cache.value(for: url) { () -> [QuotaReading]? in
            guard let root = JSONFile.load(url) as? [String: Any] else { return nil }
            return Self.parse(root)
        } ?? []
        lastProblem = readings.isEmpty ? "~/.claude.json 里没有可用的额度缓存" : nil
        return readings
    }

    static func parse(_ root: [String: Any]) -> [QuotaReading]? {
        guard let cached = root["cachedUsageUtilization"] as? [String: Any],
              let util = cached["utilization"] as? [String: Any] else { return [] }
        guard let fetchedAt = QuotaDates.parse(cached["fetchedAtMs"]) else { return [] }
        return ClaudeUsageParser.parse(util, fetchedAt: fetchedAt, source: "Claude Code 缓存")
    }
}

/// Claude 的用量对象（/api/oauth/usage 的返回，也就是 ~/.claude.json 里缓存的 utilization）→ 读数。
/// 缓存来源和官方接口来源共用这一份。
enum ClaudeUsageParser {
    static func parse(_ util: [String: Any], fetchedAt: Date, source: String) -> [QuotaReading] {
        var out: [QuotaReading] = []

        // 新格式：limits 数组，带模型范围（比如只算 Fable 的每周额度）。
        if let limits = util["limits"] as? [[String: Any]], !limits.isEmpty {
            for l in limits {
                guard let used = number(l["percent_precise"]) ?? number(l["percent"]) else { continue }
                let kind = (l["kind"] as? String ?? "").lowercased()
                let group = (l["group"] as? String)
                // 范围可能是某个模型，也可能是某个界面 (surface)；都没有名字的「scoped」限额也不能和总的撞键。
                var scopeName: String?
                if let scope = l["scope"] as? [String: Any] {
                    let model = scope["model"] as? [String: Any]
                    let surface = scope["surface"] as? [String: Any]
                    scopeName = (model?["display_name"] as? String) ?? (model?["id"] as? String)
                        ?? (surface?["display_name"] as? String)
                }
                if (scopeName ?? "").trimmingCharacters(in: .whitespaces).isEmpty, kind.contains("scoped") {
                    scopeName = kind
                }
                let windowName: String
                if kind.contains("session") || kind.contains("five") || group == "session" || group == "5h" {
                    windowName = "5h"
                } else if kind.contains("week") || group == "weekly" {
                    windowName = "weekly"
                } else if kind.contains("month") {
                    windowName = "30d"
                } else {
                    windowName = group ?? kind
                }
                out.append(QuotaReading(
                    agent: .claude,
                    windowKey: QuotaNaming.windowKey(name: windowName, minutes: nil, scope: scopeName),
                    group: nil,
                    remainingPercent: clampPercent(100 - used),
                    resetsAt: QuotaDates.parse(l["resets_at"]),
                    source: source,
                    fetchedAt: fetchedAt))
            }
        }

        // 旧格式 / 补充：five_hour、seven_day、seven_day_opus、seven_day_sonnet。
        let named: [(String, String, String?)] = [
            ("five_hour", "5h", nil),
            ("seven_day", "weekly", nil),
            ("seven_day_opus", "weekly", "Opus"),
            ("seven_day_sonnet", "weekly", "Sonnet"),
        ]
        for (key, window, scope) in named {
            guard let w = util[key] as? [String: Any],
                  let used = number(w["utilization_precise"]) ?? number(w["utilization"]) else { continue }
            let wk = QuotaNaming.windowKey(name: window, minutes: nil, scope: scope)
            if out.contains(where: { $0.windowKey == wk }) { continue }
            out.append(QuotaReading(agent: .claude, windowKey: wk, group: nil,
                                    remainingPercent: clampPercent(100 - used),
                                    resetsAt: QuotaDates.parse(w["resets_at"]),
                                    source: source, fetchedAt: fetchedAt))
        }
        return QuotaNaming.uniquified(out)
    }
}

// MARK: - cross-ai 缓存：~/AI-Shared/quota/{claude,codex,agy}.json

/// cross-ai 已经在后台把三家的额度整理好了（Claude 来自状态栏或 CodexBar，Codex 来自对话记录，
/// Antigravity 来自 agy usage，至少隔 10 分钟读一次）。只读文件，不起进程。
final class CrossAIQuotaSource: QuotaSource {
    let name = "cross-ai 缓存"
    private(set) var lastProblem: String?
    private let dir: URL
    private var caches: [AgentKind: MtimeCache<FileInfo>] = [:]

    /// 一个缓存文件里我们要的东西。
    struct FileInfo {
        var readings: [QuotaReading]
        /// cross-ai 最近一次「试过」去拉的时间（成功的 fetched_at 和失败也会写的 tried_at 取较新的）。
        var lastTried: Date?
    }

    static let files: [(AgentKind, String)] = [(.claude, "claude.json"), (.codex, "codex.json"), (.antigravity, "agy.json")]

    /// agy.json 里 cross-ai 最近一次去拉 agy 的时间（失败也算）。
    private(set) var agyLastTried: Date?

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let custom = ProcessInfo.processInfo.environment["CROSS_AI_HOME"]
        let base = custom.map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("AI-Shared")
        dir = base.appendingPathComponent("quota")
    }

    var directory: URL { dir }
    /// cross-ai 跑 agy 时拿着这把锁（flock）。
    var agyLockURL: URL { dir.appendingPathComponent(".agy.lock") }

    func read(now: Date) -> [QuotaReading] {
        var out: [QuotaReading] = []
        var missing: [String] = []
        for (agent, file) in Self.files {
            let url = dir.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path) else {
                missing.append(file)
                if agent == .antigravity { agyLastTried = nil }
                continue
            }
            let cache = caches[agent] ?? MtimeCache<FileInfo>()
            caches[agent] = cache
            let info = cache.value(for: url) { () -> FileInfo? in
                guard let obj = JSONFile.load(url) as? [String: Any] else { return nil }
                return FileInfo(readings: Self.parse(obj, agent: agent), lastTried: Self.lastTried(obj))
            }
            out += info?.readings ?? []
            if agent == .antigravity { agyLastTried = info?.lastTried }
        }
        lastProblem = missing.isEmpty ? nil : "cross-ai 缓存缺少 " + missing.joined(separator: "、")
        return out
    }

    static func lastTried(_ obj: [String: Any]) -> Date? {
        [QuotaDates.parse(obj["fetched_at"]), QuotaDates.parse(obj["tried_at"])].compactMap { $0 }.max()
    }

    static func parse(_ obj: [String: Any], agent: AgentKind) -> [QuotaReading] {
        guard let fetchedAt = QuotaDates.parse(obj["fetched_at"]),
              let windows = obj["windows"] as? [[String: Any]] else { return [] }
        let rawSource = obj["source"] as? String ?? "?"
        let source = "cross-ai（" + rawSource + "）"
        return QuotaNaming.uniquified(windows.compactMap { w in
            guard let remaining = number(w["remaining_percent"]) else { return nil }
            return QuotaReading(
                agent: agent,
                windowKey: QuotaNaming.windowKey(name: w["name"] as? String, minutes: number(w["minutes"])),
                group: w["group"] as? String,
                remainingPercent: clampPercent(remaining),
                resetsAt: QuotaDates.meaningful(QuotaDates.parse(w["resets_at_iso"])),
                source: source,
                fetchedAt: fetchedAt)
        })
    }
}

// MARK: - Antigravity：自己跑 agy usage（后备）

/// 平时 cross-ai 已经每 10 分钟读一次 agy，这里只在它连「试」都很久没试过时才自己跑，免得重复起进程。
/// 跑之前屏蔽浏览器（防止弹登录页）、关自动更新，超时就杀掉。
/// 进程在自己的后台队列上跑，不挡调度队列；状态只在 stateQueue（调度方的串行队列）上读写。
final class AgyUsageSource: QuotaSource {
    let name = "agy usage"
    private(set) var lastProblem: String?
    private var lastAttempt: Date?
    private var lastReadings: [QuotaReading] = []
    private var inFlight = false
    private let agyPath: String?
    private let runner = DispatchQueue(label: "IslandPals.Monitor.agy", qos: .utility)

    /// 两次自己跑 agy 之间至少隔多久。调度方在没装 cross-ai 时改成 5 分钟。
    var minInterval: TimeInterval = 15 * 60
    /// 已有数据（或 cross-ai 最近一次尝试）比这个新，就不跑。
    var freshEnough: TimeInterval = 20 * 60
    /// 由调度方告诉它：别的来源里 Antigravity 最新的数据，或 cross-ai 最近一次去拉的时间。
    var newestKnown: Date?
    /// 网络通不通。nil 表示还不知道（网络监视的第一次回调还没到），先不跑：
    /// Mac 刚唤醒时 DNS 还没好，agy 会卡在登录上。
    var networkUp: Bool?
    /// cross-ai 跑 agy 时拿着的锁；拿不到就说明它正在跑，这次让给它。nil 表示不管锁。
    var lockURL: URL?
    /// 状态都在这个队列上动；后台跑完也回到这里。
    var stateQueue: DispatchQueue = .main
    /// 后台跑完、结果存好之后（在 stateQueue 上）调用，让调度方重新合并、发布。
    var onFinished: (() -> Void)?

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let candidates = [
            home.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        agyPath = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 在 stateQueue 上调用。马上返回手上已有的读数；该跑的话在后台跑，跑完调 onFinished。
    func read(now: Date) -> [QuotaReading] {
        guard let agyPath else { lastProblem = "没装 agy"; return [] }
        if inFlight { return lastReadings }
        if let newestKnown, now.timeIntervalSince(newestKnown) < freshEnough {
            // cross-ai 在管 agy，数据也新：这个来源没什么问题，清掉以前留下的提示。
            lastProblem = nil
            return lastReadings
        }
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < minInterval { return lastReadings }
        guard networkUp == true else {
            lastProblem = networkUp == nil ? "还不知道网络通不通，先不跑 agy" : "网络没通，先不跑 agy"
            return lastReadings
        }
        // 只读方式打开锁文件，不新建；文件不在说明没装 cross-ai，照常跑。
        var lockFD: Int32 = -1
        if let lockURL {
            lockFD = open(lockURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            if lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
                close(lockFD)
                lastProblem = "cross-ai 正在跑 agy，这次不重复跑"
                return lastReadings
            }
        }
        lastAttempt = now
        inFlight = true
        lastProblem = "正在跑 agy usage"
        let fd = lockFD
        let back = stateQueue
        runner.async { [weak self] in
            let text = Self.run(agyPath, args: ["usage", "--output-format", "json"], timeout: 45)
            if fd >= 0 { close(fd) }   // 关掉就放锁
            let fetchedAt = Date()
            back.async { self?.finish(text: text, fetchedAt: fetchedAt) }
        }
        return lastReadings
    }

    private func finish(text: String?, fetchedAt: Date) {
        inFlight = false
        defer { onFinished?() }
        guard let text else { lastProblem = "agy usage 没有返回"; return }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            lastProblem = "agy usage 的输出认不出"
            return
        }
        let r = Self.parse(obj, fetchedAt: fetchedAt)
        if r.isEmpty { lastProblem = "agy usage 里没有额度数据"; return }
        lastProblem = nil
        lastReadings = r
    }

    static func parse(_ obj: [String: Any], fetchedAt: Date) -> [QuotaReading] {
        guard (obj["status"] as? String)?.uppercased() != "ERROR",
              let command = obj["command"] as? [String: Any],
              let data = command["data"] as? [String: Any],
              let groups = data["groups"] as? [[String: Any]] else { return [] }
        var out: [QuotaReading] = []
        for g in groups {
            let groupName = g["name"] as? String
            for b in (g["buckets"] as? [[String: Any]]) ?? [] {
                guard let frac = number(b["remaining_fraction"]) else { continue }
                let window = (b["window"] as? String) ?? (b["name"] as? String)
                out.append(QuotaReading(
                    agent: .antigravity,
                    windowKey: QuotaNaming.windowKey(name: window, minutes: nil),
                    group: groupName,
                    remainingPercent: clampPercent(frac * 100),
                    resetsAt: QuotaDates.meaningful(QuotaDates.parse(b["reset_time"])),
                    source: "agy usage",
                    fetchedAt: fetchedAt))
            }
        }
        return QuotaNaming.uniquified(out)
    }

    /// 跑 agy（或别的只读命令），带超时。stdin 接 /dev/null，屏蔽打开浏览器、关自动更新。只有正常退出才返回输出。
    static func run(_ path: String, args: [String], timeout: TimeInterval) -> String? {
        let env = ["BROWSER": "/usr/bin/false", "AGY_CLI_DISABLE_AUTO_UPDATE": "true", "NO_COLOR": "1"]
        guard let r = ProcessRunner.run(path, args: args, extraEnv: env, timeout: timeout),
              !r.timedOut, r.status == 0 else { return nil }
        return String(data: r.output, encoding: .utf8)
    }
}
