import Darwin
import Foundation

/// Read-only, deliberately separate from PalSession and TurnEnd. A task-count
/// change must never close a conversation, trigger a celebration or send input.
struct CrossAITeam: Decodable, Equatable, Identifiable {
    struct Assignment: Decodable, Equatable, Identifiable {
        let id, owner, status: String
        let questionPending, questionToLead: Bool?
        var title: String
        var detail, artifact: String?
        // Derived locally. A snapshot cannot enable UI controls by itself.
        var controlAvailable = false
        enum CodingKeys: String, CodingKey {
            case id, owner, status, title, detail, artifact
            case questionPending = "question_pending"
            case questionToLead = "question_to_lead"
        }
        var agent: AgentKind? { AgentKind(loose:owner) }
        // Waiting for an answer does not stop the worker's actual dispatch.
        var displayStatus: String {
            questionPending == true && status != "cancelled" ? "waiting" : status
        }
        var priority: Int {
            switch displayStatus {
            case "waiting","blocked","failed": return 0
            case "running": return 1
            case "done","cancelled": return 3
            default: return 2
            }
        }
    }

    let version: Int
    let id, status: String
    let verdict: String?
    let ciStatus: String?
    let unresolvedCount: Int?
    var title, project: String
    let completed, total, calls, maxCalls, unread: Int
    let updated: TimeInterval
    var tasks: [Assignment]
    var stale = false

    enum CodingKeys: String, CodingKey {
        case version, id, title, status, verdict, project, completed, total, calls, unread, updated, tasks
        case maxCalls = "max_calls"
        case ciStatus = "ci_status"
        case unresolvedCount = "unresolved_count"
    }

    var statusCommand: String { "cross-ai team status \(id)" }
    // Delivery, a local check and remote CI are independent. Old snapshots
    // may have no CI field, so "verified" alone only confirms a local check.
    enum Badge: Equatable {
        case lifecycle(String), waiting(Int), review, stale
        case ciFailed, ciPending, ciUnknown, ciPassed, verified, approved, collected
    }

    var reviewPending: Bool {
        if status == "ready" { return verdict == "needs-attention" }
        return status == "done" && ![nil,"verified","approve","delivered"].contains(verdict)
    }
    var pendingQuestions: Int {
        guard status != "cancelled" else { return 0 }
        return max(unresolvedCount ?? 0, tasks.lazy.filter { $0.displayStatus == "waiting" }.count)
    }

    var badge: Badge {
        if status == "cancelled" { return .lifecycle(status) }
        switch ciStatus {
        case "pending": return .ciPending
        case "failed": return .ciFailed
        case "passed", "", nil: break
        default: return .ciUnknown
        }
        let questions = pendingQuestions
        if questions > 0 { return .waiting(questions) }
        if reviewPending { return .review }
        if stale { return .stale }
        guard status == "done" else { return .lifecycle(status) }
        if ciStatus == "passed" { return .ciPassed }
        switch verdict {
        case "verified": return .verified
        case "approve": return .approved
        default: return .collected
        }
    }

    var needsAttention: Bool {
        guard status != "cancelled" else { return false }
        if unread > 0 { return true }
        switch badge {
        case .ciPending, .ciFailed, .ciUnknown, .waiting, .review: return true
        default:
            return ["blocked","failed","partial","waiting"].contains(status) || tasks.contains { $0.priority == 0 }
        }
    }

    // Direct messages and open questions must outrank passive CI checks when
    // the task panel reaches its eight-team limit.
    var hasMail: Bool { status != "cancelled" && (unread > 0 || pendingQuestions > 0) }

    // Do not let the finished-card preference or shorter expiry hide new mail.
    var closed: Bool { (status == "done" || status == "cancelled") && !needsAttention }

    /// Retain assignment order within each priority group and avoid showing
    /// task text, paths or provider names hidden by the user's settings.
    func visible(using settings: Settings) -> CrossAITeam? {
        guard !settings.privateDisplay, settings.keepFinishedCards || !closed else { return nil }
        var copy = self
        if !settings.disabledAgents.isEmpty {
            copy.tasks.removeAll { task in
                if let agent = task.agent { return !settings.isEnabled(agent) }
                return false
            }
            guard !copy.tasks.isEmpty else { return nil }
        }
        // The overall title can include the names of hidden assignments.
        if !settings.showSnippets || copy.tasks.count != tasks.count {
            copy.title = ""
            copy.project = ""
        }
        for i in copy.tasks.indices {
            copy.tasks[i].controlAvailable = settings.showSnippets && !stale &&
                CrossAITeamControl.eligible(copy.tasks[i], in:self)
            if !settings.showSnippets {
                copy.tasks[i].title = ""
                copy.tasks[i].detail = nil
                copy.tasks[i].artifact = nil
            }
        }
        return copy
    }
}

enum CrossAITeamReader {
    static var root: URL {
        let base = ProcessInfo.processInfo.environment["CROSS_AI_HOME"]
        if let base, base.hasPrefix("/") {
            return URL(fileURLWithPath:base).appendingPathComponent("teams", isDirectory:true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cross-ai/teams",isDirectory:true)
    }

    /// Only this restricted identifier can appear in a copied command.
    static func validID(_ id: String) -> Bool {
        id.utf8.count == 16 && id.hasPrefix("t-") &&
            id.utf8.dropFirst(2).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The parent replaces island.json atomically. Open the expected regular
    /// file directly. No CLI, database, logs or other files are consulted.
    private static func read(_ id: String, rootFD: Int32, now: Date) -> CrossAITeam? {
        let dir = openat(rootFD,id,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        let fd = openat(dir,"island.json",O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        defer { try? handle.close() }
        var info = stat()
        let limit = 256 * 1024
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= limit,
              let data = try? handle.read(upToCount:limit+1), data.count <= limit,
              var run = try? JSONDecoder().decode(CrossAITeam.self, from:data),
              run.version == 1, run.id == id,
              run.updated.isFinite, run.updated <= now.timeIntervalSince1970 + 300,
              // A 40-task custom plan may also have integration, test and review steps.
              run.total == run.tasks.count, (1...128).contains(run.total),
              run.completed == run.tasks.filter({ $0.status == "done" }).count,
              run.calls >= 0, run.maxCalls >= 0, run.unread >= 0, (run.unresolvedCount ?? 0) >= 0,
              Set(run.tasks.map(\.id)).count == run.tasks.count,
              run.tasks.allSatisfy({ !$0.id.isEmpty && $0.id.utf8.count <= 128 }),
              ["planned","running","blocked","waiting","failed","partial","cancelled","done","ready","paused"].contains(run.status)
        else { return nil }
        let age = now.timeIntervalSince1970 - run.updated
        guard age < (run.closed ? 12 * 3600 : 7 * 86400) else { return nil }
        guard run.status != "done" || run.completed == run.total else { return nil }
        run.stale = run.status == "running" && age > 3600
        run.tasks.sort { $0.priority < $1.priority }
        return run
    }

    /// Only consulted after an explicit click. An exported snapshot without
    /// its local run remains view-only. Do not follow redirected state files.
    static func actionable(_ id: String, root: URL = root) -> CrossAITeam? {
        guard validID(id) else { return nil }
        let fd = open(root.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let dir = openat(fd,id,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        var info = stat()
        guard fstatat(dir,"run.json",&info,AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= 16*1024*1024
        else { return nil }
        return read(id,rootFD:fd,now:Date())
    }

    static func load(root: URL = root, now: Date = Date()) -> [CrossAITeam] {
        let rootFD = open(root.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return [] }
        defer { close(rootFD) }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(at:root,
            includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles) else { return [] }
        let candidates = contents.compactMap { url -> (URL, Date)? in
            guard validID(url.lastPathComponent), let info = try? url.resourceValues(forKeys:keys),
                  info.isDirectory == true, info.isSymbolicLink != true else { return nil }
            return (url,info.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        let runs = candidates.prefix(32).compactMap { read($0.0.lastPathComponent,rootFD:rootFD,now:now) }.sorted { a,b in
            if a.hasMail != b.hasMail { return a.hasMail }
            if a.closed != b.closed { return !a.closed }
            if a.needsAttention != b.needsAttention { return a.needsAttention }
            if a.updated != b.updated { return a.updated > b.updated }
            return a.id < b.id
        }
        return Array(runs.prefix(8))
    }

    /// Restrict Finder to this team's reports and patches. Never launch a
    /// delivered file or pass arbitrary text from the snapshot to a shell.
    static func artifactURL(_ path: String, run: String, root: URL = root) -> URL? {
        guard validID(run), !path.contains("\0"), path.utf8.count < PATH_MAX,
              !path.hasPrefix("/Volumes/"), !path.hasPrefix("/Network/") else { return nil }
        let prefix = root.appendingPathComponent(run).path + "/"
        guard path.hasPrefix(prefix),
              !path.dropFirst(prefix.count).split(separator:"/").contains(where: { $0.hasPrefix(".") })
        else { return nil }
        let url = URL(fileURLWithPath:path,isDirectory:false)
        return ["md","patch","diff"].contains(url.pathExtension.lowercased()) ? url : nil
    }

    static func canReveal(_ path: String, run: String, root: URL = root) -> Bool {
        guard let url = artifactURL(path,run:run,root:root) else { return false }
        return url.standardizedFileURL.path == path && url.resolvingSymlinksInPath().path == path
            && (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true
    }
}
