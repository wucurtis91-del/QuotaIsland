import Foundation
import PalsCore
import SQLite3

/// The desktop catalog holds the display name, including asynchronous renames.
final class CodexSidebarTitles {
    static let home = CodexPaths.home(home: FileManager.default.homeDirectoryForCurrentUser,
                                      environment: ProcessInfo.processInfo.environment)
    private let database: URL
    private let index: URL
    // Accessed only on the reader queue. The index is an append-only list of renames.
    private var indexStamp: Date?
    private var indexedTitles: [String: String] = [:]
    private let queue = DispatchQueue(label: "islandpals.sidebar-titles", qos: .utility)
    private var timer: Timer?
    private var loading = false
    private(set) var titles: [String: String] = [:]

    init(home: URL) {
        database = home.appendingPathComponent("sqlite/codex.db")
        index = home.appendingPathComponent("session_index.jsonl")
    }

    func start(store: SessionStore) {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self, weak store] _ in
            guard let self, let store, !self.loading else { return }
            let ids = Set(store.sessions.flatMap(\.codexTitleIDs) + store.finished.flatMap { $0.session.codexTitleIDs })
            guard !ids.isEmpty else { self.titles.removeAll(); return }
            self.loading = true
            self.queue.async {
                let indexDate = (try? self.index.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if self.indexStamp != indexDate {
                    self.indexedTitles = Self.readIndex(self.index)
                    self.indexStamp = indexDate
                }
                var local: [String: String] = [:]
                for id in ids { local[id] = self.indexedTitles[id] }
                let remaining = ids.subtracting(local.keys)
                let names = local.merging(Self.read(remaining, database: self.database)) { current, _ in current }
                DispatchQueue.main.async {
                    self.loading = false
                    if self.titles != names {
                        self.titles = names
                        store.refreshCodexTitles()
                    }
                }
            }
        }
    }

    static func readIndex(_ index: URL) -> [String: String] {
        struct Entry: Decodable { let id: String; let thread_name: String }
        guard let data = try? Data(contentsOf: index, options: .mappedIfSafe) else { return [:] }
        var names: [String: String] = [:]
        let decoder = JSONDecoder()
        for line in data.split(separator: 10) {
            guard let entry = try? decoder.decode(Entry.self, from: line) else { continue }
            let title = entry.thread_name.trimmingCharacters(in: .whitespacesAndNewlines)
            names[entry.id] = title.isEmpty || CodexCardPrompt.isBoilerplate(title) ? nil : title
        }
        return names
    }

    /// A window title can confirm a jump only when every matching catalog row belongs
    /// to the target conversation. Two chats can have exactly the same display name.
    static func identifies(_ ids: Set<String>, title: String, database: URL) -> Bool {
        guard !ids.isEmpty, !title.isEmpty else { return false }
        var db: OpaquePointer?
        let status = sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard status == SQLITE_OK else { return false }
        let sql = "SELECT DISTINCT thread_id FROM local_thread_catalog WHERE display_title = ? AND missing_candidate = 0"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        return title.withCString { text in
            guard sqlite3_bind_text(stmt, 1, text, -1, nil) == SQLITE_OK else { return false }
            defer { sqlite3_clear_bindings(stmt) }
            var row = sqlite3_step(stmt)
            var found = false
            while row == SQLITE_ROW {
                guard let id = sqlite3_column_text(stmt, 0), ids.contains(String(cString: id)) else { return false }
                found = true
                row = sqlite3_step(stmt)
            }
            return found && row == SQLITE_DONE
        }
    }

    static func read(_ ids: Set<String>, database: URL) -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        var db: OpaquePointer?
        let status = sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard status == SQLITE_OK else { return [:] }
        var statement: OpaquePointer?
        let query = """
            SELECT display_title FROM local_thread_catalog
            WHERE thread_id = ? AND missing_candidate = 0
            ORDER BY (host_id = 'local') DESC, source_updated_at DESC LIMIT 1
            """
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        var titles: [String: String] = [:]
        for id in ids {
            id.withCString { pointer in
                sqlite3_bind_text(statement, 1, pointer, -1, nil)
                defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
                guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return }
                let title = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty, !CodexCardPrompt.isBoilerplate(title) { titles[id] = title }
            }
        }
        return titles
    }
}
