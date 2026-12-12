import Foundation

/// The same completion can appear in both the task list and the away briefing.
/// A new turn in the same session must survive an earlier clear animation.
struct FinishedRecordID: Hashable {
    let key: String
    let at: Date
}

extension FinishedCard {
    var recordID: FinishedRecordID { .init(key: id, at: finishedAt) }
}

struct BriefItem: Identifiable, Equatable {
    enum Result: Int { case waiting,failed,done }
    var session: PalSession
    var result: Result
    var at: Date
    var id: String { session.key }
    var completedRecordID: FinishedRecordID? {
        result == .done ? .init(key: id, at: at) : nil
    }
}

struct AwayTracker {
    private var events = [String:BriefItem]()
    private var lastActive: Date?
    private var awaySince: Date?

    mutating func record(_ session: PalSession,_ result:BriefItem.Result,at:Date) {
        guard !session.isDemo else { return }
        events[session.key] = BriefItem(session:session,result:result,at:at)
        if events.count > 80, let first = events.values.min(by:{ $0.at < $1.at }) { events[first.id] = nil }
    }
    mutating func clear(_ key:String) { events[key] = nil }
    mutating func clearFinished(_ records: Set<FinishedRecordID>) {
        for record in records where events[record.key]?.completedRecordID == record {
            events[record.key] = nil
        }
    }
    mutating func update(now:Date,idle:TimeInterval,waiting:Set<String>) -> [BriefItem] {
        guard idle.isFinite, idle >= 0 else { return [] }
        let active = now.addingTimeInterval(-idle)
        let previous = lastActive
        lastActive = active
        if idle >= 300 { awaySince = awaySince ?? active; return [] }
        // A screen wake can skip all timer ticks between leaving and returning.
        if let previous, active.timeIntervalSince(previous) >= 300 { awaySince = awaySince ?? previous }
        guard let start = awaySince else {
            events = events.filter { $0.value.at >= active }
            return []
        }
        awaySince = nil
        defer { events.removeAll() }
        return events.values.filter { $0.at >= start && ($0.result != .waiting || waiting.contains($0.id)) }
            .sorted { a,b in a.result == b.result ? a.at > b.at : a.result.rawValue < b.result.rawValue }
    }
}

struct EditCollision: Identifiable, Equatable {
    var path: String
    var sessions: [PalSession]
    var at: Date
    var id: String { path }
}

struct EditTracker {
    private struct Writer { let session: PalSession; let at:Date }
    private var writers = [String:[String:Writer]]()
    private var cooldown = [String: Date]()
    static let window: TimeInterval = 60

    mutating func updateFamily(_ session: PalSession) {
        for path in Array(writers.keys) {
            guard var group = writers[path],
                  let previous = group.first(where: { $0.value.session.key == session.key }) else { continue }
            group[previous.key] = nil
            if (group[session.rootKey]?.at ?? .distantPast) < previous.value.at {
                group[session.rootKey] = Writer(session:session, at:previous.value.at)
            }
            writers[path] = group
        }
    }

    mutating func write(_ session:PalSession,path:String,active:Set<String>,at:Date) -> EditCollision? {
        guard path.hasPrefix("/"), active.contains(session.key), !session.isDemo else { return nil }
        writers = writers.compactMapValues { entries in
            let valid = entries.filter { active.contains($0.value.session.key) && at.timeIntervalSince($0.value.at) < Self.window }
            return valid.isEmpty ? nil : valid
        }
        cooldown = cooldown.filter { at.timeIntervalSince($0.value) < 90 }
        var group = writers[path] ?? [:]
        group[session.rootKey] = Writer(session:session,at:at)
        writers[path] = group
        guard group.count > 1 else { return nil }
        let pair = path + "\n" + group.keys.sorted().joined(separator:"\n")
        guard cooldown[pair] == nil else { return nil }
        cooldown[pair] = at
        let actors = group.values.sorted { $0.at == $1.at ? $0.session.key < $1.session.key : $0.at < $1.at }
        return EditCollision(path:path,sessions:actors.map(\.session),at:at)
    }
}

struct ProjectGroup: Identifiable {
    let id: String
    let folder: String?
    let roots: [PalSession]
    let children: [String:[PalSession]]
    let priority: Bool

    static func make(_ sessions:[PalSession],priority:Set<String>) -> [ProjectGroup] {
        let index = Dictionary(sessions.map { ($0.key,$0) },uniquingKeysWith:{ a,_ in a })
        func waiting(_ s:PalSession) -> Bool { s.waiting || priority.contains(s.key) }
        func primary(_ s:PalSession) -> PalSession {
            var owner = s, visited = Set<String>()
            while owner.rootKey != owner.key, let parent = index[owner.rootKey] {
                guard visited.insert(owner.key).inserted, visited.count <= 16 else { return s }
                owner = parent
            }
            return owner
        }
        var owners = [String:String]()
        var byGroup = [String:[PalSession]]()
        var order = [String]()
        for s in sessions {
            let root = primary(s)
            let group = root.projectPath ?? "session:" + root.key
            owners[s.key] = root.key
            if byGroup[group] == nil { order.append(group) }
            byGroup[group,default:[]].append(s)
        }
        return order.map { id in
            let items = byGroup[id] ?? []
            let children = Dictionary(grouping:items.filter { owners[$0.key] != $0.key }) { owners[$0.key] ?? $0.key }
            func important(_ s:PalSession) -> Bool { waiting(s) || children[s.key]?.contains(where:waiting) == true }
            let roots = items.filter { owners[$0.key] == $0.key }.sorted { important($0) && !important($1) }
            return ProjectGroup(id:id,folder:roots.first?.projectPath,roots:roots,children:children,priority:items.contains(where:waiting))
        }.sorted { $0.priority && !$1.priority }
    }
}

/// A celebration is a cohort of overlapping independent turns, never just
/// two recent completions with a matching folder name.
struct TeamFinish {
    private struct Run {
        let start: Date
        var awaiting: Set<String>
        var done: [AgentKind] = []
        var eligible = true
    }
    private var runs = [String:Run]()
    mutating func cancel(_ s:PalSession) {
        if let folder = s.projectPath { runs[folder]?.eligible = false }
    }
    mutating func finished(_ s:PalSession,others:[PalSession],success:Bool,at:Date) -> [AgentKind]? {
        guard let folder = s.projectPath, !s.isDemo, s.rootKey == s.key else { return nil }
        runs = runs.filter { at.timeIntervalSince($0.value.start) <= 900 }
        let same = others.filter { !$0.isDemo && $0.projectPath == folder }
        let live = Set(same.map(\.rootKey))
        guard !live.isEmpty || runs[folder] != nil else { return nil }
        var run = runs[folder] ?? Run(start:at,awaiting:[s.key])
        guard run.awaiting.contains(s.key) || !run.awaiting.isDisjoint(with:live) else { runs[folder] = nil; return nil }
        run.awaiting.remove(s.key)
        if !success || !run.awaiting.isSubset(of:live) || same.contains(where: { $0.waiting }) { run.eligible = false }
        if !run.done.contains(s.agent) { run.done.append(s.agent) }
        run.awaiting = live
        guard live.isEmpty else { runs[folder] = run; return nil }
        runs[folder] = nil
        return run.eligible && run.done.count > 1 ? run.done : nil
    }
}

struct QuotaRisk: Identifiable, Equatable {
    let quota: AgentQuota
    let minutesEarly: Int
    let minutesRemaining: Int
    let observedMinutes: Int
    var id: String { quota.id }
    init?(_ q:AgentQuota,at:Date) {
        guard (0...1200).contains(at.timeIntervalSince(q.fetchedAt)), q.remainingPercent > 0,
              let reset = q.resetsAt, reset > at,
              case let .projection(empty,rate,minutes) = q.outlook, rate > 0, rate.isFinite,
              minutes >= 30, empty > at, reset.timeIntervalSince(empty) >= 300 else { return nil }
        quota = q
        minutesRemaining = max(1,Int((empty.timeIntervalSince(at) / 60).rounded()))
        minutesEarly = Int((reset.timeIntervalSince(empty) / 60).rounded())
        observedMinutes = minutes
    }
}

struct RiskTracker {
    private var notified = [String:Date]()
    mutating func newRisk(_ quota:AgentQuota,at:Date) -> QuotaRisk? {
        guard let risk = QuotaRisk(quota,at:at), let reset = quota.resetsAt else { return nil }
        notified = notified.filter { $0.value > at }
        if let old = notified[quota.id], abs(old.timeIntervalSince(reset)) < 60 { return nil }
        notified[quota.id] = reset
        return risk
    }
}

extension QuotaRisk {
    /// The useful quantity is how long one can keep working at this pace,
    /// not the potentially multi-day gap between running out and the reset.
    var summary: String {
        if minutesRemaining < 5 { return L("按当前速度，不足 5 分钟","Under 5 min at this pace") }
        let quantum = minutesRemaining >= 120 ? 15 : 5
        let rounded = ((minutesRemaining + quantum/2) / quantum) * quantum
        let h = rounded / 60, m = rounded % 60
        let duration = [h > 0 ? L("\(h) 小时","\(h)h") : nil,
                        m > 0 ? L("\(m) 分钟","\(m)m") : nil].compactMap { $0 }.joined(separator:" ")
        return L("按当前速度，还能用约 \(duration)","About \(duration) left at this pace")
    }
    var detail: String {
        let basis = L("按近 \(observedMinutes) 分钟的平均消耗速度连续使用，预计会在重置前用完。",
                      "At the average rate over the last \(observedMinutes) min, continuous use may exhaust this quota before reset.")
        guard let reset = quota.resetsAt else { return basis }
        let time = reset.formatted(date:.abbreviated,time:.shortened)
        return basis + L("重置时间为 \(time)。"," Resets \(time).")
    }
}
