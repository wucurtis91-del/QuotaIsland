import AppKit

/// Work Mode can run without CLI hooks. Its desktop log records local executor turn
/// preparation, temporary route aliases and teardown. Only consume those event types.
struct CodexWorkTurns {
    struct Turn {
        let started: Date
        var ids: Set<String>
    }
    private(set) var turns: [String: Turn] = [:]
    private let clock: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    mutating func consume(_ line: Substring, since: Date) {
        let fields = line.split(separator: " ")
        guard fields.count >= 6, fields[1] == "info",
              let date = clock.date(from: String(fields[0])), date >= since else { return }
        func id(_ key: String) -> String? {
            let prefix = key + "="
            guard let field = fields.first(where: { $0.hasPrefix(prefix) }) else { return nil }
            let raw = String(field.dropFirst(prefix.count))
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
            turns[key] = Turn(started: date, ids: [key])
        case route + "reassigned browser use route", route + "bound local Work Codex session route":
            let bound = message.hasPrefix(route + "bound")
            guard let old = id(bound ? "browserConversationId" : "sourceConversationId"),
                  let new = id(bound ? "conversationId" : "targetConversationId"),
                  let key = turns.first(where: { $0.value.ids.contains(old) })?.key else { return }
            turns[key]?.ids.insert(new)
        case route + "canceled local Work session route", "[electron-message-handler] [desktop-notifications] received turn-complete":
            guard let ended = id("conversationId") else { return }
            turns = turns.filter { !$0.value.ids.contains(ended) }
        default: break
        }
    }

    mutating func expire(before date: Date) {
        turns = turns.filter { $0.value.started >= date }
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
    var onUpdate: (([String: CodexWorkTurns.Turn]) -> Void)?

    func start() {
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(400))
        source.setEventHandler { [weak self] in self?.poll() }
        timer = source
        source.resume()
    }

    private func poll() {
        let now = Date()
        let current = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first?.processIdentifier
        if now >= nextConfigCheck {
            enabled = HookInstaller.shared.status(.codex).state == .current
            nextConfigCheck = now.addingTimeInterval(10)
        }
        let wasActive = !turns.turns.isEmpty
        if current != pid || !enabled {
            turns = CodexWorkTurns()
            file = nil
            pid = current
        }
        if enabled, let current {
            let cutoff = now.addingTimeInterval(-3600)
            turns.expire(before: cutoff)
            let dates = Set([day.string(from: now), day.string(from: cutoff)])
            let fm = FileManager.default
            let logs = dates.flatMap { date in
                (try? fm.contentsOfDirectory(at: root.appendingPathComponent(date),
                                            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            }.filter { $0.lastPathComponent.contains("-\(current)-t0-") && $0.pathExtension == "log" }
            let sorted = logs.compactMap { url -> (URL, Date)? in
                guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      modified >= cutoff else { return nil }
                return (url, modified)
            }.sorted { $0.1 < $1.1 }
            // On rotation finish the old file first, then follow the newer segments.
            let start = sorted.firstIndex { $0.0 == file } ?? 0
            for (url, _) in sorted.dropFirst(start) { read(url, since: cutoff) }
        }
        if wasActive || !turns.turns.isEmpty {
            let snapshot = turns.turns
            DispatchQueue.main.async { [weak self] in self?.onUpdate?(snapshot) }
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
        let cap: UInt64 = 1024 * 1024
        if size - offset > cap {
            offset = size - cap
            partial.removeAll()
            discardLine = true
        }
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: Int(size - offset)) else { return }
        offset += UInt64(data.count)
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
