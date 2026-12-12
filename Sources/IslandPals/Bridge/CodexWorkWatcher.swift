import AppKit

/// Work Mode can run without CLI hooks. Its desktop log records local executor turn
/// preparation and teardown. A helper from the same desktop launch acknowledges follow-up messages.
struct CodexWorkTurns {
    struct Turn {
        var started: Date
        var ids: Set<String>
        let renderer: String?
        var sidebarAliases: Set<String> = []
        var possibleCompletion: Date?
        var latestSignal: Date?
        var turnID: String?
        var pendingMessage: Date?

        var lastSignal: Date { latestSignal ?? started }
        func isUnconfirmed(at now: Date) -> Bool { now.timeIntervalSince(lastSignal) >= 600 }
    }
    // Follow-ups can carry only the executor ID. Retain explicit desktop bindings
    // for title lookup across turns, separate from the IDs used to decide completion.
    private var sidebarAliases: [String: Set<String>] = [:]
    private var lastEnd: [String: Date] = [:]
    private(set) var turns: [String: Turn] = [:]
    struct Completion {
        let key: String
        let turn: Turn
        let date: Date
    }
    private(set) var completions: [Completion] = []
    struct Notice {
        let event: String
        let session: String
        let date: Date
    }
    private var notices: [Notice] = []
    mutating func drainNotices() -> [Notice] {
        defer { notices.removeAll(keepingCapacity:true) }
        return notices
    }

    mutating func drainCompletions() -> [Completion] {
        defer { completions.removeAll() }
        return completions
    }

    /// An active entry is positive evidence only. A missing row (including on a
    /// different desktop build) never means that the task finished.
    mutating func observeActive(_ observed: [String:Date], at now: Date) {
        for (key, turn) in turns {
            let ids = turn.ids.union(turn.sidebarAliases)
            guard let signal = ids.compactMap({ observed[String($0.split(separator:":").last ?? "")] }).max(),
                  signal > turn.lastSignal, (-5...120).contains(now.timeIntervalSince(signal)) else { continue }
            turns[key]?.latestSignal = signal
        }
    }

    /// Keep only the timestamp and trailing identifiers. Never queue the content
    /// between the log marker and those two fields, even on a startup replay.
    static let pulseMarker = " info [host-app-server-manager] Reasoning summary item completed "
    static func pulseMetadata(_ line: String) -> String? {
        guard let marker = line.range(of:pulseMarker),
              line[..<marker.lowerBound].last == "Z",
              let tail = line.range(of:" threadId=",options:.backwards),
              tail.lowerBound >= marker.upperBound else { return nil }
        let ids = line[tail.lowerBound...].split(separator:" ")
        guard ids.count == 2, ids[1].hasPrefix("turnId="),
              UUID(uuidString:String(ids[0].dropFirst(9))) != nil,
              UUID(uuidString:String(ids[1].dropFirst(7))) != nil else { return nil }
        return String(line[..<marker.lowerBound]) + " info [host-app-server-manager] activity " + ids.joined(separator:" ")
    }

    private let clock: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    mutating func consume(_ line: Substring, since: Date) {
        if line.contains(Self.pulseMarker) {
            if let pulse = Self.pulseMetadata(String(line)) { consume(pulse[...], since:since) }
            return
        }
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
        case "[host-app-server-manager] activity":
            guard let thread = id("threadId"), let turnID = id("turnId"),
                  let key = turns.first(where:{ $0.value.ids.contains(thread) })?.key,
                  var active = turns[key], date >= active.started else { return }
            // An addUserMessage response can also mean steering. Only reset a
            // recent timer when the desktop actually reports a different turn.
            if let prior = active.turnID, prior != turnID {
                guard let start = active.pendingMessage, date >= start else { return }
                active.started = start
                active.possibleCompletion = nil
            }
            active.pendingMessage = nil
            active.turnID = turnID
            active.latestSignal = max(active.lastSignal,date)
            turns[key] = active
        case "[AppServerConnection] response_routed":
            if let method = field("method"),
               let event = ["thread/archive":"SessionArchived", "thread/unarchive":"SessionRestored",
                            "thread/delete":"SessionDeleted", "turn/interrupt":"Interrupt",
                            "thread/compact/start":"PreCompact"][method] {
                guard field("errorCode") == "null", let session = id("conversationId") ?? id("threadId") else { return }
                if ["SessionArchived", "SessionDeleted", "Interrupt"].contains(event) {
                    lastEnd[session] = date
                    if let key = turns.first(where: { $0.value.ids.contains(session) && $0.value.started <= date })?.key {
                        turns.removeValue(forKey:key)
                    }
                    completions.removeAll { $0.turn.ids.contains(session) && $0.date <= date }
                }
                notices.append(Notice(event:event,session:session,date:date))
                return
            }
            // Steering an existing turn also sends addUserMessage. Keep the original start.
            guard field("method") == "turn/addUserMessage", field("errorCode") == "null",
                  let conversation = id("conversationId"), date > (lastEnd[conversation] ?? .distantPast) else { return }
            let key = turns.first { $0.value.ids.contains(conversation) }?.key ?? conversation
            if turns[key] == nil {
                turns[key] = Turn(started: date, ids: [conversation], renderer: nil,
                                  sidebarAliases: sidebarAliases[conversation] ?? [])
            } else if turns[key]?.isUnconfirmed(at:date) == true {
                // A fresh acknowledgement after a lost terminal event is the
                // first evidence for the next task. Do not recycle the old timer.
                turns[key]?.started = date
                turns[key]?.possibleCompletion = nil
                turns[key]?.turnID = nil
                turns[key]?.pendingMessage = nil
            } else if let active = turns[key], date >= active.lastSignal {
                turns[key]?.pendingMessage = date
            }
            let latest = max(turns[key]?.lastSignal ?? date, date)
            turns[key]?.latestSignal = latest
        case route + "prepared local Work session route":
            guard let key = id("conversationId") else { return }
            if turns[key] == nil {
                turns[key] = Turn(started: date, ids: [key], renderer: field("ownerWebContentsId"),
                                  sidebarAliases: sidebarAliases[key] ?? [])
            }
            turns[key]?.latestSignal = date
        case route + "reassigned browser use route", route + "bound local Work Codex session route":
            let bound = message.hasPrefix(route + "bound")
            guard let old = id(bound ? "browserConversationId" : "sourceConversationId"),
                  let new = id(bound ? "conversationId" : "targetConversationId") else { return }
            let aliases = (sidebarAliases[old] ?? []).union([old])
            sidebarAliases[new] = aliases
            if let active = turns[new] { turns[new]?.sidebarAliases = active.sidebarAliases.union(aliases) }
            guard let key = turns.first(where: { $0.value.ids.contains(old) })?.key else { return }
            turns[key]?.sidebarAliases.formUnion(aliases)
            if let other = turns[new], new != key {
                turns[key]?.ids.formUnion(other.ids)
                turns.removeValue(forKey: new)
            }
            turns[key]?.ids.insert(new)
            turns[key]?.latestSignal = date
        case "[electron-message-handler] [desktop-notifications] received turn-complete":
            guard let ended = id("conversationId") else { return }
            if let current = turns.values.first(where:{ $0.ids.contains(ended) }),
               let expected = current.turnID, let reported = id("turnId"), expected != reported { return }
            let latest = max(lastEnd[ended] ?? date, date)
            lastEnd[ended] = latest
            if let key = turns.first(where: { $0.value.ids.contains(ended) })?.key,
               let active = turns[key], active.started <= date,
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
    private struct Cursor {
        var offset: UInt64 = 0
        var partial = Data()
        var discardLine = false
    }
    private var cursors: [URL: Cursor] = [:]
    private var launchPrefix: String?
    private var logFiles: [URL] = []
    private let hooks: HookInstaller
    private let activeSignals: ((UUID,Date)->[String:Date])?
    private var nextHeartbeatCheck = Date.distantPast
    init(hooks: HookInstaller = .shared, activeSignals: ((UUID,Date)->[String:Date])? = nil) {
        self.hooks = hooks
        self.activeSignals = activeSignals
    }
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
    // The main process and its helper have different PIDs but the same launch UUID.
    // Selecting all t0 logs by date alone can import another running desktop instance.
    static func familyPrefix(_ filename: String, pid: pid_t) -> String? {
        guard let range = filename.range(of: "-\(pid)-t0-"),
              filename.hasPrefix("codex-desktop-") else { return nil }
        let prefix = String(filename[..<range.lowerBound])
        guard UUID(uuidString: String(prefix.dropFirst("codex-desktop-".count))) != nil else { return nil }
        return prefix + "-"
    }

    private func discoverLogs(pid: pid_t, now: Date) {
        let fm = FileManager.default
        var files: [URL] = []
        if launchPrefix == nil {
            let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                       options: [.skipsHiddenFiles])
            while let url = walker?.nextObject() as? URL {
                guard url.pathExtension == "log", url.lastPathComponent.contains("-t0-"),
                      let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      changed >= processStart else { continue }
                files.append(url)
            }
            launchPrefix = files.compactMap { Self.familyPrefix($0.lastPathComponent, pid: pid) }.first
        } else {
            let dirs = Set([now, now.addingTimeInterval(-86400)].map { root.appendingPathComponent(day.string(from: $0)) })
            files = dirs.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        }
        guard let prefix = launchPrefix else { return }
        logFiles = Array(Set(files.filter { $0.pathExtension == "log" && $0.lastPathComponent.hasPrefix(prefix)
            && $0.lastPathComponent.contains("-t0-") }))
    }

    var onNotice: ((CodexWorkTurns.Notice) -> Void)?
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
              String(owner[..<dash]).caseInsensitiveCompare(ProcessInfo.processInfo.hostName) == .orderedSame,
              let pid = pid_t(owner[owner.index(after: dash)...]), pid > 1,
              kill(pid, 0) == 0 || errno == EPERM else { return nil }
        return pid
    }

    private func poll() {
        let now = Date()
        let current = Self.desktopPID()
        if now >= nextConfigCheck {
            enabled = hooks.status(.codex).pointsAtThisApp
            nextConfigCheck = now.addingTimeInterval(10)
        }
        let wasActive = !turns.turns.isEmpty
        if current != pid || !enabled {
            turns = CodexWorkTurns()
            cursors.removeAll()
            logFiles.removeAll()
            launchPrefix = nil
            pid = current
            nextLogDiscovery = .distantPast
            nextHeartbeatCheck = .distantPast
        }
        if enabled, let current {
            if now >= nextLogDiscovery {
                nextLogDiscovery = now.addingTimeInterval(4)
                if launchPrefix == nil {
                    let lock = FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Library/Application Support/Codex/SingletonLock")
                    let lockDate = (try? FileManager.default.attributesOfItem(atPath: lock.path))?[.creationDate] as? Date
                    processStart = (NSRunningApplication(processIdentifier: current)?.launchDate
                        ?? lockDate ?? now.addingTimeInterval(-86400)).addingTimeInterval(-2)
                }
                discoverLogs(pid: current, now: now)
            }
            var events: [String] = []
            for file in logFiles { read(file, events: &events) }
            // Millisecond ISO timestamps sort lexically. Replay across both processes,
            // including startup recovery, before publishing a single coherent snapshot.
            for line in events.sorted() { turns.consume(line[...], since: processStart) }
            if now >= nextHeartbeatCheck, let activeSignals, let launchPrefix,
               let launch = UUID(uuidString:String(launchPrefix.dropFirst("codex-desktop-".count).dropLast())),
               turns.turns.values.contains(where:{ now.timeIntervalSince($0.lastSignal) >= 480 }) {
                nextHeartbeatCheck = now.addingTimeInterval(30)
                turns.observeActive(activeSignals(launch,now),at:now)
            }
        }
        let completed = turns.drainCompletions().filter { $0.date >= launched }
        let notices = turns.drainNotices().filter { $0.date >= launched }
        if wasActive || !turns.turns.isEmpty || !completed.isEmpty || !notices.isEmpty {
            let snapshot = turns.turns
            DispatchQueue.main.async { [weak self] in
                notices.forEach { self?.onNotice?($0) }
                self?.onUpdate?(snapshot, completed)
            }
        }
    }

    private func read(_ url: URL, events: inout [String]) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return }
        var cursor = cursors[url] ?? Cursor()
        if size < cursor.offset { cursor = Cursor() }
        guard size > cursor.offset, (try? handle.seek(toOffset: cursor.offset)) != nil else { return }
        while cursor.offset < size {
            let count = Int(min(size - cursor.offset, 64 * 1024))
            guard let data = try? handle.read(upToCount: count), !data.isEmpty else { break }
            cursor.offset += UInt64(data.count)
            cursor.partial.append(data)
            while let newline = cursor.partial.firstIndex(of: 10) {
                if !cursor.discardLine, cursor.partial.distance(from: cursor.partial.startIndex, to: newline) <= 8192 {
                    let line = String(decoding: cursor.partial[..<newline], as: UTF8.self)
                    if line.contains(CodexWorkTurns.pulseMarker) {
                        if let pulse = CodexWorkTurns.pulseMetadata(line) { events.append(pulse) }
                    } else if line.contains("session route") || line.contains("reassigned browser use route")
                        || line.contains("received turn-complete") || line.contains(" method=turn/addUserMessage ")
                        || line.contains(" method=turn/interrupt ") || line.contains(" method=thread/archive ")
                        || line.contains(" method=thread/unarchive ") || line.contains(" method=thread/delete ")
                        || line.contains(" method=thread/compact/start ") {
                        events.append(line)
                    }
                }
                cursor.partial = cursor.partial.suffix(from: newline + 1)
                cursor.discardLine = false
            }
            if cursor.partial.count > 8192 { cursor.partial.removeAll(); cursor.discardLine = true }
        }
        cursors[url] = cursor
    }
}
