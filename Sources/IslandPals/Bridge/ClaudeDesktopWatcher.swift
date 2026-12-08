import Foundation
import Darwin

/// 盯着 Claude 桌面版的会话记录文件：
/// ~/Library/Application Support/Claude/claude-code-sessions/<账号>/<组织>/local_*.json
/// - isArchived 从 false 变 true → 归档动画
/// - cliSessionId → title，给钩子事件配上桌面版里的会话标题
/// 只读，不改这些文件。
final class ClaudeDesktopWatcher {
    struct Entry { var mtime: Date; var archived: Bool; var title: String; var cli: String? }

    private let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    private let queue = DispatchQueue(label: "islandpals.claude-desktop", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var known: [String: Entry] = [:]
    private var primed = false

    private let lock = NSLock()
    private var titles: [String: String] = [:]
    private var localIds: [String: String] = [:]   // cliSessionId → local_…

    /// (标题, cliSessionId) —— 在主线程回调。
    var onArchived: ((String, String?) -> Void)?

    func title(forCLISession id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return titles[id]
    }

    func localId(forCLISession id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return localIds[id]
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 2.0, leeway: .milliseconds(400))
        t.setEventHandler { [weak self] in self?.scan() }
        t.resume()
        timer = t
    }

    private func scan() {
        let fm = FileManager.default
        guard let accounts = try? fm.contentsOfDirectory(atPath: root.path) else { primed = true; return }
        var seen = Set<String>()
        for acct in accounts {
            let acctURL = root.appendingPathComponent(acct)
            guard let orgs = try? fm.contentsOfDirectory(atPath: acctURL.path) else { continue }
            for org in orgs {
                let orgURL = acctURL.appendingPathComponent(org)
                guard let files = try? fm.contentsOfDirectory(atPath: orgURL.path) else { continue }
                for f in files where f.hasPrefix("local_") && f.hasSuffix(".json") {
                    let path = orgURL.appendingPathComponent(f).path
                    seen.insert(path)
                    var st = stat()
                    guard stat(path, &st) == 0 else { continue }
                    let mtime = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9)
                    if let old = known[path], old.mtime == mtime { continue }
                    guard let data = fm.contents(atPath: path),
                          let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                    let archived = obj["isArchived"] as? Bool ?? false
                    let title = (obj["title"] as? String) ?? ""
                    let cli = obj["cliSessionId"] as? String
                    if primed, let old = known[path], !old.archived, archived {
                        let shown = title.isEmpty ? "Claude 会话" : title
                        DispatchQueue.main.async { [weak self] in self?.onArchived?(shown, cli) }
                    }
                    known[path] = Entry(mtime: mtime, archived: archived, title: title, cli: cli)
                    if let cli {
                        let rawLocal = obj["sessionId"] as? String
                        let local = (rawLocal?.isEmpty == false) ? rawLocal! : String(f.dropLast(5))
                        lock.lock()
                        localIds[cli] = local
                        if !title.isEmpty { titles[cli] = title }
                        lock.unlock()
                    }
                }
            }
        }
        for k in known.keys where !seen.contains(k) { known.removeValue(forKey: k) }
        primed = true
    }
}
