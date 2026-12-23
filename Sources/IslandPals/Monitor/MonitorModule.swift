import AppKit
import Foundation
import Network
import os

/// 监控模块对外的入口。AppDelegate 启动时调用 MonitorModule.start()。
/// 它读各家官方客户端自己留下的数据（文件、对话记录），定时问一次官方用量（Claude 用 Claude Code 自己存的登录，
/// Codex 起 codex app-server，Antigravity 跑 agy usage），往 MonitorHub.shared 里写 quotas 和 moods。
enum MonitorModule {
    static func start() { QuotaMonitor.shared.start() }

    /// 立刻重读一次（比如菜单里点「刷新额度」，或者一个任务刚结束）。
    static func refreshNow() { QuotaMonitor.shared.refresh(reason: "manual") }

    /// 给菜单「关于 / 调试」用的一段文字：每个来源的状态、合并后的额度、情绪。
    static func debugReport() -> String { QuotaMonitor.shared.debugReport() }
}

final class QuotaMonitor {
    static let shared = QuotaMonitor()

    private let log = Logger(subsystem: "IslandPals", category: "Monitor")
    private let queue = DispatchQueue(label: "IslandPals.Monitor", qos: .utility)
    private let claudeCache = ClaudeUsageCacheSource()
    private let claudeLive = ClaudeOAuthUsageSource()
    private let codexLogs = CodexSessionLogSource()
    private let codexServer = CodexAppServerSource()
    private let crossAI = CrossAIQuotaSource()
    private let agy = AgyUsageSource()
    private let moods = MoodEngine()
    private let forecastKey = "monitor.forecastHistory.v1"
    private var forecastHistory = QuotaForecastHistory()
    private var trends = QuotaTrendHistory()
    private var lastTrendSave = Date.distantPast
    private var pendingTrendWrite = false

    private var started = false
    private var timer: DispatchSourceTimer?
    private var oneShots: [String: DispatchWorkItem] = [:]
    private let reportLock = NSLock()
    private var report = "额度监控还没开始"
    private var dirWatch: DispatchSourceFileSystemObject?
    private var pathMonitor: NWPathMonitor?
    /// nil：网络监视的第一次回调还没到。这时不跑 agy。
    private var networkUp: Bool?
    private var suspendedUntil: Date?
    private var lastMerged: [QuotaReading] = []
    private var lastRefresh: Date?
    private var lastReason = ""

    /// 平时多久读一次（只读缓存文件，很便宜）；低电量模式下放慢。
    private var interval: TimeInterval {
        ProcessInfo.processInfo.isLowPowerModeEnabled ? 180 : 60
    }

    private var debugEnabled: Bool { ProcessInfo.processInfo.environment["ISLANDPALS_MONITOR_DEBUG"] == "1" }

    func start() {
        let first: Bool = queue.sync {
            if started { return false }
            started = true
            return true
        }
        guard first else { return }
        ResetCardCenter.shared.redeem = { [weak self] onlyIfExhausted, key, done in
            self?.redeemCodex(onlyIfExhausted: onlyIfExhausted, key: key, done: done)
        }
        queue.async { [self] in
            loadSettings()
            trends = QuotaTrendHistory.load()
            if let data = UserDefaults.standard.data(forKey: forecastKey),
               let saved = try? JSONDecoder().decode(QuotaForecastHistory.self, from: data) {
                forecastHistory = saved
            }
            agy.stateQueue = queue
            agy.lockURL = crossAI.agyLockURL
            agy.onFinished = { [weak self] in self?.refreshOnQueue(reason: "agy") }
            claudeLive.stateQueue = queue
            claudeLive.onFinished = { [weak self] in self?.refreshOnQueue(reason: "claude-api") }
            codexServer.stateQueue = queue
            codexServer.onFinished = { [weak self] in self?.refreshOnQueue(reason: "codex-app-server") }
            startTimer()
            watchCrossAIDirectory()
            watchNetwork()
            refreshOnQueue(reason: "start")
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.suspendedUntil = .distantFuture }
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            // 刚唤醒时 Wi-Fi 和 DNS 还没好：等 20 秒再读，免得 agy 卡在登录上。
            self?.queue.async {
                self?.suspendedUntil = Date().addingTimeInterval(20)
                self?.schedule(after: 21, reason: "wake")
            }
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.startTimer() }
        }
    }

    func refresh(reason: String) {
        queue.async { [self] in
            if reason == "manual" {
                // 手动刷新：Claude 接口和 Codex app-server 这次不等间隔（出错后的等待照旧）。
                claudeLive.requestSoon()
                codexServer.requestSoon()
            }
            refreshOnQueue(reason: reason)
        }
    }

    /// 不会卡住调用方（菜单在主线程上调用）：返回上次刷新后生成的文字。
    func debugReport() -> String {
        reportLock.lock(); defer { reportLock.unlock() }
        return report
    }

    private func makeReport() -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        var lines: [String] = []
        lines.append("额度监控 · 上次刷新 \(lastRefresh.map(f.string) ?? "还没有")（\(lastReason)）")
        for s in [claudeLive, claudeCache, codexLogs, codexServer, crossAI, agy] as [QuotaSource] {
            lines.append("· \(s.name)：\(s.lastProblem ?? "正常")")
        }
        let hidden = lastMerged.filter(\.unused).count
        for r in QuotaMerger.visible(lastMerged) {
            let q = r.asAgentQuota
            let reset = q.resetsAt.map { " · \(f.string(from: $0)) 重置" } ?? ""
            let value = q.isAwaitingRefresh ? "等待刷新" : String(format: "剩 %.0f%%", q.remainingPercent)
            lines.append("\(q.agent.displayName) \(q.window) \(value)"
                         + reset + " · \(f.string(from: q.fetchedAt)) 的数据 · \(q.source)")
        }
        if hidden > 0 { lines.append("（另有 \(hidden) 个没用过的 Antigravity 窗口没显示，100%）") }
        let moodText = AgentKind.allCases.compactMap { a in moods.moods[a].map { "\(a.displayName)=\($0.rawValue)" } }
        lines.append("情绪：" + (moodText.isEmpty ? "（没有数据）" : moodText.joined(separator: "，")))
        return lines.joined(separator: "\n")
    }

    // MARK: - 刷新

    private func refreshOnQueue(reason: String) {
        let now = Date()
        if let until = suspendedUntil, until > now { return }
        suspendedUntil = nil

        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let claudeCached = claudeCache.read(now: now)
        let codexLogged = codexLogs.read(now: now)
        var readings = claudeCached + crossAI.read(now: now) + codexLogged

        // Claude：Claude Code 自己刚问过（缓存够新）就不问；问的话在后台问，问完再来一次 refresh。
        // 只看官方客户端自己写的数据算不算新，不看 cross-ai（它转手的时间不代表数据本身新）。
        claudeLive.networkUp = networkUp
        claudeLive.minInterval = lowPower ? 300 : 120
        claudeLive.newestKnown = claudeCached.map(\.fetchedAt).max()
        readings += claudeLive.read(now: now)

        // Codex：对话记录里的主额度够新（Codex 正在用时每轮都会写）就不起 app-server。
        // 只看主额度（limit_id "codex"）：只有某个模型单独的额度新，不代表 5 小时 / 每周窗口新。
        codexServer.networkUp = networkUp
        codexServer.minInterval = lowPower ? 600 : 300
        // 对话记录里没有重置卡：每半小时至少问一次。
        let cardFresh = codexServer.cardCheckedAt.map { now.timeIntervalSince($0) < 1800 } ?? false
        codexServer.newestKnown = cardFresh ? codexLogs.newestMain : nil
        readings += codexServer.read(now: now)

        agy.networkUp = networkUp
        // 没装 cross-ai 时没人替我们定时跑 agy：自己 5 分钟跑一次；装了就让给它（它 10 分钟跑一次）。
        agy.minInterval = FileManager.default.fileExists(atPath: crossAI.directory.path) ? 15 * 60 : 5 * 60
        // cross-ai 最近试过（哪怕失败了）也算：它在管 agy，我们就不重复跑。
        agy.newestKnown = (readings.filter { $0.agent == .antigravity }.map(\.fetchedAt)
                           + [crossAI.agyLastTried].compactMap { $0 }).max()
        // agy 要跑的话在后台跑，这里只拿它手上已有的；跑完会再来一次 refresh(reason: "agy")。
        readings += agy.read(now: now)

        let merged = QuotaMerger.merge(readings, now: now)
        // 心情看全部（含没用过的组），岛上只显示用过的。
        let newMoods = moods.update(merged, now: now)
        lastMerged = merged
        lastRefresh = now
        lastReason = reason
        let previousHistory = forecastHistory
        var visible = forecastHistory.project(QuotaMerger.visible(merged), now: now)
        for i in visible.indices {
            visible[i].issue = refreshIssue(for: visible[i].agent)
        }
        if reason == "start" {
            let points = previousHistory.seedTrends(for: QuotaMerger.visible(merged), now: now)
            pendingTrendWrite = trends.ingest(points, now: now, maxAge: 7200)
        }
        let changed = trends.ingest(visible, now: now)
        pendingTrendWrite = changed || pendingTrendWrite
        if changed || reason == "start" {
            let current = trends
            DispatchQueue.main.async { QuotaTrendModel.shared.history = current }
        }
        if pendingTrendWrite, now.timeIntervalSince(lastTrendSave) >= 120 {
            lastTrendSave = now
            do {
                try trends.save()
                pendingTrendWrite = false
                DispatchQueue.main.async { QuotaTrendModel.shared.saveFailed = false }
            } catch {
                DispatchQueue.main.async { QuotaTrendModel.shared.saveFailed = true }
            }
        }
        if forecastHistory != previousHistory, let data = try? JSONEncoder().encode(forecastHistory) {
            UserDefaults.standard.set(data, forKey: forecastKey)
        }
        publish(visible, newMoods,
                moods.primary.mapValues(\.asAgentQuota))
        checkResetCards(merged, now: now)
        scheduleNextEvent(now: now)
        let text = makeReport()
        reportLock.lock(); report = text; reportLock.unlock()

        if debugEnabled {
            log.info("refresh(\(reason, privacy: .public)): \(merged.count) windows, moods \(String(describing: newMoods), privacy: .public)")
        }
    }

    private func refreshIssue(for agent: AgentKind) -> QuotaIssue? {
        guard networkUp != false else { return .offline }
        let reason: String?
        switch agent {
        case .claude: reason = claudeLive.lastProblem
        case .codex: reason = codexServer.lastProblem
        case .antigravity: reason = agy.lastProblem
        }
        guard let reason, !reason.contains("还不知道网络") else { return nil }
        if reason.contains("正在跑") { return .busy }
        if reason.contains("已关闭") { return .disabled }
        if ["登录","钥匙串","401","403"].contains(where: reason.contains) { return .signIn }
        return .failed
    }

    /// primary：每家决定心情的那个窗口（Antigravity 没用过的 Gemini 组也会填，显示 100%），给岛上的额度小环用。
    private func publish(_ quotas: [AgentQuota], _ newMoods: [AgentKind: PalMood], _ primary: [AgentKind: AgentQuota]) {
        DispatchQueue.main.async {
            let hub = MonitorHub.shared
            if hub.quotas != quotas { hub.quotas = quotas }
            if hub.moods != newMoods { hub.moods = newMoods }
            if hub.primaryQuota != primary { hub.primaryQuota = primary }
        }
    }

    // MARK: - 重置卡

    /// 把卡的数量交给界面；开了「用完时自动使用」的那家要是真用完了，就用一次。
    private func checkResetCards(_ merged: [QuotaReading], now: Date) {
        let cards: [AgentKind: ResetCard] = codexServer.card.map { [.codex: $0] } ?? [:]
        let exhausted = Set(AgentKind.allCases.filter { ResetCardRule.isExhausted($0, merged, now: now) })
        let recovered = Dictionary(uniqueKeysWithValues: AgentKind.allCases.compactMap { a in
            ResetCardRule.hasQuota(a, merged, now: now).map { (a, $0) }
        })
        DispatchQueue.main.async {
            let hub = MonitorHub.shared
            if hub.resetCards != cards { hub.resetCards = cards }
            ResetCardCenter.shared.quotasUpdated(exhausted: exhausted, recovered: recovered, cards: cards, now: now)
        }
    }

    private func redeemCodex(onlyIfExhausted: Bool, key: String, done: @escaping (ResetCardOutcome) -> Void) {
        queue.async { [self] in
            codexServer.redeem(key: key, onlyIfExhausted: onlyIfExhausted) { [weak self] outcome in
                self?.log.notice("reset card codex auto=\(onlyIfExhausted) outcome=\(outcome.rawValue, privacy: .public)")
                DispatchQueue.main.async { done(outcome) }
                self?.refreshOnQueue(reason: "reset-card")
            }
        }
    }

    // MARK: - 调度

    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(15))
        t.setEventHandler { [weak self] in self?.refreshOnQueue(reason: "timer") }
        t.resume()
        timer = t
    }

    /// 在最近的重置时间点（或 refreshed 情绪结束时）补一次刷新，让吉祥物准时开心、准时恢复。
    private func scheduleNextEvent(now: Date) {
        let nextReset = lastMerged.compactMap(\.resetsAt).filter { $0 > now }.min()
        let nextMood = moods.nextMoodChange(after: now)
        guard let next = [nextReset, nextMood].compactMap({ $0 }).min() else { return }
        let delay = next.timeIntervalSince(now) + 2
        // 太远的交给常规定时器；60 秒内的才单独安排。
        guard delay < interval else { return }
        schedule(after: delay, reason: "reset")
    }

    /// 同一种原因只留最后一次安排（防抖）；不同原因互不取消。
    private func schedule(after seconds: TimeInterval, reason: String) {
        oneShots[reason]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.oneShots[reason] = nil
            self?.refreshOnQueue(reason: reason)
        }
        oneShots[reason] = item
        queue.asyncAfter(deadline: .now() + max(0.5, seconds), execute: item)
    }

    /// cross-ai 写完缓存文件（原子替换）时目录会变，马上读一次，防抖 2 秒。
    private func watchCrossAIDirectory() {
        let path = crossAI.directory.path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: queue)
        src.setEventHandler { [weak self] in self?.schedule(after: 2, reason: "cross-ai") }
        src.setCancelHandler { close(fd) }
        src.resume()
        dirWatch = src
    }

    private func watchNetwork() {
        let m = NWPathMonitor()
        // 回调本来就在 queue 上。网络刚通（包括启动后第一次知道网络是通的）时，5 秒后补读一次，
        // 不用等下一次定时器（最多 60 秒，低电量 180 秒）。
        m.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let up = path.status == .satisfied
            let was = networkUp
            networkUp = up
            if up, was != true { schedule(after: 5, reason: "network") }
        }
        m.start(queue: queue)
        pathMonitor = m
    }

    // MARK: - 设置

    /// 阈值可以用 defaults 改，比如：defaults write <App 的 bundle id> monitor.tiredBelow -float 25
    /// 不想让 App 联网问用量：monitor.claudeLive -bool false、monitor.codexAppServer -bool false。
    private func loadSettings() {
        let d = UserDefaults.standard
        if let v = d.object(forKey: "monitor.claudeLive") as? Bool { claudeLive.enabled = v }
        if let v = d.object(forKey: "monitor.codexAppServer") as? Bool { codexServer.enabled = v }
        if let v = d.object(forKey: "monitor.tiredBelow") as? Double { moods.tiredBelow = v }
        if let v = d.object(forKey: "monitor.exhaustedBelow") as? Double { moods.exhaustedBelow = v }
        if let g = d.string(forKey: "monitor.antigravityGroup") {
            moods.antigravityGroup = g
        } else if let g = Self.crossAIAgyGroup() {
            moods.antigravityGroup = g
        }
    }

    /// 和 cross-ai 用同一个设置：~/AI-Shared/config.json 里的 agy_quota_group。
    private static func crossAIAgyGroup() -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("AI-Shared/config.json")
        guard let obj = JSONFile.load(url, retries: 0) as? [String: Any], obj.keys.contains("agy_quota_group") else { return nil }
        return (obj["agy_quota_group"] as? String) ?? ""
    }
}
