import Foundation
import Combine
import Darwin
import PalsCore

/// 每日按模型统计的真实 Token 桶（可缓存到磁盘，支持秒级增量刷新）。
struct DayModelUsage: Codable, Equatable {
    var input: Int64 = 0
    var output: Int64 = 0
    var cacheRead: Int64 = 0
    var cacheWrite: Int64 = 0

    var totalTokens: Int64 { input + output + cacheRead + cacheWrite }

    mutating func add(_ o: DayModelUsage) {
        input += o.input
        output += o.output
        cacheRead += o.cacheRead
        cacheWrite += o.cacheWrite
    }
}

struct DailyPoint: Identifiable, Equatable {
    let day: String       // yyyy-MM-dd
    let label: String     // MM/dd
    let tokens: Int64
    let costUSD: Double
    var input: Int64 = 0
    var output: Int64 = 0
    var cacheRead: Int64 = 0
    var cacheWrite: Int64 = 0
    var models: [ModelStat] = []      // 这一天用得最多的模型，按 tokens 从大到小，最多 3 个
    var id: String { day }
}

struct ModelStat: Identifiable, Equatable {
    let model: String
    let tokens: Int64
    let costUSD: Double
    var id: String { model }
}

struct AgentUsageSummary: Equatable {
    var agent: AgentKind
    var todayTokens: Int64 = 0
    var sevenDayTokens: Int64 = 0
    var thirtyDayTokens: Int64 = 0
    var lifetimeTokens: Int64 = 0
    var todayCostUSD: Double = 0
    var thirtyDayCostUSD: Double = 0
    var dailySeries: [DailyPoint] = []   // 最近 182 天（26 周）按天序列
    var topModels: [ModelStat] = []
    var extraWindows: [WidgetQuotaSnapshot.WindowEntry] = []
    var sessionCount: Int = 0
}

enum UsageRange: String, CaseIterable, Identifiable {
    case week = "7d"
    case month = "30d"
    case quarter = "90d"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .week: return L("7天", "7d")
        case .month: return L("30天", "30d")
        case .quarter: return L("90天", "90d")
        }
    }
    var days: Int {
        switch self {
        case .week: return 7
        case .month: return 30
        case .quarter: return 90
        }
    }
}

enum UsageChartMode: String, CaseIterable, Identifiable {
    case daily = "daily"
    case weekly = "weekly"
    case cumulative = "cumulative"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .daily: return L("每天", "Daily")
        case .weekly: return L("每周", "Weekly")
        case .cumulative: return L("累计", "Total")
        }
    }
}

/// 高性能流式增量 Token 用量与费用统计引擎：
/// - 用 POSIX getline + 零拷贝字节扫描直接提取字段，5GB 日志仅占几 MB 内存、秒级扫完
/// - 最新文件优先扫描，先在 100ms 内出「今日 / 近 7 天」，再后台补全历史并写盘缓存
final class TokenAnalyticsStore: ObservableObject {
    static let shared = TokenAnalyticsStore()

    @Published private(set) var byAgent: [AgentKind: AgentUsageSummary] = [:]
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isScanning = false

    private let queue = DispatchQueue(label: "islandpals.token-analytics", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var fileCache: [String: CachedFileEntry] = [:]
    private var started = false
    private var scanningFlag = false

    private struct CachedFileEntry: Codable {
        var mtime: Double
        var size: Int64
        var agent: String
        var buckets: [String: [String: DayModelUsage]]
    }

    private var cacheURL: URL {
        PalsPaths.supportDir.appendingPathComponent("token-analytics-cache-v1.json")
    }

    func start() {
        guard !started else { return }
        started = true
        queue.async { [weak self] in
            self?.loadCache()
            self?.publishCurrent()
            self?.scanNow()
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 90, repeating: 90, leeway: .seconds(15))
        t.setEventHandler { [weak self] in self?.scanNow() }
        t.resume()
        timer = t
    }

    func refreshNow() {
        queue.async { [weak self] in self?.scanNow() }
    }

    func summary(for agent: AgentKind) -> AgentUsageSummary {
        byAgent[agent] ?? AgentUsageSummary(agent: agent)
    }

    func combinedSummary(for agents: [AgentKind]) -> AgentUsageSummary {
        struct DayAcc {
            var label: String
            var tokens: Int64 = 0
            var cost: Double = 0
            var input: Int64 = 0
            var output: Int64 = 0
            var cacheRead: Int64 = 0
            var cacheWrite: Int64 = 0
            var models: [String: (tokens: Int64, cost: Double)] = [:]
        }
        var total = AgentUsageSummary(agent: agents.first ?? .claude)
        var dailyMap: [String: DayAcc] = [:]
        var modelMap: [String: (tokens: Int64, cost: Double)] = [:]
        for a in agents {
            let s = summary(for: a)
            total.todayTokens += s.todayTokens
            total.sevenDayTokens += s.sevenDayTokens
            total.thirtyDayTokens += s.thirtyDayTokens
            total.lifetimeTokens += s.lifetimeTokens
            total.todayCostUSD += s.todayCostUSD
            total.thirtyDayCostUSD += s.thirtyDayCostUSD
            total.sessionCount += s.sessionCount
            for p in s.dailySeries {
                var cur = dailyMap[p.day] ?? DayAcc(label: p.label)
                cur.tokens += p.tokens
                cur.cost += p.costUSD
                cur.input += p.input
                cur.output += p.output
                cur.cacheRead += p.cacheRead
                cur.cacheWrite += p.cacheWrite
                for m in p.models where m.tokens > 0 {
                    var mc = cur.models[m.model] ?? (0, 0)
                    mc.tokens += m.tokens
                    mc.cost += m.costUSD
                    cur.models[m.model] = mc
                }
                dailyMap[p.day] = cur
            }
            for m in s.topModels {
                var cur = modelMap[m.model] ?? (0, 0)
                cur.tokens += m.tokens
                cur.cost += m.costUSD
                modelMap[m.model] = cur
            }
        }
        total.dailySeries = dailyMap.keys.sorted().map { k in
            let v = dailyMap[k]!
            let topDayModels = v.models
                .map { ModelStat(model: $0.key, tokens: $0.value.tokens, costUSD: $0.value.cost) }
                .sorted { $0.tokens > $1.tokens }
                .prefix(3)
                .map { $0 }
            return DailyPoint(
                day: k,
                label: v.label,
                tokens: v.tokens,
                costUSD: v.cost,
                input: v.input,
                output: v.output,
                cacheRead: v.cacheRead,
                cacheWrite: v.cacheWrite,
                models: topDayModels
            )
        }
        total.topModels = modelMap
            .map { ModelStat(model: $0.key, tokens: $0.value.tokens, costUSD: $0.value.cost) }
            .sorted { $0.tokens > $1.tokens }
        return total
    }

    // MARK: - 增量扫描（最新文件优先 + 流式零拷贝）

    private func scanNow() {
        guard !scanningFlag else { return }
        scanningFlag = true
        DispatchQueue.main.async { self.isScanning = true }
        defer {
            scanningFlag = false
            DispatchQueue.main.async { self.isScanning = false }
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        var livePaths = Set<String>()
        var dirty = false
        var parsedThisRun = 0

        let claudeFiles = enumerateJSONLSortedNewestFirst(under: home.appendingPathComponent(".claude/projects"))
        let codexFiles = enumerateJSONLSortedNewestFirst(under: home.appendingPathComponent(".codex/sessions"))

        let allJobs: [(url: URL, mtime: Double, size: Int64, agent: String)] =
            claudeFiles.map { ($0.url, $0.mtime, $0.size, "claude") }
            + codexFiles.map { ($0.url, $0.mtime, $0.size, "codex") }

        for job in allJobs {
            let path = job.url.path
            livePaths.insert(path)
            if let old = fileCache[path], old.mtime == job.mtime, old.size == job.size {
                continue
            }
            let buckets = job.agent == "claude"
                ? fastParseClaudeJSONL(path)
                : fastParseCodexJSONL(path)
            fileCache[path] = CachedFileEntry(mtime: job.mtime, size: job.size, agent: job.agent, buckets: buckets)
            dirty = true
            parsedThisRun += 1

            // 最新 20 个文件扫完立刻先推送一次（< 100ms 就能看到今日与近期数据），之后每 120 个文件刷新一次
            if parsedThisRun == 20 || parsedThisRun % 120 == 0 {
                publishCurrent()
                saveCache()
            }
        }

        for k in Array(fileCache.keys) where !livePaths.contains(k) {
            fileCache.removeValue(forKey: k)
            dirty = true
        }
        if dirty { saveCache() }
        publishCurrent()
    }

    private func publishCurrent() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let agyBrain = home.appendingPathComponent(".gemini/antigravity/brain")
        let agySessions = (try? FileManager.default.contentsOfDirectory(atPath: agyBrain.path))?
            .filter { !$0.hasPrefix(".") }.count ?? 0
        let built = aggregate(agySessions: agySessions)
        let now = Date()
        DispatchQueue.main.async {
            self.byAgent = built
            self.lastUpdated = now
            WidgetSync.shared.syncNow(force: false)
        }
    }

    private func enumerateJSONLSortedNewestFirst(under root: URL) -> [(url: URL, mtime: Double, size: Int64)] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path),
              let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [(URL, Double, Int64)] = []
        for case let url as URL in en {
            guard url.pathExtension == "jsonl" else { continue }
            var st = stat()
            if stat(url.path, &st) == 0 {
                let mt = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9
                out.append((url, mt, Int64(st.st_size)))
            }
        }
        out.sort { $0.1 > $1.1 }
        return out
    }

    // MARK: - 零拷贝流式 C 解析器（跳过所有巨型 base64 行，内存恒定 < 4MB）

    private func fastParseClaudeJSONL(_ path: String) -> [String: [String: DayModelUsage]] {
        guard let fp = fopen(path, "r") else { return [:] }
        defer { fclose(fp) }

        struct MsgRec {
            var day: String
            var model: String
            var usage: DayModelUsage
        }
        var byMsgId: [String: MsgRec] = [:]
        var anon = 0

        var lineBuf: UnsafeMutablePointer<CChar>? = nil
        var cap: Int = 0
        defer { free(lineBuf) }

        let fallbackDay = todayString()
        while true {
            let n = getline(&lineBuf, &cap, fp)
            if n <= 0 { break }
            guard let ptr = lineBuf else { continue }
            // 极速过滤：不含 "usage" 和 "output_tokens" 直接跳过（跳过 95% 的超大 tool/图片行）
            guard let usagePos = findBytes(ptr, n, "\"usage\"") else { continue }
            let usageOff = UnsafePointer(ptr).distance(to: usagePos)
            let remLen = n - usageOff
            guard findBytes(usagePos, remLen, "\"output_tokens\"") != nil else { continue }

            let input = extractInt64(in: usagePos, len: min(remLen, 2048), key: "\"input_tokens\"")
            let output = extractInt64(in: usagePos, len: min(remLen, 2048), key: "\"output_tokens\"")
            let cacheRead = extractInt64(in: usagePos, len: min(remLen, 2048), key: "\"cache_read_input_tokens\"")
            let cacheWrite = extractInt64(in: usagePos, len: min(remLen, 2048), key: "\"cache_creation_input_tokens\"")
            let u = DayModelUsage(input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)
            guard u.totalTokens > 0 else { continue }

            // 从行首小窗口提取 timestamp / model / message id（不用 JSONSerialization）
            let headLen = min(n, 4096)
            let ts = extractString(in: ptr, len: headLen, key: "\"timestamp\"")
                ?? extractString(in: usagePos, len: min(remLen, 2048), key: "\"timestamp\"")
            let day = ts.flatMap { extractLocalDay(fromISO: $0) } ?? fallbackDay
            let rawModel = extractString(in: ptr, len: headLen, key: "\"model\"") ?? "claude"
            let model = normalizeModel(rawModel)
            let msgId = extractString(in: ptr, len: headLen, key: "\"id\":\"msg_")
                .map { "msg_" + $0 }
                ?? { anon += 1; return "a\(anon)" }()

            if let prev = byMsgId[msgId] {
                if u.totalTokens >= prev.usage.totalTokens {
                    byMsgId[msgId] = MsgRec(day: day, model: model, usage: u)
                }
            } else {
                byMsgId[msgId] = MsgRec(day: day, model: model, usage: u)
            }
        }

        var buckets: [String: [String: DayModelUsage]] = [:]
        for rec in byMsgId.values {
            var dayMap = buckets[rec.day] ?? [:]
            var cur = dayMap[rec.model] ?? DayModelUsage()
            cur.add(rec.usage)
            dayMap[rec.model] = cur
            buckets[rec.day] = dayMap
        }
        return buckets
    }

    private func fastParseCodexJSONL(_ path: String) -> [String: [String: DayModelUsage]] {
        guard let fp = fopen(path, "r") else { return [:] }
        defer { fclose(fp) }

        var lineBuf: UnsafeMutablePointer<CChar>? = nil
        var cap: Int = 0
        defer { free(lineBuf) }

        var latest: DayModelUsage?
        var latestDay = todayString()
        var model = "codex"

        while true {
            let n = getline(&lineBuf, &cap, fp)
            if n <= 0 { break }
            guard let ptr = lineBuf else { continue }

            if model == "codex", let m = extractString(in: ptr, len: min(n, 2048), key: "\"model\"") {
                model = normalizeModel(m)
            }
            guard let totalPos = findBytes(ptr, n, "\"total_token_usage\"") else { continue }
            let off = UnsafePointer(ptr).distance(to: totalPos)
            let rem = min(n - off, 1024)
            let input = extractInt64(in: totalPos, len: rem, key: "\"input_tokens\"")
            let output = extractInt64(in: totalPos, len: rem, key: "\"output_tokens\"")
                + extractInt64(in: totalPos, len: rem, key: "\"reasoning_output_tokens\"")
            let cacheRead = extractInt64(in: totalPos, len: rem, key: "\"cached_input_tokens\"")
            let cacheWrite = extractInt64(in: totalPos, len: rem, key: "\"cache_write_input_tokens\"")
            let u = DayModelUsage(input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)
            if u.totalTokens >= (latest?.totalTokens ?? 0) {
                latest = u
                if let ts = extractString(in: ptr, len: min(n, 512), key: "\"timestamp\""),
                   let d = extractLocalDay(fromISO: ts) {
                    latestDay = d
                }
            }
        }

        guard let finalUsage = latest, finalUsage.totalTokens > 0 else { return [:] }
        return [latestDay: [model: finalUsage]]
    }

    // MARK: - 极速字节匹配辅助函数

    @inline(__always)
    private func findBytes(_ hay: UnsafePointer<CChar>, _ hayLen: Int, _ needle: StaticString) -> UnsafePointer<CChar>? {
        guard hayLen >= needle.utf8CodeUnitCount else { return nil }
        return needle.withUTF8Buffer { nb -> UnsafePointer<CChar>? in
            guard let found = memmem(hay, hayLen, nb.baseAddress, nb.count) else { return nil }
            return UnsafePointer(found.assumingMemoryBound(to: CChar.self))
        }
    }

    @inline(__always)
    private func extractInt64(in ptr: UnsafePointer<CChar>, len: Int, key: StaticString) -> Int64 {
        guard let pos = findBytes(ptr, len, key) else { return 0 }
        var p = pos.advanced(by: key.utf8CodeUnitCount)
        let end = ptr.advanced(by: len)
        while p < end && (p.pointee == 58 || p.pointee == 32 || p.pointee == 9) { p = p.advanced(by: 1) } // ':', ' ', '\t'
        var val: Int64 = 0
        var hasDigit = false
        while p < end {
            let c = p.pointee
            if c >= 48 && c <= 57 {
                val = val &* 10 &+ Int64(c - 48)
                hasDigit = true
                p = p.advanced(by: 1)
            } else {
                break
            }
        }
        return hasDigit ? val : 0
    }

    @inline(__always)
    private func extractString(in ptr: UnsafePointer<CChar>, len: Int, key: StaticString) -> String? {
        guard let pos = findBytes(ptr, len, key) else { return nil }
        var p = pos.advanced(by: key.utf8CodeUnitCount)
        let end = ptr.advanced(by: len)
        // 如果 key 本身已经包含值开头的引号（如 `"id":"msg_`），直接读到下一个引号
        if key.utf8CodeUnitCount > 0 {
            let lastByte = key.withUTF8Buffer { $0.last ?? 0 }
            if lastByte == 34 { // '"'
                while p < end && (p.pointee == 58 || p.pointee == 32 || p.pointee == 9) { p = p.advanced(by: 1) }
                guard p < end && p.pointee == 34 else { return nil }
                p = p.advanced(by: 1)
            }
        }
        let start = p
        while p < end && p.pointee != 34 && p.pointee != 10 && p.pointee != 0 {
            p = p.advanced(by: 1)
        }
        let count = start.distance(to: p)
        guard count > 0 && count < 128 else { return nil }
        return String(decoding: UnsafeRawBufferPointer(start: start, count: count), as: UTF8.self)
    }

    // MARK: - 汇总与定价估算

    private func aggregate(agySessions: Int) -> [AgentKind: AgentUsageSummary] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let labelFmt = DateFormatter()
        labelFmt.dateFormat = "MM/dd"

        let last182Days: [(key: String, label: String)] = (0..<182).reversed().compactMap { offset in
            guard let d = cal.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return (df.string(from: d), labelFmt.string(from: d))
        }
        let todayKey = last182Days.last?.key ?? df.string(from: today)
        let last7Set = Set(last182Days.suffix(7).map(\.key))
        let last30Set = Set(last182Days.suffix(30).map(\.key))

        var result: [AgentKind: AgentUsageSummary] = [:]

        for agent in AgentKind.allCases {
            var summary = AgentUsageSummary(agent: agent)
            var dailyTokens: [String: Int64] = [:]
            var dailyCost: [String: Double] = [:]
            var dailyUsage: [String: DayModelUsage] = [:]
            var dailyModels: [String: [String: (tokens: Int64, cost: Double)]] = [:]
            var modelTotals: [String: (tokens: Int64, cost: Double)] = [:]
            var count = 0

            for entry in fileCache.values where entry.agent == agent.rawValue {
                count += 1
                for (day, models) in entry.buckets {
                    for (model, u) in models {
                        let toks = u.totalTokens
                        let cost = estimateCostUSD(model: model, usage: u)
                        summary.lifetimeTokens += toks
                        dailyTokens[day, default: 0] += toks
                        dailyCost[day, default: 0] += cost
                        var du = dailyUsage[day] ?? DayModelUsage()
                        du.add(u)
                        dailyUsage[day] = du
                        if toks > 0 {
                            var dm = dailyModels[day] ?? [:]
                            var mc = dm[model] ?? (0, 0)
                            mc.tokens += toks
                            mc.cost += cost
                            dm[model] = mc
                            dailyModels[day] = dm
                        }
                        if day == todayKey {
                            summary.todayTokens += toks
                            summary.todayCostUSD += cost
                        }
                        if last7Set.contains(day) { summary.sevenDayTokens += toks }
                        if last30Set.contains(day) {
                            summary.thirtyDayTokens += toks
                            summary.thirtyDayCostUSD += cost
                            var cur = modelTotals[model] ?? (0, 0)
                            cur.tokens += toks
                            cur.cost += cost
                            modelTotals[model] = cur
                        }
                    }
                }
            }

            summary.sessionCount = agent == .antigravity ? agySessions : count
            summary.dailySeries = last182Days.map { d in
                let u = dailyUsage[d.key] ?? DayModelUsage()
                let topDayModels: [ModelStat] = (dailyModels[d.key] ?? [:])
                    .map { ModelStat(model: $0.key, tokens: $0.value.tokens, costUSD: $0.value.cost) }
                    .sorted { $0.tokens > $1.tokens }
                    .prefix(3)
                    .map { $0 }
                return DailyPoint(
                    day: d.key,
                    label: d.label,
                    tokens: dailyTokens[d.key] ?? 0,
                    costUSD: dailyCost[d.key] ?? 0,
                    input: u.input,
                    output: u.output,
                    cacheRead: u.cacheRead,
                    cacheWrite: u.cacheWrite,
                    models: topDayModels
                )
            }
            summary.topModels = modelTotals
                .map { ModelStat(model: $0.key, tokens: $0.value.tokens, costUSD: $0.value.cost) }
                .sorted { $0.tokens > $1.tokens }

            result[agent] = summary
        }

        return result
    }

    private func estimateCostUSD(model: String, usage u: DayModelUsage) -> Double {
        let m = model.lowercased()
        let (inP, outP, cacheReadP, cacheWriteP): (Double, Double, Double, Double)
        // 对齐 CodexBar 定价表（$/1M tokens）：Opus 4.5+/5.5/Fable 为 $5/$25/$0.50/$6.25
        if m.contains("opus") || m.contains("fable") {
            (inP, outP, cacheReadP, cacheWriteP) = (5.0, 25.0, 0.50, 6.25)
        } else if m.contains("haiku") {
            (inP, outP, cacheReadP, cacheWriteP) = (1.0, 5.0, 0.10, 1.25)
        } else if m.contains("sonnet") || m.contains("claude") {
            (inP, outP, cacheReadP, cacheWriteP) = (3.00, 15.00, 0.30, 3.75)
        } else if m.contains("codex") || m.contains("gpt") || m.contains("o3") || m.contains("o4") {
            (inP, outP, cacheReadP, cacheWriteP) = (1.75, 14.00, 0.175, 1.75)
        } else {
            (inP, outP, cacheReadP, cacheWriteP) = (2.00, 8.00, 0.20, 2.00)
        }
        return (Double(u.input) * inP
                + Double(u.output) * outP
                + Double(u.cacheRead) * cacheReadP
                + Double(u.cacheWrite) * cacheWriteP) / 1_000_000.0
    }

    private func normalizeModel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "unknown" }
        if let range = trimmed.range(of: #"-\d{8}$"#, options: .regularExpression) {
            return String(trimmed[..<range.lowerBound])
        }
        return trimmed
    }

    private static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let localDayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func extractLocalDay(fromISO s: String) -> String? {
        guard !s.isEmpty else { return nil }
        if let d = Self.isoWithFrac.date(from: s) ?? Self.isoPlain.date(from: s) {
            return Self.localDayFmt.string(from: d)
        }
        if s.count >= 10 { return String(s.prefix(10)) }
        return nil
    }

    private func todayString() -> String {
        Self.localDayFmt.string(from: Date())
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode([String: CachedFileEntry].self, from: data) else { return }
        fileCache = decoded
    }

    private func saveCache() {
        guard let data = try? JSONEncoder().encode(fileCache) else { return }
        try? FileManager.default.createDirectory(at: PalsPaths.supportDir, withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }
}

func formatTokens(_ n: Int64) -> String {
    if n >= 1_000_000_000 { return String(format: "%.2fB", Double(n) / 1_000_000_000) }
    if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
    if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
    return "\(n)"
}

func formatUSD(_ v: Double) -> String {
    if v >= 100 { return String(format: "$%.0f", v) }
    if v >= 10 { return String(format: "$%.1f", v) }
    return String(format: "$%.2f", v)
}
