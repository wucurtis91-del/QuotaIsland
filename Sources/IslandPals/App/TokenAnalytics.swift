import Foundation
import Combine
import Darwin
import SQLite3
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
        /// 解析这份文件用的读法版本；读法改了（版本号变了）就重读，旧缓存里没有这个字段，按 1 算。
        var parser: Int?
        /// Antigravity：这段对话里认出来的模型编号 → 显示名（"1532" → "Gemini 4 Neon (High)"）。
        var modelNames: [String: String]?
    }

    /// 各家的读法版本。Codex 2：按每次用量的增量分到当天，输入不再重复计入缓存、输出不再重复计入推理（2026-12-08）。
    /// Antigravity 2：记下模型名，汇总时跨对话统一。
    private static func parserVersion(_ agent: String) -> Int {
        switch agent {
        case "codex", "antigravity": return 2
        default: return 1
        }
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
        let codexFiles = enumerateCodexSessionFiles(home: home)

        let agyFiles = enumerateAgyConversationDBs(home: home)

        let allJobs: [(url: URL, mtime: Double, size: Int64, agent: String)] =
            claudeFiles.map { ($0.url, $0.mtime, $0.size, "claude") }
            + codexFiles.map { ($0.url, $0.mtime, $0.size, "codex") }
            + agyFiles.map { ($0.url, $0.mtime, $0.size, "antigravity") }

        for job in allJobs {
            let path = job.url.path
            livePaths.insert(path)
            if let old = fileCache[path], old.mtime == job.mtime, old.size == job.size,
               (old.parser ?? 1) == Self.parserVersion(job.agent) {
                continue
            }
            let buckets: [String: [String: DayModelUsage]]
            var modelNames: [String: String]?
            switch job.agent {
            case "claude": buckets = fastParseClaudeJSONL(path)
            case "codex":
                // 压缩存档解不开（坏文件）：这次不记缓存，文件变了再试
                guard let b = parseCodexSessionFile(path) else { continue }
                buckets = b
            default:
                // 复制时对方正好在写、或者库暂时打不开：这次不记缓存，下一轮再读
                guard let r = parseAgyConversationDB(path) else { continue }
                buckets = r.buckets
                modelNames = r.names.isEmpty ? nil : r.names
            }
            fileCache[path] = CachedFileEntry(mtime: job.mtime, size: job.size, agent: job.agent, buckets: buckets,
                                              parser: Self.parserVersion(job.agent), modelNames: modelNames)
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

    /// Codex 的会话记录：$CODEX_HOME（默认 ~/.codex）下的 sessions/ 和 archived_sessions/。
    /// 存档里的旧会话会被压成 .jsonl.zst。同一个会话两边都有时只算 sessions/ 里那份。
    private func enumerateCodexSessionFiles(home: URL) -> [(url: URL, mtime: Double, size: Int64)] {
        let env = ProcessInfo.processInfo.environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespaces) ?? ""
        let codexHome = env.isEmpty ? home.appendingPathComponent(".codex")
            : URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        let live = enumerateJSONLSortedNewestFirst(under: codexHome.appendingPathComponent("sessions"))
        var seen = Set(live.map { $0.url.lastPathComponent })
        var out = live
        let fm = FileManager.default
        let archived = codexHome.appendingPathComponent("archived_sessions")
        if let en = fm.enumerator(at: archived, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in en {
                let name = url.lastPathComponent
                let base: String
                if name.hasSuffix(".jsonl") { base = name }
                else if name.hasSuffix(".jsonl.zst") { base = String(name.dropLast(4)) }
                else { continue }
                guard !seen.contains(base) else { continue }
                var st = stat()
                guard stat(url.path, &st) == 0 else { continue }
                seen.insert(base)
                let mt = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9
                out.append((url, mt, Int64(st.st_size)))
            }
        }
        out.sort { $0.mtime > $1.mtime }
        return out
    }

    // MARK: - Antigravity：读本地对话库（SQLite + protobuf）

    /// Antigravity 不写 JSONL 日志，但每段对话一个 SQLite 库：桌面版在 ~/.gemini/antigravity/conversations，
    /// 命令行（agy）在 ~/.gemini/antigravity-cli/conversations。steps 表里 step_type = 15 的一行是一次模型生成，
    /// 它的 metadata（protobuf）里：字段 1.1 = 生成时间（Unix 秒）；字段 9 = 用量，9.1 模型编号、9.2 没命中缓存的输入、
    /// 9.3 输出（含思考）、9.5 命中缓存的输入。模型显示名在 gen_metadata 里：「MODEL_PLACEHOLDER_M<编号 - 1000>」后面紧跟
    /// 字段 21 的显示名（如 Gemini 4 Neon (High)）。
    /// 这是 Antigravity 没公开的内部格式，2026-12-08 对出来的：7 段 cross-ai 调用的对话，按 9.2 + 9.3 加出来的数
    /// 和 agy --print 报的 total_tokens 一个不差。Antigravity 升级改了格式就读不到（显示没有记录），不会崩。
    /// 为了不碰 Antigravity 自己正在写的库，先把 .db 和 .db-wal 复制到临时目录再打开。
    private func enumerateAgyConversationDBs(home: URL) -> [(url: URL, mtime: Double, size: Int64)] {
        let dirs = [".gemini/antigravity/conversations", ".gemini/antigravity-cli/conversations"]
        var out: [(URL, Double, Int64)] = []
        for d in dirs {
            let dir = home.appendingPathComponent(d)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { continue }
            for n in names where n.hasSuffix(".db") {
                let url = dir.appendingPathComponent(n)
                guard let st = Self.agyFileStamp(url.path) else { continue }
                out.append((url, st.mtime, st.size))
            }
        }
        out.sort { $0.1 > $1.1 }
        return out
    }

    /// .db 和 .db-wal 合起来的修改时间与大小（新写的内容常常还在 -wal 里，.db 本身没变）。
    private static func agyFileStamp(_ path: String) -> (mtime: Double, size: Int64)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        var mt = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9
        var size = Int64(st.st_size)
        var wal = stat()
        if stat(path + "-wal", &wal) == 0 {
            mt = max(mt, Double(wal.st_mtimespec.tv_sec) + Double(wal.st_mtimespec.tv_nsec) * 1e-9)
            size += Int64(wal.st_size)
        }
        return (mt, size)
    }

    /// 返回 nil 表示这次没读成（复制途中文件变了、打不开），下一轮再试；返回空字典表示格式认不出，记进缓存不再重读。
    /// 模型名：有的对话库里只记了编号、没有显示名，先记成「Antigravity M532」，汇总时再用别的对话里认出的名字统一。
    private func parseAgyConversationDB(_ path: String) -> (buckets: [String: [String: DayModelUsage]], names: [String: String])? {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("islandpals-agy-\(UUID().uuidString)")
        guard (try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)) != nil else { return nil }
        defer { try? fm.removeItem(at: tmp) }
        let dst = tmp.appendingPathComponent("c.db").path
        guard let before = Self.agyFileStamp(path) else { return nil }
        do {
            try fm.copyItem(atPath: path, toPath: dst)
            if fm.fileExists(atPath: path + "-wal") { try fm.copyItem(atPath: path + "-wal", toPath: dst + "-wal") }
        } catch { return nil }
        guard let after = Self.agyFileStamp(path), after == before else { return nil }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dst, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        var names: [Int64: String] = [:]
        _ = Self.forEachBlob(db, "SELECT data FROM gen_metadata") { Self.scanAgyModelNames($0, into: &names) }

        var out: [String: [String: DayModelUsage]] = [:]
        let ok = Self.forEachBlob(db, "SELECT metadata FROM steps WHERE step_type = 15 AND metadata IS NOT NULL") { blob in
            guard let r = Self.parseAgyStepUsage(blob), r.ts > 0 else { return }
            let day = Self.localDayFmt.string(from: Date(timeIntervalSince1970: TimeInterval(r.ts)))
            let model = names[r.model] ?? Self.agyPlaceholderName(r.model)
            var u = out[day]?[model] ?? DayModelUsage()
            u.input += r.input
            u.output += r.output
            u.cacheRead += r.cacheRead
            out[day, default: [:]][model] = u
        }
        let nameMap = Dictionary(uniqueKeysWithValues: names.map { (String($0.key), $0.value) })
        switch ok {
        case .done: return (out, nameMap)
        case .noTable: return ([:], [:])
        case .failed: return nil
        }
    }

    private static func agyPlaceholderName(_ model: Int64) -> String {
        model >= 1000 ? "Antigravity M\(model - 1000)" : "Antigravity"
    }

    /// 所有对话库里认出来的「占位名 → 显示名」，汇总时把只记了编号的那部分并到同一个模型名下。
    private func agyNameResolver() -> [String: String] {
        var out: [String: String] = [:]
        for entry in fileCache.values where entry.agent == "antigravity" {
            for (k, name) in entry.modelNames ?? [:] {
                guard let n = Int64(k) else { continue }
                let placeholder = Self.agyPlaceholderName(n)
                if out[placeholder] == nil { out[placeholder] = name }
            }
        }
        return out
    }

    private enum BlobQueryResult { case done, noTable, failed }

    private static func forEachBlob(_ db: OpaquePointer, _ sql: String, _ body: (UnsafeRawBufferPointer) -> Void) -> BlobQueryResult {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return .noTable }
        defer { sqlite3_finalize(stmt) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { return .done }
            guard rc == SQLITE_ROW else { return .failed }
            let n = Int(sqlite3_column_bytes(stmt, 0))
            guard n > 0, let p = sqlite3_column_blob(stmt, 0) else { continue }
            body(UnsafeRawBufferPointer(start: p, count: n))
        }
    }

    /// protobuf 的 varint；越界或超过 10 字节返回 nil。
    private static func pbVarint(_ b: UnsafeRawBufferPointer, _ i: inout Int) -> UInt64? {
        var r: UInt64 = 0
        var shift: UInt64 = 0
        while i < b.count && shift < 64 {
            let c = b[i]
            i += 1
            r |= UInt64(c & 0x7f) << shift
            if c & 0x80 == 0 { return r }
            shift += 7
        }
        return nil
    }

    /// 只看一层：把这一层里字段号在 wanted 里的 varint 取出来，LEN 字段交给 onLen。认不出的线型直接放弃。
    private static func pbScan(_ b: UnsafeRawBufferPointer,
                               varints: (Int, UInt64) -> Void,
                               onLen: (Int, UnsafeRawBufferPointer) -> Void) -> Bool {
        var i = 0
        while i < b.count {
            guard let key = pbVarint(b, &i) else { return false }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let v = pbVarint(b, &i) else { return false }
                varints(field, v)
            case 1:
                i += 8
            case 2:
                guard let n = pbVarint(b, &i), n <= UInt64(b.count - i) else { return false }
                onLen(field, UnsafeRawBufferPointer(rebasing: b[i..<(i + Int(n))]))
                i += Int(n)
            case 5:
                i += 4
            default:
                return false
            }
        }
        return i == b.count
    }

    private static func parseAgyStepUsage(_ b: UnsafeRawBufferPointer)
        -> (ts: Int64, model: Int64, input: Int64, output: Int64, cacheRead: Int64)? {
        var ts: Int64 = 0, model: Int64 = 0, input: Int64 = 0, output: Int64 = 0, cacheRead: Int64 = 0
        var hasUsage = false
        let ok = pbScan(b, varints: { _, _ in }, onLen: { field, sub in
            if field == 1 {
                _ = pbScan(sub, varints: { f, v in if f == 1 { ts = Int64(clamping: v) } }, onLen: { _, _ in })
            } else if field == 9 {
                hasUsage = true
                _ = pbScan(sub, varints: { f, v in
                    switch f {
                    case 1: model = Int64(clamping: v)
                    case 2: input = Int64(clamping: v)
                    case 3: output = Int64(clamping: v)
                    case 5: cacheRead = Int64(clamping: v)
                    default: break
                    }
                }, onLen: { _, _ in })
            }
        })
        guard ok, hasUsage, input + output + cacheRead > 0 else { return nil }
        return (ts, model, input, output, cacheRead)
    }

    /// 在 gen_metadata 里找「MODEL_PLACEHOLDER_M532」+ 字段 21（0xAA 0x01）+ 显示名，记成 1532 → "Gemini 4 Neon (High)"。
    private static func scanAgyModelNames(_ b: UnsafeRawBufferPointer, into names: inout [Int64: String]) {
        let tag = Array("MODEL_PLACEHOLDER_M".utf8)
        guard b.count > tag.count + 4 else { return }
        var i = 0
        while i + tag.count < b.count {
            var match = true
            for k in 0..<tag.count where b[i + k] != tag[k] { match = false; break }
            if !match { i += 1; continue }
            var j = i + tag.count
            var num: Int64 = 0
            var digits = 0
            while j < b.count, b[j] >= 0x30, b[j] <= 0x39, digits < 6 {
                num = num * 10 + Int64(b[j] - 0x30)
                j += 1
                digits += 1
            }
            i = j
            guard digits > 0, j + 2 < b.count, b[j] == 0xAA, b[j + 1] == 0x01 else { continue }
            var k = j + 2
            guard let n = pbVarint(b, &k), n > 0, n < 80, Int(n) <= b.count - k else { continue }
            let name = String(decoding: UnsafeRawBufferPointer(rebasing: b[k..<(k + Int(n))]), as: UTF8.self)
            if names[1000 + num] == nil { names[1000 + num] = name }
        }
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

    /// 返回 nil 表示这次没读成，不记缓存、下一轮再读。压缩存档解不开（坏文件）算读成了、记成空的，文件变了才重读。
    private func parseCodexSessionFile(_ path: String) -> [String: [String: DayModelUsage]]? {
        var acc = CodexAccumulator()
        if path.hasSuffix(".zst") {
            // 存档不会再变，解压一次（1 亿字节约 0.1 秒）记进缓存就不再读了
            guard let compressed = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
            guard let data = try? ZstdDecoder.decompress(compressed) else { return [:] }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress, raw.count > 0 else { return }
                let p = base.assumingMemoryBound(to: CChar.self)
                var start = 0
                while start < raw.count {
                    let rest = raw.count - start
                    let len = memchr(p + start, 10, rest)
                        .map { UnsafeRawPointer(p + start).distance(to: UnsafeRawPointer($0)) + 1 } ?? rest
                    consumeCodexLine(p + start, len, &acc)
                    start += len
                }
            }
            return acc.buckets
        }
        guard let fp = fopen(path, "r") else { return [:] }
        defer { fclose(fp) }
        var lineBuf: UnsafeMutablePointer<CChar>? = nil
        var cap: Int = 0
        defer { free(lineBuf) }
        while true {
            let n = getline(&lineBuf, &cap, fp)
            if n <= 0 { break }
            guard let ptr = lineBuf else { continue }
            consumeCodexLine(UnsafePointer(ptr), n, &acc)
        }
        return acc.buckets
    }

    /// Codex 每次模型回复后写一条 token_count 事件，里面的 total_token_usage 是这个会话到此为止的累计：
    /// total_tokens = input_tokens + output_tokens；input_tokens 已经含 cached_input_tokens，
    /// output_tokens 已经含 reasoning_output_tokens。所以按相邻两条累计的差算每次用量，记到那条事件的当天、当时的模型；
    /// 累计没变的重复事件跳过，累计变小（会话重置）就从 0 重新算。
    private struct CodexAccumulator {
        var buckets: [String: [String: DayModelUsage]] = [:]
        var model = "codex"
        var sawTurnContext = false
        var prev: (input: Int64, cached: Int64, output: Int64, cacheWrite: Int64, total: Int64)?
    }

    private func consumeCodexLine(_ ptr: UnsafePointer<CChar>, _ n: Int, _ acc: inout CodexAccumulator) {
        let head = min(n, 256)
        if findBytes(ptr, head, "\"type\":\"turn_context\"") != nil {
            if let m = extractString(in: ptr, len: min(n, 16384), key: "\"model\"") {
                acc.model = normalizeModel(m)
                acc.sawTurnContext = true
            }
            return
        }
        guard findBytes(ptr, min(n, 512), "\"type\":\"token_count\"") != nil,
              let totalPos = findBytes(ptr, n, "\"total_token_usage\"") else {
            // 很老的记录没有 turn_context：退回用第一次出现的 model 字段
            if !acc.sawTurnContext, acc.model == "codex",
               let m = extractString(in: ptr, len: min(n, 2048), key: "\"model\"") {
                acc.model = normalizeModel(m)
            }
            return
        }
        // 只在 total_token_usage 这个对象里找（它没有嵌套），免得读到后面 last_token_usage 的数
        let off = ptr.distance(to: totalPos)
        var objLen = min(n - off, 1024)
        if let close = memchr(totalPos, 125, objLen) {   // '}'
            objLen = UnsafeRawPointer(totalPos).distance(to: UnsafeRawPointer(close)) + 1
        }
        let total = extractInt64(in: totalPos, len: objLen, key: "\"total_tokens\"")
        let cur = (input: extractInt64(in: totalPos, len: objLen, key: "\"input_tokens\""),
                   cached: extractInt64(in: totalPos, len: objLen, key: "\"cached_input_tokens\""),
                   output: extractInt64(in: totalPos, len: objLen, key: "\"output_tokens\""),
                   cacheWrite: extractInt64(in: totalPos, len: objLen, key: "\"cache_write_input_tokens\""),
                   total: total)
        var base: (input: Int64, cached: Int64, output: Int64, cacheWrite: Int64, total: Int64) = (0, 0, 0, 0, 0)
        if let p = acc.prev {
            if p == cur { return }
            if cur.total >= p.total { base = p }
        }
        acc.prev = cur
        let dIn = max(0, cur.input - base.input)
        let dCached = max(0, cur.cached - base.cached)
        let dWrite = max(0, cur.cacheWrite - base.cacheWrite)
        let dOut = max(0, cur.output - base.output)
        guard dIn + dOut > 0 else { return }
        let day = extractString(in: ptr, len: min(n, 512), key: "\"timestamp\"").flatMap { extractLocalDay(fromISO: $0) }
            ?? todayString()
        var u = acc.buckets[day]?[acc.model] ?? DayModelUsage()
        u.input += max(0, dIn - dCached - dWrite)
        u.cacheRead += min(dCached, dIn)
        u.cacheWrite += min(dWrite, max(0, dIn - dCached))
        u.output += dOut
        acc.buckets[day, default: [:]][acc.model] = u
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
        let agyNames = agyNameResolver()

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
                    for (rawModel, u) in models {
                        let model = agyNames[rawModel] ?? rawModel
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
