import Foundation
import SQLite3

enum WorkerState: String, Codable {
    case running, done, failed, stopped, unknown
}

struct CodexWorker: Identifiable, Equatable {
    let id: String
    let name: String
    let state: WorkerState
}

struct CodexWorkerGroup: Equatable {
    let parent: String
    let started: Date
    let updated: Date
    let reported: Bool
    let workers: [CodexWorker]
    var running: Int { workers.filter { $0.state == .running }.count }
}

enum WorkReports {
    static let directory = URL(fileURLWithPath: "/tmp/quotaisland-work-\(getuid())", isDirectory: true)
    private struct Report: Decodable {
        let version, run, revision: Int
        let parent: String
        let started, updated: Double
        let end: Bool
        let children: [String: WorkerState]
    }

    static func read(at dir: URL = directory, now: Date = Date()) -> [String: CodexWorkerGroup] {
        var info = stat()
        guard lstat(dir.path, &info) == 0, info.st_uid == getuid(),
              (info.st_mode & S_IFMT) == S_IFDIR, info.st_mode & 0o077 == 0,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                                      options: .skipsHiddenFiles) else { return [:] }
        var groups: [String: CodexWorkerGroup] = [:]
        for file in files where file.pathExtension == "json" {
            guard UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
                  lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
                  info.st_mode & 0o077 == 0, info.st_size <= 65536,
                  now.timeIntervalSince1970 - Double(info.st_mtimespec.tv_sec) < 902,
                  let data = try? Data(contentsOf: file), let r = try? JSONDecoder().decode(Report.self, from: data),
                  r.version == 1, r.run > 0, r.revision > 0, !r.end, !r.children.isEmpty,
                  r.parent == file.deletingPathExtension().lastPathComponent, r.children.count <= 64,
                  r.children.keys.allSatisfy({ !$0.isEmpty && $0.count <= 80 && $0.rangeOfCharacter(from: .controlCharacters) == nil }),
                  r.started <= r.updated, (-2...900).contains(now.timeIntervalSince1970 - r.updated) else { continue }
            groups[r.parent] = CodexWorkerGroup(parent: r.parent, started: Date(timeIntervalSince1970: r.started),
                updated: Date(timeIntervalSince1970: r.updated), reported: true,
                workers: r.children.keys.sorted().map { CodexWorker(id: $0, name: $0, state: r.children[$0]!) })
        }
        return groups
    }
}

/// thread_spawn_edges identifies children. Its "open" state only means a thread
/// can receive another turn. Use the child's actual rollout lifecycle to label it.
final class CodexWorkerReader {
    private let home: URL
    private var cache: [String: (date: Date, size: UInt64, state: WorkerState)] = [:]
    init(home: URL) { self.home = home }

    static func lastLifecycle(in bytes: Data) -> WorkerState {
        let json = JSONDecoder()
        struct Envelope: Decodable {
            let type: String
            let payload: Payload
            struct Payload: Decodable { let type: String }
        }
        for line in bytes.split(separator: 10).reversed() {
            guard line.prefix(180).range(of: Data("event_msg".utf8)) != nil,
                  let row = try? json.decode(Envelope.self, from: line), row.type == "event_msg" else { continue }
            switch row.payload.type {
            case "task_started", "turn_started": return .running
            case "task_complete", "turn_complete": return .done
            case "turn_aborted": return .stopped
            case "turn_failed": return .failed
            default: continue
            }
        }
        return .unknown
    }

    private func lifecycle(at path: String) -> WorkerState {
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard ["sessions", "archived_sessions"].contains(where: { file.path.hasPrefix(home.appendingPathComponent($0).path + "/") }),
              file.pathExtension == "jsonl",
              let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = attrs.contentModificationDate, let size = attrs.fileSize else { return .unknown }
        if let old = cache[path], old.date == date, old.size == UInt64(size) { return old.state }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return .unknown }
        defer { try? handle.close() }
        let bytes = min(262144, size)
        guard (try? handle.seek(toOffset: UInt64(size - bytes))) != nil,
              let data = try? handle.read(upToCount: bytes) else { return .unknown }
        let state = Self.lastLifecycle(in: data)
        if cache.count > 512 { cache.removeAll() }
        cache[path] = (date, UInt64(size), state)
        return state
    }

    func groups(parents: [String: Date]) -> [String: CodexWorkerGroup] {
        var groups = WorkReports.read()
        guard !parents.isEmpty else { return groups }
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(home.appendingPathComponent("state_5.sqlite").path, &db, SQLITE_OPEN_READONLY, nil)
        defer { if let db { sqlite3_close(db) } }
        guard opened == SQLITE_OK else { return groups }
        var stmt: OpaquePointer?
        let query = """
        SELECT t.id, t.agent_path, t.agent_nickname, e.status, t.rollout_path, t.updated_at
          FROM thread_spawn_edges e JOIN threads t ON t.id=e.child_thread_id
         WHERE e.parent_thread_id=? AND t.updated_at>=?
         ORDER BY t.updated_at DESC, t.id LIMIT 64
        """
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return groups }
        defer { sqlite3_finalize(stmt) }
        func string(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        for (parent, start) in parents where groups[parent] == nil {
            sqlite3_reset(stmt)
            var children: [CodexWorker] = []
            var updated = start
            parent.withCString { ptr in
                sqlite3_bind_text(stmt, 1, ptr, -1, nil)
                sqlite3_bind_int64(stmt, 2, Int64(start.timeIntervalSince1970))
                defer { sqlite3_clear_bindings(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let id = string(0)
                    guard UUID(uuidString: id) != nil else { continue }
                    let name = string(1).split(separator: "/").last.map(String.init) ?? string(2)
                    let state: WorkerState
                    switch string(3) {
                    case "closed", "shutdown": state = .stopped
                    case "failed", "errored": state = .failed
                    default: state = lifecycle(at: string(4))
                    }
                    updated = max(updated, Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 5))))
                    children.append(CodexWorker(id: id, name: name.isEmpty ? String(id.suffix(8)) : String(name.prefix(80)), state: state))
                }
            }
            if !children.isEmpty {
                groups[parent] = CodexWorkerGroup(parent: parent, started: start, updated: updated, reported: false, workers: children)
            }
        }
        return groups
    }
}
