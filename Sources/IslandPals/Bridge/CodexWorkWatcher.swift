import AppKit

/// Work Mode can run without CLI hooks. Its desktop log records local executor turn
/// preparation, temporary route aliases and teardown. Only consume those event types.
struct CodexWorkTurns {
    struct Turn {
        let started: Date
        var ids: Set<String>
        let renderer: String?
        var possibleCompletion: Date?
        var latestSignal: Date?
        var metadata: CodexThreadMetadata?

        var lastSignal: Date { latestSignal ?? started }
        func isUnconfirmed(at now: Date) -> Bool { now.timeIntervalSince(lastSignal) >= 600 }
    }
    private(set) var turns: [String: Turn] = [:]
    struct Completion {
        let key: String
        let turn: Turn
        let date: Date
    }
    private(set) var completions: [Completion] = []

    mutating func drainCompletions() -> [Completion] {
        defer { completions.removeAll() }
        return completions
    }

    private let clock: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    mutating func consume(_ line: Substring, since: Date) {
        let fields = line.split(separator: " ")
        guard fields.count >= 6, fields[1] == "info",
              let date = clock.date(from: String(fields[0])), date >= since else { return }
        func field(_ key: String) -> String? {
            let prefix = key + "="
            guard let field = fields.first(where: { $0.hasPrefix(prefix) }) else { return nil }
            return String(field.dropFirst(prefix.count))
        }
        func id(_ key: String) -> String? {
            guard let raw = field(key) else { return nil }
            let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 1 || (parts.count == 2 && ["client-new-thread", "local-chatgpt"].contains(parts[0])),
                  let last = parts.last, UUID(uuidString: String(last)) != nil else { return nil }
            return raw
        }
        let message = fields.dropFirst(2).prefix { !$0.contains("=") }.joined(separator: " ")
        let route = "[browser-session-registry] IAB_LIFECYCLE "
        switch message {
        case route + "prepared local Work session route":
            guard let key = id("conversationId") else { return }
            if turns[key] == nil {
                turns[key] = Turn(started: date, ids: [key], renderer: field("ownerWebContentsId"))
            }
            turns[key]?.latestSignal = date
        case route + "reassigned browser use route", route + "bound local Work Codex session route":
            let bound = message.hasPrefix(route + "bound")
            guard let old = id(bound ? "browserConversationId" : "sourceConversationId"),
                  let new = id(bound ? "conversationId" : "targetConversationId"),
                  let key = turns.first(where: { $0.value.ids.contains(old) })?.key else { return }
            turns[key]?.ids.insert(new)
            turns[key]?.latestSignal = date
        case "[electron-message-handler] [desktop-notifications] received turn-complete":
            guard let ended = id("conversationId") else { return }
            if let key = turns.first(where: { $0.value.ids.contains(ended) })?.key,
               let turn = turns.removeValue(forKey: key) {
                completions.append(Completion(key: key, turn: turn, date: date))
            } else if let renderer = field("rendererWebContentsId") {
                // The desktop can omit the final route binding. Require both a completion
                // in the same renderer and teardown of that specific local route.
                let candidates = turns.filter { $0.value.renderer == renderer }
                if candidates.count == 1, let (key, candidate) = candidates.first,
                   candidate.ids.allSatisfy({ $0.contains(":") }) {
                    turns[key]?.possibleCompletion = date
                }
            }
        case route + "canceled local Work session route":
            guard let ended = id("conversationId"),
                  let key = turns.first(where: { $0.value.ids.contains(ended) })?.key,
                  let turn = turns.removeValue(forKey: key) else { return }
            if let end = turn.possibleCompletion, (0...2).contains(date.timeIntervalSince(end)) {
                completions.append(Completion(key: key, turn: turn, date: end))
            }
        default: break
        }
    }


}

final class CodexWorkWatcher {
    private let queue = DispatchQueue(label: "islandpals.codex-work", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var turns = CodexWorkTurns()
    private var pid: pid_t?
    private var file: URL?
    private var offset: UInt64 = 0
    private var partial = Data()
    private var discardLine = false
    private var enabled = false
    private var nextConfigCheck = Date.distantPast
    private let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/com.openai.codex")
    private let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy/MM/dd"
        return f
    }()
    private let launched = Date()
    private var processStart = Date.distantPast
    private var nextLogDiscovery = Date.distantPast
    private let database = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/state_5.sqlite")
    private var metadata: [Set<String>: CodexThreadMetadata] = [:]
    private var checkedIDs = Set<Set<String>>()
    private var nextMetadataCheck = Date.distantPast

    private func titleInfo(for ids: Set<String>) -> CodexThreadMetadata? {
        if checkedIDs.insert(ids).inserted {
            metadata[ids] = CodexThreadMetadata.lookup(ids: ids, database: database)
        }
        return metadata[ids]
    }

    private func initialLogs(pid: pid_t) -> [URL] {
        let fm = FileManager.default
        let files = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                  options: [.skipsHiddenFiles])
        var logs: [(URL, Date)] = []
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "log", url.lastPathComponent.contains("-\(pid)-t0-"),
                  let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  changed >= processStart else { continue }
            logs.append((url, changed))
        }
        return logs.sorted { $0.1 < $1.1 }.map(\.0)
    }
    var onUpdate: (([String: CodexWorkTurns.Turn], [CodexWorkTurns.Completion]) -> Void)?

    func start() {
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(400))
        source.setEventHandler { [weak self] in self?.poll() }
        timer = source
        source.resume()
    }

    // LaunchServices can temporarily return no applications even while the main
    // desktop process is writing logs. Chromium records its owner in this lock.
    static func desktopPID() -> pid_t? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first {
            return app.processIdentifier
        }
        let lock = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Codex/SingletonLock")
        guard let owner = try? FileManager.default.destinationOfSymbolicLink(atPath: lock.path),
              let dash = owner.lastIndex(of: "-"),
              owner[..<dash] == ProcessInfo.processInfo.hostName,
              let pid = pid_t(owner[owner.index(after: dash)...]), pid > 1,
              kill(pid, 0) == 0 || errno == EPERM else { return nil }
        return pid
    }

    private func poll() {
        let now = Date()
        let current = Self.desktopPID()
        if now >= nextConfigCheck {
            enabled = HookInstaller.shared.status(.codex).state == .current
            nextConfigCheck = now.addingTimeInterval(10)
        }
        let wasActive = !turns.turns.isEmpty
        if current != pid || !enabled {
            turns = CodexWorkTurns()
            file = nil
            pid = current
            nextLogDiscovery = .distantPast
        }
        if enabled, let current {
            if file == nil, now >= nextLogDiscovery {
                nextLogDiscovery = now.addingTimeInterval(10)
                // Rebuild active turns for this instance, including starts before midnight.
                let lock = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/Codex/SingletonLock")
                let lockDate = (try? FileManager.default.attributesOfItem(atPath: lock.path))?[.creationDate] as? Date
                processStart = NSRunningApplication(processIdentifier: current)?.launchDate
                    ?? lockDate ?? now.addingTimeInterval(-86400)
                processStart = processStart.addingTimeInterval(-2)
                for url in initialLogs(pid: current) { read(url, since: processStart) }
            } else if let file {
                let directories = Set([file.deletingLastPathComponent(), root.appendingPathComponent(day.string(from: now), isDirectory: true)])
                let logs = directories.flatMap {
                    (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                }.filter { $0.lastPathComponent.contains("-\(current)-t0-") && $0.pathExtension == "log" }
                let sorted = logs.compactMap { url -> (URL, Date)? in
                    guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                          modified >= processStart else { return nil }
                    return (url, modified)
                }.sorted { $0.1 < $1.1 }
                let start = sorted.firstIndex { $0.0 == file } ?? 0
                for (url, _) in sorted.dropFirst(start) { read(url, since: processStart) }
            }
        }
        if now >= nextMetadataCheck {
            checkedIDs.removeAll()
            metadata.removeAll()
            nextMetadataCheck = now.addingTimeInterval(60)
        }
        let completed = turns.drainCompletions().filter { $0.date >= launched }.map { end in
            var turn = end.turn
            turn.metadata = titleInfo(for: turn.ids)
            return CodexWorkTurns.Completion(key: end.key, turn: turn, date: end.date)
        }
        if wasActive || !turns.turns.isEmpty || !completed.isEmpty {
            let snapshot = turns.turns.mapValues { value in
                var turn = value
                turn.metadata = titleInfo(for: value.ids)
                return turn
            }
            DispatchQueue.main.async { [weak self] in self?.onUpdate?(snapshot, completed) }
        }
    }

    private func read(_ url: URL, since cutoff: Date) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return }
        if url != file || size < offset {
            file = url
            offset = 0
            partial.removeAll()
            discardLine = false
        }
        guard size > offset else { return }
        guard (try? handle.seek(toOffset: offset)) != nil else { return }
        // A large log or a busy poll interval must not discard the start or completion.
        while offset < size {
            let count = Int(min(size - offset, 64 * 1024))
            guard let data = try? handle.read(upToCount: count), !data.isEmpty else { break }
            offset += UInt64(data.count)
            consume(data, since: cutoff)
        }
    }

    private func consume(_ data: Data, since cutoff: Date) {
        partial.append(data)
        while let newline = partial.firstIndex(of: 10) {
            if !discardLine {
                let line = String(decoding: partial[..<newline], as: UTF8.self)
                if line.contains("session route") || line.contains("reassigned browser use route") || line.contains("received turn-complete") {
                    turns.consume(line[...], since: cutoff)
                }
            }
            partial = partial.suffix(from: newline + 1)
            discardLine = false
        }
        if partial.count > 8192 { partial.removeAll(); discardLine = true }
    }
}
