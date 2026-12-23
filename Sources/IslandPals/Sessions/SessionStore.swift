import AppKit
import Combine
import PalsCore

/// 全 App 唯一的会话状态。钩子事件、桌面版归档、跨桌面快捷回复和演示都从这里进。
/// 监控模块只读它，不另挂钩子。
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [PalSession] = []
    /// 做完的会话保留在任务页底部的「已完成」卡片，不影响 sessions 的语义。
    @Published private(set) var finished: [FinishedCard] = []
    @Published private(set) var recentEvents: [SessionEvent] = []
    var onReport: ((PalSession,Bool,Date,Bool) -> Void)?
    private let observingSince = Date()
    private var hiddenWorkTurns: [String: Date] = [:]

    private func record(_ session: PalSession, _ message: String, at date: Date = Date()) {
        guard !session.isDemo else { return }
        recentEvents.insert(SessionEvent(date: date, agent: session.agent,
                                         suffix: String(session.sessionId.suffix(6)), message: message), at: 0)
        if recentEvents.count > 60 { recentEvents.removeLast() }
    }
    @Published private(set) var burst: Burst?
    @Published private(set) var workConsentCard: Burst?
    var displayedBurst: Burst? {
        guard var b = (settings.isEnabled(.codex) ? workConsentCard : nil) ?? burst else { return nil }
        if settings.privateDisplay {
            b.title = b.agent.displayName
            b.subtitle = b.kind == .error ? L("任务失败","Task failed") : L("有新动态","New activity")
            b.optionsPreview = []
        }
        return b
    }

    func updateWorkConsent(_ notice: WorkConsentNotice?) {
        guard let notice else {
            if let old = workConsentCard {
                workConsentCard = nil
                // Resume any ordinary announcement that the permission card covered.
                if var paused = burst {
                    paused.start = paused.start.addingTimeInterval(Date().timeIntervalSince(max(paused.start, old.start)))
                    burst = paused
                }
            }
            return
        }
        let title = L("等待授权", "Permission needed") + " · " + notice.connector
        let subtitle = notice.tool ?? L("ChatGPT 正在等待你的选择", "ChatGPT is waiting for your choice")
        guard workConsentCard?.title != title || workConsentCard?.subtitle != subtitle else { return }
        workConsentCard = Burst(kind: .waiting, agent: .codex, title: title, subtitle: subtitle,
                                duration: .infinity, jumpLabel: L("去 ChatGPT 处理", "Open ChatGPT"), isWorkConsent: true)
    }
    @Published private(set) var pops: [Pop] = []
    /// 当前需要用户在小窗里回复的 Grill / 选择 / 权限确认请求。
    @Published private(set) var pendingRequest: PendingRequest? {
        didSet {
            if oldValue?.id != pendingRequest?.id { pendingShownAt = Date() }
            if oldValue != nil && pendingRequest == nil && burst != nil { burst?.start = Date() }
        }
    }
    /// 当前这张卡片是什么时候换上来的：刚换上来的 0.4 秒内不接受点击和快捷键，免得给上一张的一下点到了这一张。
    private var pendingShownAt = Date.distantPast
    private var cardJustSwapped: Bool { Date().timeIntervalSince(pendingShownAt) < 0.4 }
    /// 点击跳转只激活了软件或失败时的轻量提示（约 3 秒后自动收起）。
    @Published private(set) var jumpNotice: JumpNotice?

    /// 自你上次发消息以来已经报过完成的会话。系统再把它叫醒（后台通知、别的会话发来消息），回两句又停时不再报一次。
    private var celebratedAt: [String: Date] = [:]
    private var requestQueue: [PendingRequest] = []
    /// 先收着不弹的请求：发来时你正看着那个会话，它自己的对话框也开着，不用岛再弹一遍。
    /// 你换到别的会话、应用或桌面时还没答，就弹到岛上（见 wakeDormantRequests）；你又回到那个会话，没碰过的卡片再收回来。
    /// 只收 holdable 的请求（那家 AI 自己的框和钩子同时在、哪边先答算哪边）；会卡住它的钩子（PreToolUse）不能收着。
    /// 注意：你在 Claude 的框里答了，Claude 并不断开钩子，靠 hostPrompts 读它的日志知道答掉了（见 resolveAnsweredInHost）。
    private var dormantRequests: [PendingRequest] = []
    /// Claude 桌面版自己的框什么时候被你答掉（读 main.log）。
    private let hostPrompts = ClaudeHostPrompts.shared
    /// 日志里的框（rid）认领岛上的哪张卡片。
    private var hostBinder = ClaudeHostBinder()
    /// 卡片 id → 它那个会话在 Claude 桌面版里的 local_ id（每半秒都要用，查一次记下来）。
    private var hostLocalIds: [String: String] = [:]
    /// 收着的请求从什么时候起你没在看那个会话了：要连着 0.6 秒都不在才弹，免得锁屏、启动器一闪就弹出来。
    private var outOfViewSince: [String: TimeInterval] = [:]
    /// 卡着那家 AI 的卡片从什么时候起你在看那个会话了：连着 0.8 秒才交回去（见 releaseBlockingInView）。
    private var inViewSince: [String: TimeInterval] = [:]
    /// 自己换上来的卡片：前一张不是你在岛上处理掉的（在终端或 AI 自己的窗口里答了、会话往下走了），排队的这张自己顶上来。
    /// 你可能还没看见它，全局快捷键要多等一会儿才算数（见 ApprovalCardBody.submitFromHotkey）。
    private var unseenSwapIds: Set<String> = []
    func arrivedUnseen(_ id: String) -> Bool { unseenSwapIds.contains(id) }
    private var workspaceObservers: [NSObjectProtocol] = []
    private var queue: [Burst] = []
    private var recentSignals: [String: (at: Date, observed: Bool, turn: String?, tool: String?)] = [:]
    private var terminalSignals: [String: (at: Date, turn: String?)] = [:]
    private var nextBurstVariant: [AgentKind: [BurstKind: Int]] = [:]
    private var tickTimer: Timer?
    private var demoTimers: [Timer] = []
    private var jumpNoticeWork: DispatchWorkItem?
    private var jumpSeq = 0
    let settings: Settings
    private var focusWatch: AnyCancellable?
    private var nextProjectTick = Date.distantPast
    private var nextRiskCheck = Date.distantPast
    private var unconfirmed = [String:[String:String]]()
    private var contextWarned = Set<String>()
    private var edits = EditTracker()
    private var risks = RiskTracker()
    private var team = TeamFinish()
    private var families = [AgentKind:[String:String]]()
    private var away = AwayTracker()
    @Published private(set) var quietCompletions = 0
    @Published private(set) var collisions = [EditCollision]()
    @Published private(set) var briefing = [BriefItem]()
    var onShowTab: ((PeekTab) -> Void)?
    var titleLookup: ((AgentKind, String) -> String?)?
    /// 回写给 EventServer（requestId, responsePayload）。
    /// 把回答写回等着的钩子；返回 false 表示钩子已经不在了（那家 AI 自己处理掉了，或者超时），没送到。
    var onSendReply: ((String, [String: Any]) -> Bool)?
    /// 任务完成庆祝回调（供出走导演触发周边庆祝出走）。
    /// 完成庆祝之后：第二个参数 = 跑了 10 分钟以上、你此刻又不在那个会话（S3 叼纸条出来）。
    var onTaskCelebrated: ((AgentKind, Bool) -> Void)?
    /// 吉祥物在岛外时它那家提交了（S4 掉金币）。
    var onOutsideCommit: ((AgentKind, String) -> Void)?
    /// 这家的吉祥物现在在岛外吗（自动出岛或被拖出去）。
    var isOutside: ((AgentKind) -> Bool)?
    /// 它在岛外时，它那家的推送、开工交给岛外那只演，岛上不弹（弹了会把它叫回来）。
    var onOutsideBurst: ((Burst) -> Void)?
    /// 演示用「立刻出岛」：命令行 `islandpals-hook demo outing-perimeter|outing-fullscreen` 也走这里（true = 满屏）。
    var onDemoOuting: ((Bool) -> Void)?

    let staleAfter: TimeInterval = 3 * 60
    let demoStaleAfter: TimeInterval = 35
    let waitingStaleAfter: TimeInterval = 30 * 60
    let playAfter: TimeInterval = 12
    let finishedMaxCount = 8
    let finishedStaleAfter: TimeInterval = 6 * 3600

    init(settings:Settings = .shared) {
        self.settings = settings
        settings.expireFocus(at:Date())
        focusWatch = settings.$focus.removeDuplicates().dropFirst().sink { [weak self] mode in
            self?.focusChanging(to:mode)
        }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        // 换应用、换桌面时看看收着的请求能不能弹了。换桌面时前台应用晚一点才更新，隔一下再看一次。
        let wc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(wc.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            self?.wakeDormantRequests()
        })
        workspaceObservers.append(wc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            self?.wakeDormantRequests()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self?.wakeDormantRequests() }
        })
    }

    deinit {
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    /// 你是不是正看着这个请求的会话（会话已经从列表里移走了就用请求带着的快照）。
    private func isInView(_ req: PendingRequest) -> Bool {
        let s = sessions.first(where: { $0.key == req.sessionKey }) ?? req.session
        return s.map { SessionJumper.isSessionInView($0) } ?? SessionJumper.isAgentFrontmost(req.agent, session: nil)
    }

    /// 锁屏、屏保在最前面：你不在看屏幕，收着的先别弹。
    private static let lockedFrontBundles: Set<String> = ["com.apple.loginwindow", "com.apple.ScreenSaver.Engine"]

    /// 收着的请求里，你已经没在看那个会话的（换了应用、换了桌面、在 Claude 里换到别的会话），连着 0.6 秒都这样就弹到岛上。
    /// 岛上批准被关掉了：收着的全部交回给它自己处理。
    private func wakeDormantRequests() {
        guard !dormantRequests.isEmpty else { updateHostPoll(); return }
        guard settings.autoQuickReply else {
            for r in dormantRequests where r.canReplyDirectly { reply(r.id, ["action": "passthrough"]) }
            dormantRequests.removeAll()
            outOfViewSince.removeAll()
            updateHostPoll()
            return
        }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let locked = Self.lockedFrontBundles.contains(front)
        let now = ProcessInfo.processInfo.systemUptime
        var still: [PendingRequest] = []
        for req in dormantRequests {
            if !settings.isEnabled(req.agent) {
                outOfViewSince[req.id] = nil
                enqueueRequest(req)          // 这家关掉了：交回去
            } else if isInView(req) {
                outOfViewSince[req.id] = nil
                still.append(req)
            } else if locked {
                still.append(req)
            } else {
                let since = outOfViewSince[req.id] ?? now
                outOfViewSince[req.id] = since
                if now - since >= 0.6 {
                    outOfViewSince[req.id] = nil
                    enqueueRequest(req)
                } else {
                    still.append(req)
                }
            }
        }
        dormantRequests = still
        updateHostPoll()
    }

    /// 岛上排着、显示着的可收卡片，你又回到了那个会话（它自己的框就在眼前）：收回去。
    /// 鼠标正在卡片上（面板拿着键盘）、刚换上来的卡片不动。
    private func reholdInViewRequests() {
        guard settings.autoQuickReply else { return }
        var moved: [PendingRequest] = []
        requestQueue.removeAll { r in
            guard r.holdable, isInView(r) else { return false }
            moved.append(r)
            return true
        }
        if let p = pendingRequest, p.holdable, !cardJustSwapped, !(NSApp?.keyWindow is IslandPanel), isInView(p) {
            moved.append(p)
            advancePendingRequest(byUser: false)
        }
        dormantRequests.append(contentsOf: moved)
    }

    /// 卡着那家 AI 的卡片（Codex 的批准和提问、Antigravity、PreToolUse 拦下的提问）已经在岛上了，你又去看那个会话：
    /// 连着 0.8 秒都在看就交回给它，它自己的框出来，在那儿答。交回去以后就不能再弹回岛上了（钩子已经回话）。
    /// 鼠标正在卡片上（面板拿着键盘）、刚换上来的卡片不动；锁屏时不动。
    private func releaseBlockingInView() {
        guard settings.autoQuickReply else { return }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        guard !Self.lockedFrontBundles.contains(front) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let panelKey = NSApp?.keyWindow is IslandPanel
        func due(_ r: PendingRequest) -> Bool {
            guard r.blocksHost, r.canReplyDirectly, isInView(r) else { inViewSince[r.id] = nil; return false }
            let since = inViewSince[r.id] ?? now
            inViewSince[r.id] = since
            return now - since >= 0.8
        }
        var released: [PendingRequest] = []
        requestQueue.removeAll { r in
            guard due(r) else { return false }
            released.append(r)
            return true
        }
        for r in released {
            inViewSince[r.id] = nil
            reply(r.id, ["action": "passthrough"])
        }
        if let p = pendingRequest, p.blocksHost {
            if cardJustSwapped || panelKey {
                inViewSince[p.id] = nil
            } else if due(p) {
                inViewSince[p.id] = nil
                dismissPendingRequest(passthrough: true, byUser: false)
            }
        }
    }

    /// 岛上（收着、排着、显示着）能被 Claude 自己的框答掉的卡片，交给 hostBinder 认领框。不见了的它记成墓碑。
    private func syncHostBinder() {
        let all = dormantRequests + (pendingRequest.map { [$0] } ?? []) + requestQueue
        var cards: [ClaudeHostBinder.Card] = []
        var lids: [String: String] = [:]
        for r in all where r.agent == .claude && r.holdable && r.canReplyDirectly {
            let lid = hostLocalIds[r.id] ?? {
                let s = sessions.first(where: { $0.key == r.sessionKey }) ?? r.session
                return s.flatMap(SessionJumper.claudeLocalId)
            }()
            guard let lid else { continue }
            lids[r.id] = lid
            cards.append(.init(id: r.id, localId: lid, tool: r.toolName, createdAt: r.createdAt))
        }
        hostLocalIds = lids
        hostBinder.observe(cards, now: Date())
    }

    /// 你在那家 AI 自己的框里答掉了（Claude 桌面版：读它的日志），对应的卡片收掉，不报「已发送」。
    /// 哪张卡片对哪个框由 hostBinder 在框出现时认领（见 ClaudeHostBinder）；认领的卡片已经没了就什么都不做。
    private func resolveAnsweredInHost(_ id: String) {
        guard let key = (dormantRequests.first { $0.id == id } ?? (pendingRequest?.id == id ? pendingRequest : nil)
                         ?? requestQueue.first { $0.id == id })?.sessionKey else { return }
        outOfViewSince[id] = nil
        if pendingRequest?.id == id {
            dismissPendingRequest(passthrough: true, byUser: false)
        } else {
            reply(id, ["action": "passthrough"])
            dormantRequests.removeAll { $0.id == id }
            requestQueue.removeAll { $0.id == id }
        }
        clearWaitingIfNoRequests(key)
    }

    /// 有可收的请求（收着的、排着的、显示着的）时每半秒看一次：
    /// Claude 的日志里有没有你在它框里答掉的、你现在在看哪个会话（在 Claude 里换会话没有「换了应用」的通知，
    /// 要看它的配置，只在文件变了时才真去读）。都没了就停。
    private var hostPoll: Timer?

    private func updateHostPoll() {
        syncHostBinder()        // 刚收掉的卡片记成墓碑（停表以后就没人记了）
        let watch: (PendingRequest) -> Bool = { $0.holdable || $0.blocksHost }
        let any = !dormantRequests.isEmpty || requestQueue.contains(where: watch) || pendingRequest.map(watch) == true
        if !any {
            hostPoll?.invalidate()
            hostPoll = nil
            outOfViewSince.removeAll()
            inViewSince.removeAll()
        } else if hostPoll == nil {
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.hostPollTick() }
            }
            t.tolerance = 0.15
            RunLoop.main.add(t, forMode: .common)
            hostPoll = t
            hostPollTick()
        }
    }

    private func hostPollTick() {
        syncHostBinder()
        let ev = hostPrompts.poll()
        let now = Date()
        hostBinder.add(ev.emitted, now: now)
        for a in ev.answered {
            if let id = hostBinder.answered(a, now: now) { resolveAnsweredInHost(id) }
        }
        reholdInViewRequests()
        releaseBlockingInView()
        wakeDormantRequests()       // 里面会调 updateHostPoll
    }

    var visibleSessions: [PalSession] {
        sessions.filter { settings.isEnabled($0.agent) }.map(masked)
    }

    var visibleFinished: [FinishedCard] {
        finished.filter { settings.isEnabled($0.session.agent) }.map { card in
            guard settings.privateDisplay else { return card }
            var copy = card
            copy.session = masked(card.session)
            copy.title = copy.session.title
            return copy
        }
    }

    // MARK: - 交互动作（大图标跳转 + 跨桌面快捷回复）

    func jump(to session: PalSession) {
        performJump(session)
    }

    /// 点击完成/提醒动画卡片，一键跳回对应原会话并立刻收起动画。
    func jumpToBurst(_ b: Burst) {
        guard b.canJump, displayedBurst?.id == b.id else { return }
        if let page = b.openedPage {
            burst = nil
            if let app = NSWorkspace.shared.urlForApplication(toOpen: page) {
                NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            }
            return
        }
        if let tab = b.moment?.destination {
            burst = nil
            onShowTab?(tab)
            return
        }
        if b.isWorkConsent {
            guard workConsentCard?.id == b.id else { return }
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first?.activate()
            return
        }
        let target = b.sourceSession ?? PalSession(
            key: "\(b.agent.rawValue):burst",
            agent: b.agent,
            sessionId: "default",
            title: b.title,
            startedAt: b.start,
            enteredAt: b.start,
            lastEventAt: Date(),
            activity: .thinking,
            activityAt: Date(),
            isPlaceholder: true
        )
        burst = nil
        performJump(target)
    }

    /// 仅从灵动岛移除单张卡片（不影响原会话）。
    func archiveCard(_ key: String) {
        if let session = sessions.first(where: { $0.key == key }), session.isDesktopWorkTurn {
            hiddenWorkTurns[session.sessionId] = session.startedAt
        }
        remove(key)
    }

    var visibleBriefing: [BriefItem] {
        guard !settings.privateDisplay else { return [] }
        return briefing.filter { settings.isEnabled($0.session.agent) }
    }

    var clearableFinished: Set<FinishedRecordID> {
        Set(visibleFinished.map(\.recordID)).union(visibleBriefing.compactMap(\.completedRecordID))
    }

    /// A session ending retires its regular card but is not a user dismissal of the briefing.
    func removeFinished(_ key: String) {
        finished.removeAll { $0.id == key }
    }

    func clearFinished(_ selection: Set<FinishedRecordID>? = nil) {
        let records = selection ?? clearableFinished
        guard !records.isEmpty else { return }
        if !finished.isEmpty { finished.removeAll { records.contains($0.recordID) } }
        if !briefing.isEmpty {
            briefing.removeAll { item in
                guard let id = item.completedRecordID else { return false }
                return records.contains(id)
            }
        }
        away.clearFinished(records)
    }

    /// 点击「已完成」卡片跳回原会话；精确切入后移除该卡，只切到软件或失败时保留。
    func jump(toFinished card: FinishedCard) {
        performJump(card.session) { [weak self] outcome in
            if case .exact = outcome {
                self?.clearFinished([card.recordID])
            }
        }
    }

    func jumpToPendingRequest() {
        guard let req = pendingRequest else { return }
        // 会话已被移出列表时，用发请求时存下的快照跳
        let targetSession = sessions.first(where: { $0.key == req.sessionKey }) ?? req.session
        dismissPendingRequest(passthrough: true)
        if let s = targetSession {
            performJump(s)
        } else {
            let fallback = PalSession(key: req.sessionKey, agent: req.agent, sessionId: "default",
                                      title: req.title, startedAt: Date(), enteredAt: Date(),
                                      lastEventAt: Date(), activity: .waiting, activityAt: Date(),
                                      isPlaceholder: true)
            performJump(fallback)
        }
    }

    /// 「去 Claude 里批准」：只能在 Claude 自己框里批的请求（hostOnly），跳到那个会话。
    /// 能收着的卡片收起来、钩子接着等：你在 Claude 里答了，读它的日志收掉；没答就离开了，再弹回岛上。
    /// 跳过去要一会儿，先给 2.5 秒，这段时间里还没看到那个会话也不弹回来（跳失败了过一会儿会弹回来）。
    /// - Parameter id: 点的是哪一张卡片；已经换成别的卡就不作数。
    func approveInHost(id: String) {
        guard let req = pendingRequest, req.id == id, req.kind == .permission, req.hostOnly, !cardJustSwapped else { return }
        let target = sessions.first(where: { $0.key == req.sessionKey }) ?? req.session
        guard req.holdable, req.canReplyDirectly, let target else {
            jumpToPendingRequest()
            return
        }
        outOfViewSince[req.id] = ProcessInfo.processInfo.systemUptime + 2.5
        dormantRequests.append(req)
        advancePendingRequest(byUser: true)
        performJump(target)
        updateHostPoll()
    }

    private func performJump(_ session: PalSession, onOutcome: ((SessionJumper.Outcome) -> Void)? = nil) {
        jumpSeq += 1
        let seq = jumpSeq
        clearJumpNotice()
        SessionJumper.jump(to: session) { [weak self] outcome in
            guard let self, seq == self.jumpSeq else { return }
            self.handleJumpOutcome(outcome, for: session)
            onOutcome?(outcome)
        }
    }

    private func handleJumpOutcome(_ outcome: SessionJumper.Outcome, for session: PalSession) {
        switch outcome {
        case .exact, .linkSubmitted:
            clearJumpNotice()
        case .appBroughtForward:
            // 本来就没有可定位的会话（演示/占位卡片），叫到前台就是预期结果，不提示
            clearJumpNotice()
        case .appOnly(let appName):
            let target = appName.isEmpty ? session.agent.displayName : appName
            showJumpNotice(JumpNotice(
                agent: session.agent,
                isFailure: false,
                text: L("只切到了 \(target)，未定位到该会话", "Opened \(target) only · session not located")
            ))
        case .failed(let appName):
            let target = appName.isEmpty ? session.agent.displayName : appName
            showJumpNotice(JumpNotice(
                agent: session.agent,
                isFailure: true,
                text: L("未能打开 \(target)", "Couldn't open \(target)")
            ))
        }
    }

    private func showJumpNotice(_ notice: JumpNotice) {
        jumpNoticeWork?.cancel()
        jumpNotice = notice
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.jumpNotice?.id == notice.id else { return }
            self.jumpNotice = nil
            self.jumpNoticeWork = nil
        }
        jumpNoticeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    private func clearJumpNotice() {
        jumpNoticeWork?.cancel()
        jumpNoticeWork = nil
        if jumpNotice != nil { jumpNotice = nil }
    }

    func submitQuickReply(answer: String, allow: Bool = true, answersMap: [String: Any]? = nil, id: String? = nil) {
        guard let req = pendingRequest, id == nil || req.id == id, !cardJustSwapped else { return }
        if req.kind == .permission {
            submitApproval(allow ? .allowOnce : .deny(nil), for: req.id)
            return
        }
        // 什么都没答（空着按了回车）：不算回复，卡片留着。不然钩子什么也不交回去，那边会一直等着，岛上却说「已发送」。
        if answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, answersMap?.isEmpty ?? true { return }
        if req.canReplyDirectly {
            var payload: [String: Any] = ["action": "answer", "answer": answer]
            if let answersMap, !answersMap.isEmpty { payload["answers"] = answersMap }
            guard reply(req.id, payload) == true else { notDelivered(req); return }
        }
        finishRequest(req, sentTitle: L("已发送回复", "Reply Sent"), subtitle: answer)
    }

    /// 提问卡片上的「跳过」：告诉那家 AI 你不选，让它自己判断着往下走（和 Claude 自己提问框里的「跳过」一样）。
    /// - Parameter id: 按的是哪一张卡片；已经换成别的卡就不作数。
    func skipQuestion(id: String) {
        guard let req = pendingRequest, req.id == id, req.canSkip, !cardJustSwapped else { return }
        if req.canReplyDirectly {
            guard reply(req.id, ["action": "skip"]) == true else { notDelivered(req); return }
        }
        finishRequest(req, sentTitle: L("已跳过", "Skipped"), subtitle: req.questions.first?.question ?? req.prompt)
    }

    /// 岛上批准的三种回答。
    enum ApprovalChoice: Equatable {
        case allowOnce
        case allowAlways
        case deny(String?)
    }

    /// - Parameter id: 点的是哪一张卡片。卡片在你点下去之前被换掉了（上一张自己收了），就不作数。
    func submitApproval(_ choice: ApprovalChoice, for id: String? = nil) {
        guard let req = pendingRequest, req.kind == .permission, !cardJustSwapped else { return }
        if let id, id != req.id { return }
        // Claude 不认钩子对这种请求的「允许」：别报「已允许」，送你去它自己的框里点
        if req.hostOnly, choice == .allowOnce || choice == .allowAlways {
            approveInHost(id: req.id)
            return
        }
        var payload: [String: Any]
        let sentTitle: String
        var subtitle = req.title
        switch choice {
        case .allowOnce:
            payload = ["action": "allow"]
            sentTitle = L("已允许", "Allowed")
        case .allowAlways:
            payload = ["action": "allow"]
            if req.agent == .claude, let s = req.approval?.suggestions.first,
               let obj = try? JSONSerialization.jsonObject(with: s.raw) {
                payload = ["action": "allowAlways", "updatedPermissions": [obj]]
                subtitle = s.label
            } else if req.agent == .antigravity, let p = req.approval?.agyAllowPrefix {
                subtitle = p
            }
            sentTitle = L("已设为总是允许", "Always Allowed")
        case .deny(let msg):
            payload = ["action": "deny"]
            let m = (msg ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !m.isEmpty { payload["message"] = m; subtitle = m }
            sentTitle = L("已拒绝", "Denied")
        }
        if req.canReplyDirectly {
            // 钩子已经不在了：这次点击没有作用，别报「已允许」，也别记「总是允许」
            guard reply(req.id, payload) == true else { notDelivered(req); return }
            if choice == .allowAlways, req.agent == .antigravity, let p = req.approval?.agyAllowPrefix {
                Approvals.rememberAgyAllow(p)
            }
        }
        if choice == .allowOnce || choice == .allowAlways, let k = req.onAllowKind,
           let sess = sessions.first(where: { $0.key == req.sessionKey }) {
            fireToolKind(k, key: req.sessionKey, agent: req.agent, session: sess)
        }
        finishRequest(req, sentTitle: sentTitle, subtitle: subtitle)
    }

    /// 回话给等着的钩子；返回有没有送到。
    @discardableResult
    private func reply(_ id: String, _ payload: [String: Any]) -> Bool {
        onSendReply?(id, payload) ?? false
    }

    /// 点了，但等着的钩子已经不在了（在终端里处理掉了，或者等太久超时）：收起卡片，说一声。
    private func notDelivered(_ req: PendingRequest) {
        advancePendingRequest()
        enqueue(Burst(kind: .done, agent: req.agent, title: L("这个请求已经结束了", "Request already closed"),
                      subtitle: L("已经在别处处理，或者等太久超时了", "Handled elsewhere or timed out"), duration: 2.4,
                      sourceSession: sessions.first(where: { $0.key == req.sessionKey }) ?? req.session))
    }

    /// 等着回答的钩子不在了（那家 AI 在终端或它自己的窗口里处理掉了，或超时）：把对应的卡片收起来，不发任何东西。
    /// - Parameter hungUp: true 表示钩子进程没了（那家 AI 在终端或自己的窗口里处理掉了）；false 表示等太久超时（它自己的对话框还开着）。
    func requestExpired(_ id: String, hungUp: Bool = true) {
        let dormant = dormantRequests.first { $0.id == id }
        dormantRequests.removeAll { $0.id == id }
        outOfViewSince[id] = nil
        inViewSince[id] = nil
        defer { updateHostPoll() }
        let req = dormant ?? (pendingRequest?.id == id ? pendingRequest : requestQueue.first { $0.id == id })
        // 钩子自己等到 270 秒超时走掉也是「断开」，但那家 AI 的框可能还开着：不当成已经处理掉，会话还算在等你
        let timedOut = req.map { Date().timeIntervalSince($0.createdAt) >= 260 } ?? false
        let hungUp = hungUp && !timedOut
        if pendingRequest?.id == id {
            advancePendingRequest(byUser: false)
        } else {
            requestQueue.removeAll { $0.id == id }
        }
        // 已经在别处处理掉了：这个会话不再「等你」（除非它还有别的请求在排队）
        if hungUp, req?.subagentId == nil, let key = req?.sessionKey { clearWaitingIfNoRequests(key) }
    }

    /// 这个会话的请求在别处答掉了：岛上也没有它别的请求了，就不再显示「等你」。
    private func clearWaitingIfNoRequests(_ key: String) {
        guard pendingRequest?.sessionKey != key, !requestQueue.contains(where: { $0.sessionKey == key }),
              !dormantRequests.contains(where: { $0.sessionKey == key }) else { return }
        update(key) {
            guard $0.waiting else { return }
            $0.waiting = false
            $0.activity = .thinking
            $0.activityAt = Date()
            $0.lastEventAt = Date()
        }
    }

    /// git push / commit / 计划打勾这些小动画。
    private func fireToolKind(_ kind: String?, key: String, agent: AgentKind, session sess: PalSession) {
        if kind == "push" { enqueue(Burst(kind: .push, agent: agent, title: L("正在推送代码", "Pushing to remote"), subtitle: "「\(titleFor(key))」", duration: 2.8, sourceSession: sess)) }
        if kind == "commit" {
            // 它在外面：金币掉在它脚边（S4），岛上那只不在就不在岛上冒
            if isOutside?(agent) == true { onOutsideCommit?(agent, key) } else { pop(key, .commit) }
            if !sess.isDemo { MascotDirector.shared.noteCommit(agent) }
        }
        if kind == "step" { pop(key, .step) }
    }

    private func finishRequest(_ req: PendingRequest, sentTitle: String, subtitle: String) {
        update(req.sessionKey) {
            guard req.subagentId == nil, !requestQueue.contains(where: { $0.sessionKey == req.sessionKey && $0.subagentId == nil }) else { return }
            $0.waiting = false
            $0.activity = .thinking
            $0.activityAt = Date()
            $0.lastEventAt = Date()
        }
        advancePendingRequest()
        enqueue(Burst(kind: .done, agent: req.agent, title: sentTitle,
                      subtitle: clip(subtitle.isEmpty ? req.title : subtitle, 24), duration: 2.2,
                      sourceSession: sessions.first(where: { $0.key == req.sessionKey }) ?? req.session))
    }

    /// 排在当前这条后面还有几个请求。
    var queuedRequestCount: Int { requestQueue.count }

    private func resolvePermissionHandledElsewhere(_ key: String) {
        // 子代理的请求不跟着主线程走：主线程回合结束了，后台子代理可能还在等你批准
        // 问题卡片也算：Claude 的 AskUserQuestion 走 PermissionRequest 时，你在它自己的窗口里答了，会话就接着往下走。
        func mine(_ r: PendingRequest) -> Bool {
            r.sessionKey == key && (r.kind == .permission || r.kind == .question) && r.canReplyDirectly && (r.subagentId ?? "").isEmpty
        }
        for r in requestQueue where mine(r) { reply(r.id, ["action": "passthrough"]) }
        requestQueue.removeAll { mine($0) }
        for r in dormantRequests where mine(r) { reply(r.id, ["action": "passthrough"]) }
        dormantRequests.removeAll { mine($0) }
        if let req = pendingRequest, mine(req) {
            dismissPendingRequest(passthrough: true, byUser: false)
        }
    }

    /// Antigravity 的 run_command：按它自己的权限设置决定要不要拦到岛上。
    /// 顺序：岛上批准关着 → 不插手；Antigravity 自己不会问（Turbo 等）→ 不插手；
    /// 你点过「总是允许」且这条完全对得上 → 直接允许并提示一下；否则弹卡片。
    private func gateAntigravityCommand(reqId: String, key: String, session: PalSession, event e: [String: Any]) {
        let a = e["approval"] as? [String: Any]
        let cmd = (a?["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let truncated = (a?["commandTruncated"] as? Bool) == true
        let kind = e["kind"] as? String
        func passthrough() {
            reply(reqId, ["action": "passthrough"])
            fireToolKind(kind, key: key, agent: .antigravity, session: session)
        }
        guard !cmd.isEmpty, settings.isEnabled(.antigravity), settings.autoQuickReply,
              Approvals.agyNeedsApproval() else { passthrough(); return }
        if !truncated, let prefix = Approvals.agyAlwaysAllowed(cmd) {
            if reply(reqId, ["action": "allow"]) == true {
                fireToolKind(kind, key: key, agent: .antigravity, session: session)
                enqueue(Burst(kind: .done, agent: .antigravity, title: L("已自动允许", "Auto-allowed"),
                              subtitle: clip(prefix, 24), duration: 1.8, sourceSession: session))
            }
            return
        }
        if maybePopupQuickReply(reqId: reqId, session: session, kind: .permission, event: e, onAllowKind: kind,
                                blocksHost: true) {
            setWaiting(key, .antigravity, reason: L("要你批准一条命令", "Approve a command"), suppressBurst: true)
        } else {
            fireToolKind(kind, key: key, agent: .antigravity, session: session)
        }
    }

    /// - Parameter byUser: 是你在岛上关掉的（点了关闭、跳回原会话）。false 表示别处处理掉了，排队的下一张算「自己换上来的」。
    func dismissPendingRequest(passthrough: Bool = true, byUser: Bool = true) {
        guard let req = pendingRequest else { return }
        if passthrough && req.canReplyDirectly {
            reply(req.id, ["action": "passthrough"])
        }
        advancePendingRequest(byUser: byUser)
    }

    private func advancePendingRequest(byUser: Bool = true) {
        if let old = pendingRequest { unseenSwapIds.remove(old.id) }
        if requestQueue.isEmpty {
            pendingRequest = nil
        } else {
            let next = requestQueue.removeFirst()
            if !byUser { unseenSwapIds.insert(next.id) }
            pendingRequest = next
        }
    }

    private func enqueueRequest(_ req: PendingRequest) {
        guard settings.isEnabled(req.agent), !settings.privateDisplay else {
            if req.canReplyDirectly { reply(req.id, ["action": "passthrough"]) }
            return
        }
        if pendingRequest == nil {
            pendingRequest = req
        } else {
            requestQueue.append(req)
        }
    }

    // MARK: - 事件入口

    func updateWorkTurns(_ turns: [String: CodexWorkTurns.Turn], completed: [CodexWorkTurns.Completion], now: Date = Date()) {
        let prefix = "work-mode:"
        let native = Set(sessions.filter { $0.agent == .codex && !$0.sessionId.hasPrefix(prefix) }.map(\.sessionId))
        // Keep silent routes in the watcher for possible resumption, never in
        // sessions (also used by widgets, alerts, team completion and menus).
        let visible = turns.filter { !$0.value.isUnconfirmed(at:now) && $0.value.ids.isDisjoint(with:native) }
        func show(_ id: String, _ turn: CodexWorkTurns.Turn, active: Bool) -> String {
            let sid = prefix + id
            let key = "codex:" + sid
            let current = sessions.first(where: { $0.key == key })
            // A Work route may start with a provisional ID and acquire its sidebar ID later.
            let ids = turn.ids.union(turn.sidebarAliases).sorted { ($0.contains(":") ? 1 : 0, $0) < ($1.contains(":") ? 1 : 0, $1) }
                .compactMap { $0.split(separator: ":").last.map(String.init) }
            let title = codexTitle(for: ids) ?? current?.title ?? "Codex Work Mode"
            let signal = turn.lastSignal
            if current == nil {
                _ = ensure(key, .codex, sid, ["hostBundle": "com.openai.codex"])
                if let i = sessions.firstIndex(where: { $0.key == key }), i > 0 {
                    sessions.insert(sessions.remove(at: i), at: 0)
                }
            }
            if current?.workTitleIDs != ids || current?.title != title || current?.turnID != turn.turnID || current?.lastEventAt != signal || current?.startedAt != turn.started {
                update(key) {
                    $0.title = title
                    $0.workTitleIDs = ids
                    $0.turnID = turn.turnID
                    $0.startedAt = turn.started
                    $0.lastEventAt = signal
                }
                if let session = sessions.first(where: { $0.key == key }) {
                    if current?.startedAt != turn.started {
                        record(session, L("桌面回合开始", "Desktop turn started"), at: turn.started)
                        if active, turn.started >= observingSince {
                            enqueue(Burst(kind: .started, agent: .codex,
                                          title: L("Codex 开始工作", "Codex started working"),
                                          subtitle: title, duration: 2.4, sourceSession: session))
                        }
                    }
                }
            }
            return key
        }
        for end in completed where end.turn.ids.isDisjoint(with: native) {
            if finished.contains(where: { end.turn.ids.contains($0.session.sessionId) && $0.finishedAt >= end.turn.started }) { continue }
            guard hiddenWorkTurns[prefix + end.key] != end.turn.started else { continue }
            let key = show(end.key, end.turn, active: false)
            finish(key, agent: .codex, failed: false, endedAt: end.date)
        }
        for s in sessions where s.agent == .codex && s.sessionId.hasPrefix(prefix) {
            let id = String(s.sessionId.dropFirst(prefix.count))
            if visible[id] == nil {
                if turns[id]?.isUnconfirmed(at:now) == true {
                    record(s, L("桌面信号中断，暂时收起", "Desktop signal lost, temporarily hidden"))
                } else {
                    record(s, L("桌面追踪结束", "Desktop tracking ended"))
                }
                team.cancel(s)
                remove(s.key)
            }
        }
        hiddenWorkTurns = hiddenWorkTurns.filter { sid, started in
            turns[String(sid.dropFirst(prefix.count))]?.started == started
        }
        for (id, turn) in visible.sorted(by: { $0.value.started < $1.value.started }) {
            if hiddenWorkTurns[prefix + id] != turn.started {
                let key = "codex:" + prefix + id
                if let previous = sessions.first(where: { $0.key == key }), previous.startedAt != turn.started {
                    team.cancel(previous)
                    remove(key)
                }
                _ = show(id, turn, active: true)
            }
        }
    }

    func handle(_ e: [String: Any]) {
        let event = (e["event"] as? String) ?? ""
        if event == "Demo" {
            demo(kind: e["kind"] as? String ?? "all", agent: AgentKind(loose: e["agent"] as? String ?? ""))
            return
        }
        guard let agent = AgentKind(loose: e["agent"] as? String ?? "") else { return }
        let rawID = (e["session"] as? String) ?? "default"
        let observed = e["observed"] as? Bool == true
        let turn = e["turnID"] as? String
        // A Work session can have a temporary, sidebar and executor ID. Never
        // create a second card for read-only supplemental events.
        let nativeKey = agent.rawValue + ":" + rawID
        let matches: (PalSession) -> Bool = { s in
            s.key == nativeKey || (s.agent == agent && (s.hostSessionId == rawID ||
                (s.isDesktopWorkTurn && s.workTitleIDs.contains(rawID))))
        }
        let current = sessions.first { $0.key == nativeKey } ?? sessions.first(where: matches)
        let previous = finished.first(where: { matches($0.session) })?.session
        let session = current ?? previous
        let sid = observed ? (session?.sessionId ?? rawID) : rawID
        let key = agent.rawValue + ":" + sid
        if ["SessionArchived","SessionRestored","SessionDeleted"].contains(event) {
            let kind: BurstKind = event == "SessionArchived" ? .archived : (event == "SessionDeleted" ? .deleted : .restored)
            conversationChanged(kind, agent: agent, id: rawID, title: e["title"] as? String,
                                matches: matches, demo: rawID.hasPrefix("demo-"))
            return
        }
        // Manual compaction has its own turn ID after the previous chat ended.
        if observed, let turn, let existing = session?.turnID, existing != turn,
           current != nil || event != "PreCompact" { return }
        if observed, let timestamp = e["ts"] as? Double, let current,
           timestamp + 0.5 < current.startedAt.timeIntervalSince1970 { return }
        if event == "UserPromptSubmit" || event == "PreInvocation" {
            terminalSignals[key] = nil
        } else if let end = terminalSignals[key], Date().timeIntervalSince(end.at) < 15,
                  turn == nil || turn == end.turn || end.turn == nil {
            if ["Stop","StopFailure","Interrupt","PreCompact"].contains(event) { return }
            if event == "PreToolUse", !((e["expectReply"] as? Bool) ?? false) { return }
        }
        if observed && event == "FileWritten" {
            guard let current, let paths = e["verifiedWrites"] as? [String] else { return }
            for path in paths.prefix(24) {
                guard let file = ProjectSignals.localFile(path,cwd:current.cwd), ProjectSignals.signature(file) != nil else { continue }
                unconfirmed[key]?[file] = nil
                verifiedWrite(key,path:file)
            }
            return
        }
        if observed && event == "PreToolUse" && (current == nil || current?.waiting == true) { return }
        if observed && event == "PreToolUse", let current, !current.isDesktopWorkTurn,
           current.activityAt.timeIntervalSince1970 > (e["ts"] as? Double ?? 0) + 0.5,
           e["kind"] == nil { return }
        defer { debugTrace(event: event, key: key, e: e) }
        OutputSpeedTracker.shared.touch(key: key, agent: agent, sessionId: sid, transcript: e["transcript"] as? String)
        if !sid.hasPrefix("demo-"), MascotDirector.shared.consumeBirthdayIfDue() {
            enqueueBirthdayBurst()
        }
        let tool = e["tool"] as? String
        var kind = e["kind"] as? String
        if let k = kind, ["commit","push"].contains(k), event == "PreToolUse",
           duplicateSignal(key + ":" + k, event: e, interval: 5) { kind = nil }
        let expectReply = (e["expectReply"] as? Bool) == true
        let reqId = e["requestId"] as? String

        // 这个会话已经往下走了（工具跑完、回合结束、又开始想下一步）：说明批准已经在终端或 AI 软件里处理掉了，岛上的卡片收起来。
        if ["PostToolUse", "PostInvocation", "AfterTool", "PreInvocation", "Stop", "StopFailure", "UserPromptSubmit"].contains(event),
           ((e["subagentId"] as? String) ?? "").isEmpty {
            resolvePermissionHandledElsewhere(key)
        }

        switch event {
        case "UserPromptSubmit", "PreInvocation":
            let existed = sessions.contains { $0.key == key }
            // 你发了新消息 = 新的一件事。系统自己叫醒它（autoWake）不算：那是上一件事的后续。
            // Antigravity 没有 UserPromptSubmit，做完收起后再来的 PreInvocation 就是新的一件事。
            let autoWake = (e["autoWake"] as? Bool) == true
            let newTask = (event == "UserPromptSubmit" && !autoWake) || (event == "PreInvocation" && !existed)
            if newTask { celebratedAt[key] = nil }
            let session = ensure(key, agent, sid, e)
            if newTask {
                discardGroupReward(session)
                away.clear(key)
                briefing.removeAll { $0.id == key }
                unconfirmed[key] = nil
                update(key) { $0.outputs = []; $0.stepTitle = nil }
            }
            mergeContext(key,e)
            if let turn { update(key) { $0.turnID = turn } }
            if newTask || !existed { record(session, L("接到回合开始事件", "Received turn start")) }
            if event == "UserPromptSubmit" || !existed {
                update(key) {
                    $0.activity = .thinking
                    $0.activityAt = Date()
                    $0.waiting = false
                    clearTurnAsk(&$0)
                    $0.lastEventAt = Date()
                    $0.wrappedUp = false
                    $0.statusNote = nil
                    if newTask { $0.planInTask = false }
                }
            } else {
                update(key) {
                    $0.lastEventAt = Date()
                    $0.statusNote = nil
                    if $0.waiting {
                        $0.waiting = false
                        clearTurnAsk(&$0)
                        $0.activity = .thinking
                        $0.activityAt = Date()
                    }
                }
            }
        case "PreToolUse", "BeforeTool":
            // 子代理（Task、后台工作流）的工具调用和主线程共用同一个会话 ID。
            // 它们只说明「后台还在跑」，不能把主线程的「等你 / 等你决定」冲掉。
            let sess = ensure(key,agent,sid,e)
            if !observed {
                mergeContext(key,e)
                observeChanges(key,e)
            } else if let writes = e["verifiedWrites"] as? [String] {
                for path in writes.prefix(24) { verifiedWrite(key,path:path) }
            }
            let directQuestion = (agent == .codex && ["request_user_input","request_user_input_async"].contains(tool?.lowercased() ?? ""))
                || (agent == .antigravity && tool?.lowercased() == "ask_question")
            if let sub = e["subagentId"] as? String, !sub.isEmpty {
                update(key) {
                    $0.lastEventAt = Date()
                    if !$0.waiting {
                        $0.activity = .subagent
                        $0.activityAt = Date()
                    }
                }
                if expectReply, let reqId {
                    if directQuestion {
                        maybePopupQuickReply(reqId: reqId, session: sess, kind: .question, event: e,
                                             canSkip: true, islandOnly: true)
                    } else { reply(reqId, ["action":"passthrough"]) }
                }
                break
            }
            let isWrapUp = isTurnWrapUp(tool)
            // 计划记账：回合停下时据此判断「做完了」还是「只做完一个阶段」。
            let planOp = e["plan"] as? [String: Any]
            let priorDone = sess.planInTask ? sess.plan?.doneCount : nil
            update(key) {
                $0.statusNote = nil
                if let planOp {
                    var p = $0.plan ?? PlanTrack()
                    p.apply(planOp)
                    $0.plan = p
                    $0.stepTitle = planOp["current"] as? String
                    $0.planInTask = true
                }
                if isWrapUp {
                    $0.wrappedUp = true
                    $0.plan?.completeAll()
                }
            }
            if planOp != nil, let priorDone, let plan = sessions.first(where: { $0.key == key })?.plan {
                // Whole-list updates have no "advance" key. Do not animate the
                // initial snapshot, unchanged lists, or a repeated explicit done.
                if plan.doneCount > priorDone { kind = "step" }
                else if kind == "step", plan.total > 0 { kind = nil }
            }
            let incomingTurnAsk = (e["turnAsk"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let incomingTurnOpts = (e["turnAskOptions"] as? [String])?.filter { !$0.isEmpty } ?? []
            let act = Activity.forTool(tool ?? "")
            if isWrapUp {
                update(key) {
                    $0.activity = act
                    $0.activityAt = Date()
                    $0.lastEventAt = Date()
                    if let ask = incomingTurnAsk {
                        $0.turnAsk = ask
                        $0.turnAskOptions = Array(incomingTurnOpts.prefix(3))
                        if $0.turnAskNotified != ask { $0.turnAskNotified = nil }
                    } else {
                        clearTurnAsk(&$0)
                    }
                }
                if expectReply, let reqId { reply(reqId, ["action": "passthrough"]) }
            } else if act == .waiting {
                update(key) { clearTurnAsk(&$0) }
                let reason = (e["question"] as? String) ?? (tool == "AskUserQuestion" ? L("有个问题要你回答", "Needs your answer") : L("等你看一下计划", "Waiting for plan review"))
                setWaiting(key, agent, reason: reason, suppressBurst: expectReply)
                if expectReply, let reqId {
                    if agent == .claude && (tool ?? "").lowercased() == "askuserquestion" {
                        // 紧接着会来 PermissionRequest：在那儿弹卡片。那条钩子和 Claude 自己的提问框同时跑，
                        // 两边哪边答都行；这里拦住的话，Claude 窗口里就看不到问题了。
                        reply(reqId, ["action": "passthrough"])
                    } else {
                        // PreToolUse 会卡住它：Codex 的 request_user_input、Antigravity 的 ask_question、ExitPlanMode。
                        // 提问可以在岛上跳过（回一个带说明的拦下）；看计划的不行。
                        // Desktop questions must remain answerable while the source app is frontmost.
                        // Closing or jumping to the original app hands the unanswered form back.
                        maybePopupQuickReply(reqId: reqId, session: sess, kind: .question, event: e,
                                             canSkip: directQuestion, blocksHost: !directQuestion, islandOnly: directQuestion)
                    }
                }
            } else {
                update(key) {
                    $0.activity = act
                    $0.activityAt = Date()
                    $0.waiting = false
                    if let ask = incomingTurnAsk {
                        $0.turnAsk = ask
                        $0.turnAskOptions = Array(incomingTurnOpts.prefix(3))
                        if $0.turnAskNotified != ask { $0.turnAskNotified = nil }
                    } else {
                        clearTurnAsk(&$0)
                    }
                    $0.lastEventAt = Date()
                }
                if expectReply, let reqId {
                    if agent == .antigravity {
                        gateAntigravityCommand(reqId: reqId, key: key, session: sess, event: e)
                    } else {
                        reply(reqId, ["action": "passthrough"])
                    }
                }
            }
            // Antigravity 的命令要先过批准：push / commit 的小动画等放行了再放（见 gateAntigravityCommand）
            if !(agent == .antigravity && expectReply) {
                if kind == "push", e["alsoCommit"] as? Bool == true { fireToolKind("commit", key: key, agent: agent, session: sess) }
                fireToolKind(kind, key: key, agent: agent, session: sess)
            }
        case "PostToolUse", "PostInvocation", "AfterTool":
            touch(key)
        case "PermissionRequest", "Elicitation":
            let sess = ensure(key, agent, sid, e)
            // Claude 的 AskUserQuestion 也会走 PermissionRequest（PreToolUse 那一下交回给它之后）：在岛上按问题卡片显示，不当成批准。
            let isQuestion = event == "PermissionRequest" && (tool ?? "").lowercased() == "askuserquestion"
            let reqKind: PendingRequestKind = event == "Elicitation" ? .elicitation : (isQuestion ? .question : .permission)
            let reason = (e["question"] as? String)
                ?? (event == "Elicitation"
                    ? L("有个问题要你回答", "Needs your input")
                    : L("要你批准\(tool.map { "：" + $0 } ?? "一个操作")", "Approval needed\(tool.map { ": " + $0 } ?? "")"))
            setWaiting(key, agent, reason: reason, suppressBurst: expectReply)
            if expectReply, let reqId {
                // Claude 桌面版显示自己的批准 / 提问框时钩子是同时跑的，哪边先答算哪边，所以可以先收着；
                // 你在它框里答了它不断开钩子，靠读它的日志收卡（见 resolveAnsweredInHost）。
                // 终端里的 Claude 没有日志可读，-p / SDK 跑的没有框，都不收。
                // 工作流里的子代理要批准时 Claude 不弹自己的框（日志里也没有）：只能在岛上答，你看着那个会话也照样弹。
                let noHostDialog = agent == .claude && (e["subagentType"] as? String ?? "").lowercased().contains("workflow")
                // 「使用软件」这类授权 Claude 只认它自己框里的点击：岛上给「去 Claude 里批准」和「拒绝」
                let hostOnly = agent == .claude && event == "PermissionRequest" && Approvals.claudeNeedsHostApproval(tool: tool)
                maybePopupQuickReply(reqId: reqId, session: sess, kind: reqKind, event: e,
                                     holdWhileFrontmost: agent == .claude && event == "PermissionRequest"
                                        && sess.entrypoint == "claude-desktop" && !noHostDialog,
                                     canSkip: agent == .claude && isQuestion,
                                     blocksHost: agent == .codex,
                                     islandOnly: noHostDialog,
                                     hostOnly: hostOnly)
            }
        case "Notification":
            let nt = (e["ntype"] as? String ?? "").lowercased()
            if nt.contains("permission") || nt.contains("elicitation") {
                _ = ensure(key, agent, sid, e)
                setWaiting(key, agent, reason: (e["message"] as? String) ?? L("要你批准一个操作", "Approval required"))
            }
        case "SubagentStart":
            _ = ensure(key, agent, sid, e)
            update(key) {
                if let id = e["subagentId"] as? String {
                    $0.subtaskNames[id] = e["subagentType"] as? String ?? L("子任务","Subtask")
                }
                $0.subagents = max($0.subtaskNames.count,$0.subagents+1)
                $0.lastEventAt = Date()
                if !$0.waiting { $0.activity = .subagent; $0.activityAt = Date() }
            }
        case "SubagentStop":
            update(key) {
                if let id = e["subagentId"] as? String { $0.subtaskNames[id] = nil }
                $0.subagents = max($0.subtaskNames.count, $0.subagents - 1)
                $0.lastEventAt = Date()
            }
        case "PreCompact":
            let compacted = e["compactCompleted"] as? Bool == true
            if compacted, let prior = recentSignals[key + ":compact"], prior.tool == nil,
               prior.turn == nil || prior.turn == turn, Date().timeIntervalSince(prior.at) < 120 {
                recentSignals[key + ":compact"] = (Date(), true, turn, e["toolID"] as? String)
                return
            }
            guard !duplicateSignal(key + ":compact", event: e, interval: 120, collapseSameSource: true) else { return }
            if burst?.moment == .context && burst?.sourceSession?.key == key { burst = nil }
            queue.removeAll { $0.moment == .context && $0.sourceSession?.key == key }
            update(key) { $0.contextUsed = nil; $0.contextLimit = nil }
            // A manual compression outside a turn should only play the burst.
            let sess = current ?? placeholder(agent, sid)
            update(key) {
                if !$0.waiting { $0.activity = .squish; $0.activityAt = Date() }
                $0.lastEventAt = Date()
            }
            record(sess, compacted ? L("上下文已压缩", "Context compacted") : L("正在压缩上下文", "Compacting context"))
            let title = compacted ? L("\(agent.displayName) 已整理记忆", "\(agent.displayName) compacted")
                                  : L("\(agent.displayName) 在整理记忆", "\(agent.displayName) compacting")
            enqueue(Burst(kind: .compacting, agent: agent, title: title,
                          subtitle: L("压缩上下文", "Condensing earlier context"), duration: 2.8,
                          sourceSession: sess))
        case "TaskCompleted":
            pop(key, .step)
        case "Stop":
            verifyWrites(key)
            if let outputs = e["outputs"] as? [String] {
                update(key) { session in
                    let files = outputs.prefix(12).filter { ProjectSignals.isDeliverable($0) }
                    session.outputs = Array((files + session.outputs.filter { !files.contains($0) }).prefix(12))
                }
            }
            endTurn(key, agent: agent, e: e)
        case "Interrupt", "StopFailure":
            guard (e["subagentId"] as? String ?? "").isEmpty else { return }
            let target = current ?? previous ?? placeholder(agent, sid)
            if event == "Interrupt" {
                stopSession(target, turn: turn)
            } else {
                discardObsoleteBursts(for: key)
                if current == nil {
                    // A failed outcome can arrive just after the ordinary Stop.
                    // Correct the finished card without resurrecting a task.
                    if let i = finished.firstIndex(where: { $0.id == key }) { finished[i].failed = true }
                    showFailure(target, title: target.title)
                } else {
                    finish(key, agent: agent, failed: true)
                }
            }
        case "SessionEnd":
            remove(key)
            removeFinished(key)
            celebratedAt[key] = nil
        default:
            if expectReply, let reqId { reply(reqId, ["action": "passthrough"]) }
        }
    }

    /// 弹出岛上的卡片；返回 false 表示没弹（岛上批准关着、或者你正看着那个 AI 软件），已经交回给它自己处理。
    /// - Parameter holdWhileFrontmost: 你正看着那个 AI 软件时先收着不弹，换走了还没答再弹（见 dormantRequests）。
    ///   只给那家 AI 会同时显示自己对话框的钩子用；会卡住它的钩子收着，它自己的窗口里就看不到问题了。
    @discardableResult
    private func maybePopupQuickReply(reqId: String, session: PalSession, kind: PendingRequestKind, event e: [String: Any],
                                      onAllowKind: String? = nil, holdWhileFrontmost: Bool = false,
                                      canSkip: Bool = false, blocksHost: Bool = false, islandOnly: Bool = false,
                                      hostOnly: Bool = false) -> Bool {
        guard settings.autoQuickReply, !settings.privateDisplay, settings.isEnabled(session.agent) else {
            reply(reqId, ["action": "passthrough"])
            return false
        }
        // 你正看着这个会话（Claude 桌面版要窗口里显示的就是它，其他家看软件在不在最前面）：问题就在眼前，不弹卡片打扰。
        // 能收着的先收着，你换到别的会话、应用或桌面时还没答，再弹到岛上；不能收着的直接交回给它。
        let agentFrontmost = !islandOnly && SessionJumper.isSessionInView(session, wait: 0.45)
        if agentFrontmost && !holdWhileFrontmost {
            reply(reqId, ["action": "passthrough"])
            return false
        }
        let toolName = e["tool"] as? String
        let prompt = (e["question"] as? String)
            ?? (e["summary"] as? String)
            ?? (e["message"] as? String)
            ?? (kind == .permission ? "允许执行 \(toolName ?? "此操作") 吗？" : "需要你的回复才能继续")

        var parsedQuestions: [AskQuestionItem] = []
        if let rawQs = e["questions"] as? [[String: Any]] {
            for (qi, q) in rawQs.prefix(4).enumerated() {
                guard let qt = q["question"] as? String, !qt.isEmpty else { continue }
                let hdr = (q["header"] as? String) ?? ""
                let multi = (q["multiSelect"] as? Bool) ?? false
                var qOpts: [QuickReplyOption] = []
                if let rawOpts = q["options"] as? [[String: Any]] {
                    for (oi, item) in rawOpts.prefix(4).enumerated() {
                        let lbl = (item["label"] as? String) ?? ""
                        guard !lbl.isEmpty else { continue }
                        let desc = item["description"] as? String
                        let rec = lbl.contains("推荐") || lbl.contains("推薦") || lbl.lowercased().contains("recommended")
                        qOpts.append(QuickReplyOption(id: "\(qi)-\(oi)", label: lbl, detail: desc, recommended: rec))
                    }
                }
                parsedQuestions.append(AskQuestionItem(id: "q-\(qi)", header: hdr, question: qt, options: qOpts, multiSelect: multi))
            }
        }

        var options: [QuickReplyOption] = parsedQuestions.first?.options ?? []
        if options.isEmpty, let rawOpts = e["options"] as? [[String: Any]] {
            for (idx, item) in rawOpts.enumerated() {
                let label = (item["label"] as? String) ?? ""
                guard !label.isEmpty else { continue }
                let detail = item["description"] as? String
                let rec = label.contains("推荐") || label.contains("推薦") || label.lowercased().contains("recommended")
                options.append(QuickReplyOption(id: "\(idx)", label: label, detail: detail, recommended: rec))
            }
        }
        if kind == .permission && options.isEmpty {
            options = [
                QuickReplyOption(id: "allow", label: "允许本次", detail: nil, recommended: true),
                QuickReplyOption(id: "deny", label: "拒绝", detail: nil, recommended: false),
            ]
        }

        let approval = kind == .permission ? Approvals.detail(from: e, agent: session.agent) : nil
        let req = PendingRequest(
            id: reqId,
            sessionKey: session.key,
            agent: session.agent,
            kind: kind,
            title: kind == .permission
                ? Approvals.title(agent: session.agent, tool: toolName, detail: approval)
                : L("\(session.agent.displayName) 等你确认", "\(session.agent.displayName) needs input"),
            prompt: prompt,
            toolName: toolName,
            options: options,
            questions: parsedQuestions,
            canReplyDirectly: true,
            createdAt: Date(),
            session: session,
            approval: approval,
            subagentId: (e["subagentId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            onAllowKind: onAllowKind,
            canSkip: canSkip,
            holdable: holdWhileFrontmost,
            blocksHost: blocksHost && !holdWhileFrontmost,
            hostOnly: hostOnly
        )
        if agentFrontmost {
            dormantRequests.append(req)
        } else {
            enqueueRequest(req)
        }
        updateHostPoll()
        return true
    }

    // MARK: - 会话生命周期

    private func placeholder(_ agent: AgentKind, _ id: String, title: String? = nil) -> PalSession {
        let now = Date()
        return PalSession(key: agent.rawValue + ":" + id, agent: agent, sessionId: id,
                          title: title ?? titleLookup?(agent, id) ?? agent.displayName,
                          startedAt: now, enteredAt: now, lastEventAt: now,
                          activity: .thinking, activityAt: now, isDemo: id.hasPrefix("demo-"),
                          isPlaceholder: id == "default")
    }

    /// A single command can arrive from both a hook and a history reader.
    /// Two different calls from one source remain separate.
    private func duplicateSignal(_ key: String, event: [String: Any], interval: Double,
                                 collapseSameSource: Bool = false) -> Bool {
        let now = Date(), observed = event["observed"] as? Bool == true
        let turn = event["turnID"] as? String, tool = event["toolID"] as? String
        if let last = recentSignals[key],
           last.turn == nil || turn == nil || last.turn == turn {
            let dt = now.timeIntervalSince(last.at)
            if last.observed != observed && dt < interval { return true }
            if tool != nil && last.tool == tool && dt < interval { return true }
            if collapseSameSource && dt < 3 { return true }
        }
        recentSignals[key] = (now, observed, turn, tool)
        return false
    }

    private func discardObsoleteBursts(for key: String) {
        queue.removeAll { $0.sourceSession?.key == key }
        if burst?.sourceSession?.key == key { burst = nil }
    }

    private func markTerminal(_ s: PalSession, turn: String?) {
        if s.isDesktopWorkTurn { hiddenWorkTurns[s.sessionId] = s.startedAt }
        if !s.isDemo { terminalSignals[s.key] = (Date(), turn ?? s.turnID) }
        celebratedAt[s.key] = nil
    }

    private func conversationChanged(_ kind: BurstKind, agent: AgentKind, id: String,
                                     title: String?, matches: (PalSession) -> Bool, demo: Bool) {
        let live = sessions.filter(matches)
        let target = live.first ?? finished.first(where: { matches($0.session) })?.session ??
            placeholder(agent, id, title: title)
        let token = agent.rawValue + ":" + id + ":lifecycle"
        if !demo, let old = recentSignals[token], old.tool == kind.rawValue,
           Date().timeIntervalSince(old.at) < 12 { return }
        if !demo { recentSignals[token] = (Date(), true, nil, kind.rawValue) }
        if kind != .restored {
            discardGroupReward(target)
            for s in live { team.cancel(s); markTerminal(s, turn: nil); remove(s.key) }
            away.clear(target.key)
            briefing.removeAll { matches($0.session) }
            collisions.removeAll { $0.sessions.contains(where:matches) }
            finished.removeAll { matches($0.session) }
            queue.removeAll { $0.sourceSession.map(matches) == true }
            if burst?.sourceSession.map(matches) == true { burst = nil }
        } else { terminalSignals[target.key] = nil }
        if !demo && kind == .archived && agent == .claude { MascotDirector.shared.noteArchive() }
        let label: String
        switch kind {
        case .archived: label = L("已归档", "Archived")
        case .restored: label = L("已取消归档", "Restored")
        case .deleted: label = L("已删除会话", "Conversation deleted")
        default: return
        }
        let name = title.flatMap { $0.isEmpty ? nil : $0 } ?? target.title
        record(target, label)
        enqueue(Burst(kind: kind, agent: agent, title: label,
                      subtitle: settings.showSnippets && name != agent.displayName
                        ? clip(name, 28) : L("\(agent.displayName) 会话", "\(agent.displayName) conversation"),
                      duration: 3.1, sourceSession: target, preview: demo))
    }

    private func discardGroupReward(_ s: PalSession) {
        guard !s.isDemo, let folder = s.projectPath else { return }
        func obsolete(_ item: Burst) -> Bool {
            guard case .ensemble = item.moment else { return false }
            return !item.isPreview && item.sourceSession?.projectPath == folder
        }
        queue.removeAll(where:obsolete)
        if let b = burst, obsolete(b) { burst = nil }
    }

    private func stopSession(_ s: PalSession, turn: String? = nil) {
        team.cancel(s)
        discardGroupReward(s)
        away.clear(s.key)
        markTerminal(s, turn: turn)
        discardObsoleteBursts(for: s.key)
        remove(s.key)
        removeFinished(s.key)
        record(s, L("手动停止", "Stopped by user"))
        enqueue(Burst(kind: .stopped, agent: s.agent,
                      title: L("\(s.agent.displayName) 已停止", "\(s.agent.displayName) stopped"),
                      subtitle: settings.showSnippets ? clip(s.title, 24) : L("本轮已中断", "Turn interrupted"),
                      duration: 2.6, sourceSession: s))
    }

    private func showFailure(_ s: PalSession, title: String) {
        markTerminal(s, turn: nil)
        let safe = !s.isDemo && MascotDirector.safeModeDue(s.agent)
        team.cancel(s)
        discardGroupReward(s)
        away.record(s,.failed,at:Date())
        record(s, L("任务失败", "Task failed"))
        enqueue(Burst(kind: .error, agent: s.agent,
                      title: L("\(s.agent.displayName) 出错了", "\(s.agent.displayName) failed"),
                      subtitle: settings.showSnippets ? clip(title, 24) : L("本轮未完成", "Turn failed"),
                      duration: safe ? 5.5 : 3.6, sourceSession: s, moment:safe ? .safeMode : nil))
    }

    // MARK: - 会话

    /// Relationships are explicit only. Missing data never links two sessions
    /// by matching title, timestamps or folder. Reject cycles and long chains.
    func setFamilies(_ parents:[String:String],for agent:AgentKind) {
        var roots = [String:String]()
        for child in parents.keys {
            var id = child, seen = Set<String>()
            while let parent = parents[id], !parent.isEmpty, seen.insert(id).inserted, seen.count <= 16 {
                id = parent
            }
            if id != child && parents[id] == nil { roots[child] = id }
        }
        families[agent] = roots
        for i in sessions.indices where sessions[i].agent == agent {
            if let root = roots[sessions[i].sessionId], root != sessions[i].rootSessionId {
                sessions[i].rootSessionId = root
                edits.updateFamily(sessions[i])
            }
        }
    }

    @discardableResult
    private func ensure(_ key: String, _ agent: AgentKind, _ sid: String, _ e: [String: Any]) -> PalSession {
        // 同一会话又开始干活时，从「已完成」里拿掉
        if !finished.isEmpty { finished.removeAll { $0.id == key } }
        func text(_ k: String) -> String? {
            (e[k] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        func fill(_ s: inout PalSession) {
            if let v = text("cwd") { s.cwd = v }
            if let folder = text("projectPath"),folder.hasPrefix("/") {
                s.projectPath = folder
                s.branch = text("branch")
            }
            if let v = text("termProgram") { s.termProgram = v }
            if let v = text("tty") { s.tty = v }
            if let n = e["hostPid"] as? NSNumber, n.int32Value > 1 { s.hostPid = n.int32Value }
            if let v = text("hostSession") { s.hostSessionId = v }
            if let v = text("entrypoint") { s.entrypoint = v }
            if let v = text("hostBundle") { s.hostBundleId = v }
            if let v = text("itermSession") { s.itermSessionId = v }
            if let root = families[agent]?[sid] { s.rootSessionId = root }
            else if let v = text("rootSession") { s.rootSessionId = families[agent]?[v] ?? v }
        }
        if let idx = sessions.firstIndex(where: { $0.key == key }) {
            fill(&sessions[idx])
            return sessions[idx]
        }
        let isDemoSession = sid.hasPrefix("demo-")
        if !isDemoSession {
            // 一旦有真实 AI 会话进来，自动清掉所有残留的演示假任务
            // 用 remove() 一个个清，演示的审批卡片也跟着收掉
            for demoKey in sessions.filter({ $0.isDemo }).map(\.key) { remove(demoKey) }
        }
        let now = Date()
        var s = PalSession(key: key, agent: agent, sessionId: sid, title: initialTitle(agent, sid, e),
                           startedAt: now, enteredAt: now, lastEventAt: now,
                           activity: .thinking, activityAt: now, isDemo: isDemoSession)
        fill(&s)
        sessions.append(s)
        return s
    }

    private func initialTitle(_ agent: AgentKind, _ sid: String, _ e: [String: Any]) -> String {
        if let t = titleLookup?(agent, sid), !t.isEmpty { return t }
        if settings.showSnippets, let s = e["snippet"] as? String, !s.isEmpty,
           agent != .codex || !CodexCardPrompt.isBoilerplate(s) { return s }
        if let cwd = e["cwd"] as? String, !cwd.isEmpty {
            let last = (cwd as NSString).lastPathComponent
            if !last.isEmpty, !last.hasPrefix("scratch-") { return last }
        }
        return L("\(agent.displayName) 会话", "\(agent.displayName) Session")
    }

    private func codexTitle(for ids: [String]) -> String? {
        for id in ids {
            if let title = titleLookup?(.codex, id), !title.isEmpty { return title }
        }
        return nil
    }

    func refreshCodexTitles() {
        for i in sessions.indices {
            if let title = codexTitle(for: sessions[i].codexTitleIDs), sessions[i].title != title {
                sessions[i].title = title
            }
        }
        for i in finished.indices {
            if let title = codexTitle(for: finished[i].session.codexTitleIDs), finished[i].title != title {
                var card = finished[i]
                card.title = title
                card.session.title = title
                finished[i] = card
            }
        }
    }

    private func titleFor(_ key: String) -> String {
        guard let s = sessions.first(where: { $0.key == key }) else { return "" }
        if let title = codexTitle(for: s.codexTitleIDs) { return title }
        if s.agent == .claude, let t = titleLookup?(.claude, s.sessionId), !t.isEmpty { return t }
        return s.title
    }

    private func update(_ key: String, _ f: (inout PalSession) -> Void) {
        guard let i = sessions.firstIndex(where: { $0.key == key }) else { return }
        f(&sessions[i])
    }

    private func touch(_ key: String) { update(key) { $0.lastEventAt = Date() } }

    private func setWaiting(_ key: String, _ agent: AgentKind, reason: String, suppressBurst: Bool = false) {
        let was = sessions.first(where: { $0.key == key })?.waiting ?? false
        update(key) { $0.waiting = true; $0.waitingReason = reason; $0.activity = .waiting; $0.activityAt = Date(); $0.lastEventAt = Date() }
        if !was, let s = sessions.first(where:{ $0.key == key }) { away.record(s,.waiting,at:Date()) }
        if !was && !suppressBurst {
            // 带上原会话，点卡片能跳回去（以前不带，只能把软件叫到前台）
            enqueue(Burst(kind: .waiting, agent: agent, title: L("\(agent.displayName) 在等你", "\(agent.displayName) waiting"), subtitle: clip(reason, 22), duration: 2.8,
                          sourceSession: sessions.first(where: { $0.key == key })))
        }
    }

    /// 排查用：存在 hook-debug.on 时，把每个事件处理完后的会话状态记一行到 hook-debug.log。
    private func debugTrace(event: String, key: String, e: [String: Any]) {
        guard Bundle.main.bundleIdentifier == "com.keao.islandpals" else { return }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/IslandPals")
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("hook-debug.on").path) else { return }
        let s = sessions.first(where: { $0.key == key })
        var rec: [String: Any] = [
            "app": 1, "t": Date().timeIntervalSince1970, "event": event, "key8": String(key.suffix(8)),
            "sub": ((e["subagentId"] as? String)?.isEmpty == false),
            "exists": s != nil, "waiting": s?.waiting ?? false,
            "hasTurnAsk": !(s?.turnAsk ?? "").isEmpty, "activity": s.map { "\($0.activity)" } ?? "-",
            "burst": burst?.title ?? "-", "queued": queue.count, "finishedCards": finished.count,
        ]
        if let t = e["tool"] as? String { rec["tool"] = t }
        if let n = s?.statusNote { rec["note"] = n }
        if let p = s?.plan { rec["plan"] = "\(p.doneCount)/\(p.total)\(s?.planInTask == true ? "" : " old")" }
        if s?.wrappedUp == true { rec["wrappedUp"] = true }
        if celebratedAt[key] != nil { rec["celebrated"] = true }
        if let sp = OutputSpeedTracker.shared.summaries[key] {
            rec["tps"] = "\(OutputSpeed.format(sp.latest.tps))/\(sp.requests)/\(sp.via ?? "watch")"
        }
        for k in ["bgTasks", "wakeups", "stopReason", "planSteps", "lastTool", "autoWake"] { if let v = e[k] { rec[k] = "\(v)" } }
        guard let d = try? JSONSerialization.data(withJSONObject: rec, options: [.sortedKeys]),
              var line = String(data: d, encoding: .utf8) else { return }
        line += "\n"
        let url = dir.appendingPathComponent("hook-debug.log")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.data(using: .utf8)!.write(to: url)
        }
    }

    private func isTurnWrapUp(_ tool: String?) -> Bool {
        guard let t = tool?.lowercased() else { return false }
        return t.hasPrefix("mcp__ccd_turn__") && t.hasSuffix("wrap_up")
    }

    private func clearTurnAsk(_ s: inout PalSession) {
        s.turnAsk = nil
        s.turnAskOptions = []
        s.turnAskNotified = nil
    }

    /// 回合结束（Stop）：先看活是不是真干完了，再决定报「完成啦」、留在列表里，还是「停下等你」。
    private func endTurn(_ key: String, agent: AgentKind, e: [String: Any]) {
        guard let s = sessions.first(where: { $0.key == key }) else { return }
        func count(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
        let stopReason = e["stopReason"] as? String
        // Antigravity：这一回合最后停在「等你看计划 / 等你回答」上，是一个阶段完了，不是整件事完了。
        let stopVerdict = TurnEndInput(stopReason: stopReason).verdict()
        if stopVerdict == .canceled { stopSession(s); return }
        if stopVerdict == .failed { finish(key, agent: agent, failed: true); return }
        if agent == .antigravity, let last = e["lastTool"] as? String,
           last == "exit_plan_mode" || last == "ask_question" {
            setWaiting(key, agent, reason: last == "exit_plan_mode"
                       ? L("等你看一下计划", "Waiting for plan review")
                       : L("有个问题要你回答", "Needs your answer"))
            return
        }
        var plan = s.planInTask ? s.plan : nil
        if let steps = e["planSteps"] as? [String] { plan = PlanTrack(statuses: steps) }
        let input = TurnEndInput(
            backgroundTasks: count(e["bgTasks"]),
            wakeups: count(e["wakeups"]),
            stopReason: stopReason,
            wrappedUp: s.wrappedUp,
            plan: plan,
            alreadyCelebrated: celebratedAt[key] != nil
        )
        switch input.verdict() {
        case .celebrate:
            finish(key, agent: agent, failed: false)
        case .failed:
            finish(key, agent: agent, failed: true)
        case .canceled:
            stopSession(s)
        case .quiet:
            finish(key, agent: agent, failed: false, announce: false)
        case .background(let tasks, _):
            let note = tasks > 0 ? L("后台还在跑", "Running in background") : L("待会儿会自己接着干", "Resumes on its own")
            update(key) {
                $0.statusNote = note
                $0.activity = .subagent
                $0.activityAt = Date()
                $0.lastEventAt = Date()
            }
        case .stoppedMidPlan(let done, let total):
            let note = L("停在 \(done)/\(total) 步，等你", "Paused at \(done)/\(total)")
            let looking = SessionJumper.isSessionInView(s)
            setWaiting(key, agent, reason: note, suppressBurst: looking)
            update(key) { $0.statusNote = note }
        }
    }

    /// announce = false：悄悄收起（留「已完成」卡片，不播完成动画、不响、不计入庆祝）。
    private func finish(_ key: String, agent: AgentKind, failed: Bool, announce: Bool = true, endedAt: Date = Date()) {
        guard let s = sessions.first(where: { $0.key == key }) else { return }
        if !failed, let ask = s.turnAsk, !ask.isEmpty {
            let alreadyNotified = (s.turnAskNotified == ask)
            let now = Date()
            update(key) {
                $0.waiting = true
                $0.waitingReason = ask
                $0.activity = .waiting
                $0.activityAt = now
                $0.lastEventAt = now
                $0.turnAskNotified = ask
            }
            if !alreadyNotified { away.record(s,.waiting,at:now) }
            // 用户正看着这个 AI 软件（它在最前台）时，问题就在眼前，不再弹卡片打扰；列表里这一行照样标成「等你决定」。
            if !alreadyNotified, let updated = sessions.first(where: { $0.key == key }),
               !SessionJumper.isSessionInView(updated) {
                enqueue(Burst(
                    kind: .waiting,
                    agent: agent,
                    title: L("\(agent.displayName) 等你决定", "\(agent.displayName) needs your call"),
                    subtitle: ask,
                    duration: 4.5,
                    sourceSession: updated,
                    optionsPreview: updated.turnAskOptions,
                    jumpLabel: L("去回答", "Answer")
                ))
            }
            return
        }
        record(s, failed ? L("收到失败事件", "Received failure") : L("收到结束事件", "Received turn end"), at: endedAt)
        let title = titleFor(key)
        let elapsed = max(0, endedAt.timeIntervalSince(s.startedAt))
        if settings.keepFinishedCards && !s.isDemo {
            let card = FinishedCard(
                session: s,
                title: title,
                finishedAt: endedAt,
                elapsed: elapsed,
                failed: failed
            )
            finished.removeAll { $0.id == key }
            finished.insert(card, at: 0)
            if finished.count > finishedMaxCount {
                finished = Array(finished.prefix(finishedMaxCount))
            }
        }
        let ensemble = projectFinished(s,failed:failed,announce:announce,at:endedAt)
        remove(key)
        guard announce else {
            record(s, L("静默结束", "Ended without alert"))
            return
        }
        if !failed { celebratedAt[key] = Date() }
        if failed {
            showFailure(s, title: title)
            return
        }
        guard settings.focus == .normal || s.isDemo else { return }
        if let ensemble {
            teamReward(ensemble,s)
            return
        }
        guard elapsed >= settings.celebrateMinSeconds || s.isDemo else {
            record(s, L("低于完成提醒时长", "Below completion alert threshold"))
            return
        }
        enqueue(Burst(kind: .done, agent: agent, title: L("\(agent.displayName) 完成啦", "\(agent.displayName) finished"),
                      subtitle: L("「\(clip(title, 12))」· 用时 \(durationText(elapsed))", "“\(clip(title, 14))” · \(durationText(elapsed))"), duration: 4.2, sourceSession: s))
        if !s.isDemo {
            MascotDirector.shared.noteFinish()
            var viewing = false
            if let front = NSWorkspace.shared.frontmostApplication {
                if let bundle = s.hostBundleId, !bundle.isEmpty { viewing = front.bundleIdentifier == bundle }
                else if let pid = s.hostPid { viewing = front.processIdentifier == pid }
            }
            onTaskCelebrated?(agent, elapsed >= 600 && !viewing)
        }
        if settings.sound { NSSound(named: "Glass")?.play() }
    }

    private func remove(_ key: String) {
        unconfirmed[key] = nil
        contextWarned.remove(key)
        // A very short turn can end while its start announcement is still queued or visible.
        queue.removeAll { $0.kind == .started && $0.sourceSession?.key == key }
        if burst?.kind == .started, burst?.sourceSession?.key == key {
            if queue.isEmpty { burst = nil } else { present(queue.removeFirst(), at: Date()) }
        }
        sessions.removeAll { $0.key == key }
        pops.removeAll { $0.sessionKey == key }
        if pendingRequest?.sessionKey == key { dismissPendingRequest(passthrough: true, byUser: false) }
        requestQueue.removeAll { $0.sessionKey == key }
        for r in dormantRequests where r.sessionKey == key { reply(r.id, ["action": "passthrough"]) }
        dormantRequests.removeAll { $0.sessionKey == key }
    }

    private func pop(_ key: String, _ kind: PopKind) {
        guard sessions.contains(where: { $0.key == key }) else { return }
        pops.append(Pop(sessionKey: key, kind: kind))
    }

    // MARK: - 大动画排队

    private func enqueue(_ b: Burst) {
        guard b.isBirthday || settings.isEnabled(b.agent) else {
            if b.kind == .done, let s = b.sourceSession { record(s, L("该 AI 的提醒已关闭", "Agent alerts disabled")) }
            return
        }
        if !b.isPreview, settings.focus != .normal {
            if [.hello,.done,.started,.push,.compacting,.archived,.restored,.deleted].contains(b.kind) { return }
            if settings.privateDisplay && b.kind != .error && b.kind != .waiting { return }
        }
        if [.push, .started, .compacting].contains(b.kind), isOutside?(b.agent) == true {
            onOutsideBurst?(b)
            return
        }
        var adjusted = b
        if b.kind == .done || b.kind == .waiting {
            let variant = nextBurstVariant[b.agent]?[b.kind] ?? 0
            adjusted.animationVariant = variant
            nextBurstVariant[b.agent, default: [:]][b.kind] = variant + 1
        }
        if !b.isBirthday && b.moment == nil {
            adjusted.duration = MascotPacks.burstDuration(for: b.agent, kind: b.kind, base: b.duration, variant: adjusted.animationVariant)
        }
        if burst == nil || (burst?.isPreview == true && !b.isPreview) || (b.isPreview && burst?.isPreview == true) {
            present(adjusted, at: Date())
        } else if queue.count < 16 {
            queue.append(adjusted)
            if b.kind == .done, let s = b.sourceSession { record(s, L("完成提醒已排队", "Completion alert queued")) }
        } else if b.kind == .done, let s = b.sourceSession {
            record(s, L("提醒队列已满", "Alert queue full"))
        }
    }

    private func present(_ item: Burst, at now: Date) {
        var next = item
        next.start = now
        burst = next
        if next.kind != .done, let session = next.sourceSession, next.kind != .compacting,
           ![.archived, .restored, .deleted, .error, .stopped].contains(next.kind) {
            record(session, next.title, at: now)
        }
        if next.kind == .done, let session = next.sourceSession {
            record(session, L("已触发完成动画", "Completion animation triggered"), at: now)
        }
    }

    private func tick() {
        let now = Date()
        if now >= nextProjectTick {
            nextProjectTick = now.addingTimeInterval(1)
            projectTick(now, idle: Etiquette.secondsSinceAnyInput())
        }
        if pendingRequest == nil && workConsentCard == nil && burst == nil && !queue.isEmpty {
            present(queue.removeFirst(),at:now)
        }
        if recentSignals.count > 128 { recentSignals = recentSignals.filter { now.timeIntervalSince($0.value.at) < 125 } }
        if terminalSignals.count > 64 { terminalSignals = terminalSignals.filter { now.timeIntervalSince($0.value.at) < 20 } }
        if pendingRequest == nil, workConsentCard == nil || !settings.isEnabled(.codex), let b = burst, now.timeIntervalSince(b.start) > b.duration {
            if queue.isEmpty { burst = nil } else { present(queue.removeFirst(), at: now) }
        }
        if !pops.isEmpty { pops.removeAll { now.timeIntervalSince($0.start) > 1.6 } }
        let stale = sessions.filter {
            // The desktop watcher owns this lifetime. A quiet turn can run for hours.
            if $0.isDesktopWorkTurn { return false }
            // 等你的、回合停了但后台还在跑的，都可能很久没有新事件，别当成没人管的旧卡片收掉
            let limit: TimeInterval = $0.isDemo ? demoStaleAfter
                : (($0.waiting || $0.statusNote != nil) ? waitingStaleAfter : staleAfter)
            return now.timeIntervalSince($0.lastEventAt) > limit
        }
        for s in stale { remove(s.key) }
        if !finished.isEmpty {
            finished.removeAll { now.timeIntervalSince($0.finishedAt) > finishedStaleAfter }
        }
    }

    func currentActivity(_ s: PalSession, now: Date, index: Int) -> Activity {
        if s.waiting { return .waiting }
        if s.isDesktopWorkTurn { return now.timeIntervalSince(s.activityAt) < playAfter ? s.activity : .thinking }
        if s.subagents > 0 && now.timeIntervalSince(s.activityAt) > 4 { return .subagent }
        if now.timeIntervalSince(s.activityAt) < playAfter { return s.activity }
        let slot = Int(now.timeIntervalSince(s.activityAt) / 5) + index * 2 + abs(s.key.hashValue % 3)
        return Activity.play[slot % Activity.play.count]
    }

    // MARK: - 演示

    private func clearPreviews() {
        demoTimers.forEach { $0.invalidate() }
        demoTimers.removeAll()
        for s in sessions where s.isDemo { remove(s.key); celebratedAt[s.key] = nil }
        queue.removeAll { $0.isPreview }
        if burst?.isPreview == true { burst = nil }
        if burst == nil && !queue.isEmpty { present(queue.removeFirst(), at: Date()) }
    }

    private func enqueueBirthdayBurst(preview:Bool = false) {
        enqueue(Burst(
            kind: .hello,
            agent: .claude,
            title: L("生日快乐", "Happy Birthday"),
            subtitle: "",
            duration: MascotDirector.shared.birthdayBurstDuration(),
            isBirthday: true,preview:preview
        ))
    }

    func hello(allowBirthday: Bool = true) {
        if allowBirthday, MascotDirector.shared.consumeBirthdayIfDue() {
            enqueueBirthdayBurst()
            return
        }
        enqueue(Burst(kind: .hello, agent: .claude, title: L("QuotaIsland 已就绪", "QuotaIsland Ready"),
                      subtitle: L("Claude、Codex、Antigravity 待命中", "Claude, Codex & Antigravity standing by"), duration: 3.2, preview:!allowBirthday))
    }

    private func fake(_ agent: AgentKind, _ event: String, _ extra: [String: Any] = [:]) {
        var e: [String: Any] = ["agent": agent.rawValue, "event": event, "session": "demo-" + agent.rawValue]
        extra.forEach { e[$0] = $1 }
        handle(e)
    }

    private func later(_ t: TimeInterval, _ f: @escaping () -> Void) {
        let timer = Timer.scheduledTimer(withTimeInterval: t, repeats: false) { _ in f() }
        demoTimers.append(timer)
    }

    private func startDemo(_ a: AgentKind) {
        let snippets: [String: String] = [
            "claude": L("QuotaIsland 界面升级方案", "QuotaIsland UI Upgrade"),
            "codex": L("修 PCB 作业", "Fix PCB Homework"),
            "antigravity": L("EEE 交流电复数公式整理", "AC Phasor Formula Notes"),
        ]
        fake(a, "UserPromptSubmit", ["snippet": snippets[a.rawValue]!])
        update("\(a.rawValue):demo-\(a.rawValue)") { $0.startedAt = Date().addingTimeInterval(-192) }
    }

    private func ensureDemoAgentOnStage(_ a: AgentKind) -> Bool {
        guard settings.isEnabled(a) else { return false }
        // 这一家已经排在最前面（真实会话或演示会话都算）：什么都不用动。
        if let first = visibleSessions.first, first.agent == a {
            if first.isDemo { touch(first.key) }
            return true
        }
        // 否则只起（或续上）演示会话，并且只把演示会话挪到最前面。真实会话的顺序不动：
        // 演示会话过期、或下一条真实事件进来时会被清掉，岛上原来的主会话自己回来。
        let demoKey = "\(a.rawValue):demo-\(a.rawValue)"
        if sessions.contains(where: { $0.key == demoKey }) { touch(demoKey) } else { startDemo(a) }
        if let i = sessions.firstIndex(where: { $0.key == demoKey }), i != 0 {
            sessions.insert(sessions.remove(at: i), at: 0)
        }
        return visibleSessions.first?.agent == a
    }

    /// 演示用的审批内容（截图、自测用）。
    private func demoApproval(kind: String, agent a: AgentKind) -> (tool: String, detail: ApprovalDetail) {
        // 演示里只出现对外的名字 QuotaIsland（截图会用到），不出现内部的 IslandPals。
        let cwd = "~/Documents/QuotaIsland"
        if kind == "approval-edit" {
            var d = ApprovalDetail()
            d.path = "~/Documents/QuotaIsland/Sources/Monitor/QuotaSources.swift"
            d.oldText = "var minInterval: TimeInterval = 15 * 60"
            d.newText = "var minInterval: TimeInterval = 5 * 60"
            d.cwd = cwd
            if a == .claude {
                d.suggestions = [PermissionSuggestion(label: L("自动接受改文件 · 本次会话", "Auto-accept edits · this session"), raw: Data("{}".utf8))]
            }
            return (a == .codex ? "apply_patch" : (a == .antigravity ? "replace_file_content" : "Edit"), d)
        }
        var d = ApprovalDetail()
        d.cwd = cwd
        if kind == "approval-risk" {
            d.command = "git push --force origin main"
            d.description = L("把改写过的提交推到远端", "Push the rewritten commits")
        } else {
            switch a {
            case .codex:
                d.command = "swift build -c release\nsh Tools/monitor-check/run.sh"
                d.description = L("编译并跑额度模块的检查", "Build and run the quota checks")
            case .antigravity:
                d.command = "npm run test -- --watch=false"
                d.agyAllowPrefix = "npm run"
            default:
                d.command = "scripts/build.sh --install && open -a QuotaIsland"
                d.description = L("重新编译并安装 QuotaIsland", "Rebuild and install QuotaIsland")
                d.suggestions = [PermissionSuggestion(label: "Bash(scripts/build.sh:*) · " + L("本项目", "this project"), raw: Data("{}".utf8))]
            }
        }
        d.risk = Approvals.risk(command: d.command, path: nil)
        return (a == .antigravity ? "run_command" : (a == .codex ? "shell" : "Bash"), d)
    }

    func demo(kind: String, agent: AgentKind?) {
        let a = agent ?? .claude
        let key = "\(a.rawValue):demo-\(a.rawValue)"
        switch kind {
        case "egg-safe","briefing","collision","ensemble","context","quota":
            previewMoment(kind,agent:a)
        case "hello": hello(allowBirthday: false)
        case "start": startDemo(a)
        case "three":
            for x in AgentKind.allCases { startDemo(x) }
        case "grill":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            // 演示卡片挂在演示会话上：会话 35 秒没动静会被收掉、卡片跟着没了，所以这里算一次动静
            update(key) { $0.waiting = true; $0.activity = .waiting; $0.lastEventAt = Date() }
            let q1 = AskQuestionItem(
                id: "demo-q1",
                header: L("停靠位置", "Placement"),
                question: L("平时更喜欢把灵动岛放在屏幕哪里？", "Where do you prefer to place the island?"),
                options: [
                    QuickReplyOption(id: "0-0",
                                     label: L("顶部灵动岛（推荐）", "Top Dynamic Island (Recommended)"),
                                     detail: L("贴合 MacBook PROLED 开孔，滑上去展开", "Fits MacBook PROLED cutout, hover to expand"),
                                     recommended: true),
                    QuickReplyOption(id: "0-1",
                                     label: L("右上角悬浮岛", "Top-Right Floating Island"),
                                     detail: L("完全避开系统声音胶囊，独立停靠角落", "Zero overlap with system audio pill"),
                                     recommended: false),
                ],
                multiSelect: false
            )
            let q2 = AskQuestionItem(
                id: "demo-q2",
                header: L("小组件展示", "Desktop Widget"),
                question: L("桌面小组件想看哪些数据？（可多选）", "Which metrics do you want on the Desktop Widget?"),
                options: [
                    QuickReplyOption(id: "1-0",
                                     label: L("各家剩余额度百分比", "Remaining Quota %"),
                                     detail: L("Claude / Antigravity 多窗口进度条", "Claude / Antigravity multi-window bars"),
                                     recommended: true),
                    QuickReplyOption(id: "1-1",
                                     label: L("7 天 Token 柱状图", "7-Day Token Activity Chart"),
                                     detail: L("看每天消耗趋势和 30 天估算", "Daily usage trend & 30d estimate"),
                                     recommended: false),
                    QuickReplyOption(id: "1-2",
                                     label: L("下次重置倒计时", "Reset Countdown"),
                                     detail: L("精确到小时与分钟", "Down to hours and minutes"),
                                     recommended: false),
                ],
                multiSelect: true
            )
            // 有真实的请求在等：排回队首，演示完接着显示
            if let real = pendingRequest, real.canReplyDirectly { requestQueue.insert(real, at: 0) }
            pendingRequest = PendingRequest(
                id: "demo-grill",
                sessionKey: key,
                agent: a,
                kind: .question,
                title: L("\(a.displayName) 等你确认", "\(a.displayName) Waiting for You"),
                prompt: q1.question,
                toolName: a == .claude ? "AskUserQuestion" : (a == .codex ? "request_user_input_async" : "ask_question"),
                options: q1.options,
                questions: [q1, q2],
                canReplyDirectly: false,
                createdAt: Date(),
                canSkip: true
            )
        case "approval", "approval-risk", "approval-edit":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            // 演示卡片挂在演示会话上：会话 35 秒没动静会被收掉、卡片跟着没了，所以这里算一次动静
            update(key) { $0.waiting = true; $0.activity = .waiting; $0.lastEventAt = Date() }
            let demo = demoApproval(kind: kind, agent: a)
            // 有真实的请求在等：把它排回队首，演示完接着显示，不能被演示顶掉
            if let real = pendingRequest, real.canReplyDirectly { requestQueue.insert(real, at: 0) }
            pendingRequest = PendingRequest(
                id: "demo-" + kind,
                sessionKey: key,
                agent: a,
                kind: .permission,
                title: Approvals.title(agent: a, tool: demo.tool, detail: demo.detail),
                prompt: demo.detail.command ?? demo.detail.path ?? "",
                toolName: demo.tool,
                options: [],
                questions: [],
                canReplyDirectly: false,
                createdAt: Date(),
                approval: demo.detail
            )
        case "tools":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            let tools = ["Bash", "Read", "Edit", "WebSearch", "mcp__claude-in-chrome__navigate", "TaskUpdate", "mcp__rea__inspect", "Agent"]
            for (i, t) in tools.enumerated() { later(Double(i) * 3.5) { [weak self] in self?.fake(a, "PreToolUse", ["tool": t]) } }
        case "play":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            update(key) { $0.activityAt = Date().addingTimeInterval(-60) }
        case "done":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            fake(a, "Stop")
        case "archive", "restore", "delete":
            let event = kind == "archive" ? "SessionArchived" : (kind == "delete" ? "SessionDeleted" : "SessionRestored")
            fake(a, event, ["title": L("示例会话", "Example session")])
        case "stop":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            fake(a, "Interrupt")
        case "step":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            fake(a, "TaskCompleted")
        case "wait":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            fake(a, "PermissionRequest", ["tool": "Bash"])
        case "error":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            fake(a, "StopFailure")
        case "compact":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            fake(a, "PreCompact")
        case "push":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            fake(a, "PreToolUse", ["tool": "Bash", "kind": "push"])
        case "commit":
            if !sessions.contains(where: { $0.key == key }) { startDemo(a) }
            fake(a, "PreToolUse", ["tool": "Bash", "kind": "commit"])
        case "egg-birthday":
            enqueueBirthdayBurst(preview:true)
        case "egg-geminids":
            if ensureDemoAgentOnStage(.antigravity) {
                MascotDirector.shared.forceEgg(.antigravity, id: "geminids")
            }
        case "egg-eclipse":
            if ensureDemoAgentOnStage(.antigravity) {
                MascotDirector.shared.forceEgg(.antigravity, id: "eclipse")
            }
        case "egg-saver":
            if ensureDemoAgentOnStage(.codex) {
                MascotDirector.shared.forceEgg(.codex, id: "screensaver_corner")
            }
        case "outing-perimeter": onDemoOuting?(false)
        case "outing-fullscreen": onDemoOuting?(true)
        case "clear": clearPreviews()
        case "all":
            clearPreviews()
            hello(allowBirthday: false)
            later(3.6) { [weak self] in self?.startDemo(.claude) }
            let tools = ["Bash", "Read", "Edit", "WebSearch", "mcp__claude-in-chrome__navigate", "TaskUpdate", "Agent"]
            for (i, t) in tools.enumerated() { later(5 + Double(i) * 3) { [weak self] in self?.fake(.claude, "PreToolUse", ["tool": t]) } }
            later(26) { [weak self] in self?.startDemo(.codex) }
            later(29) { [weak self] in self?.startDemo(.antigravity) }
            later(34) { [weak self] in self?.fake(.codex, "PermissionRequest", ["tool": "apply_patch"]) }
            later(39) { [weak self] in self?.fake(.antigravity, "PreCompact") }
            later(44) { [weak self] in self?.fake(.claude, "PreToolUse", ["tool": "Bash", "kind": "push"]) }
            later(49) { [weak self] in self?.fake(.claude, "Stop") }
            later(54) { [weak self] in self?.fake(.codex, "StopFailure") }
            later(59) { [weak self] in self?.fake(.antigravity, "Stop") }
            later(64) { [weak self] in self?.demo(kind: "archive", agent: .claude) }
        default:
            // 不认识的演示名什么都不做。以前这里会清空岛上的会话、播完整演示，打错一个字就把真实会话清掉。
            NSLog("QuotaIsland: unknown demo kind %@, ignored", kind)
        }
    }
}

func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }

func durationText(_ t: TimeInterval) -> String {
    let s = Int(t)
    if s < 60 { return L("\(s) 秒", "\(s)s") }
    if s < 3600 { return L("\(s / 60) 分 \(s % 60) 秒", "\(s / 60)m \(s % 60)s") }
    return L("\(s / 3600) 小时 \(s % 3600 / 60) 分", "\(s / 3600)h \(s % 3600 / 60)m")
}

/// 窄胶囊里的短计时：41s、10m、2h。
func shortClockText(_ t: TimeInterval) -> String {
    let s = max(0, Int(t))
    return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" : "\(s / 3600)h"
}

func clockText(_ t: TimeInterval) -> String {
    let s = max(0, Int(t))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) }
    return String(format: "%02d:%02d", s / 60, s % 60)
}

// MARK: - Projects, attention and verified outputs

extension SessionStore {
    var prioritySessions: Set<String> {
        Set((requestQueue + dormantRequests + [pendingRequest].compactMap { $0 }).map(\.sessionKey))
    }

    func readBriefing() { briefing.removeAll(); quietCompletions = 0 }
    func hideCollision(_ id:String) { collisions.removeAll { $0.id == id } }
    func markQuietRead() { if quietCompletions != 0 { quietCompletions = 0 } }

    private func masked(_ original:PalSession) -> PalSession {
        guard settings.privateDisplay else { return original }
        var s = original
        s.title = L("\(s.agent.displayName) 会话","\(s.agent.displayName) session")
        s.cwd = nil; s.projectPath = nil; s.branch = nil; s.stepTitle = nil
        s.waitingReason = s.waiting ? L("等你处理","Needs attention") : ""
        s.statusNote = nil; s.turnAsk = nil; s.turnAskNotified = nil
        s.turnAskOptions = []; s.outputs = []; s.subtaskNames = [:]
        return s
    }

    private func focusChanging(to focus:IslandFocus) {
        if focus != .quiet { markQuietRead() }
        guard focus != .normal else { return }
        queue.removeAll { $0.kind == .done || $0.kind == .hello || $0.kind == .started }
        if let b = burst, [.done,.hello,.started].contains(b.kind) { burst = nil }
        guard focus == .presentation else { return }
        let pending = [pendingRequest].compactMap { $0 } + requestQueue + dormantRequests
        requestQueue.removeAll(); dormantRequests.removeAll(); pendingRequest = nil
        unseenSwapIds.removeAll(); inViewSince.removeAll(); outOfViewSince.removeAll()
        for req in pending where req.canReplyDirectly { reply(req.id,["action":"passthrough"]) }
        updateHostPoll()
        clearJumpNotice()
    }

    func projectTick(_ now:Date, idle:TimeInterval) {
        settings.expireFocus(at:now)
        let live = visibleSessions.filter { !$0.isDemo }
        let waiting = Set(live.filter(\.waiting).map(\.key)).union(prioritySessions)
        let returned = away.update(now:now,idle:idle,waiting:waiting)
            .filter { settings.isEnabled($0.session.agent) }
        if !returned.isEmpty {
            let keys = Set(returned.map(\.id))
            briefing = Array((returned + briefing.filter { !keys.contains($0.id) }).prefix(40))
                .sorted { $0.result.rawValue < $1.result.rawValue }
            let participants = AgentKind.allCases.filter { agent in returned.contains { $0.session.agent == agent } }
            let wait = returned.filter { $0.result == .waiting }.count
            let bad = returned.filter { $0.result == .failed }.count
            let done = returned.count - wait - bad
            let counts = [wait > 0 ? L("\(wait) 件等你","\(wait) waiting") : nil,
                          bad > 0 ? L("\(bad) 件失败","\(bad) failed") : nil,
                          done > 0 ? L("\(done) 件完成","\(done) done") : nil].compactMap { $0 }
            if let agent = participants.first {
                enqueue(Burst(kind:wait+bad > 0 ? .waiting : .done, agent:agent,
                              title:L("离开期间","While you were away"),subtitle:counts.joined(separator:" · "),
                              duration:5, jumpLabel:L("看简报","Review"),moment:.briefing(participants)))
            }
        }
        if briefing.contains(where:{ $0.result == .waiting && !waiting.contains($0.id) }) {
            briefing.removeAll { $0.result == .waiting && !waiting.contains($0.id) }
        }
        if !collisions.isEmpty {
            let valid = collisions.filter { now.timeIntervalSince($0.at) < 300 }
            if valid.count != collisions.count { collisions = valid }
        }
        guard !live.isEmpty, settings.focus == .normal, now >= nextRiskCheck else { return }
        nextRiskCheck = now.addingTimeInterval(30)
        for q in MonitorHub.shared.quotas where live.contains(where: { $0.agent == q.agent && !$0.waiting }) {
            guard let risk = risks.newRisk(q,at:now) else { continue }
            enqueue(Burst(kind:.waiting,agent:q.agent,title:L("\(q.agent.displayName) 额度提醒","\(q.agent.displayName) quota"),
                          subtitle:risk.summary,duration:4.5,jumpLabel:L("看用量","Usage"),moment:.quota))
            break
        }
    }

    /// 重置卡自动用掉了、替你打开了页面，或者没成：在岛上说一声。
    func resetCardUsed(_ agent: AgentKind, _ use: ResetCardUse) {
        let name = agent.displayName
        switch use.outcome {
        case .reset:
            enqueue(Burst(kind: .done, agent: agent, title: L("\(name) 额度回满了", "\(name) quota refilled"),
                          subtitle: L("额度用完，自动用掉了 1 张重置卡", "Ran out, so one reset was used"),
                          duration: 6, jumpLabel: L("看用量", "Usage"), moment: .quota))
        case .openedPage:
            enqueue(Burst(kind: .waiting, agent: agent, title: L("\(name) 每周额度用完了", "\(name) weekly quota is out"),
                          subtitle: L("重置页已打开，点 Reset for free 就回满", "Reset page is open. Click “Reset for free”"),
                          duration: 10, jumpLabel: L("去点一下", "Go to page"), openedPage: ResetCardRoute.claudePage))
        case .failed:
            enqueue(Burst(kind: .error, agent: agent, title: L("重置卡没用成", "Reset didn't go through"),
                          subtitle: L("卡没动，过几分钟再试", "Nothing was used. Trying again soon"),
                          duration: 5, jumpLabel: L("看用量", "Usage"), moment: .quota))
        case .unconfirmed:
            enqueue(Burst(kind: .error, agent: agent, title: L("重置卡没收到确认", "Reset not confirmed"),
                          subtitle: L("会按同一次请求再试，不会多扣", "Retrying the same request. It won't use another"),
                          duration: 5, jumpLabel: L("看用量", "Usage"), moment: .quota))
        case .nothingToReset, .noCard, .notExhausted:
            break
        }
    }

    private func mergeContext(_ key:String,_ event:[String:Any]) {
        guard let used = event["contextUsed"] as? Int, let limit = event["contextLimit"] as? Int,
              limit > 0, (0...limit).contains(used), let s = sessions.first(where: { $0.key == key }),
              s.contextUsed != used || s.contextLimit != limit else { return }
        update(key) { $0.contextUsed = used; $0.contextLimit = limit }
        let fraction = Double(used) / Double(limit)
        if fraction < 0.8 { contextWarned.remove(key) }
        guard fraction >= 0.9, contextWarned.insert(key).inserted, !s.isDemo else { return }
        enqueue(Burst(kind:.compacting,agent:s.agent,title:L("上下文已用 \(Int(fraction*100))%","Context \(Int(fraction*100))% full"),
                      subtitle:L("\(s.agent.displayName) 可能很快整理记忆","\(s.agent.displayName) may compact soon"),
                      duration:3,sourceSession:s,jumpLabel:L("看任务","Tasks"),moment:.context))
    }

    private func observeChanges(_ key:String,_ e:[String:Any]) {
        guard let candidates = e["writeCandidates"] as? [String:String], !candidates.isEmpty,
              let s = sessions.first(where: { $0.key == key }), !s.isDemo else { return }
        for (path,stamp) in candidates.prefix(24) where path.hasPrefix("/") {
            unconfirmed[key,default:[:]][path] = stamp
        }
        // A PreToolUse call can still be denied. Only emit after a change on disk.
        for delay in [0.3,1.5,5.0] {
            DispatchQueue.main.asyncAfter(deadline:.now()+delay) { [weak self] in
                guard let self, self.sessions.contains(where: { $0.key == key && $0.startedAt == s.startedAt }) else { return }
                self.verifyWrites(key,only:candidates,expire:delay >= 5)
            }
        }
    }

    private func verifyWrites(_ key:String,only:[String:String]? = nil,expire:Bool = false) {
        guard let pending = unconfirmed[key], !pending.isEmpty else { return }
        for (path,stamp) in pending where only == nil || only?[path] == stamp {
            if let current = ProjectSignals.signature(path), current != stamp {
                unconfirmed[key]?[path] = nil
                verifiedWrite(key,path:path)
            } else if expire { unconfirmed[key]?[path] = nil }
        }
        if unconfirmed[key]?.isEmpty == true { unconfirmed[key] = nil }
    }

    private func verifiedWrite(_ key:String,path:String) {
        guard let s = sessions.first(where:{ $0.key == key }),!s.isDemo,settings.isEnabled(s.agent) else { return }
        if !s.outputs.contains(path), s.outputs.count < 12, ProjectSignals.isDeliverable(path,explicit:false) {
            update(key) { $0.outputs.append(path) }
        }
        let active = Set(visibleSessions.map(\.key))
        if let collision = edits.write(s,path:path,active:active,at:Date()) {
            collisions = Array(([collision] + collisions.filter { $0.id != path }).prefix(8))
            enqueue(Burst(kind:.waiting,agent:s.agent,title:L("两段会话在改同一文件","Concurrent edits"),
                          subtitle:(path as NSString).lastPathComponent,duration:4.5,jumpLabel:L("查看会话","Review"),
                          moment:.collision(collision.sessions.map(\.agent))))
        }
    }

    private func projectFinished(_ s:PalSession,failed:Bool,announce:Bool,at:Date) -> [AgentKind]? {
        guard !s.isDemo, settings.isEnabled(s.agent) else { return nil }
        if announce {
            onReport?(s,failed,at,settings.showSnippets && !settings.privateDisplay && settings.keepFinishedCards)
            away.record(s,failed ? .failed : .done,at:at)
            if settings.focus == .quiet && !failed { quietCompletions += 1 }
        }
        let rest = visibleSessions.filter { $0.key != s.key }
        let canCelebrate = !failed && announce && !s.waiting && !prioritySessions.contains(s.key)
            && !rest.contains(where:{ $0.projectPath == s.projectPath && prioritySessions.contains($0.key) })
        return team.finished(s,others:rest,success:canCelebrate,at:at)
    }

    private func teamReward(_ agents:[AgentKind],_ s:PalSession) {
        guard settings.focus == .normal, let folder = s.projectPath else { return }
        let name = (folder as NSString).lastPathComponent
        enqueue(Burst(kind:.done,agent:s.agent,title:L("项目任务全部完成","Project tasks complete"),
                      subtitle:name,duration:4.4,sourceSession:s,jumpLabel:L("看成果","View results"),moment:.ensemble(agents)))
    }

    private func previewMoment(_ name:String,agent:AgentKind) {
        let all = AgentKind.allCases
        let spec: (IslandMoment,BurstKind,String,String)
        switch name {
        case "egg-safe": spec = (.safeMode,.error,L("安全模式","Safe mode"),"Codex")
        case "briefing": spec = (.briefing(all),.waiting,L("离开期间","While you were away"),L("1 件等你 · 2 件完成","1 waiting · 2 done"))
        case "collision": spec = (.collision([.claude,.codex]),.waiting,L("两段会话在改同一文件","Concurrent edits"),"Canvas.swift")
        case "ensemble": spec = (.ensemble(all),.done,L("项目任务全部完成","Project tasks complete"),"QuotaIsland")
        case "context": spec = (.context,.compacting,L("上下文已用 91%","Context 91% full"),L("可能很快整理记忆","May compact soon"))
        default: spec = (.quota,.waiting,L("额度提醒","Quota forecast"),L("可能比重置早 40 分钟用完","May run out 40 min early"))
        }
        enqueue(Burst(kind:spec.1,agent:name == "egg-safe" ? .codex : agent,title:spec.2,
                      subtitle:spec.3,duration:4.5,moment:spec.0,preview:true))
    }
}
