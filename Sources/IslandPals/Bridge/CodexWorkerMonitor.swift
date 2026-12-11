import Foundation

final class CodexWorkerMonitor {
    private let queue = DispatchQueue(label: "islandpals.codex-workers", qos: .utility)
    private let reader: CodexWorkerReader
    private var timer: Timer?
    private var busy = false

    init() {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        reader = CodexWorkerReader(home: home.resolvingSymlinksInPath())
    }

    func start(store: SessionStore) {
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self, weak store] _ in
            MainActor.assumeIsolated {
                guard let self, let store, !self.busy else { return }
                guard store.settings.isEnabled(.codex) else {
                    if !store.workerGroups.isEmpty { store.workerGroups = [:] }
                    return
                }
                var parents: [String: Date] = [:]
                for s in store.sessions where s.agent == .codex {
                    for id in s.workerParentIDs { parents[id] = s.startedAt }
                }
                self.busy = true
                let query = parents
                self.queue.async {
                    let groups = self.reader.groups(parents: query)
                    DispatchQueue.main.async {
                        self.busy = false
                        if groups != store.workerGroups { store.workerGroups = groups }
                    }
                }
            }
        }
        self.timer = timer
        timer.tolerance = 0.4
        RunLoop.main.add(timer, forMode: .common)
        timer.fire()
    }

    deinit { timer?.invalidate() }
}
