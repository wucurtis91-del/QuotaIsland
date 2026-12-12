import Foundation
import Combine
import CryptoKit
import PalsCore

/// One entry per completed root turn. Only a one-way key, time, result and eligible
/// file names are retained. No prompts, working folders, session titles or paths.
final class DailyReport: ObservableObject {
    static let shared = DailyReport(url:PalsPaths.supportDir.appendingPathComponent("daily-tasks-v1.json"), now:Date())

    struct Summary {
        var done = 0, failed = 0, seconds = 0
        var files: [String] = []
    }
    private struct Entry: Codable {
        var id: String
        var agent: AgentKind
        var ended: Date
        var seconds: Int
        var failed: Bool
        var files: [String]
    }
    private var entries: [Entry]
    private let url: URL
    private(set) var saveFailed = false
    private let calendar = Calendar.autoupdatingCurrent

    init(url: URL, now: Date) {
        self.url = url
        entries = (try? JSONDecoder().decode([Entry].self,from:Data(contentsOf:url))) ?? []
        let count = entries.count
        prune(now)
        if entries.count != count { save() }
    }

    private func prune(_ now: Date) {
        guard let first = calendar.date(byAdding:.day,value:-29,to:calendar.startOfDay(for:now)) else { return }
        entries.removeAll { $0.ended < first }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true,
                                                    attributes:[.posixPermissions:0o700])
            try JSONEncoder().encode(entries).write(to:url,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
            saveFailed = false
        } catch { saveFailed = true }
    }

    func record(_ session:PalSession, failed:Bool, ended:Date, names:Bool) {
        guard !session.isDemo, !session.isPlaceholder, session.rootKey == session.key,
              ended >= session.startedAt else { return }
        let stamp = session.turnID ?? String(session.startedAt.timeIntervalSince1970)
        let key = SHA256.hash(data:Data((session.key + "\n" + stamp).utf8))
            .map { String(format:"%02x",$0) }.joined()
        guard !entries.contains(where:{ $0.id == key }) else { return }
        let files = names && !failed ? session.outputs.filter { ProjectSignals.isDeliverable($0) }
            .map { URL(fileURLWithPath:$0).lastPathComponent } : []
        objectWillChange.send()
        entries.append(Entry(id:key,agent:session.agent,ended:ended,
                             seconds:Int(ended.timeIntervalSince(session.startedAt)),
                             failed:failed,files:Array(Set(files)).sorted()))
        prune(ended)
        save()
    }

    func summary(day:Date, agent:AgentKind) -> Summary {
        var value = Summary()
        for entry in entries where entry.agent == agent && calendar.isDate(entry.ended,inSameDayAs:day) {
            if entry.failed { value.failed += 1 } else { value.done += 1 }
            value.seconds += entry.seconds
            value.files += entry.files
        }
        value.files = Array(Set(value.files)).sorted()
        return value
    }
}
