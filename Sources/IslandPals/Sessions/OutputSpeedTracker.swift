import Foundation
import Combine
import Darwin
import SQLite3
import PalsCore

/// 岛上每个会话的输出速度（tok/s）。算法和口径见 PalsCore 的 OutputSpeed。
///
/// - 钩子事件进来时 `touch` 一下：记下会话和它的记录文件（钩子带来的 transcript 路径；没带就按会话号自己找）。
/// - 最近 20 分钟有动静的会话，每 2 秒读一次记录新写的部分（JSONL 只读增量；第一次只读最后 4 MB）。
///   Antigravity 读对话库最近 60 次生成，和 agy-powertools 一样只读打开。
/// - cross-ai 调 Claude（--no-session-persistence）、Codex（--ephemeral）时那家不落盘，读 cross-ai 边跑边写的
///   速度记录：`<CROSS_AI_HOME 或 ~/.cross-ai 或 ~/AI-Shared>/speed/<家>-<会话号>.json`。
/// 只读计时和 token 数，不读也不留对话内容。
final class OutputSpeedTracker: ObservableObject {
    static let shared = OutputSpeedTracker()

    /// 会话 key（"claude:<id>"）→ 速度。
    @Published private(set) var summaries: [String: OutputSpeed.Summary] = [:]

    private let queue = DispatchQueue(label: "islandpals.output-speed", qos: .utility)
    private var watches: [String: Watch] = [:]
    private var crossAI: [String: CrossAIRecord] = [:]
    private var crossAIStamps: [String: Double] = [:]
    private var timer: DispatchSourceTimer?
    private let home: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    private final class Watch {
        let key: String
        let agent: AgentKind
        let sessionId: String
        var transcript: String?
        var lastTouch = Date()
        var nextLocate = Date.distantPast
        // JSONL
        var inode: UInt64 = 0
        var offset: UInt64 = 0
        var pending = Data()
        var claude = ClaudeTranscriptSpeed()
        var codex = CodexRolloutSpeed()
        // Antigravity
        var dbStamp: String?
        var nextDBRead = Date.distantPast
        var agy: [OutputSpeed.Sample] = []

        init(key: String, agent: AgentKind, sessionId: String) {
            self.key = key
            self.agent = agent
            self.sessionId = sessionId
        }

        var samples: [OutputSpeed.Sample] {
            switch agent {
            case .claude: return claude.samples
            case .codex: return codex.samples
            case .antigravity: return agy
            }
        }

        func reset() {
            inode = 0
            offset = 0
            pending = Data()
            claude = ClaudeTranscriptSpeed()
            codex = CodexRolloutSpeed()
        }
    }

    struct CrossAIRecord: Decodable {
        var agent: String
        var session: String
        var samples: [Sample]
        struct Sample: Decodable {
            var at: Double
            var out: Int
            var tps: Double
            var streamed: Bool
            var ms: Double
        }
    }

    // MARK: - 入口

    /// 会话有动静了（钩子或观察到的事件）。任何线程都可以调。
    func touch(key: String, agent: AgentKind, sessionId: String, transcript: String?) {
        guard !sessionId.isEmpty, sessionId != "default", !sessionId.hasPrefix("demo-"),
              !sessionId.hasPrefix("work-mode:") else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let w = self.watches[key] ?? Watch(key: key, agent: agent, sessionId: sessionId)
            self.watches[key] = w
            w.lastTouch = Date()
            if let t = transcript, t.hasPrefix("/"), t != w.transcript, FileManager.default.fileExists(atPath: t) {
                w.transcript = t
                w.reset()
            }
            self.startTimerIfNeeded()
            self.refresh(w)
            self.publish()
        }
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        let now = Date()
        for (k, w) in watches where now.timeIntervalSince(w.lastTouch) > 6 * 3600 { watches[k] = nil }
        for w in watches.values where now.timeIntervalSince(w.lastTouch) < 20 * 60 { refresh(w) }
        readCrossAI(now: now)
        publish()
    }

    private func publish() {
        var out: [String: OutputSpeed.Summary] = [:]
        for (key, record) in crossAI {
            let samples = record.samples.map {
                OutputSpeed.Sample(at: $0.at, outputTokens: $0.out, tps: $0.tps, streamed: $0.streamed, durationMs: $0.ms)
            }
            if let s = OutputSpeed.summarize(samples, via: "cross-ai") { out[key] = s }
        }
        for (key, w) in watches {
            if let s = OutputSpeed.summarize(w.samples) { out[key] = s }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.summaries != out else { return }
            self.summaries = out
        }
    }

    // MARK: - 读各家的记录

    private func refresh(_ w: Watch) {
        switch w.agent {
        case .claude, .codex:
            if w.transcript == nil { locate(w) }
            guard let path = w.transcript else { return }
            readJSONL(w, path: path)
        case .antigravity:
            readAntigravity(w)
        }
    }

    /// 钩子没带记录路径（老版本钩子、观察到的事件）时按会话号找。找不到 30 秒后再试。
    private func locate(_ w: Watch) {
        let now = Date()
        guard now >= w.nextLocate else { return }
        w.nextLocate = now.addingTimeInterval(30)
        let fm = FileManager.default
        switch w.agent {
        case .claude:
            let root = home.appendingPathComponent(".claude/projects")
            for dir in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
                let p = root.appendingPathComponent(dir).appendingPathComponent(w.sessionId + ".jsonl").path
                if fm.fileExists(atPath: p) { w.transcript = p; return }
            }
        case .codex:
            // rollout-<时间>-<会话号>.jsonl，放在 ~/.codex/sessions/年/月/日 下；只找最近三天
            let root = home.appendingPathComponent(".codex/sessions")
            let cal = Calendar.current
            for back in 0..<3 {
                guard let day = cal.date(byAdding: .day, value: -back, to: now) else { continue }
                let c = cal.dateComponents([.year, .month, .day], from: day)
                let dir = root.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0))
                for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
                where name.hasPrefix("rollout-") && name.hasSuffix("-\(w.sessionId).jsonl") {
                    w.transcript = dir.appendingPathComponent(name).path
                    return
                }
            }
        case .antigravity:
            break
        }
    }

    private static let firstReadLimit: UInt64 = 4 << 20
    private static let perTickLimit: UInt64 = 16 << 20

    private func readJSONL(_ w: Watch, path: String) {
        var st = stat()
        guard stat(path, &st) == 0 else { return }
        let size = UInt64(st.st_size)
        let inode = UInt64(st.st_ino)
        if inode != w.inode || size < w.offset {
            w.reset()
            w.inode = inode
        }
        guard size > w.offset else { return }
        var skipFirst = false
        if w.offset == 0 && size > Self.firstReadLimit {
            w.offset = size - Self.firstReadLimit
            skipFirst = true
        }
        let end = min(size, w.offset + Self.perTickLimit)
        guard let h = FileHandle(forReadingAtPath: path) else { return }
        defer { try? h.close() }
        do { try h.seek(toOffset: w.offset) } catch { return }
        guard let chunk = try? h.read(upToCount: Int(end - w.offset)), !chunk.isEmpty else { return }
        w.offset += UInt64(chunk.count)
        var data = w.pending
        data.append(chunk)
        var start = data.startIndex
        var first = skipFirst
        while let nl = data[start...].firstIndex(of: 0x0A) {
            defer { start = data.index(after: nl) }
            if first { first = false; continue }
            guard nl > start else { continue }
            let line = String(decoding: data[start..<nl], as: UTF8.self)
            switch w.agent {
            case .claude: w.claude.feed(Substring(line))
            case .codex: w.codex.feed(Substring(line))
            case .antigravity: break
            }
        }
        // 半行留到下次；跳过开头半行时如果整块都没换行，就继续跳
        w.pending = first ? Data() : Data(data[start...])
        if w.pending.count > 32 << 20 { w.pending = Data() }
    }

    private func antigravityDB(_ id: String) -> String? {
        for dir in [".gemini/antigravity/conversations", ".gemini/antigravity-cli/conversations"] {
            let p = home.appendingPathComponent(dir).appendingPathComponent(id + ".db").path
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return nil
    }

    private func dbStamp(_ path: String) -> (stamp: String, mtime: Double)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        var mt = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9
        var stamp = "\(st.st_size)"
        var wal = stat()
        if stat(path + "-wal", &wal) == 0 {
            mt = max(mt, Double(wal.st_mtimespec.tv_sec) + Double(wal.st_mtimespec.tv_nsec) * 1e-9)
            stamp += "+\(wal.st_size)"
        }
        return ("\(stamp)@\(mt)", mt)
    }

    private func readAntigravity(_ w: Watch) {
        let now = Date()
        guard now >= w.nextDBRead, let path = antigravityDB(w.sessionId), let stamp = dbStamp(path),
              stamp.stamp != w.dbStamp else { return }
        w.nextDBRead = now.addingTimeInterval(3)
        // 正在用的库只读打不开（WAL 模式），也不该去碰：把 .db 和 .db-wal 复制一份再读。
        // APFS 上 copyItem 是写时克隆，几十 MB 的库也是瞬间、不占空间。
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("islandpals-speed-\(UUID().uuidString)")
        guard (try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)) != nil else { return }
        defer { try? fm.removeItem(at: tmp) }
        let copy = tmp.appendingPathComponent("c.db").path
        do {
            try fm.copyItem(atPath: path, toPath: copy)
            if fm.fileExists(atPath: path + "-wal") { try fm.copyItem(atPath: path + "-wal", toPath: copy + "-wal") }
        } catch { return }
        guard dbStamp(path)?.stamp == stamp.stamp else { return }   // 复制途中又写了：下一轮再来
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT data FROM gen_metadata ORDER BY idx DESC LIMIT 60", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        var samples: [OutputSpeed.Sample] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { return }   // 正被写、锁着：下一轮再读
            let n = Int(sqlite3_column_bytes(stmt, 0))
            guard n > 0, let p = sqlite3_column_blob(stmt, 0) else { continue }
            if let s = AntigravitySpeed.sample(UnsafeRawBufferPointer(start: p, count: n), at: stamp.mtime) {
                samples.append(s)
            }
        }
        w.agy = samples.reversed()
        w.dbStamp = stamp.stamp
    }

    // MARK: - cross-ai 的速度记录

    private var crossAIDirs: [URL] {
        var dirs: [URL] = []
        if let custom = ProcessInfo.processInfo.environment["CROSS_AI_HOME"], !custom.isEmpty {
            dirs.append(URL(fileURLWithPath: (custom as NSString).expandingTildeInPath).appendingPathComponent("speed"))
        }
        dirs.append(home.appendingPathComponent(".cross-ai/speed"))
        dirs.append(home.appendingPathComponent("AI-Shared/speed"))
        return dirs
    }

    private func readCrossAI(now: Date) {
        let fm = FileManager.default
        var seen = Set<String>()
        for dir in crossAIDirs {
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".json") {
                let path = dir.appendingPathComponent(name).path
                var st = stat()
                guard stat(path, &st) == 0 else { continue }
                let mt = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9
                guard now.timeIntervalSince1970 - mt < 6 * 3600 else { continue }
                seen.insert(path)
                if crossAIStamps[path] == mt { continue }
                crossAIStamps[path] = mt
                guard st.st_size < 1 << 20, let data = fm.contents(atPath: path),
                      let r = try? JSONDecoder().decode(CrossAIRecord.self, from: data),
                      let agent = AgentKind(loose: r.agent), !r.session.isEmpty else { continue }
                crossAI[agent.rawValue + ":" + r.session] = r
            }
        }
        for path in crossAIStamps.keys where !seen.contains(path) { crossAIStamps[path] = nil }
        if crossAI.count > 400 { crossAI = crossAI.filter { _, r in (r.samples.last?.at ?? 0) > now.timeIntervalSince1970 - 6 * 3600 } }
    }
}
