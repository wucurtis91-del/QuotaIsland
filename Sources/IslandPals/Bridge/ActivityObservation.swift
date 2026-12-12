import Foundation
import SQLite3

/// Local state changes supplement hooks. Do not pass transcripts, prompts or SQL error text to the UI.
struct LocalNotice {
    let event: String
    let session: String
    var title: String? = nil
    var turn: String? = nil
    var tool: String? = nil
    var date: Date? = nil
    var item: String? = nil
    var files: [String] = []

    func message(_ agent: AgentKind) -> [String:Any] {
        var data: [String:Any] = ["event":event, "agent":agent.rawValue, "session":session, "observed":true,
                                  "ts":(date ?? Date()).timeIntervalSince1970]
        data["title"] = title
        data["turnID"] = turn
        data["tool"] = tool
        data["toolID"] = item
        if event == "PreCompact", item != nil { data["compactCompleted"] = true }
        if !files.isEmpty { data["verifiedWrites"] = files }
        return data
    }
}

/// Includes the inode for atomic rewrites. Avoid polling contents of unchanged files.
struct LocalStamp: Equatable {
    let inode: UInt64
    let size: Int64
    let seconds: Int
    let nanos: Int
    init?(_ url:URL) {
        var info = stat()
        guard stat(url.path,&info) == 0 else { return nil }
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
    }
    static func database(_ url: URL) -> [LocalStamp?] {
        [LocalStamp(url), LocalStamp(URL(fileURLWithPath:url.path + "-wal"))]
    }
}

struct ActivityDB {
    let url: URL
    init(_ url: URL) { self.url = url }

    /// Return nil for every partial/error result, including busy and unknown schema.
    func rows(_ sql: String) -> [[String?]]? {
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        guard sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,nil) == SQLITE_OK else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        var result: [[String?]] = []
        let count = sqlite3_column_count(stmt)
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                result.append((0..<count).map { sqlite3_column_text(stmt,$0).map { String(cString:$0) } })
            case SQLITE_DONE: return result
            default: return nil
            }
        }
    }

    func parents(_ sql: String) -> [String:String]? {
        guard let rows = rows(sql) else { return nil }
        var links = [String:String]()
        for row in rows {
            guard let child = row[0], let parent = row[1], !child.isEmpty, !parent.isEmpty,
                  child != parent, child.count < 200, parent.count < 200 else { continue }
            links[child] = parent
        }
        return links
    }

    static func newest(_ prefix: String, under home: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath:home.path)) ?? []
        return names.compactMap { name -> (Int,String)? in
            guard name.hasPrefix(prefix), name.hasSuffix(".sqlite"),
                  let v = Int(name.dropFirst(prefix.count).dropLast(7)), v >= 0 else { return nil }
            return (v,name)
        }.max { $0.0 < $1.0 }.map { home.appendingPathComponent($0.1) }
    }
}

/// Missing in two consecutive successful directory/catalog reads. A failed
/// read, a database migration or a whole batch being evicted isn't a deletion.
struct Disappearance {
    private var tracked = Set<String>()
    private(set) var pending = Set<String>()
    mutating func observe(_ present: Set<String>) -> Set<String> {
        let absent = tracked.subtracting(present)
        defer { tracked = present }
        if absent.count > 8 { pending = []; return [] }
        let confirmed = pending.subtracting(present)
        pending = absent
        return confirmed
    }
}

final class CodexActivityReader {
    /// Only same-launch, recent desktop heartbeats may extend an existing Work
    /// turn. No account IDs, prompts or timeline records are selected.
    static func activeWork(home: URL, launch: UUID, now: Date) -> [String:Date] {
        let db = ActivityDB(home.appendingPathComponent("sqlite/codex.db"))
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        guard let rows = db.rows("""
            SELECT thread_id, max(observed_at_ms) FROM active_chat_turns
            WHERE launch_id = '\(launch.uuidString)' COLLATE NOCASE
                AND observed_at_ms BETWEEN \(ms-120000) AND \(ms+5000)
            GROUP BY thread_id LIMIT 256
            """) else { return [:] }
        var signals = [String:Date]()
        for row in rows {
            guard let id = row[0], UUID(uuidString:id) != nil, let stamp = row[1].flatMap(Double.init) else { continue }
            signals[id] = Date(timeIntervalSince1970:stamp / 1000)
        }
        return signals
    }

    private let home: URL
    private(set) var parents = [String:String]()
    private var pendingChanges = [Int64:Date]()
    private var stateURL: URL?
    private var historyURL: URL?
    private var nextDiscovery = Date.distantPast
    private var stateStamp: [LocalStamp?] = []
    private var historyStamp: [LocalStamp?] = []
    private var old: [String: Bool] = [:]
    private var paths: [String: String] = [:]
    private var missing = Disappearance()
    private var high: Int64?
    private var turnStatus: [String: String] = [:]
    private var seen: [String:Date] = [:]
    private var hasEnd = false
    private var since: Date?

    init(home: URL) { self.home = home }

    func scan(now: Date) -> [LocalNotice] {
        if since == nil { since = now }
        if now >= nextDiscovery {
            nextDiscovery = now.addingTimeInterval(15)
            if let db = ActivityDB.newest("state_",under:home), stateURL != db {
                stateURL = db; stateStamp = []; old = [:]; paths = [:]; missing = Disappearance()
            }
            if let db = ActivityDB.newest("thread_history_", under:home), historyURL != db {
                historyURL = db; historyStamp = []; high = nil; turnStatus = [:]; seen = [:]
            }
        }
        var out = [LocalNotice]()
        if let stateURL { out += catalog(stateURL) }
        if let historyURL { out += history(historyURL, now:now) }
        return out
    }

    private func catalog(_ url: URL) -> [LocalNotice] {
        let stamp = LocalStamp.database(url)
        guard let file = stamp[0], stamp != stateStamp || !missing.pending.isEmpty else { return [] }
        let db = ActivityDB(url)
        guard let rows = db.rows("SELECT id,archived,name,rollout_path FROM threads")
                ?? db.rows("SELECT id,archived,NULL,NULL FROM threads") else { return [] }
        if let prior = stateStamp.first ?? nil, prior.inode != file.inode {
            old = [:]; paths = [:]; missing = Disappearance()
        }
        parents = db.parents("""
            SELECT id, CASE WHEN json_valid(source)
                THEN json_extract(source,'$.subagent.thread_spawn.parent_thread_id') END
            FROM threads WHERE source LIKE '%thread_spawn%'
            """) ?? [:]
        stateStamp = stamp
        var current: [String:Bool] = [:], out = [LocalNotice]()
        for row in rows {
            guard let id = row[0], !id.isEmpty, let raw = row[1], ["0","1"].contains(raw) else { return [] }
            let flag = raw == "1"
            current[id] = flag
            paths[id] = row[3]
            if let previous = old[id], previous != flag {
                out.append(LocalNotice(event:flag ? "SessionArchived" : "SessionRestored",session:id,title:row[2]))
            }
        }
        for id in missing.observe(Set(current.keys)) {
            // A rebuilt search index can temporarily omit conversations that are still on disk.
            if let file = paths[id], file.hasPrefix(home.path + "/") {
                let other = home.appendingPathComponent("archived_sessions").appendingPathComponent((file as NSString).lastPathComponent).path
                if [file,other,file+".zst",other+".zst"].contains(where: FileManager.default.fileExists(atPath:)) { continue }
            }
            out.append(LocalNotice(event:"SessionDeleted",session:id))
        }
        old = current
        paths = paths.filter { current[$0.key] != nil || missing.pending.contains($0.key) }
        return out
    }

    private static let toolNames = ["webSearch":"web_search","imageView":"view_file","fileChange":"apply_patch",
                                    "commandExecution":"exec_command","subAgentActivity":"spawn_agent",
                                    "collabAgentToolCall":"spawn_agent","imageGeneration":"image_generation"]

    private func history(_ url: URL, now: Date) -> [LocalNotice] {
        let stamp = LocalStamp.database(url)
        guard let file = stamp[0], stamp != historyStamp else { return [] }
        let db = ActivityDB(url)
        guard let raw = db.rows("SELECT ifnull(max(rowid),0) FROM thread_items")?.first?[0], let end = Int64(raw),
              let turns = db.rows("SELECT thread_id,turn_id,status,completed_at FROM thread_turns ORDER BY rowid DESC LIMIT 256") else { return [] }
        let reset = high == nil || (high ?? 0) > end || (historyStamp.first ?? nil)?.inode != file.inode
        if reset {
            high = end; seen = [:]; pendingChanges = [:]
            hasEnd = db.rows("SELECT completed_at_ms FROM thread_items LIMIT 0") != nil
        }
        var out = [LocalNotice]()
        let cutoff = max((since ?? now).addingTimeInterval(-1), now.addingTimeInterval(-90))
        if let high, high < end {
            // Only metadata here. For file changes, query just status and affected paths below.
            let stampExpr = hasEnd ? "ifnull(completed_at_ms,created_at_ms)" : "created_at_ms"
            guard let rows = db.rows("SELECT thread_id,turn_id,item_id,item_type,\(stampExpr),rowid FROM thread_items WHERE rowid > \(max(high,end-2048)) AND rowid <= \(end) ORDER BY rowid") else { return [] }
            seen = seen.filter { now.timeIntervalSince($0.value) < 180 }
            for row in rows {
                guard let id = row[0], let turn = row[1], let item = row[2], let type = row[3],
                      let ms = row[4].flatMap(Double.init) else { continue }
                let date = Date(timeIntervalSince1970:ms / 1000)
                let key = id + ":" + turn + ":" + item
                guard date >= cutoff, date <= now.addingTimeInterval(5), seen[key] == nil else { continue }
                if type == "fileChange", let rowID = row[5].flatMap(Int64.init) {
                    pendingChanges[rowID] = date
                }
                if type == "contextCompaction" {
                    out.append(LocalNotice(event:"PreCompact",session:id,turn:turn,date:date,item:item))
                } else if let tool = Self.toolNames[type], now.timeIntervalSince(date) < 8 {
                    out.append(LocalNotice(event:"PreToolUse",session:id,turn:turn,tool:tool,date:date,item:item))
                } else { continue }
                seen[key] = now
            }
        }
        out += confirmedChanges(db, since:cutoff)
        var current = [String:String]()
        for row in turns.reversed() {
            guard let id = row[0], let turn = row[1], let status = row[2] else { continue }
            let key = id + ":" + turn
            current[key] = status
            guard !reset, turnStatus[key] != status, ["failed","interrupted"].contains(status),
                  let seconds = row[3].flatMap(Double.init) else { continue }
            let date = Date(timeIntervalSince1970:seconds)
            guard date >= cutoff, date <= now.addingTimeInterval(5) else { continue }
            out.append(LocalNotice(event: status == "failed" ? "StopFailure" : "Interrupt",session:id,turn:turn,date:date))
        }
        turnStatus = current; self.high = end; historyStamp = stamp
        return out
    }

    /// In-progress items can be updated in place. Never pass diffs or tool output to the app.
    private func confirmedChanges(_ db: ActivityDB, since cutoff: Date) -> [LocalNotice] {
        pendingChanges = pendingChanges.filter { $0.value >= cutoff }
        guard !pendingChanges.isEmpty else { return [] }
        let ids = pendingChanges.keys.sorted().suffix(64)
        let values = ids.map(String.init).joined(separator:",")
        guard let rows = db.rows("""
            SELECT i.rowid, i.thread_id, i.turn_id, i.item_id, json_extract(i.item_json,'$.status'),
                   json_extract(c.value,'$.path'),json_extract(c.value,'$.kind.type')
            FROM thread_items i LEFT JOIN json_each(i.item_json, '$.changes') c ON c.key < 24
            WHERE i.rowid IN (\(values)) AND i.item_type='fileChange' AND json_valid(i.item_json)
            ORDER BY i.rowid,c.key
            """) else { return [] }
        var byRow = [Int64:LocalNotice]()
        var remaining = [Int64:Date]()
        for row in rows {
            guard let number = row[0].flatMap(Int64.init),let date = pendingChanges[number],
                  let id = row[1], let turn = row[2], let item = row[3] else { continue }
            if row[4] == "inProgress" { remaining[number] = date; continue }
            guard row[4] == "completed", let path = row[5], !path.isEmpty, row[6] != "delete" else { continue }
            byRow[number,default:LocalNotice(event:"FileWritten",session:id,turn:turn,date:date,item:item)].files.append(path)
        }
        pendingChanges = remaining
        return ids.compactMap { byRow[$0] }
    }
}

/// Bounded, incremental JSONL reader. A line split over multiple writes is decoded
/// only on its newline. After file replacement, the consumer validates event age.
struct LocalLines {
    private var offset: UInt64 = 0
    private var partial = Data()
    private var discard = false
    private var stamp: LocalStamp?
    mutating func read(_ url: URL, baseline: Bool, limit: Int = 512 * 1024, consume: (Data)->Void) {
        guard let current = LocalStamp(url), current != stamp, current.size >= 0 else { return }
        let end = UInt64(current.size)
        if baseline { stamp = current; offset = end; return }
        if current.inode != stamp?.inode || offset > end || end == offset {
            offset = 0; partial.removeAll(); discard = false
        }
        if end - offset > limit {
            offset = end - UInt64(limit); partial.removeAll(); discard = true
        }
        guard let h = try? FileHandle(forReadingFrom:url) else { return }
        defer { try? h.close() }
        guard (try? h.seek(toOffset:offset)) != nil else { return }
        while offset < end {
            guard let d = try? h.read(upToCount:Int(min(end-offset,65536))), !d.isEmpty else { return }
            offset += UInt64(d.count)
            partial.append(d)
            while let lf = partial.firstIndex(of:10) {
                if !discard { consume(Data(partial[..<lf])) }
                partial = partial.suffix(from:lf+1)
                discard = false
            }
            if partial.count > 262144 { partial.removeAll(); discard = true }
        }
        stamp = current
    }
}

final class AntigravityActivityReader {
    private let home: URL
    private var since: Date?
    private var missing = Disappearance()
    private var archived = [String:Bool]()
    private var annotationStamps = [String:LocalStamp]()
    private var dbStamp: [LocalStamp?] = []
    private(set) var parents = [String:String]()
    private var dbFlags = [String:Bool]()
    private var physical = Set<String>()
    private var archivedMoves = Set<String>()
    private var folders = Set<String>()
    private var brainStamp: LocalStamp?
    private var tails = [String:LocalLines]()
    private var checkpoints = [String:Int]()
    private let seconds = ISO8601DateFormatter()
    private let millis: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(home: URL) { self.home = home }

    func scan(now: Date) -> [LocalNotice] {
        let first = since == nil
        if first { since = now }
        var out = [LocalNotice]()
        let files = home.appendingPathComponent("conversations")
        let existing = try? FileManager.default.contentsOfDirectory(atPath:files.path)
        let previousFiles = physical
        if let existing {
            physical = Set(existing.compactMap { name -> String? in
                let url = files.appendingPathComponent(name)
                let id = url.deletingPathExtension().lastPathComponent
                guard ["db","pb"].contains(url.pathExtension), UUID(uuidString:id) != nil else { return nil }
                return id
            })
        }
        // Use only the unindexed archive flag. Mixed chunks mean an update is in progress.
        let db = home.appendingPathComponent("conversation_summaries.db")
        let stamp = LocalStamp.database(db)
        var changes = [String:Bool]()
        if stamp[0] != nil, dbStamp != stamp {
            let index = ActivityDB(db)
            if let map = index.parents("SELECT conversation_id,parent_conversation_id FROM conversation_summaries WHERE parent_conversation_id IS NOT NULL") {
                parents = map
            }
            if let rows = index.rows("""
               SELECT conversation_id, min(CAST(archived AS INTEGER)), max(CAST(archived AS INTEGER))
               FROM conversations_fts GROUP BY conversation_id
               """) {
                let present = Set(rows.compactMap { $0[0] })
                dbFlags = dbFlags.filter { present.contains($0.key) }
                for row in rows {
                    guard let id = row[0], UUID(uuidString:id) != nil, row[1] == row[2], let value = row[1],
                          ["0","1"].contains(value) else { continue }
                    let flag = value == "1"
                    if dbFlags[id] != flag { changes[id] = flag }
                    dbFlags[id] = flag
                }
                dbStamp = stamp
            }
        }
        let annotations = home.appendingPathComponent("annotations")
        if let names = try? FileManager.default.contentsOfDirectory(atPath:annotations.path) {
            for name in names where name.hasSuffix(".pbtxt") {
                let id = String(name.dropLast(6))
                let url = annotations.appendingPathComponent(name)
                guard UUID(uuidString:id) != nil, let info = LocalStamp(url),
                      annotationStamps[id] != info, info.size < 524288,
                      let text = try? String(contentsOf:url,encoding:.utf8) else { continue }
                annotationStamps[id] = info
                if let flag = Self.archiveFlag(text) {
                    changes[id] = flag
                } else if text.hasPrefix("title:"), !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    changes[id] = changes[id] ?? dbFlags[id] ?? false
                }
            }
        }
        for (id,flag) in changes {
            if let previous = archived[id], previous != flag {
                out.append(LocalNotice(event:flag ? "SessionArchived" : "SessionRestored",session:id))
            }
            archived[id] = flag
        }
        for id in physical where archived[id] == nil { archived[id] = false }
        if existing != nil {
            // An archive can move the physical file. Keep it tracked until the
            // archive marker itself vanishes, including across the second scan.
            archivedMoves.formUnion(previousFiles.subtracting(physical))
            archivedMoves.formUnion(missing.pending)
            archivedMoves = archivedMoves.filter { id in
                !physical.contains(id) && archived[id] == true && (dbFlags[id] == true ||
                    FileManager.default.fileExists(atPath:annotations.appendingPathComponent(id+".pbtxt").path))
            }
            for id in missing.observe(physical.union(archivedMoves)) {
                out.append(LocalNotice(event:"SessionDeleted",session:id))
                archived[id] = nil; dbFlags[id] = nil; annotationStamps[id] = nil
                tails[id] = nil; checkpoints[id] = nil
            }
        }
        let brain = home.appendingPathComponent("brain")
        if let info = LocalStamp(brain), brainStamp != info,
           let entries = try? FileManager.default.contentsOfDirectory(atPath:brain.path) {
            folders = Set(entries.filter { UUID(uuidString:$0) != nil })
            brainStamp = info
            tails = tails.filter { folders.contains($0.key) }
        }
        let cutoff = max((since ?? now).addingTimeInterval(-1),now.addingTimeInterval(-90))
        for id in folders {
            let path = brain.appendingPathComponent(id + "/.system_generated/logs/transcript.jsonl")
            var tail = tails[id] ?? LocalLines()
            tail.read(path,baseline:first) { line in
                guard line.range(of:Data("\"CHECKPOINT\"".utf8)) != nil,
                      let item = try? JSONSerialization.jsonObject(with:line) as? [String:Any],
                      item["source"] as? String == "SYSTEM", item["type"] as? String == "CHECKPOINT",
                      item["status"] as? String == "DONE", let step = item["step_index"] as? Int,
                      step > (self.checkpoints[id] ?? -1), let timestamp = item["created_at"] as? String,
                      let date = self.seconds.date(from:timestamp) ?? self.millis.date(from:timestamp),
                      date >= cutoff, date <= now.addingTimeInterval(5) else { return }
                self.checkpoints[id] = step
                out.append(LocalNotice(event:"PreCompact",session:id,date:date,item:"checkpoint-\(step)"))
            }
            tails[id] = tail
        }
        return out
    }

    private static func archiveFlag(_ text: String) -> Bool? {
        for line in text.split(whereSeparator:\.isNewline) {
            let fields = line.split(separator:":",maxSplits:1)
            guard fields.count == 2, fields[0] == "archived" || fields[0] == "is_archived" else { continue }
            switch fields[1].trimmingCharacters(in:.whitespaces) {
            case "true", "1": return true
            case "false", "0": return false
            default: break
            }
        }
        return nil
    }
}

/// One low-priority, coalesced timer for all supplemental reads. Re-enabling a
/// provider takes a fresh baseline instead of reporting changes from its time off.
final class ActivityObservation {
    var onEvent: ((AgentKind,LocalNotice)->Void)?
    var onFamilies: ((AgentKind,[String:String])->Void)?
    private var families = [AgentKind:[String:String]]()
    private let queue = DispatchQueue(label:"islandpals.activity-observation", qos:.utility)
    private var timer: DispatchSourceTimer?
    private var codex: CodexActivityReader?
    private var ag: [AntigravityActivityReader] = []
    private var nextConfig = Date.distantPast

    func start() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue:queue)
        source.schedule(deadline:.now(), repeating:1.6, leeway:.milliseconds(320))
        source.setEventHandler { [weak self] in self?.poll() }
        timer = source
        source.resume()
    }
    deinit { timer?.cancel() }
    private func poll() {
        let now = Date()
        if now >= nextConfig {
            nextConfig = now.addingTimeInterval(10)
            if HookInstaller.shared.status(.codex).pointsAtThisApp {
                if codex == nil { codex = CodexActivityReader(home:CodexSidebarTitles.home) }
            } else { codex = nil }
            if HookInstaller.shared.status(.antigravity).pointsAtThisApp {
                if ag.isEmpty {
                    let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
                    ag = ["antigravity","antigravity-cli","antigravity-ide"].map { AntigravityActivityReader(home:root.appendingPathComponent($0)) }
                }
            } else { ag = [] }
        }
        let events = (codex?.scan(now:now) ?? []).map { (AgentKind.codex,$0) }
            + ag.flatMap { $0.scan(now:now) }.map { (AgentKind.antigravity,$0) }
        let combined = ag.reduce(into:[String:String]()) { $0.merge($1.parents) { first,_ in first } }
        let maps: [AgentKind:[String:String]] = [.codex:codex?.parents ?? [:],.antigravity:combined]
        let changed = maps.filter { families[$0.key] != $0.value }
        families = maps
        if !events.isEmpty || !changed.isEmpty {
            DispatchQueue.main.async { [weak self] in
                for (agent,map) in changed { self?.onFamilies?(agent,map) }
                for (agent,notice) in events { self?.onEvent?(agent,notice) }
            }
        }
    }
}
