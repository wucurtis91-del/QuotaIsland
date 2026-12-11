import AppKit
import ApplicationServices
import Darwin

/// 点击会话行/提醒卡片时，跳转到「那一个会话」；无法精确切入或超时时，退回到「把软件叫到前台」。
enum SessionJumper {
    enum Outcome: Equatable {
        case exact(String)     // 已精确切到目标会话（附目标软件名，不含 id/标题）
        case linkSubmitted(String) // 交出了目标会话链接，客户端尚未确认当前会话
        case appOnly(String)   // 试过定位会话但没成功，只把软件叫到了前台
        case failed(String)    // 未能打开目标软件
        case appBroughtForward(String) // 本来就没有可定位的会话（演示/占位），按预期只叫软件到前台，不提示
    }

    /// 路由结果：要么当场有结论，要么深链已交给 Claude，结论要等它把会话记录写回磁盘再定。
    private enum Routed {
        case done(Outcome)
        case verifyClaude(ClaudeVerify)
    }

    /// 一次 Claude 深链的核对参数（不含标题；id 只在内存里用，不写日志）。
    private struct ClaudeVerify {
        let localId: String
        let before: Double?     // 打开前磁盘上的 lastFocusedAt（毫秒），没有该键为 nil
        let openMs: Double      // 交出深链那一刻的墙钟时间（毫秒）
        let openedAt: Date
        let deadline: Date
        let primaryBefore: String?  // 打开前 Claude 配置里记的主会话 id；读不到为 nil
        let logBase: LogMark        // 打开前 main.log 的 inode + 大小，核对时只读之后追加的部分
        let handoffTimedOut: Bool   // 交出深链时等回调超时（冷启动路线）
    }

    /// main.log 的位置标记：inode 变了或文件变小都当作日志轮换过，从头读。
    private struct LogMark: Equatable {
        let inode: UInt64
        let size: UInt64
    }

    /// Claude 桌面版：cliSessionId → local_… 会话 id。由 AppDelegate 接到 ClaudeDesktopWatcher。
    static var claudeLocalIdLookup: ((String) -> String?)?
    /// 跳完回调（主线程）：供外部观察结果（不含敏感 id/标题）。
    static var onOutcome: ((PalSession, Outcome) -> Void)?

    private static let queue = DispatchQueue(label: "islandpals.jump", qos: .userInitiated)
    private static let externalTimeout: TimeInterval = 1.5
    private static let agyAXColdTimeout: TimeInterval = 3.0
    /// Antigravity 辅助功能路线在本次 App 运行期间是否已成功过（仅在 serial queue 上读写）。
    private static var agyAXWarmedUp = false

    /// Claude 深链交出去之后的核对窗口。Claude 18.35363.2 写会话记录有防抖：空闲 1 秒、正在跑一轮 3 秒，
    /// 防抖不断被重新触发时最多推迟到 3 倍（空闲 3 秒、运行中 9 秒）。运行中 9 秒 + 写盘排队余量 → 10 秒。
    private static let claudeVerifyWindow: TimeInterval = 10
    /// Claude 没在运行（冷启动）或深链交接本身超时：要先启动、整页加载再写盘，给 20 秒。
    private static let claudeColdVerifyWindow: TimeInterval = 20
    /// 核对轮询间隔：只 stat 一下文件，变了才读。
    private static let claudeVerifyInterval: TimeInterval = 0.25
    /// lastFocusedAt 必须不早于交出深链的时刻（容忍 50 毫秒墙钟误差），防止把用户自己之前看这个会话、还没落盘的那次写入当成证据。
    private static let claudeFocusSlackMs: Double = 50
    /// 每轮最多读 main.log 新追加的 512 KB：正常一轮只有几行，封顶防止日志暴涨或轮换后从头读时一次读几 MB。
    private static let claudeLogReadCap = 512 * 1024
    /// Claude 自己记「主窗口正在显示哪个会话」的配置文件；目标已在屏幕上显示时 lastFocusedAt 不会变，靠它和 main.log 作证。
    private static let claudeConfigPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json").path
    /// Claude 的主日志：切到会话时会写带 id 的行（setFocusedSession / Warming up session），出现目标 id 即为证据。
    private static let claudeMainLogPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Claude/main.log").path

    /// 核对专用队列：不占用跳转串行队列，第二次点击可以立刻开始。
    private static let verifyQueue = DispatchQueue(label: "islandpals.jump.verify", qos: .utility)
    /// 当前唯一的核对计时器及其代号（只在 verifyQueue 上读写）。
    private static var verifyTimer: DispatchSourceTimer?
    private static var verifyTimerGen = 0
    /// 每次新跳转 / 取消都会加一；正在核对的旧跳转发现代号变了就提前停下，结果作废。
    private static let genLock = NSLock()
    private static var generation = 0
    /// 还没核对完的那次 Claude 跳转（genLock 保护）。同一会话在截止前又被点一次时沿用它更早的基准，免得基准太晚把对的跳转判成没切到。
    private static var pendingClaude: (verify: ClaudeVerify, gen: Int)?

    private static let claudeBundle = "com.anthropic.claudefordesktop"
    private static let agyBundles = ["com.google.antigravity", "com.google.Antigravity", "com.antigravity.app"]
    private static let codexBundle = "com.openai.codex"
    private static let terminalBundle = "com.apple.Terminal"
    private static let itermBundle = "com.googlecode.iterm2"

    // MARK: - 入口

    static func jump(to session: PalSession, completion: ((Outcome) -> Void)? = nil) {
        // 新的一次点击：之前还在核对的跳转作废（SessionStore 的 seq 也会丢掉它的结果）
        let gen = bumpGeneration()
        queue.async {
            // 排队期间已被更新的点击取代：什么都不做，不再打开链接、不再等待（结果本来也会被丢弃）
            guard currentGeneration() == gen else { return }
            switch route(session, gen: gen) {
            case .done(let outcome):
                // 当场有结论的跳转（含跳到别的会话/软件）：之前那条待核对记录不再沿用
                clearPendingClaude(gen: nil)
                deliver(outcome, for: session, completion: completion, note: nil)
            case .verifyClaude(let v):
                // 串行队列只负责交出深链；核对在 verifyQueue 上进行，期间不出任何提示
                startClaudeVerification(v, gen: gen) { outcome in
                    let waited = String(format: "after %.1fs", Date().timeIntervalSince(v.openedAt))
                    deliver(outcome, for: session, completion: completion, note: waited)
                }
            }
        }
    }

    /// 取消正在进行的核对（清空全部会话等场景）；旧结果不会再回调。
    static func cancelVerification() {
        bumpGeneration()
        clearPendingClaude(gen: nil)
        verifyQueue.async { stopVerifyTimer(gen: nil) }
    }

    /// 清掉待核对记录；gen 为 nil 时无条件清，否则只清属于这次核对的那条。
    private static func clearPendingClaude(gen: Int?) {
        genLock.lock()
        defer { genLock.unlock() }
        if let gen, pendingClaude?.gen != gen { return }
        pendingClaude = nil
    }

    private static func deliver(_ outcome: Outcome, for session: PalSession,
                                completion: ((Outcome) -> Void)?, note: String?) {
        // 只记录 agent 与结果类别（和核对耗时），绝不把会话 id 或标题写进日志
        if let note {
            NSLog("[IslandPals] jump %@ -> %@ %@", session.agent.rawValue, logLabel(outcome), note)
        } else {
            NSLog("[IslandPals] jump %@ -> %@", session.agent.rawValue, logLabel(outcome))
        }
        DispatchQueue.main.async {
            onOutcome?(session, outcome)
            completion?(outcome)
        }
    }

    @discardableResult
    private static func bumpGeneration() -> Int {
        genLock.lock()
        defer { genLock.unlock() }
        generation += 1
        return generation
    }

    private static func currentGeneration() -> Int {
        genLock.lock()
        defer { genLock.unlock() }
        return generation
    }

    private static func logLabel(_ outcome: Outcome) -> String {
        switch outcome {
        case .exact(let target): return "exact(\(target))"
        case .linkSubmitted(let target): return "linkSubmitted(\(target))"
        case .appOnly(let target): return "appOnly(\(target))"
        case .failed(let target): return "failed(\(target))"
        case .appBroughtForward(let target): return "appBroughtForward(\(target))"
        }
    }

    private static func route(_ s: PalSession, gen: Int) -> Routed {
        // 演示会话、没带原会话的占位卡片都没有可定位的目标，只激活对应桌面软件，不算「未定位」
        if s.isDemo || s.isPlaceholder {
            return .done(activateDefaultApp(for: s.agent))
        }
        if let outcome = routeTerminal(s) { return .done(outcome) }

        // 2. 桌面软件里的会话
        switch s.agent {
        case .claude: return jumpClaudeDesktop(s, gen: gen)
        case .antigravity: return .done(jumpAntigravity(s))
        case .codex: return .done(jumpCodex(s, gen: gen))
        }
    }

    /// 1. 跑在终端里的会话；返回 nil 表示交给桌面软件那条路线。
    private static func routeTerminal(_ s: PalSession) -> Outcome? {
        let term = (s.termProgram ?? "").lowercased()
        let inClaudeDesktop = s.entrypoint == "claude-desktop"
        let termIsAppleTerminal = term.contains("apple_terminal") || term == "terminal"
        // TERM_PROGRAM 非空且不是 Apple_Terminal 时，忽略继承来的 __CFBundleIdentifier=com.apple.Terminal
        let allowTerminalBundleFallback = term.isEmpty || termIsAppleTerminal
        let isAppleTerminal = termIsAppleTerminal || (allowTerminalBundleFallback && s.hostBundleId == terminalBundle)
        let isITerm = term.contains("iterm") || (term.isEmpty && s.hostBundleId == itermBundle)

        // 1. 跑在终端里的会话：优先按控制终端 tty 选标签页
        if !inClaudeDesktop, let tty = s.tty, isValidTTY(tty) {
            // 有 hostPid 时先确认宿主进程仍存活且挂载在同一 tty，防止 tty 回收后误跳他人标签页
            let hostAlive = s.hostPid.map { isHostProcessAlive($0, onTTY: tty) } ?? true
            if isAppleTerminal {
                if hostAlive, focusTerminalTab(tty: tty) { return .exact("Terminal") }
                let bid = (allowTerminalBundleFallback ? s.hostBundleId : nil).flatMap { $0.isEmpty ? nil : $0 } ?? terminalBundle
                return activate(bundleIds: [bid], fallbackNames: ["Terminal"])
                    ? .appOnly("Terminal")
                    : .failed("Terminal")
            }
            if isITerm {
                if hostAlive, focusITermSession(sessionId: s.itermSessionId, tty: tty) { return .exact("iTerm2") }
                let bid = (term.isEmpty ? s.hostBundleId : nil).flatMap { $0.isEmpty ? nil : $0 } ?? itermBundle
                return activate(bundleIds: [bid], fallbackNames: ["iTerm"])
                    ? .appOnly("iTerm2")
                    : .failed("iTerm2")
            }
            // 其他终端（Ghostty / WezTerm / Warp 等）：激活承载它的宿主 App
            if let host = s.hostBundleId, !host.isEmpty,
               !(host == terminalBundle && !allowTerminalBundleFallback) {
                let name = displayName(forBundleId: host, fallback: s.agent.displayName)
                if activate(bundleIds: [host], fallbackNames: []) { return .appOnly(name) }
            }
        }
        return nil
    }

    /// 没有可定位目标时只叫软件到前台：成功算预期结果（appBroughtForward），不提示「未定位」。
    private static func activateDefaultApp(for agent: AgentKind) -> Outcome {
        switch agent {
        case .claude:
            return activate(bundleIds: [claudeBundle], fallbackNames: ["Claude"]) ? .appBroughtForward("Claude") : .failed("Claude")
        case .antigravity:
            return activate(bundleIds: agyBundles, fallbackNames: ["Antigravity"]) ? .appBroughtForward("Antigravity") : .failed("Antigravity")
        case .codex:
            return activate(bundleIds: [codexBundle], fallbackNames: ["Codex"]) ? .appBroughtForward("Codex") : .failed("Codex")
        }
    }

    /// 判断该 Agent 对应的软件是否正在当前前台激活（用来决定是否需要跨桌面弹出小窗）。
    static func isAgentFrontmost(_ agent: AgentKind, session: PalSession?) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        let bid = (front.bundleIdentifier ?? "").lowercased()
        let name = (front.localizedName ?? "").lowercased()
        let term = (session?.termProgram ?? "").lowercased()
        let allowTerminalHost = term.isEmpty || term.contains("apple_terminal") || term == "terminal"
        if let host = session?.hostBundleId?.lowercased(), !host.isEmpty,
           !(host == terminalBundle.lowercased() && !allowTerminalHost),
           bid == host {
            return true
        }
        if !term.isEmpty {
            if term.contains("apple_terminal") && bid == "com.apple.terminal" { return true }
            if term.contains("iterm") && bid.contains("iterm") { return true }
            if term.contains("ghostty") && name.contains("ghostty") { return true }
            if term.contains("wezterm") && name.contains("wezterm") { return true }
        }
        switch agent {
        case .claude: return bid == claudeBundle || name == "claude"
        case .antigravity: return bid.contains("antigravity") || name.contains("antigravity")
        case .codex: return bid == codexBundle || name == "codex"
        }
    }

    /// 你是不是正看着这个会话（决定岛上要不要弹卡片）。
    /// Claude 桌面版的会话：Claude 在最前面，并且它窗口里（主窗口或分屏）显示的正是这个会话；
    /// 在 Claude 里看着别的会话时不算，这个会话的问题、批准照样弹到岛上。读不到 Claude 的配置时退回只看 Claude 在不在最前面。
    /// Antigravity：它在最前面，并且 Hub 窗口里开着的正是这段对话（看它调试端口上的页面地址 /c/<id>）；
    /// 在首页或别的对话里不算。读不到调试端口时退回只看它在不在最前面。
    /// 其他会话（终端、VS Code 里的 Claude、Codex）按承载它的那个软件在不在最前面算；
    /// 那家自己的桌面版在最前面不算（问题在终端里，不在桌面版里）。
    /// - Parameter wait: 要读 Antigravity 页面、手上又没有新的结果时，最多等多久（秒）；0 = 用上次的结果，后台去刷新。
    static func isSessionInView(_ s: PalSession, wait: TimeInterval = 0) -> Bool {
        // -p / SDK 跑的 Claude 没有自己的框：你看着哪儿都没用，问题只能在岛上答
        if s.agent == .claude, let ep = s.entrypoint, ep.hasPrefix("sdk") { return false }
        guard isAgentFrontmost(s.agent, session: s) else { return false }
        // 那个应用在前面，但这个桌面上没有它的窗口（换到了一个空桌面）：不算在看
        guard let front = NSWorkspace.shared.frontmostApplication,
              hasOnScreenWindow(pids: [front.processIdentifier]) else { return false }
        if hostedOutsideAgentApp(s, front: front.bundleIdentifier ?? "") { return false }
        // agy 命令行跑在终端里时，最前面的是终端，不看 Antigravity 窗口里开着哪段对话
        if s.agent == .antigravity, isAgentApp(.antigravity, (front.bundleIdentifier ?? "").lowercased()) {
            let ids = [s.rootSessionId, s.sessionId].compactMap { $0 }.filter(isConversationId)
            guard !ids.isEmpty else { return true }
            switch agyShownConversation(wait: wait) {
            case .unknown: return true
            case .noConversation: return false
            case .conversation(let shown): return ids.contains(shown)
            }
        }
        guard s.agent == .claude,
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == claudeBundle,
              let id = claudeLocalId(s) else { return true }
        // 先看 Claude 日志里它自己记的「开着哪个会话」：在 Chat、新会话页这些地方配置里的会话还留着，日志里是 null。
        // 开着的是别的会话时，这个会话还可能在分屏里，再看配置。
        switch ClaudeHostPrompts.shared.currentFocus() {
        case .session(let f) where f == id:
            return true
        case .none:
            return false
        case .session(let f):
            // 分屏：这个会话在旁边的窗格里，或者它在主窗格、你点着的是旁边的窗格。
            // 不单看主窗格：刚换会话时配置要晚一秒才更新，主窗格还写着上一个会话。
            guard let panes = claudePanes() else { return false }
            return panes.extras.contains(id) || (panes.primary == id && panes.extras.contains(f))
        case .unknown:
            guard let shown = claudeVisibleSessionIds() else { return true }
            return shown.contains(id)
        }
    }

    /// 最前面的是那家自己的桌面版，但这个会话明明跑在别处（终端、VS Code 等）：
    /// isAgentFrontmost 会因为「那家的软件在前面」算它在前面，这里排除掉。
    static func hostedOutsideAgentApp(_ s: PalSession, front: String) -> Bool {
        let front = front.lowercased()
        guard isAgentApp(s.agent, front) else { return false }
        let hasTerminal = !(s.termProgram ?? "").isEmpty || (s.tty.map(isValidTTY) ?? false)
        if s.agent == .claude {
            if s.entrypoint == "claude-desktop" { return false }
            // 在 Claude 桌面版自带的终端窗格里跑的命令行 Claude（TERM_PROGRAM=claude-desktop）：
            // 那个窗格不一定开着，不能因为 Claude 在前面就算你在看
            if hasTerminal { return true }
        }
        let host = (s.hostBundleId ?? "").lowercased()
        if !host.isEmpty { return !isAgentApp(s.agent, host) }
        // 不知道宿主：有终端的迹象才算在别处
        return hasTerminal
    }

    /// 是不是那家自己的桌面版（bundle id 已转小写）。
    private static func isAgentApp(_ agent: AgentKind, _ bid: String) -> Bool {
        switch agent {
        case .claude: return bid == claudeBundle.lowercased()
        case .codex: return bid == codexBundle.lowercased()
        case .antigravity: return agyBundles.contains { $0.lowercased() == bid } || bid.contains("antigravity")
        }
    }

    /// Claude 配置里记着的、窗口里正显示的会话：主窗口的 lastPrimaryCodeSession，加上分屏（extraPanesByMode）里出现的会话。
    /// 拿不到主窗口那一项时返回 nil（交给调用方退回旧判断）。
    static func claudeVisibleSessionIds(fromConfig data: Data) -> Set<String>? {
        guard let p = claudePanes(fromConfig: data), let primary = p.primary else { return nil }
        return p.extras.union([primary])
    }

    /// Claude 配置里的窗格：主窗格的会话（JSON 里是 null 时为 nil）和分屏里的其他会话。读不出来（写到一半等）返回 nil。
    static func claudePanes(fromConfig data: Data) -> (primary: String?, extras: Set<String>)? {
        func object(_ x: Any?) -> [String: Any]? {
            if let d = x as? [String: Any] { return d }
            if let s = x as? String, let d = s.data(using: .utf8),
               let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { return o }
            return nil
        }
        guard let root = object(try? JSONSerialization.jsonObject(with: data)),
              let prefs = object(root["preferences"]),
              let epitaxy = object(prefs["epitaxyPrefs"]),
              let pane = object(epitaxy["desktop-frame.paneStore.v1"]),
              let state = object(pane["state"]) else { return nil }
        let primary = (object(state["lastPrimaryCodeSession"])?["id"] as? String).flatMap { isClaudeLocalId($0) ? $0 : nil }
        var ids: Set<String> = []
        // 分屏的结构没有文档，不按字段解析：把它整个转成文字，找里面的 local_ id（和云端会话的 session_ id）。
        if let extra = state["extraPanesByMode"] {
            var text = extra as? String
            if text == nil, JSONSerialization.isValidJSONObject(extra),
               let d = try? JSONSerialization.data(withJSONObject: extra) {
                text = String(data: d, encoding: .utf8)
            }
            if let text, let re = try? NSRegularExpression(pattern: "local_[A-Za-z0-9-]{1,64}|session_[A-Za-z0-9]{1,64}") {
                for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    if let r = Range(m.range, in: text) { ids.insert(String(text[r])) }
                }
            }
        }
        return (primary, ids)
    }

    /// 读配置有缓存：文件没变（修改时间、大小都一样）就用上次的结果。岛上收着请求时每半秒问一次。
    private static let visibleLock = NSLock()
    private static var visibleCache: (stamp: FileStamp, panes: (primary: String?, extras: Set<String>))?

    private static func claudePanes() -> (primary: String?, extras: Set<String>)? {
        guard let stamp = fileStamp(claudeConfigPath) else { return nil }
        visibleLock.lock()
        if let c = visibleCache, c.stamp == stamp { visibleLock.unlock(); return c.panes }
        visibleLock.unlock()
        // Claude 正写到一半时读不出来：先用上次读到的，不记缓存，下一次再读
        guard let data = FileManager.default.contents(atPath: claudeConfigPath),
              let panes = claudePanes(fromConfig: data) else {
            visibleLock.lock(); defer { visibleLock.unlock() }
            return visibleCache?.panes
        }
        visibleLock.lock()
        visibleCache = (stamp, panes)
        visibleLock.unlock()
        return panes
    }

    /// 日志里还没读到「开着哪个会话」时的退路：只看配置。主窗格是 null（不在 Code 会话里）时只算分屏里的。
    private static func claudeVisibleSessionIds() -> Set<String>? {
        guard let p = claudePanes() else { return nil }
        return p.extras.union(p.primary.map { [$0] } ?? [])
    }

    // MARK: - Claude 桌面版

    private static let claudeSessionsRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")

    /// 和桌面版自己的校验一致：/^local_[A-Za-z0-9-]{1,64}$/
    static func isClaudeLocalId(_ s: String) -> Bool {
        s.range(of: "^local_[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
    }

    /// 先用钩子带来的 CLAUDE_CODE_HOST_SESSION_ID；没有（旧会话）再按 cliSessionId 查对照表与会话记录。
    static func claudeLocalId(_ s: PalSession) -> String? {
        if let h = s.hostSessionId, isClaudeLocalId(h) { return h }
        if let id = claudeLocalIdLookup?(s.sessionId), isClaudeLocalId(id) { return id }
        return scanClaudeLocalId(cliSession: s.sessionId)
    }

    /// 直接扫会话记录（记录是紧凑 JSON，cliSessionId 在文件最前面，只读开头 1KB）。
    private static func scanClaudeLocalId(cliSession cli: String) -> String? {
        guard cli.range(of: "^[0-9a-fA-F-]{36}$", options: .regularExpression) != nil else { return nil }
        let fm = FileManager.default
        let needle = Data("\"cliSessionId\":\"\(cli)\"".utf8)
        for acct in (try? fm.contentsOfDirectory(atPath: claudeSessionsRoot.path)) ?? [] {
            let a = claudeSessionsRoot.appendingPathComponent(acct)
            for org in (try? fm.contentsOfDirectory(atPath: a.path)) ?? [] {
                let o = a.appendingPathComponent(org)
                for f in (try? fm.contentsOfDirectory(atPath: o.path)) ?? [] where f.hasPrefix("local_") && f.hasSuffix(".json") {
                    guard let h = FileHandle(forReadingAtPath: o.appendingPathComponent(f).path) else { continue }
                    let head = h.readData(ofLength: 1024)
                    try? h.close()
                    if head.range(of: needle) != nil { return String(f.dropLast(5)) }
                }
            }
        }
        return nil
    }

    /// 顶层键扫描结果：找到数值 / 顶层对象读完也没有这个键 / 文件读不了或只写了一半（当作没有新消息，下轮再读）。
    enum TopLevelScan: Equatable {
        case value(Double)
        case absent
        case incomplete
    }

    /// 在紧凑 JSON 里只找「顶层对象」的某个键的数值，不依赖它在文件里的位置；嵌套对象里同名的键、字符串里的同名文字都不算。
    /// 数值后面没有分隔符（文件可能写到一半）时返回 .incomplete。
    static func scanTopLevelNumber(_ data: Data, key: String) -> TopLevelScan {
        let keyBytes = Array(key.utf8)
        let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\"), colon = UInt8(ascii: ":")
        let comma = UInt8(ascii: ","), lbrace = UInt8(ascii: "{"), rbrace = UInt8(ascii: "}")
        let lbracket = UInt8(ascii: "["), rbracket = UInt8(ascii: "]")
        func isWS(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }
        func isNum(_ c: UInt8) -> Bool {
            (c >= 0x30 && c <= 0x39) || c == UInt8(ascii: "-") || c == UInt8(ascii: "+")
                || c == UInt8(ascii: ".") || c == UInt8(ascii: "e") || c == UInt8(ascii: "E")
        }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> TopLevelScan in
            let b = raw.bindMemory(to: UInt8.self)
            let n = b.count
            var i = 0
            while i < n, isWS(b[i]) { i += 1 }
            guard i < n else { return .incomplete }
            guard b[i] == lbrace else { return .incomplete }
            i += 1
            var depth = 1          // 当前所在容器层数；1 = 直接在顶层对象里
            var expectKey = true   // 顶层对象里下一个字符串是不是键
            while i < n {
                let c = b[i]
                if c == quote {
                    let start = i + 1
                    var j = start
                    var closed = false
                    while j < n {
                        if b[j] == backslash { j += 2; continue }
                        if b[j] == quote { closed = true; break }
                        j += 1
                    }
                    guard closed else { return .incomplete }
                    if depth == 1 && expectKey {
                        expectKey = false
                        if j - start == keyBytes.count,
                           keyBytes.indices.allSatisfy({ b[start + $0] == keyBytes[$0] }) {
                            var k = j + 1
                            while k < n, isWS(b[k]) { k += 1 }
                            guard k < n else { return .incomplete }
                            guard b[k] == colon else { return .incomplete }
                            k += 1
                            while k < n, isWS(b[k]) { k += 1 }
                            let numStart = k
                            while k < n, isNum(b[k]) { k += 1 }
                            guard k < n else { return .incomplete }          // 数值可能还没写完
                            guard k > numStart else { return .absent }      // 值不是数字（例如 null）
                            let t = b[k]
                            guard t == comma || t == rbrace || isWS(t) else { return .absent }
                            let text = String(decoding: UnsafeBufferPointer(rebasing: b[numStart..<k]), as: UTF8.self)
                            return Double(text).map { .value($0) } ?? .absent
                        }
                    }
                    i = j + 1
                    continue
                }
                switch c {
                case lbrace, lbracket:
                    depth += 1
                case rbrace, rbracket:
                    depth -= 1
                    if depth == 0 { return .absent }   // 顶层对象完整结束，没有这个键
                case comma:
                    if depth == 1 { expectKey = true }
                default:
                    break
                }
                i += 1
            }
            return .incomplete
        }
    }

    /// 这个会话在所有账号/组织目录下的记录文件（遍历全部目录，不会因为第一个目录里没有就提前放弃）。
    private static func claudeRecordPaths(_ localId: String) -> [String] {
        guard isClaudeLocalId(localId) else { return [] }
        let fm = FileManager.default
        var paths: [String] = []
        for acct in (try? fm.contentsOfDirectory(atPath: claudeSessionsRoot.path)) ?? [] {
            let a = claudeSessionsRoot.appendingPathComponent(acct)
            for org in (try? fm.contentsOfDirectory(atPath: a.path)) ?? [] {
                let p = a.appendingPathComponent(org).appendingPathComponent(localId + ".json").path
                if fm.fileExists(atPath: p) { paths.append(p) }
            }
        }
        return paths
    }

    private static func readLastFocusedAt(path: String) -> TopLevelScan {
        // 不用内存映射：Claude 可能正在改写这个文件
        guard let data = FileManager.default.contents(atPath: path) else { return .incomplete }
        return scanTopLevelNumber(data, key: "lastFocusedAt")
    }

    /// 某个会话最近一次被切到前面的时间（毫秒），用来核对深链是否生效；多个目录都有时取最大值。
    private static func claudeLastFocusedAt(_ localId: String) -> Double? {
        var best: Double?
        for p in claudeRecordPaths(localId) {
            if case .value(let v) = readLastFocusedAt(path: p) { best = max(best ?? v, v) }
        }
        return best
    }

    private static func jumpClaudeDesktop(_ s: PalSession, gen: Int) -> Routed {
        guard let id = claudeLocalId(s),
              let url = URL(string: "claude://claude.ai/epitaxy/\(id)"),
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeBundle) else {
            return .done(activate(bundleIds: [claudeBundle], fallbackNames: ["Claude"]) ? .appOnly("Claude") : .failed("Claude"))
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundle)
        let wasRunning = !running.isEmpty
        // 在运行但屏幕上一个普通窗口都没有（窗口关了/最小化/在别的桌面）：要先建窗口、加载页面，按冷启动等
        let hadWindow = wasRunning && hasOnScreenWindow(pids: Set(running.map(\.processIdentifier)))
        let before = claudeLastFocusedAt(id)
        let primaryBefore = readClaudePrimarySessionId()
        let logBase = claudeLogMark()
        let openedAt = Date()
        let openMs = openedAt.timeIntervalSince1970 * 1000
        let opened = openURL(url, withApplicationAt: app, timeout: externalTimeout)
        if opened == .failed {
            return .done(activate(bundleIds: [claudeBundle], fallbackNames: ["Claude"]) ? .appOnly("Claude") : .failed("Claude"))
        }
        // Claude 自己记着主窗口正显示的就是目标：深链只是再请求一次同一页面，界面不会重挂载、lastFocusedAt 也不会变，直接算精确切到
        // 还要求：打开前屏幕上有 Claude 窗口（窗口全关了时配置里仍留着旧值，深链可能不显示任何东西），
        // 并且本机还有这个会话的记录文件（会话已不存在时 Claude 仍会照路由走，不算切到）
        if wasRunning, hadWindow, opened == .opened, primaryBefore == id, !claudeRecordPaths(id).isEmpty {
            return .done(.exact("Claude"))
        }
        if opened == .timedOut {
            // 交接超时：系统可能还在启动 Claude，先叫它到前台一次再开始按冷启动核对
            activate(bundleIds: [claudeBundle], fallbackNames: ["Claude"])
        }
        // 深链已交出（或交接超时但没报错，系统仍会继续打开）：不在 1.5 秒时下结论。
        // 证据三选一：lastFocusedAt 变新 / Claude 配置里的主会话变成目标 / main.log 新出现带目标 id 的行；不做标题模糊 AX 搜索。
        let window = (hadWindow && opened == .opened) ? claudeVerifyWindow : claudeColdVerifyWindow
        var v = ClaudeVerify(localId: id, before: before, openMs: openMs, openedAt: openedAt,
                             deadline: openedAt.addingTimeInterval(window), primaryBefore: primaryBefore,
                             logBase: logBase, handoffTimedOut: opened == .timedOut)
        genLock.lock()
        // 同一会话在上一次核对截止前又被点：沿用更早的基准和打开时刻，截止时间取两者中较晚的
        if let p = pendingClaude?.verify, p.localId == id, Date() < p.deadline {
            v = ClaudeVerify(localId: id, before: p.before, openMs: p.openMs, openedAt: p.openedAt,
                             deadline: max(p.deadline, v.deadline), primaryBefore: p.primaryBefore,
                             logBase: p.logBase, handoffTimedOut: p.handoffTimedOut || v.handoffTimedOut)
        }
        pendingClaude = (v, gen)
        genLock.unlock()
        return .verifyClaude(v)
    }

    /// 这些进程在当前屏幕上有没有普通层级（layer 0）的窗口；只看属主 pid 和层级，不读窗口标题。
    private static func hasOnScreenWindow(pids: Set<pid_t>) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains { w in
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pids.contains(pid) else { return false }
            return (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
        }
    }

    // MARK: - Claude 切换证据（纯函数，可单独测试）

    /// Claude 自己记的「主窗口正在显示的会话」：
    /// preferences.epitaxyPrefs["desktop-frame.paneStore.v1"].state.lastPrimaryCodeSession.id。
    /// 每一层既可能是对象，也可能是装着 JSON 的字符串，两种都认；拿不到或不是 local_ id 时返回 nil。
    static func claudePrimarySessionId(fromConfig data: Data) -> String? {
        func object(_ x: Any?) -> [String: Any]? {
            if let d = x as? [String: Any] { return d }
            if let s = x as? String, let d = s.data(using: .utf8),
               let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { return o }
            return nil
        }
        guard let root = object(try? JSONSerialization.jsonObject(with: data)),
              let prefs = object(root["preferences"]),
              let epitaxy = object(prefs["epitaxyPrefs"]),
              let pane = object(epitaxy["desktop-frame.paneStore.v1"]),
              let state = object(pane["state"]),
              let primary = object(state["lastPrimaryCodeSession"]),
              let id = primary["id"] as? String, isClaudeLocalId(id) else { return nil }
        return id
    }

    /// 扫 main.log 新追加的字节：只看到最后一个换行为止的完整行（写到一半的行留给下一轮）。
    /// 某行含「LocalSessions.setFocusedSession: sessionId=<id>」或「Warming up session <id>」，且 id 后面紧跟非 id 字符或行尾，才算命中，
    /// 所以更长的、以目标 id 开头的别的 id 不会误中。返回是否命中，以及这次读完的字节数（下一轮从这里接着读）。
    static func scanClaudeLog(_ chunk: Data, localId: String) -> (found: Bool, consumed: Int) {
        let data = Data(chunk)   // 统一成从 0 开始的下标
        guard let lastNL = data.lastIndex(of: 0x0A) else { return (false, 0) }
        let end = lastNL + 1
        func isIdChar(_ c: UInt8) -> Bool {
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
                || c == UInt8(ascii: "-") || c == UInt8(ascii: "_")
        }
        for prefix in ["LocalSessions.setFocusedSession: sessionId=", "Warming up session "] {
            let needle = Data((prefix + localId).utf8)
            var from = 0
            while from < end, let r = data.range(of: needle, in: from..<end) {
                if r.upperBound >= end || !isIdChar(data[r.upperBound]) { return (true, end) }
                from = r.lowerBound + 1
            }
        }
        return (false, end)
    }

    // MARK: - Claude 切换证据（读文件）

    private static func readClaudePrimarySessionId() -> String? {
        FileManager.default.contents(atPath: claudeConfigPath).flatMap(claudePrimarySessionId(fromConfig:))
    }

    /// main.log 当前的 inode + 大小；文件不在时记为 (0, 0)，之后出现的内容全部算新内容。
    private static func claudeLogMark() -> LogMark {
        var st = stat()
        guard stat(claudeMainLogPath, &st) == 0 else { return LogMark(inode: 0, size: 0) }
        return LogMark(inode: UInt64(st.st_ino), size: UInt64(max(0, st.st_size)))
    }

    /// 读 main.log 在 mark 之后追加的完整行（每轮封顶），看有没有目标 id 的切换行；读完把 mark 往后挪。
    private static func claudeLogMentions(_ localId: String, mark: inout LogMark) -> Bool {
        let cur = claudeLogMark()
        guard cur.inode != 0 else { return false }               // 文件不在：等它出现
        var offset = mark.size
        if cur.inode != mark.inode || cur.size < mark.size { offset = 0 }   // 轮换/截断过：从头读（封顶）
        guard cur.size > offset, let h = FileHandle(forReadingAtPath: claudeMainLogPath) else {
            mark = LogMark(inode: cur.inode, size: min(offset, cur.size))
            return false
        }
        defer { try? h.close() }
        let want = Int(min(cur.size - offset, UInt64(claudeLogReadCap)))
        guard (try? h.seek(toOffset: offset)) != nil,
              let data = try? h.read(upToCount: want), !data.isEmpty else { return false }
        let r = scanClaudeLog(data, localId: localId)
        // 读满一整块却没有一个换行：整块跳过，免得卡在原地
        let consumed = (r.consumed == 0 && data.count >= claudeLogReadCap) ? data.count : r.consumed
        mark = LogMark(inode: cur.inode, size: offset + UInt64(consumed))
        return r.found
    }

    /// 记录文件的修改时间 + 大小，变了才重新读。
    private struct FileStamp: Equatable {
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: Int64
    }

    private static func fileStamp(_ path: String) -> FileStamp? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return FileStamp(mtimeSec: Int(st.st_mtimespec.tv_sec), mtimeNsec: Int(st.st_mtimespec.tv_nsec), size: Int64(st.st_size))
    }

    /// 一次核对过程中已经看过的东西：各记录文件、配置文件的修改标记，以及 main.log 读到哪儿了。
    private struct VerifyProgress {
        var seen: [String: FileStamp] = [:]
        var configStamp: FileStamp?
        var log: LogMark
    }

    /// 单次核对，三种证据任一成立就算精确切到：
    /// 1. 任一记录文件变了且 lastFocusedAt 比打开前新、并且不早于交出深链的时刻；
    /// 2. Claude 配置里的主会话 id 从别的值变成了目标；
    /// 3. main.log 新追加的行里出现了目标 id 的 setFocusedSession / Warming up session。
    /// 读到写了一半的文件不记下它的修改时间，下一轮再读。
    private static func claudeFocusConfirmed(_ v: ClaudeVerify, progress: inout VerifyProgress) -> Bool {
        // 本机已没有这个会话的记录：Claude 不认识它，配置和日志里出现目标 id 也不算切到
        let paths = claudeRecordPaths(v.localId)
        if paths.isEmpty { return false }
        if let stamp = fileStamp(claudeConfigPath), stamp != progress.configStamp,
           let primary = readClaudePrimarySessionId() {
            progress.configStamp = stamp
            if primary == v.localId && primary != v.primaryBefore { return true }
        }
        if claudeLogMentions(v.localId, mark: &progress.log) { return true }
        for p in paths {
            guard let stamp = fileStamp(p), progress.seen[p] != stamp else { continue }
            switch readLastFocusedAt(path: p) {
            case .incomplete:
                continue
            case .absent:
                progress.seen[p] = stamp
            case .value(let t):
                progress.seen[p] = stamp
                if t > (v.before ?? -Double.infinity), t >= v.openMs - claudeFocusSlackMs { return true }
            }
        }
        return false
    }

    /// 在 verifyQueue 上起唯一的核对计时器：成功、到期或被新跳转取代时停下。被取代的不回调。
    private static func startClaudeVerification(_ v: ClaudeVerify, gen: Int, finish: @escaping (Outcome) -> Void) {
        verifyQueue.async {
            stopVerifyTimer(gen: nil)
            guard currentGeneration() == gen else { return }
            var progress = VerifyProgress(log: v.logBase)
            let timer = DispatchSource.makeTimerSource(queue: verifyQueue)
            timer.schedule(deadline: .now() + claudeVerifyInterval, repeating: claudeVerifyInterval,
                           leeway: .milliseconds(50))
            timer.setEventHandler {
                guard currentGeneration() == gen else {
                    stopVerifyTimer(gen: gen)
                    NSLog("[IslandPals] jump claude -> verify superseded")
                    return
                }
                if claudeFocusConfirmed(v, progress: &progress) {
                    stopVerifyTimer(gen: gen)
                    clearPendingClaude(gen: gen)
                    finish(.exact("Claude"))
                    return
                }
                if Date() >= v.deadline {
                    stopVerifyTimer(gen: gen)
                    clearPendingClaude(gen: gen)
                    // 整个窗口都没等到证据，才说「未定位」；交接超时、到期时 Claude 进程都没有，就是没打开
                    let notRunning = v.handoffTimedOut
                        && NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundle).isEmpty
                    finish(notRunning ? .failed("Claude") : .appOnly("Claude"))
                }
            }
            verifyTimer = timer
            verifyTimerGen = gen
            timer.resume()
        }
    }

    /// 停掉核对计时器；gen 为 nil 时无条件停（只在 verifyQueue 上调用）。
    private static func stopVerifyTimer(gen: Int?) {
        guard let t = verifyTimer else { return }
        if let gen, gen != verifyTimerGen { return }
        t.setEventHandler {}
        t.cancel()
        verifyTimer = nil
    }

    // MARK: - Antigravity（2.x Hub）

    private static let agyPortFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Antigravity/DevToolsActivePort")

    private struct HubPage {
        let wsURL: URL
        let pageURL: URL
    }

    static func isConversationId(_ s: String) -> Bool {
        s.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: .regularExpression) != nil
    }

    /// 仅连本机回环地址 (127.0.0.1)，读取 Antigravity 调试端口上的 Hub 页面。
    private static func agyHubPage(timeout: TimeInterval) -> HubPage? {
        guard timeout > 0.05,
              let text = try? String(contentsOf: agyPortFile, encoding: .utf8),
              let first = text.split(separator: "\n").first,
              let port = Int(first), (1...65535).contains(port),
              let listURL = URL(string: "http://127.0.0.1:\(port)/json/list") else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: listURL)
        req.timeoutInterval = timeout
        let sem = DispatchSemaphore(value: 0)
        var list: [[String: Any]] = []
        session.dataTask(with: req) { d, _, _ in
            if let d, let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] {
                list = arr
            }
            sem.signal()
        }.resume()
        guard sem.wait(timeout: .now() + timeout) == .success else { return nil }

        for t in list where (t["type"] as? String) == "page" {
            guard let us = t["url"] as? String,
                  let page = URL(string: us),
                  page.scheme == "https", page.host == "127.0.0.1",
                  let ws = (t["webSocketDebuggerUrl"] as? String).flatMap(URL.init(string:)),
                  (ws.scheme == "ws" || ws.scheme == "wss"), ws.host == "127.0.0.1" else { continue }
            return HubPage(wsURL: ws, pageURL: page)
        }
        return nil
    }

    /// Antigravity 窗口里开着哪段对话。
    enum AgyShown: Equatable {
        /// 读不到（没有调试端口、请求失败）
        case unknown
        /// 在首页之类，没开对话
        case noConversation
        case conversation(String)
    }

    /// 只看 Hub 页面的地址（路径部分），不读、不记地址里的其他东西。
    static func agyShown(fromPageURL url: URL) -> AgyShown {
        let parts = url.pathComponents.filter { $0 != "/" }
        if parts.count >= 2, parts[0] == "c", isConversationId(parts[1]) { return .conversation(parts[1]) }
        return .noConversation
    }

    private static let agyViewLock = NSLock()
    private static var agyViewCache: (at: TimeInterval, shown: AgyShown)?
    private static var agyViewRefreshing = false
    private static let agyViewQueue = DispatchQueue(label: "islandpals.agy-view", qos: .userInitiated)

    /// 读 Antigravity 开着哪段对话：0.8 秒内读过就用上次的；否则在后台读一次（只连 127.0.0.1），最多等 wait 秒。
    static func agyShownConversation(wait: TimeInterval) -> AgyShown {
        let now = ProcessInfo.processInfo.systemUptime
        agyViewLock.lock()
        let cached = agyViewCache
        let fresh = cached.map { now - $0.at < 0.8 } ?? false
        let start = !fresh && !agyViewRefreshing
        if start { agyViewRefreshing = true }
        agyViewLock.unlock()
        if fresh, let c = cached { return c.shown }
        guard start else { return cached?.shown ?? .unknown }
        let sem = DispatchSemaphore(value: 0)
        agyViewQueue.async {
            let v = agyHubPage(timeout: 0.4).map { agyShown(fromPageURL: $0.pageURL) } ?? .unknown
            agyViewLock.lock()
            agyViewCache = (ProcessInfo.processInfo.systemUptime, v)
            agyViewRefreshing = false
            agyViewLock.unlock()
            sem.signal()
        }
        if wait > 0, sem.wait(timeout: .now() + wait) == .success {
            agyViewLock.lock()
            defer { agyViewLock.unlock() }
            return agyViewCache?.shown ?? .unknown
        }
        return cached?.shown ?? .unknown
    }

    /// 仅向本机回环 WebSocket 发送单条切会话脚本，严格在 timeout 内结束。
    private static func agyEvaluate(_ expr: String, on page: HubPage, timeout: TimeInterval) -> String? {
        guard timeout > 0.05, page.wsURL.host == "127.0.0.1" else { return nil }
        let payload: [String: Any] = [
            "id": 1,
            "method": "Runtime.evaluate",
            "params": ["expression": expr, "returnByValue": true]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return nil }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: cfg)
        let task = session.webSocketTask(with: page.wsURL)
        defer {
            task.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }
        task.resume()

        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var done = false
        var result: String?
        func finish(_ val: String?) {
            lock.lock()
            let first = !done
            if first {
                done = true
                result = val
            }
            lock.unlock()
            if first { sem.signal() }
        }

        func receive() {
            task.receive { r in
                guard case .success(let m) = r else { finish(nil); return }
                if case .string(let s) = m,
                   let obj = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any],
                   (obj["id"] as? Int) == 1 {
                    let val = ((obj["result"] as? [String: Any])?["result"] as? [String: Any])?["value"] as? String
                    finish(val)
                } else {
                    lock.lock()
                    let isDone = done
                    lock.unlock()
                    if !isDone { receive() }
                }
            }
        }
        receive()
        task.send(.string(text)) { e in if e != nil { finish(nil) } }
        guard sem.wait(timeout: .now() + timeout) == .success else { return nil }
        return result
    }

    /// 让 Hub 在页面内切到 /c/<id>（仅做这一件事），整体受 timeout 约束。
    static func agyNavigate(to id: String, timeout: TimeInterval = externalTimeout) -> Bool {
        guard isConversationId(id) else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        let firstRemaining = deadline.timeIntervalSinceNow
        guard firstRemaining > 0.05, let page = agyHubPage(timeout: min(0.5, firstRemaining)) else { return false }

        let expr = """
        (() => { if (location.pathname === "/c/\(id)") return "already";
          history.pushState({}, "", "/c/\(id)?project=outside-of-project");
          window.dispatchEvent(new PopStateEvent("popstate", { state: history.state })); return "pushed"; })()
        """
        let evalRemaining = deadline.timeIntervalSinceNow
        guard evalRemaining > 0.05,
              let r = agyEvaluate(expr, on: page, timeout: evalRemaining),
              r == "already" || r == "pushed" else { return false }
        if r == "already" { return true }

        let sleepSec = min(0.15, max(0, deadline.timeIntervalSinceNow - 0.15))
        if sleepSec > 0 { usleep(useconds_t(sleepSec * 1_000_000)) }
        let verifyRemaining = deadline.timeIntervalSinceNow
        guard verifyRemaining > 0.05 else { return false }
        return agyHubPage(timeout: verifyRemaining)?.pageURL.path == "/c/\(id)"
    }

    private static func jumpAntigravity(_ s: PalSession) -> Outcome {
        let id = [s.rootSessionId, s.sessionId].compactMap { $0 }.first(where: isConversationId)
        let runningBid = runningBundleId(in: agyBundles)
        guard let id, let runningBid else {
            return activate(bundleIds: agyBundles, fallbackNames: ["Antigravity"]) ? .appOnly("Antigravity") : .failed("Antigravity")
        }
        // 1. 有调试端口时先在页面内切到 /c/<id>，再把软件叫到前台
        if agyNavigate(to: id, timeout: externalTimeout) {
            activate(bundleIds: [runningBid], fallbackNames: ["Antigravity"])
            return .exact("Antigravity")
        }
        // 2. 没有调试端口：先把软件叫到前台，再用辅助功能精确找目标窗口里地址以 /c/<id> 结尾的链接
        guard activate(bundleIds: [runningBid], fallbackNames: ["Antigravity"]) else {
            return .failed("Antigravity")
        }
        let axTimeout = agyAXWarmedUp ? externalTimeout : agyAXColdTimeout
        if AXSidebar.pressLink(bundleId: runningBid, urlSuffix: "/c/\(id)", timeout: axTimeout) {
            agyAXWarmedUp = true
            return .exact("Antigravity")
        }
        return .appOnly("Antigravity")
    }

    // MARK: - Codex

    private static func jumpCodex(_ s: PalSession, gen: Int) -> Outcome {
        let validID = s.sessionId.range(of: "^[A-Za-z0-9_-]{8,64}$", options: .regularExpression) != nil
        var fallback = Outcome.appOnly("Codex")
        if validID,
           !NSRunningApplication.runningApplications(withBundleIdentifier: codexBundle).isEmpty,
           let url = URL(string: "codex://threads/\(s.sessionId)"),
           let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: codexBundle),
           openURL(url, withApplicationAt: app, timeout: externalTimeout) != .failed {
            // Launch Services can accept the link before Codex finishes navigating.
            fallback = .linkSubmitted("Codex")
        } else if !activate(bundleIds: [codexBundle], fallbackNames: ["Codex"]) {
            return .failed("Codex")
        }

        guard AXIsProcessTrusted(),
              CodexSidebarTitles.identifies(Set(s.codexTitleIDs), title: s.title,
                  database: CodexSidebarTitles.home.appendingPathComponent("sqlite/codex.db")) else { return fallback }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        repeat {
            guard currentGeneration() == gen else { return fallback }
            if let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == codexBundle,
               AXSidebar.focusedWindowTitle(pid: app.processIdentifier) == s.title { return .exact("Codex") }
            Thread.sleep(forTimeInterval: 0.08)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return fallback
    }

    // MARK: - 终端

    /// 核对记录的宿主进程仍存活且仍挂载在同一个控制终端上，防止 tty 被新标签页回收后误跳。
    private static func isHostProcessAlive(_ pid: Int32, onTTY expectedTTY: String) -> Bool {
        guard pid > 1, kill(pid, 0) == 0 else { return false }
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return false }
        let dev = kp.kp_eproc.e_tdev
        guard dev != -1, dev != 0 else { return false }
        var buf = [CChar](repeating: 0, count: 64)
        guard devname_r(dev, S_IFCHR, &buf, Int32(buf.count)) != nil else { return false }
        let name = String(cString: buf)
        guard !name.isEmpty, name != "??", name.hasPrefix("tty") else { return false }
        return "/dev/" + name == expectedTTY
    }

    static func isValidTTY(_ tty: String) -> Bool {
        tty.range(of: "^/dev/tty[A-Za-z0-9._-]{1,32}$", options: .regularExpression) != nil
    }

    /// AppleScript 字符串字面量转义：去掉控制字符，并转义反斜杠与双引号，避免被打断。
    static func escapeAppleScript(_ s: String) -> String {
        let cleaned = s.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
        return String(String.UnicodeScalarView(cleaned))
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// 按 tty 选中 Terminal.app 的标签页；先记窗口 id 再操作，找不到返回 no-match（不误报成功）。
    static func focusTerminalTab(tty: String) -> Bool {
        guard isValidTTY(tty) else { return false }
        let safe = escapeAppleScript(tty)
        let script = """
        tell application "Terminal"
            if not running then return "not-running"
            set hitWin to missing value
            set hitTab to 0
            repeat with w in windows
                set n to 0
                repeat with t in tabs of w
                    set n to n + 1
                    if (tty of t) is "\(safe)" then
                        set hitWin to id of w
                        set hitTab to n
                        exit repeat
                    end if
                end repeat
                if hitWin is not missing value then exit repeat
            end repeat
            if hitWin is missing value then return "no-match"
            set selected of tab hitTab of window id hitWin to true
            if miniaturized of window id hitWin then set miniaturized of window id hitWin to false
            set index of window id hitWin to 1
            activate
            return "ok"
        end tell
        """
        return runAppleScript(script, timeout: externalTimeout) == "ok"
    }

    /// iTerm2：按 ITERM_SESSION_ID（冒号后 UUID）或 tty 选会话（本机未装，未实测）。
    private static func focusITermSession(sessionId: String?, tty: String) -> Bool {
        guard isValidTTY(tty) else { return false }
        let rawSid = (sessionId?.split(separator: ":").last.map(String.init) ?? "")
            .filter { $0.isHexDigit || $0 == "-" }
        let safeSid = escapeAppleScript(rawSid)
        let safeTTY = escapeAppleScript(tty)
        let script = """
        tell application "iTerm2"
            if not running then return "not-running"
            repeat with w in windows
                repeat with tb in tabs of w
                    repeat with s in sessions of tb
                        if ("\(safeSid)" is not "" and (id of s) is "\(safeSid)") or ((tty of s) is "\(safeTTY)") then
                            select w
                            select tb
                            select s
                            activate
                            return "ok"
                        end if
                    end repeat
                end repeat
            end repeat
            return "no-match"
        end tell
        """
        return runAppleScript(script, timeout: externalTimeout) == "ok"
    }

    /// 通过 /usr/bin/osascript 在后台执行 AppleScript，不阻塞主线程，且受 timeout 限制。
    private static func runAppleScript(_ src: String, timeout: TimeInterval) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-"]
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let exitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exitSem.signal() }

        do {
            try proc.run()
        } catch {
            return nil
        }

        // 并发读出标准输出，避免管道写满死锁
        let readSem = DispatchSemaphore(value: 0)
        var outData = Data()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            readSem.signal()
        }

        if let scriptData = src.data(using: .utf8) {
            try? inPipe.fileHandleForWriting.write(contentsOf: scriptData)
        }
        try? inPipe.fileHandleForWriting.close()

        let waited = exitSem.wait(timeout: .now() + timeout)
        if waited == .timedOut {
            if proc.isRunning { proc.terminate() }
            _ = readSem.wait(timeout: .now() + 0.2)
            return nil
        }

        _ = readSem.wait(timeout: .now() + 0.2)
        guard proc.terminationStatus == 0,
              let raw = String(data: outData, encoding: .utf8) else { return nil }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 通用打开与激活

    /// 交出链接的结果：已交出 / 系统报错 / 等回调超时（系统并没有取消，仍可能继续打开，例如冷启动）。
    private enum OpenResult: Equatable {
        case opened
        case failed
        case timedOut
    }

    private static func openURL(_ url: URL, withApplicationAt appURL: URL, timeout: TimeInterval) -> OpenResult {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        let sem = DispatchSemaphore(value: 0)
        var openError: Error?
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: cfg) { _, err in
            openError = err
            sem.signal()
        }
        guard sem.wait(timeout: .now() + timeout) == .success else { return .timedOut }
        return openError == nil ? .opened : .failed
    }

    private static func launchApplication(at appURL: URL, timeout: TimeInterval) -> Bool {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        let sem = DispatchSemaphore(value: 0)
        var openError: Error?
        NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { _, err in
            openError = err
            sem.signal()
        }
        let waited = sem.wait(timeout: .now() + timeout)
        return waited == .success && openError == nil
    }

    private static func runningBundleId(in bundleIds: [String]) -> String? {
        for bid in bundleIds {
            if !NSRunningApplication.runningApplications(withBundleIdentifier: bid).isEmpty {
                return bid
            }
        }
        return nil
    }

    private static func displayName(forBundleId bid: String, fallback: String) -> String {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first,
           let name = app.localizedName, !name.isEmpty {
            return name
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            let name = url.deletingPathExtension().lastPathComponent
            if !name.isEmpty { return name }
        }
        return fallback
    }

    @discardableResult
    private static func activate(bundleIds: [String], fallbackNames: [String]) -> Bool {
        func activateRunning() -> Bool {
            for bid in bundleIds {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first {
                    if app.isHidden { app.unhide() }
                    return app.activate(options: [.activateAllWindows])
                }
            }
            if !fallbackNames.isEmpty {
                for app in NSWorkspace.shared.runningApplications {
                    let n = (app.localizedName ?? "").lowercased()
                    if fallbackNames.contains(where: { n == $0.lowercased() || n.contains($0.lowercased()) }) {
                        if app.isHidden { app.unhide() }
                        return app.activate(options: [.activateAllWindows])
                    }
                }
            }
            return false
        }

        let activatedRunning = Thread.isMainThread ? activateRunning() : DispatchQueue.main.sync(execute: activateRunning)
        if activatedRunning { return true }

        // 宿主 App 没开时退回到启动软件（沿用旧版行为），受超时约束且不卡主线程
        for bid in bundleIds {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                return launchApplication(at: url, timeout: externalTimeout)
            }
        }
        for name in fallbackNames {
            let url = URL(fileURLWithPath: "/Applications/\(name).app")
            if FileManager.default.fileExists(atPath: url.path) {
                return launchApplication(at: url, timeout: externalTimeout)
            }
        }
        return false
    }
}

/// 辅助功能精确查找：仅在目标 App 自己的窗口中寻找地址 (AXURL) 以 `/c/<id>` 结尾的 AXLink 并按下。
/// 不按菜单、不做标题模糊搜索、不模拟键盘输入；临时开启的 AXManualAccessibility 在任何退出路径都恢复原值。
enum AXSidebar {
    private static let skippedRoles: Set<String> = [
        "AXMenuBar", "AXMenu", "AXMenuItem", "AXSheet", "AXPopover"
    ]

    private static func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
    }

    private static func str(_ e: AXUIElement, _ a: String) -> String {
        (attr(e, a) as? String) ?? ""
    }

    static func focusedWindowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let window = attr(app, kAXFocusedWindowAttribute),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        let focused = window as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, 0.15)
        return attr(focused, kAXTitleAttribute) as? String
    }

    private static func matchesURLSuffix(_ element: AXUIElement, suffix: String) -> Bool {
        guard let u = attr(element, kAXURLAttribute) else { return false }
        let raw = (u as? URL)?.absoluteString ?? (u as? String) ?? ""
        guard !raw.isEmpty else { return false }
        let pathOnly = raw.components(separatedBy: "?").first?.components(separatedBy: "#").first ?? ""
        return pathOnly.hasSuffix(suffix)
    }

    private static func findLink(in axApp: AXUIElement, urlSuffix: String, deadline: Date) -> AXUIElement? {
        var match: AXUIElement?
        var visited = 0
        func walk(_ e: AXUIElement, _ depth: Int) {
            if match != nil || Date() >= deadline { return }
            visited += 1
            if visited > 8000 || depth > 45 { return }
            AXUIElementSetMessagingTimeout(e, 0.5)
            let role = str(e, kAXRoleAttribute)
            if skippedRoles.contains(role) { return }
            if role == "AXLink", matchesURLSuffix(e, suffix: urlSuffix) {
                match = e
                return
            }
            for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                walk(child, depth + 1)
                if match != nil || Date() >= deadline { return }
            }
        }
        for w in (attr(axApp, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
            walk(w, 0)
            if match != nil || Date() >= deadline { break }
        }
        return match
    }

    static func pressLink(bundleId: String, urlSuffix: String, timeout: TimeInterval) -> Bool {
        guard urlSuffix.hasPrefix("/c/"),
              AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first else {
            return false
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.5)

        // 先记下 AXManualAccessibility 原值；仅在原本为 false 时临时打开，并在所有退出路径恢复原值
        let originalManual = (attr(axApp, "AXManualAccessibility") as? NSNumber)?.boolValue ?? false
        if !originalManual {
            AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        defer {
            if !originalManual {
                AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanFalse)
            }
        }

        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let link = findLink(in: axApp, urlSuffix: urlSuffix, deadline: deadline) {
                return AXUIElementPerformAction(link, kAXPressAction as CFString) == .success
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            usleep(useconds_t(min(0.15, remaining) * 1_000_000))
        } while Date() < deadline
        return false
    }
}
