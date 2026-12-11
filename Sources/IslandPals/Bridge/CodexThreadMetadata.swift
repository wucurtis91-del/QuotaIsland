import Foundation
import SQLite3

/// Look up only thread metadata for IDs present on the desktop route. In particular,
/// never use the most recently touched project or another open conversation.
struct CodexThreadMetadata {
    var title: String?
    var project: String?

    static func lookup(ids: Set<String>, database: URL) -> Self? {
        guard !ids.isEmpty else { return nil }
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil)
        defer { if let db { sqlite3_close(db) } }
        guard opened == SQLITE_OK else { return nil }
        var stmt: OpaquePointer?
        let query = "SELECT title, cwd FROM threads WHERE id = ?"
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        // Prefer the bound ID over a temporary alias.
        for raw in ids.sorted(by: { ($0.contains(":") ? 1 : 0, $0) < ($1.contains(":") ? 1 : 0, $1) }) {
            guard let id = raw.split(separator: ":").last, UUID(uuidString: String(id)) != nil else { continue }
            sqlite3_reset(stmt)
            let found = String(id).withCString { pointer in
                sqlite3_bind_text(stmt, 1, pointer, -1, nil)
                defer { sqlite3_clear_bindings(stmt) }
                guard sqlite3_step(stmt) == SQLITE_ROW else { return Optional<Self>.none }
                let title = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
                let cwd = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
                let project = cwd.flatMap { $0.hasPrefix("/") && $0 != "/" ? URL(fileURLWithPath: $0).lastPathComponent : nil }
                let trimmed = title?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                return Self(title: trimmed.flatMap { $0.isEmpty ? nil : String($0.prefix(96)) }, project: project)
            }
            if let found { return found }
        }
        return nil
    }
}
