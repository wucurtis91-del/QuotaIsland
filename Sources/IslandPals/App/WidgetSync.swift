import Foundation
import Combine
import WidgetKit
import PalsCore

/// 只读监听 MonitorHub、TokenAnalyticsStore、SessionStore 与 Settings.widgetDisabledAgents，
/// 原子写入 ~/Library/Application Support/IslandPals/widget-snapshot.json 并通知 WidgetKit 刷新桌面小组件。
final class WidgetSync {
    static let shared = WidgetSync()
    private var bag = Set<AnyCancellable>()
    private var started = false
    private let writer = DispatchQueue(label: "islandpals.widget-snapshot", qos: .utility)
    private weak var sessionStore: SessionStore?
    private var heartbeatTimer: Timer?
    private var refresh = WidgetRefresh()
    private var pending: DispatchWorkItem?
    private var lastSnapshot: WidgetQuotaSnapshot?
    private var lastDataUpdatedAt: Date = Date()

    func start(store: SessionStore? = nil) {
        if let store { self.sessionStore = store }
        guard !started else { return }
        started = true
        let hub = MonitorHub.shared
        let settings = Settings.shared
        settings.$focus.dropFirst().receive(on:DispatchQueue.main)
            .sink { [weak self] _ in self?.syncNow(force:true) }
            .store(in:&bag)

        hub.$quotas
            .combineLatest(hub.$primaryQuota, hub.$moods, settings.$widgetDisabledAgents.combineLatest(settings.$language))
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
            .sink { [weak self] _, _, _, _ in
                self?.syncNow(force: false)
            }
            .store(in: &bag)

        if let store {
            store.$sessions
                .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.syncNow(force: false)
                }
                .store(in: &bag)
        }

        // 心跳：数据没变也每 5 分钟写一次 heartbeatAt 并刷新时间线
        let timer = Timer(timeInterval: 5 * 60, repeats: true) { [weak self] _ in
            self?.syncNow(force: true)
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer

        syncNow(force: true)
    }

    func syncNow(force: Bool = false) {
        guard started else { return }
        let now = Date()
        let snapshot = buildSnapshot(now: now)
        let kinds = force ? Set(WidgetRefresh.Kind.allCases)
            : lastSnapshot.map { WidgetRefresh.changed($0, snapshot) } ?? Set(WidgetRefresh.Kind.allCases)
        guard !kinds.isEmpty else { return }
        let delay = refresh.delay(at: now, force: force)
        if delay > 0 {
            guard pending == nil else { return }
            // Take a fresh snapshot at the deadline, never replay a stale session title.
            let job = DispatchWorkItem { [weak self] in
                self?.pending = nil
                self?.syncNow()
            }
            pending = job
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: job)
            return
        }
        pending?.cancel()
        pending = nil
        lastSnapshot = snapshot
        writer.async {
            guard snapshot.save() else { return }
            for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind.identifier) }
        }
    }

    /// 主 App 正常退出时（applicationWillTerminate）同步写入 appExitedAt 并触发刷新。
    func recordAppExit() {
        // A duplicate app launch terminates before start(). Only the live publisher owns the exit marker.
        guard started, var snapshot = lastSnapshot else { return }
        started = false
        pending?.cancel()
        pending = nil
        bag.removeAll()
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        snapshot.appExitedAt = Date()
        lastSnapshot = snapshot
        // Finish queued updates before publishing exit, including during a rapid quit/relaunch.
        writer.sync {
            if snapshot.save() { WidgetCenter.shared.reloadAllTimelines() }
        }
    }

    private func buildSnapshot(now: Date) -> WidgetQuotaSnapshot {
        let hub = MonitorHub.shared
        let analytics = TokenAnalyticsStore.shared
        let enabled = Settings.shared.enabledWidgetAgents
        let liveSessions = (sessionStore?.sessions ?? []).filter { !$0.isDemo }

        let entries: [WidgetQuotaSnapshot.AgentEntry] = enabled.map { agent in
            let primary = hub.ringQuota(for: agent)
            let mood = hub.mood(for: agent)
            let usage = analytics.summary(for: agent)

            // Keep the original reset date. QWindow renders expired readings as pending.
            let monitored = hub.quotas.filter { $0.agent == agent }
            var windows = monitored.map {
                WidgetQuotaSnapshot.WindowEntry(title: $0.window, remainingPercent: $0.remainingPercent, resetsAt: $0.resetsAt)
            }
            if windows.isEmpty { windows = usage.extraWindows }
            if windows.isEmpty, let primary {
                windows = [.init(title: primary.window, remainingPercent: primary.remainingPercent, resetsAt: primary.resetsAt)]
            }

            let mainWin = primary.map { ($0.remainingPercent, $0.window, $0.resetsAt) }
                ?? (windows.first(where: { ($0.resetsAt ?? .distantFuture) > now }) ?? windows.first).map { ($0.remainingPercent, $0.title, $0.resetsAt) }

            let agentSessions = liveSessions.filter { $0.agent == agent }
            let topSession = agentSessions.max { a, b in
                if a.lastEventAt != b.lastEventAt { return a.lastEventAt < b.lastEventAt }
                return a.startedAt < b.startedAt
            }

            return WidgetQuotaSnapshot.AgentEntry(
                agent: agent.rawValue,
                displayName: agent.displayName,
                remainingPercent: mainWin?.0,
                window: mainWin?.1 ?? "额度",
                resetsAt: mainWin?.2,
                mood: mood.rawValue,
                windows: windows,
                todayTokens: usage.todayTokens,
                todayCostUSD: usage.todayCostUSD,
                thirtyDayTokens: usage.thirtyDayTokens > 0 ? usage.thirtyDayTokens : nil,
                thirtyDayCostUSD: usage.thirtyDayCostUSD > 0 ? usage.thirtyDayCostUSD : nil,
                lifetimeTokens: usage.lifetimeTokens > 0 ? usage.lifetimeTokens : nil,
                sevenDayTokens: usage.sevenDayTokens > 0 ? usage.sevenDayTokens : nil,
                activeSessions: sessionStore == nil ? nil : agentSessions.count,
                activity: topSession?.activity.rawValue,
                sessionTitle: Settings.shared.privateDisplay ? nil : topSession?.title
            )
        }

        // 仅统计快照里实际有的这几家 AI（不拿三家合计去配一家/两家的快照）
        let combined = analytics.combinedSummary(for: enabled)
        let series91 = combined.dailySeries.suffix(91).map {
            WidgetQuotaSnapshot.DayBar(day: $0.day, label: $0.label, tokens: $0.tokens, costUSD: $0.costUSD)
        }
        let recent7 = Array(series91.suffix(7))

        let lang = Settings.shared.language.code
        let dataChanged: Bool = {
            guard let prev = lastSnapshot else { return true }
            return prev.items != entries || prev.recentDaily != recent7
                || prev.dailySeries != (series91.isEmpty ? nil : series91)
                || prev.language != lang
        }()
        if dataChanged {
            lastDataUpdatedAt = now
        }

        return WidgetQuotaSnapshot(
            updatedAt: lastDataUpdatedAt,
            items: entries,
            recentDaily: recent7,
            language: lang,
            dailySeries: series91.isEmpty ? nil : series91,
            heartbeatAt: now
        )
    }
}
