import Foundation

/// 读 Claude 桌面版的 main.log，知道两件事：
///
/// 1. 它自己的批准框、提问框什么时候出现、什么时候被你在框里答掉。
///    框出现时它写「Emitted tool permission request <rid> for <工具> in session <local_id>」，
///    你在框里点了写「Received permission response for <rid>: <once/always/…> (tool: <工具>)」。
///    在岛上答的（钩子先给了结果）不会写后一行。
///    为什么要读：你在 Claude 的框里答完以后，Claude 不会断开我们的钩子（它只在拒绝不附话、打断回合时才断），
///    岛上收着或显示着的那张卡片自己不知道已经过时了。靠这里的「已答」把它收掉。
/// 2. 它窗口里现在开着哪个 Code 会话：「LocalSessions.setFocusedSession: sessionId=<local_id|session_id|null>」。
///    只报分屏里获得焦点的那一格。换会话时先写 null 再写新的（同一毫秒）；到新会话页写 null；
///    离开 Code 页（去 Chat、Cowork）写一个 null，回来时直接写 id。云端会话是 session_01…。
///    窗口前后、最小化都不写——那个由调用方自己看 Claude 在不在最前面。
///    App 刚启动时如果停在 Chat 页什么都不写，所以读到「Starting app」就先当成没开着会话，等它报新的。
///    Claude 自己也用它判断「你正看着哪个会话」（不给那个会话发通知）。
///
/// 只在主线程用。答框的事从 App 启动时文件的末尾开始读，不回放旧日志；开着哪个会话在启动时往回找最后一行。
/// 日志行首的时间是 Claude 那边的本地时间，按文件修改时间校准（换了时区也对得上）。
final class ClaudeHostPrompts {
    static let shared = ClaudeHostPrompts()

    /// 框出现了。
    struct Emitted: Equatable {
        let rid: String
        let localId: String
        let tool: String
        /// 框出现的时刻（日志行首的时间，精确到秒，已校准；读不出来就用读到这一行的时刻）。
        let at: Date
        /// 读到这一行的时刻。
        let seen: Date
    }

    /// 你在框里答掉了。
    struct Answered: Equatable {
        let rid: String
        let localId: String
        let tool: String
        /// 框出现的时刻（同上）。
        let emittedAt: Date
        /// 你在框里答的时刻（同上）。
        let answeredAt: Date
    }

    struct Events: Equatable {
        var emitted: [Emitted] = []
        var answered: [Answered] = []
    }

    /// Claude 窗口里开着哪个会话。
    enum Focus: Equatable {
        /// 还没读到过（日志里找不到这一行）
        case unknown
        /// 没开着会话（新会话页等）
        case none
        case session(String)
    }

    enum Line: Equatable {
        case emitted(rid: String, tool: String, localId: String, at: Date?)
        case answered(rid: String, tool: String, at: Date?)
        case focused(String?)
        /// Claude 刚启动（之前报的会话作废）
        case appStarted
    }

    /// 往回找「开着哪个会话」的结果。
    enum Scan: Equatable {
        case found(Focus)
        /// 没找到；complete = 那一段整个都看过了（里面确实没换过），否则只看了末尾一截。
        case notFound(complete: Bool)
    }

    static let defaultPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Claude/main.log").path

    /// 一轮最多读多少新字节；落后太多（很久没读、日志暴涨）就跳到末尾前这么多字节接着读。
    private static let readCap: UInt64 = 512 * 1024
    private static let catchUpWindow: UInt64 = 256 * 1024
    /// 启动时往回找「开着哪个会话」最多读多少。
    private static let focusScan: UInt64 = 2 * 1024 * 1024

    private let path: String
    /// 轮换后旧日志改成的名字（main.log → main1.log）。
    private let rotatedPath: String
    private var inode: UInt64 = 0
    private var offset: UInt64 = 0
    /// 出现了、还没看到答掉的框。读到超过 15 分钟的丢掉（钩子 5 分钟就超时了）。
    private var open: [String: Emitted] = [:]
    /// 读到了、还没交给 SessionStore 的事。
    private var events = Events()
    private(set) var focus: Focus = .unknown
    /// 日志行首时间要加上多少秒才是真的时刻（Claude 和我们时区不一样、换了时区时不是 0）。
    private(set) var skew: TimeInterval = 0
    /// 这一段里读到过「开着哪个会话」或「Starting app」。
    private var sawFocusLine = false

    init(path: String = ClaudeHostPrompts.defaultPath) {
        self.path = path
        rotatedPath = (path as NSString).deletingPathExtension + "1.log"
        if let m = Self.mark(path) { inode = m.inode; offset = m.size }
        focus = Self.lastFocus(in: [path, rotatedPath])
    }

    /// 读新追加的完整行，返回这段时间里出现的框和你在 Claude 框里答掉的（都按日志里的顺序）。
    func poll() -> Events {
        ingest()
        defer { events = Events() }
        return events
    }

    /// 现在开着哪个会话（先把新写的行读进来）。
    func currentFocus() -> Focus {
        ingest()
        return focus
    }

    private func ingest() {
        guard let m = Self.mark(path) else { return }
        if m.inode != inode || m.size < offset {
            // 日志轮换（main.log 改名成 main1.log、新开一个）：旧文件上次读到的地方往后还有没读的，先读完
            if m.inode != inode, let old = Self.mark(rotatedPath), old.inode == inode, old.size > offset {
                _ = drain(rotatedPath, from: offset, mark: old, finished: true)
            }
            inode = m.inode
            offset = 0
        }
        guard m.size > offset else { return }
        offset = drain(path, from: offset, mark: m, finished: false)
        if events.emitted.count > 200 { events.emitted.removeFirst(events.emitted.count - 200) }
        if events.answered.count > 200 { events.answered.removeFirst(events.answered.count - 200) }
    }

    /// 读 [from, 文件末尾)；返回读到了哪儿（写到一半的行留给下一轮）。
    /// 落后太多（很久没读、日志暴涨）就只读最后一截，跳过的那段里只找「开着哪个会话」：
    /// 最后一截里没有这种行时，用跳过那段里最后的一行；那段太长看不完又没找到，就当不知道。
    /// - Parameter finished: 轮换下来的旧文件已经写完了，最后一行没有换行也是完整的。
    private func drain(_ file: String, from: UInt64, mark m: Mark, finished: Bool) -> UInt64 {
        sawFocusLine = false
        guard m.size > from + Self.readCap else {
            return from + read(file, from: from, mark: m, alignToLine: false, finished: finished).consumed
        }
        let start = m.size - Self.catchUpWindow
        let used = read(file, from: start, mark: m, alignToLine: true, finished: finished)
        if !sawFocusLine {
            // 跳过的是 [from, start)，加上 start 处被丢掉的半行（read 从下一行开头读起）
            let skippedEnd = start + used.dropped
            switch Self.scanFocus(file, from: from, to: skippedEnd) {
            case .found(let f): focus = f
            case .notFound(complete: true): break
            case .notFound(complete: false): focus = .unknown
            }
        }
        return start + used.consumed
    }

    /// 读 [from, 文件末尾) 里完整的行并处理。
    /// - Parameter alignToLine: from 可能落在一行中间：丢掉第一个换行之前的半行。
    /// - Returns: consumed = 用掉了多少字节（含丢掉的半行）；dropped = 开头丢掉了多少字节。
    private func read(_ file: String, from: UInt64, mark m: Mark, alignToLine: Bool, finished: Bool) -> (consumed: UInt64, dropped: UInt64) {
        let end = min(m.size, from + Self.readCap)
        guard end > from, let h = FileHandle(forReadingAtPath: file) else { return (0, 0) }
        defer { try? h.close() }
        do { try h.seek(toOffset: from) } catch { return (0, 0) }
        var chunk = h.readData(ofLength: Int(end - from))
        var dropped: UInt64 = 0
        if alignToLine {
            guard let nl = chunk.firstIndex(of: 0x0A) else { return (0, 0) }
            dropped = UInt64(nl - chunk.startIndex + 1)
            chunk = chunk.suffix(from: nl + 1)
        }
        let usable: Data
        if finished && end == m.size {
            usable = chunk
        } else {
            guard let lastNL = chunk.lastIndex(of: 0x0A) else { return (dropped, dropped) }
            usable = chunk.prefix(through: lastNL)
        }
        if end == m.size { calibrate(usable, mtime: m.mtime) }
        handle(String(decoding: usable, as: UTF8.self))
        return (dropped + UInt64(usable.count), dropped)
    }

    /// 读到了文件末尾：最后一行的时间应该就是文件的修改时间。两者差的按 15 分钟取整当时差。
    private func calibrate(_ data: Data, mtime: Date) {
        let tail = String(decoding: data.suffix(4096), as: UTF8.self)
        for raw in tail.split(separator: "\n").reversed() {
            guard raw.utf8.count >= 19, let stamp = Self.stampFormatter.date(from: String(raw.prefix(19))) else { continue }
            let d = mtime.timeIntervalSince(stamp)
            let snapped = (d / 900).rounded() * 900
            if abs(d - snapped) < 120 { skew = snapped }
            return
        }
    }

    private func handle(_ text: String) {
        let now = Date()
        open = open.filter { now.timeIntervalSince($0.value.seen) < 15 * 60 }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            // 快速跳过无关的行
            guard raw.contains("permission re") || raw.contains("setFocusedSession") || raw.contains("Starting app") else { continue }
            switch Self.parse(String(raw)) {
            case .emitted(let rid, let tool, let localId, let at)?:
                let e = Emitted(rid: rid, localId: localId, tool: tool, at: at.map { $0 + skew } ?? now, seen: now)
                open[rid] = e
                events.emitted.append(e)
            case .answered(let rid, let tool, let at)?:
                if let o = open.removeValue(forKey: rid) {
                    events.answered.append(Answered(rid: rid, localId: o.localId, tool: o.tool.isEmpty ? tool : o.tool,
                                                    emittedAt: o.at, answeredAt: at.map { $0 + skew } ?? now))
                }
            case .focused(let id)?:
                focus = id.map(Focus.session) ?? .none
                sawFocusLine = true
            case .appStarted?:
                focus = .none
                sawFocusLine = true
                open.removeAll()        // 重启了，之前的框都没了
            case nil:
                break
            }
        }
    }

    /// 单独一行日志的意思（纯函数，可以单独测）。
    static func parse(_ line: String) -> Line? {
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        let stamp = ns.length >= 19 ? stampFormatter.date(from: ns.substring(to: 19)) : nil
        if let m = emittedRE.firstMatch(in: line, range: full) {
            return .emitted(rid: ns.substring(with: m.range(at: 1)),
                            tool: ns.substring(with: m.range(at: 2)),
                            localId: ns.substring(with: m.range(at: 3)),
                            at: stamp)
        }
        if let m = answeredRE.firstMatch(in: line, range: full) {
            return .answered(rid: ns.substring(with: m.range(at: 1)), tool: ns.substring(with: m.range(at: 2)), at: stamp)
        }
        if let m = focusRE.firstMatch(in: line, range: full) {
            let v = ns.substring(with: m.range(at: 1))
            return .focused(v == "null" ? nil : v)
        }
        if appStartRE.firstMatch(in: line, range: full) != nil { return .appStarted }
        return nil
    }

    /// 启动时往回找最后一行「setFocusedSession」：先找 main.log，main.log 整个看完都没有再找轮换下来的 main1.log。
    /// 先碰到「Starting app」说明 Claude 重启以后还没报过：没开着会话。main.log 太长只看了末尾、又没找到：不知道。
    static func lastFocus(in files: [String]) -> Focus {
        for f in files {
            guard let m = mark(f) else { continue }
            switch scanFocus(f, from: 0, to: m.size) {
            case .found(let focus): return focus
            case .notFound(complete: false): return .unknown
            case .notFound(complete: true): continue
            }
        }
        return .unknown
    }

    /// 在 [from, to) 里往回找最后一行「开着哪个会话」（或 Claude 重启）。最多看末尾 2MB。
    static func scanFocus(_ file: String, from lo: UInt64, to hi: UInt64) -> Scan {
        guard hi > lo else { return .notFound(complete: true) }
        guard let h = FileHandle(forReadingAtPath: file) else { return .notFound(complete: false) }
        defer { try? h.close() }
        let start = hi - lo > focusScan ? hi - focusScan : lo
        do { try h.seek(toOffset: start) } catch { return .notFound(complete: false) }
        var data = h.readData(ofLength: Int(hi - start))
        // 只看了末尾一截：第一行可能是半行，不要
        if start > lo, let nl = data.firstIndex(of: 0x0A) { data = data.suffix(from: nl + 1) }
        let text = String(decoding: data, as: UTF8.self)
        for raw in text.split(separator: "\n").reversed() where raw.contains("setFocusedSession") || raw.contains("Starting app") {
            switch parse(String(raw)) {
            case .focused(let id)?: return .found(id.map(Focus.session) ?? .none)
            case .appStarted?: return .found(.none)
            default: continue
            }
        }
        return .notFound(complete: start == lo)
    }

    /// 行首「2026-12-08 13:16:28」，本地时间。
    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    // swiftlint:disable force_try
    private static let emittedRE = try! NSRegularExpression(
        pattern: #"Emitted tool permission request (\S+) for (\S+) in session (local_[A-Za-z0-9-]{1,64})\b"#)
    private static let answeredRE = try! NSRegularExpression(
        pattern: #"Received permission response for ([^\s:]+): \S+ \(tool: ([^)]*)\)"#)
    private static let focusRE = try! NSRegularExpression(
        pattern: #"LocalSessions\.setFocusedSession: sessionId=(null|local_[A-Za-z0-9-]{1,64}|session_[A-Za-z0-9]{1,64})\s*$"#)
    private static let appStartRE = try! NSRegularExpression(
        pattern: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} \[info\] Starting app \{\s*$"#)
    // swiftlint:enable force_try

    /// 日志里的工具名和钩子给的工具名是不是同一个。内置工具两边一样（Bash、AskUserQuestion）；
    /// MCP 工具钩子给「mcp__服务__工具」，日志里可能写成「服务:工具」，比较最后那一段。
    static func sameTool(_ hookTool: String?, _ logTool: String) -> Bool {
        guard let hookTool, !hookTool.isEmpty, !logTool.isEmpty else { return false }
        if hookTool.caseInsensitiveCompare(logTool) == .orderedSame { return true }
        let a = hookTool.components(separatedBy: "__").last ?? hookTool
        let b = logTool.split(separator: ":").last.map(String.init) ?? logTool
        return a.caseInsensitiveCompare(b) == .orderedSame
    }

    struct Mark { let inode: UInt64; let size: UInt64; let mtime: Date }

    private static func mark(_ path: String) -> Mark? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let t = st.st_mtimespec
        return Mark(inode: UInt64(st.st_ino), size: UInt64(max(0, st.st_size)),
                    mtime: Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1e9))
    }
}

/// 把 Claude 日志里的框（rid）对到岛上的卡片：框一出现就认领一张卡片，答掉时只收那一张。
/// 规则：同一个会话、同一个工具（工具名对不上时那个会话只有一张候选才算），卡片到岛上的时刻在框出现前 3 秒到后 6 秒之间，
/// 按出现的先后认领最早的那张。刚收掉的卡片（你点了关闭、跳回去）留 20 秒的「墓碑」也参与认领，
/// 这样它的框后来答掉了不会算到下一张头上。纯逻辑，不碰界面，可以单独测。
struct ClaudeHostBinder {
    struct Card: Equatable {
        let id: String
        let localId: String
        let tool: String?
        let createdAt: Date
    }

    private var live: [String: Card] = [:]
    private var tombs: [(card: Card, removedAt: Date)] = []
    /// 还没认领到卡片的框（卡片可能晚几秒才到）。
    private var pending: [ClaudeHostPrompts.Emitted] = []
    /// rid → 认领的卡片 id（可能是墓碑）。
    private var owner: [String: (card: String, at: Date)] = [:]

    init() {}

    /// 现在岛上（收着、排着、显示着）的 Claude 桌面版卡片。不见了的记成墓碑。
    mutating func observe(_ cards: [Card], now: Date) {
        let ids = Set(cards.map(\.id))
        for (id, c) in live where !ids.contains(id) { tombs.append((c, now)) }
        live = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        tombs.removeAll { now.timeIntervalSince($0.removedAt) > 20 }
        pending.removeAll { now.timeIntervalSince($0.seen) > 15 }
        owner = owner.filter { now.timeIntervalSince($0.value.at) < 15 * 60 }
        bindPending(now: now)
    }

    /// 新读到的框（日志里的顺序）。
    mutating func add(_ emitted: [ClaudeHostPrompts.Emitted], now: Date) {
        pending.append(contentsOf: emitted.filter { owner[$0.rid] == nil })
        bindPending(now: now)
    }

    /// 框答掉了：返回要收掉的卡片（还在岛上的那张）；对应的卡片已经没了就返回 nil。
    mutating func answered(_ a: ClaudeHostPrompts.Answered, now: Date) -> String? {
        if let o = owner[a.rid] { return live[o.card] != nil ? o.card : nil }
        // 还没认领到：最后再找一次，卡片必须在你答之前就有了
        guard let i = pending.firstIndex(where: { $0.rid == a.rid }) else { return nil }
        let e = pending.remove(at: i)
        guard let c = pick(e, answeredAt: a.answeredAt) else { return nil }
        owner[e.rid] = (c.id, now)
        return live[c.id] != nil ? c.id : nil
    }

    /// 测试用：这个框认领了哪张卡片。
    func owner(of rid: String) -> String? { owner[rid]?.card }

    private mutating func bindPending(now: Date) {
        var rest: [ClaudeHostPrompts.Emitted] = []
        for e in pending {
            if let c = pick(e, answeredAt: nil) { owner[e.rid] = (c.id, now) } else { rest.append(e) }
        }
        pending = rest
    }

    private func pick(_ e: ClaudeHostPrompts.Emitted, answeredAt: Date?) -> Card? {
        let bound = Set(owner.values.map(\.card))
        let all = Array(live.values) + tombs.map(\.card)
        let cands = all.filter { c in
            guard c.localId == e.localId, !bound.contains(c.id) else { return false }
            let d = c.createdAt.timeIntervalSince(e.at)
            guard d > -3, d < 6 else { return false }
            // 日志时间往下取整到秒：答的那一秒之内来的还可能是它，再晚的是下一个
            if let a = answeredAt, c.createdAt.timeIntervalSince(a) >= 1 { return false }
            return true
        }
        let byTool = cands.filter { ClaudeHostPrompts.sameTool($0.tool, e.tool) }
        let pool = byTool.isEmpty ? (cands.count == 1 ? cands : []) : byTool
        return pool.min { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id < $1.id }
    }
}
