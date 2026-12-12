import Foundation

/// User-initiated, local team administration. No run, resume, retry, permissions
/// or agent invocation. Only cross-ai writes the team files, under its own lock.
struct CrossAITeamControl {
    enum Failure: Error, Equatable {
        case readOnly, changed, invalid, unconfirmed
    }
    enum Action: Equatable {
        case deferStart, release, assign(AgentKind), reply(String)
    }
    struct Message: Decodable, Equatable {
        let id, sender, to, kind, body: String
        let reply_to: String?
    }
    struct Context: Equatable {
        let run, task, owner, coordinator, status, teamStatus: String
        let question: Message?

        var replacement: AgentKind? {
            guard question == nil else { return nil }
            return AgentKind.allCases.first { ![owner,coordinator].contains(key($0)) }
        }
        var canDefer: Bool { ["pending","ready"].contains(status) && question == nil && teamStatus != "running" }
        var deferred: Bool { question.map { holdTexts.contains($0.body) } ?? false }
    }
    private struct Handoff: Decodable {
        let coordinator: String
        let unresolved: [Message]
    }
    static func key(_ agent: AgentKind) -> String {
        agent == .antigravity ? "agy" : agent.rawValue
    }
    // Both strings are stable across language changes. A hold is an explicit
    // administrative message, never a fabricated decision or a worker request.
    static let holdTexts = [
        "[QuotaIsland] 用户暂缓启动此子任务。请等待用户解除暂缓。",
        "[QuotaIsland] The user deferred this task. Wait for the user to release it."
    ]
    static func validReply(_ text: String) -> Bool {
        !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
            text.unicodeScalars.count <= 4000 && !text.utf8.contains(0)
    }
    static func validKey(_ id: String) -> Bool {
        guard (1...40).contains(id.utf8.count), let first = id.utf8.first, (97...122).contains(first) else { return false }
        return id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
    }
    static func eligible(_ task: CrossAITeam.Assignment, in team: CrossAITeam) -> Bool {
        guard !team.stale, !["done","cancelled"].contains(team.status),
              ["claude","codex","agy"].contains(task.owner), validKey(task.id)
        else { return false }
        // An acknowledged question is still actionable, but a teammate's
        // unread note does not entitle us to answer on their behalf.
        if task.status == "waiting" || task.status == "running" {
            guard task.questionToLead != false, task.questionPending != false else { return false }
            if task.status == "waiting" { return true }
            return team.status == "running" && (task.questionPending ?? (team.unread > 0))
        }
        return team.status != "running" && ["pending","ready","blocked"].contains(task.status)
    }

    static let installed: URL? = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = [home.appendingPathComponent(".local/bin/cross-ai").path,
                     "/opt/homebrew/bin/cross-ai","/usr/local/bin/cross-ai"]
        return paths.first(where:FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath:$0) }
    }()

    let root: URL
    let executable: URL?
    init(root: URL = CrossAITeamReader.root, executable: URL? = installed) {
        self.root = root
        self.executable = executable
    }

    /// Called from the panel on the cooperative pool. An in-flight confirmation
    /// is cancelled when the user closes the panel or enters presentation mode.
    func prepare(_ run: String, task: CrossAITeam.Assignment) async throws -> Context {
        try Task.checkCancellation()
        return try inspect(run,task:task)
    }
    func confirm(_ action: Action, task: CrossAITeam.Assignment, expected: Context, english: Bool) async throws {
        try Task.checkCancellation()
        try submit(action,for:task,expected:expected,english:english)
    }

    /// Re-read the task, its coordinator and the exact outstanding question.
    /// The projected detail is truncated, and must never be used as a message ID.
    func inspect(_ run: String, task: CrossAITeam.Assignment) throws -> Context {
        guard let snapshot = CrossAITeamReader.actionable(run,root:root),
              let entry = snapshot.tasks.first(where:{ $0.id == task.id }),
              Self.eligible(entry,in:snapshot), entry.owner == task.owner,
              entry.status == task.status, entry.title == task.title else { throw Failure.changed }
        let data = try execute(["handoff","--json","--",run])
        let decoder = JSONDecoder()
        guard let live = try? decoder.decode(CrossAITeam.self, from:data),
              let handoff = try? decoder.decode(Handoff.self, from:data),
              live.id == run, live.version == 1, live.status == snapshot.status,
              live.tasks.filter({ $0.id == entry.id }).count == 1,
              let latest = live.tasks.first(where:{ $0.id == entry.id }),
              latest.owner == entry.owner, latest.status == entry.status, latest.title == entry.title,
              latest.detail == entry.detail, latest.artifact == entry.artifact,
              // An older projection lacks question flags. Only allow new
              // information from handoff, never a change to an existing flag.
              entry.questionPending == nil || latest.questionPending == entry.questionPending,
              entry.questionToLead == nil || latest.questionToLead == entry.questionToLead,
              Self.eligible(latest,in:live),
              AgentKind.allCases.map(Self.key).contains(handoff.coordinator),
              handoff.coordinator != entry.owner else { throw Failure.changed }
        let questions = handoff.unresolved.filter { $0.sender == entry.id }
        if ["waiting","running"].contains(entry.status) {
            guard questions.count == 1, let q = questions.first, q.to == "lead", q.kind == "question",
                  q.id.range(of:#"\Am-[0-9a-f]{12}\z"#, options:.regularExpression) != nil,
                  Self.validReply(q.body) else { throw Failure.changed }
        } else if !questions.isEmpty { throw Failure.changed }
        return Context(run:run,task:entry.id,owner:entry.owner,coordinator:handoff.coordinator,
                       status:entry.status,teamStatus:live.status,question:questions.first)
    }

    /// Always bind a click to the state shown in the confirmation window.
    /// Never retry an ambiguous write, even if reading its receipt fails.
    func submit(_ action: Action, for task: CrossAITeam.Assignment, expected: Context,
                english: Bool) throws {
        let state = try inspect(expected.run,task:task)
        guard state == expected else { throw Failure.changed }
        let command: [String]
        switch action {
        case .assign(let agent):
            guard state.replacement == agent else { throw Failure.invalid }
            command = ["assign","--json","--to",Self.key(agent),"--",state.run,state.task]
        case .deferStart:
            guard state.canDefer else { throw Failure.invalid }
            command = ["ask","--json","--sender",state.task,"--to","lead","--",state.run,Self.holdTexts[english ? 1 : 0]]
        case .release, .reply:
            guard let q = state.question else { throw Failure.invalid }
            let text: String
            if case .reply(let draft) = action, !state.deferred, Self.validReply(draft) {
                text = draft.trimmingCharacters(in:.whitespacesAndNewlines)
            } else if action == .release, state.deferred {
                text = english ? "[QuotaIsland] The user lifted the hold. Original task scope and permissions still apply."
                    : "[QuotaIsland] 用户已解除暂缓，原任务范围和权限不变。"
            } else { throw Failure.invalid }
            command = ["reply","--json","--",state.run,q.id,text]
        }
        guard !Task.isCancelled else { throw CancellationError() }
        let result: Data
        do { result = try execute(command) } catch { throw Failure.unconfirmed }
        let decoder = JSONDecoder()
        if case .assign(let agent) = action {
            guard let receipt = try? decoder.decode(CrossAITeam.self, from:result),
                  receipt.id == state.run, receipt.version == 1,
                  receipt.tasks.contains(where:{ $0.id == state.task && $0.owner == Self.key(agent) })
            else { throw Failure.unconfirmed }
        } else {
            guard let receipt = try? decoder.decode(Message.self,from:result) else { throw Failure.unconfirmed }
            if action == .deferStart {
                guard receipt.sender == state.task, receipt.kind == "question", receipt.to == "lead",
                      Self.holdTexts.contains(receipt.body) else { throw Failure.unconfirmed }
            } else {
                guard receipt.sender == "lead", receipt.kind == "reply", receipt.to == state.task,
                      receipt.reply_to == state.question?.id else { throw Failure.unconfirmed }
            }
        }
    }

    /// Fixed executable locations and argv, never a shell. Keep arbitrary team
    /// output out of notifications, application logs and persistent storage.
    private func execute(_ arguments: [String]) throws -> Data {
        guard let executable else { throw Failure.readOnly }
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = ["team"] + arguments
        proc.currentDirectoryURL = URL(fileURLWithPath:"/",isDirectory:true)
        proc.environment = [
            "PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME":FileManager.default.homeDirectoryForCurrentUser.path,
            "CROSS_AI_HOME":root.deletingLastPathComponent().path,
            "PYTHONDONTWRITEBYTECODE":"1", "PYTHONUTF8":"1"
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        proc.standardOutput = pipe
        do { try proc.run() } catch { throw Failure.readOnly }
        let limit = 1024 * 1024
        let timeout = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+10,execute:timeout)
        defer {
            timeout.cancel()
            try? pipe.fileHandleForReading.close()
            if proc.isRunning { proc.terminate() }
        }
        var result = Data()
        while let part = try pipe.fileHandleForReading.read(upToCount:65536), !part.isEmpty {
            result.append(part)
            guard result.count <= limit else { throw Failure.readOnly }
        }
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw Failure.readOnly }
        return result
    }
}
