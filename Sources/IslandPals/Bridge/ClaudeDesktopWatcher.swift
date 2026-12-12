import Foundation
import Darwin

/// Read-only Claude desktop metadata. Only compare successful snapshots of
/// the same account and organization. Never interpret a sign-out as deletion.
final class ClaudeDesktopWatcher {
    private struct Entry {
        var stamp: LocalStamp
        var archived: Bool
        var title: String
        var cli: String?
        var local: String
        var deleted: Bool
        var id: String { cli ?? local }
    }
    private let root: URL
    private let queue = DispatchQueue(label:"islandpals.claude-desktop",qos:.utility)
    private var timer: DispatchSourceTimer?
    private var known: [String:Entry] = [:]
    private var missing: [String:Disappearance] = [:]
    private let lock = NSLock()
    private var titles: [String:String] = [:]
    private var localIds: [String:String] = [:]
    private var tails = [String:LocalLines]()
    private var since: Date?
    private var nextConfig = Date.distantPast
    private var projects: URL?
    private let clock: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        return f
    }()
    var onEvent: ((LocalNotice) -> Void)?

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")) {
        self.root = root
    }

    func title(forCLISession id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return titles[id]
    }
    func localId(forCLISession id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return localIds[id]
    }
    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue:queue)
        t.schedule(deadline:.now(),repeating:2,leeway:.milliseconds(400))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Date()
            if now >= self.nextConfig {
                self.nextConfig = now.addingTimeInterval(10)
                self.projects = HookInstaller.shared.status(.claude).pointsAtThisApp
                    ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects") : nil
            }
            let changes = self.scan(now:now,projects:self.projects)
            guard !changes.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in changes.forEach { self?.onEvent?($0) } }
        }
        timer = t
        t.resume()
    }
    deinit { timer?.cancel() }

    func scan(now:Date = Date(), projects:URL? = nil) -> [LocalNotice] {
        let fm = FileManager.default
        if projects == nil { since = nil; tails.removeAll() }
        if projects != nil && since == nil { since = now }
        var out = [LocalNotice]()
        guard let accounts = try? fm.contentsOfDirectory(atPath:root.path) else { return [] }
        for acct in accounts {
            let acctURL = root.appendingPathComponent(acct)
            guard let orgs = try? fm.contentsOfDirectory(atPath:acctURL.path) else { continue }
            for org in orgs {
                let dir = acctURL.appendingPathComponent(org)
                guard let files = try? fm.contentsOfDirectory(atPath:dir.path) else { continue }
                var found = Set<String>()
                for f in files where f.hasPrefix("local_") && f.hasSuffix(".json") {
                    let file = dir.appendingPathComponent(f), path = file.path
                    found.insert(path)
                    let old = known[path]
                    guard let stamp = LocalStamp(file), old?.stamp != stamp,
                          let data = fm.contents(atPath:path),
                          let obj = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                          obj["sessionId"] != nil || obj["cliSessionId"] != nil || obj["isArchived"] != nil else { continue }
                    let cli = (obj["cliSessionId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? old?.cli
                    let local = (obj["sessionId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? String(f.dropLast(5))
                    let entry = Entry(stamp:stamp,archived:obj["isArchived"] as? Bool ?? old?.archived ?? false,
                                      title:obj["title"] as? String ?? old?.title ?? "", cli:cli,local:local,
                                      deleted:obj["isDeleted"] as? Bool == true)
                    if let old, !old.deleted {
                        if entry.deleted { out.append(LocalNotice(event:"SessionDeleted",session:entry.id,title:entry.title)) }
                        else if entry.archived != old.archived {
                            out.append(LocalNotice(event:entry.archived ? "SessionArchived" : "SessionRestored",
                                                   session:entry.id,title:entry.title))
                        }
                    }
                    known[path] = entry
                    // A changed desktop record can confirm a missed PreCompact hook.
                    // Only inspect the matching transcript tail, never scan a project tree.
                    if let projects, let since, now > since, !entry.deleted, !entry.archived,
                       let cli, UUID(uuidString:cli) != nil, let cwd = obj["cwd"] as? String, cwd.hasPrefix("/") {
                        let folder = cwd.replacingOccurrences(of:"[^a-zA-Z0-9]",with:"-",options:.regularExpression)
                        let log = projects.appendingPathComponent(folder).appendingPathComponent(cli+".jsonl")
                        var tail = tails[cli] ?? LocalLines()
                        tail.read(log,baseline:false) { raw in
                            guard raw.range(of:Data("\"compact_boundary\"".utf8)) != nil,
                                  let row = try? JSONSerialization.jsonObject(with:raw) as? [String:Any],
                                  row["type"] as? String == "system", row["subtype"] as? String == "compact_boundary",
                                  row["isSidechain"] as? Bool != true, row["sessionId"] as? String == cli,
                                  let uid = row["uuid"] as? String, UUID(uuidString:uid) != nil,
                                  let stamp = row["timestamp"] as? String, let date = self.clock.date(from:stamp),
                                  date >= since, (-5...90).contains(now.timeIntervalSince(date)) else { return }
                            out.append(LocalNotice(event:"PreCompact",session:cli,date:date,item:uid))
                        }
                        tails[cli] = tail
                    }
                    lock.lock()
                    if let previous = old?.cli, previous != cli || entry.deleted { localIds[previous] = nil; titles[previous] = nil }
                    if let cli, !entry.deleted {
                        localIds[cli] = local
                        if !entry.title.isEmpty { titles[cli] = entry.title }
                    }
                    lock.unlock()
                }
                for path in missing[dir.path,default:Disappearance()].observe(found) {
                    guard let old = known.removeValue(forKey:path) else { continue }
                    if let cli = old.cli {
                        tails[cli] = nil
                        lock.lock()
                        if localIds[cli] == old.local { localIds[cli] = nil; titles[cli] = nil }
                        lock.unlock()
                    }
                    if !old.deleted { out.append(LocalNotice(event:"SessionDeleted",session:old.id,title:old.title)) }
                }
            }
        }
        return out
    }
}
