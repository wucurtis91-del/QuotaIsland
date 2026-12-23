import AppKit
import ApplicationServices
import os

/// 和系统灵动岛打交道的日志（只有动作和结果，不含任何内容）。看：/usr/bin/log stream --predicate 'subsystem == "IslandPals"'
let sysLog = Logger(subsystem: "IslandPals", category: "system-island")
func slog(_ s: String) { sysLog.notice("\(s, privacy: .public)") }

/// 保护提示等也会标成 AXLiveActivity。只有明确识别的「播放中」可以自动操作菜单。
struct SystemIslandActivity {
    static let mediaNames = ["Now Playing", "播放中", "正在播放", "現正播放"]
    let frame: CGRect
    let isNowPlaying: Bool

    init(frame: CGRect, subrole: String?, description: String?) {
        self.frame = frame
        isNowPlaying = subrole == "AXLiveActivity" && Self.mediaNames.contains(description ?? "")
    }
}

/// AXPress 返回成功只表示系统接收了操作。布局以实际占位为准，同一段连续占位最多尝试一次。
struct SystemIslandState {
    private(set) var occupiedFrame: CGRect?
    private(set) var hiddenCenter: CGPoint?
    private var missingSince: TimeInterval?
    private var attempted = false
    private var acceptedAt: TimeInterval?

    var confirmingHide: Bool { acceptedAt != nil }

    mutating func observe(_ activity: SystemIslandActivity?, at now: TimeInterval,
                          shouldHide: (CGRect) -> Bool, hide: () -> Bool) {
        guard let activity else {
            guard let frame = occupiedFrame else { return }
            // 菜单栏重建时偶尔漏读一帧，不能让岛跳回中间或重新打开菜单。
            let firstMiss = missingSince ?? now
            missingSince = firstMiss
            guard now - firstMiss >= 0.5 else { return }
            if let acceptedAt, firstMiss - acceptedAt <= 1.5 {
                hiddenCenter = CGPoint(x: frame.midX, y: frame.midY)
            }
            occupiedFrame = nil
            acceptedAt = nil
            attempted = false
            return
        }

        missingSince = nil
        hiddenCenter = nil
        occupiedFrame = activity.frame
        if let acceptedAt, !activity.isNowPlaying || now - acceptedAt > 1.5 {
            self.acceptedAt = nil
        }
        guard !attempted, activity.isNowPlaying, activity.frame.height <= 44,
              shouldHide(activity.frame) else { return }
        attempted = true
        if hide() { acceptedAt = now }
    }

    mutating func didRestore() { hiddenCenter = nil }
}

/// 默认仅尝试隐藏同屏的播放胶囊。其余实时活动和「并排避让」模式都只读位置。
final class SystemIslandBridge {
    /// 系统实时活动的位置（全局 CG 坐标，左上为原点）；没有就是 nil。主线程回调。
    var onActivityChange: ((CGRect?) -> Void)?
    /// 每块屏幕最左边那个菜单栏图标（全局 CG 坐标）。只在变化时回调，主线程。
    var onIconsChange: (([CGRect]) -> Void)?
    /// 辅助功能权限变了（主线程回调）。
    var onTrustChange: ((Bool) -> Void)?

    private(set) var trusted = false
    private var state = SystemIslandState()
    private var lastSeen: CGRect?
    private let queue = DispatchQueue(label: "islandpals.system-island", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var agentPid: pid_t = 0
    private var busy = false

    /// 每轮读完之后问一下：现在要不要把系统的藏起来（仅 palFirst 模式返回 true）。由岛窗口提供（主线程）。
    var shouldHide: ((CGRect) -> Bool)?

    private static let menuBarAgentID = "com.apple.MenuBarAgent"
    private static let hideTitles = ["隐藏实时活动", "Hide Live Activity"]
    private static let settingsPrefixes = ["菜单栏设置", "Menu Bar Settings"]

    // MARK: 开始

    func start(promptForPermission: Bool) {
        let asked = UserDefaults.standard.bool(forKey: "askedAccessibility")
        let prompt = promptForPermission && !asked
        if prompt { UserDefaults.standard.set(true, forKey: "askedAccessibility") }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        trusted = AXIsProcessTrustedWithOptions(opts)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.3, repeating: 0.25, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.poll() }
        t.resume()
        timer = t
    }

    func recheckPermission() { trusted = AXIsProcessTrusted() }

    /// 切换桌面 / 屏幕后立即重查一次系统灵动岛位置。
    func forceReprobe() {
        queue.async { [weak self] in self?.poll(forced: true) }
    }

    // MARK: 轮询

    private var lastTrust: Bool?
    private var tick = 0
    /// 我们的岛出来时每 0.25 秒看一次，收着时每 1 秒。由岛窗口设置。
    var fast = false
    private var lastIcons: [CGRect]?
    private var iconsReadAt: TimeInterval = 0

    private func poll(forced: Bool = false) {
        guard !busy else { return }
        tick += 1
        if !forced && !fast && !state.confirmingHide && tick % 4 != 0 { return }
        if !trusted { trusted = AXIsProcessTrusted() }
        if trusted != lastTrust {
            lastTrust = trusted
            let t = trusted
            DispatchQueue.main.async { self.onTrustChange?(t) }
        }
        if !trusted { publish(nil); return }

        let current = currentActivity()
        state.observe(current?.activity, at: ProcessInfo.processInfo.systemUptime, shouldHide: { frame in
            DispatchQueue.main.sync { self.shouldHide?(frame) ?? false }
        }, hide: {
            guard let current else { return false }
            let accepted = self.hide(current.element)
            slog(accepted ? "已请求隐藏播放胶囊，等待确认" : "无法隐藏播放胶囊，保持并排")
            return accepted
        })
        publish(state.occupiedFrame)
        refreshIcons(forced: forced)
    }

    /// 图标很少变，岛亮着时两秒量一次，切换桌面或应用时马上量。岛收着时沿用上次的结果。
    private func refreshIcons(forced: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard lastIcons == nil || (fast && (forced || now - iconsReadAt >= 2)) else { return }
        iconsReadAt = now
        guard let icons = leadingIcons(), icons != lastIcons else { return }
        lastIcons = icons
        slog("菜单栏图标从 \(icons.map { "\(Int($0.minX))" }.joined(separator: " / ")) 开始")
        DispatchQueue.main.async { self.onIconsChange?(icons) }
    }

    /// 占位项动过之后，等系统重排完（连着两次读到一样）再报。主线程回调；读不到给空数组。
    func measureIcons(previous: [CGRect]? = nil, tries: Int = 6, _ done: @escaping ([CGRect]) -> Void) {
        queue.asyncAfter(deadline: .now() + (previous == nil ? 0.35 : 0.15)) { [weak self] in
            guard let self else { return }
            let icons = (self.trusted ? self.leadingIcons() : nil) ?? []
            if icons != previous, tries > 1 { return self.measureIcons(previous: icons, tries: tries - 1, done) }
            if !icons.isEmpty { self.lastIcons = icons }
            DispatchQueue.main.async { done(icons) }
        }
    }

    private func publish(_ r: CGRect?) {
        guard r != lastSeen else { return }
        lastSeen = r
        DispatchQueue.main.async { self.onActivityChange?(r) }
    }

    // MARK: 读

    private func agentApp() -> AXUIElement? {
        if agentPid == 0 || kill(agentPid, 0) != 0 {
            agentPid = NSRunningApplication.runningApplications(withBundleIdentifier: Self.menuBarAgentID).first?.processIdentifier ?? 0
        }
        guard agentPid != 0 else { return nil }
        let app = AXUIElementCreateApplication(agentPid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        return app
    }

    private func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
    }

    private func frame(_ e: AXUIElement) -> CGRect? {
        var p = CGPoint.zero, s = CGSize.zero
        guard let pv = attr(e, kAXPositionAttribute), let sv = attr(e, kAXSizeAttribute) else { return nil }
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    /// 系统灵动岛里正在显示的实时活动（藏起来后只剩开孔大小的占位，不算）。
    private func currentActivity() -> (element: AXUIElement, activity: SystemIslandActivity)? {
        guard let app = agentApp(),
              let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement],
              let hud = windows.first(where: { (attr($0, kAXIdentifierAttribute) as? String) == "ax-center-hud-window" }),
              let kids = attr(hud, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for k in kids where (attr(k, kAXRoleAttribute) as? String) == "AXMenuBarItem" {
            guard let f = frame(k), f.width > 0 else { continue }
            let subrole = attr(k, kAXSubroleAttribute) as? String
            guard subrole == "AXLiveActivity" || f.width >= 76 else { continue }
            return (k, SystemIslandActivity(frame: f, subrole: subrole,
                                            description: attr(k, kAXDescriptionAttribute) as? String))
        }
        return nil
    }

    /// 点开后箭头的标识会多一个 -expanded 后缀，图标临时排到开孔左边，仍以箭头为准。
    static func isOverflowArrow(_ id: String?) -> Bool { id?.hasPrefix("menu-bar-overflow-indicator") == true }

    /// 藏进「«」里的图标仍报告位置，叠在箭头后面，所以有箭头时以箭头为准。
    static func leadingIcon(_ items: [(frame: CGRect, isOverflow: Bool)]) -> CGRect? {
        let shown = items.filter { $0.frame.width > 0 && $0.frame.height > 0 }
        return shown.first(where: \.isOverflow)?.frame ?? shown.map(\.frame).min { $0.minX < $1.minX }
    }

    /// 只读每块屏幕菜单栏右侧图标的位置，不读名字，也不碰菜单。读不到时返回 nil，沿用上次的结果。
    private func leadingIcons() -> [CGRect]? {
        guard let app = agentApp(), let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        // 每个桌面各有一份同样位置的菜单栏窗口，同一位置只读一份。
        var bars: [(frame: CGRect, window: AXUIElement)] = []
        for w in windows where (attr(w, kAXSubroleAttribute) as? String) == (kAXDialogSubrole as String) {
            guard let f = frame(w), f.height > 0, f.height <= 60, !bars.contains(where: { $0.frame == f }) else { continue }
            bars.append((f, w))
        }
        let icons = bars.compactMap { bar -> CGRect? in
            let kids = (attr(bar.window, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            return Self.leadingIcon(kids.compactMap { k in
                frame(k).map { ($0, Self.isOverflowArrow(attr(k, kAXIdentifierAttribute) as? String)) }
            })
        }
        return icons.isEmpty ? nil : icons
    }

    // MARK: 藏

    private func hide(_ la: AXUIElement) -> Bool {
        guard AXUIElementPerformAction(la, "AXShowMenu" as CFString) == .success else { return false }
        for _ in 0..<60 {
            if let menu = (attr(la, kAXChildrenAttribute) as? [AXUIElement])?
                .first(where: { (attr($0, kAXRoleAttribute) as? String) == "AXMenu" }) {
                let items = (attr(menu, kAXChildrenAttribute) as? [AXUIElement]) ?? []
                let titles = items.map { (attr($0, kAXTitleAttribute) as? String) ?? "" }
                let ours = titles.contains { t in Self.settingsPrefixes.contains { t.hasPrefix($0) } }
                if ours, let i = titles.firstIndex(where: { Self.hideTitles.contains($0) }) {
                    return AXUIElementPerformAction(items[i], "AXPress" as CFString) == .success
                }
                AXUIElementPerformAction(menu, "AXCancel" as CFString)
                return false
            }
            usleep(5_000)
        }
        return false
    }

    // MARK: 放回来

    static func restoreItem(in titles: [String], mediaOnly: Bool) -> Int? {
        guard titles.contains(where: { t in settingsPrefixes.contains { t.hasPrefix($0) } }) else { return nil }
        let quotes = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "“”「」\""))
        return titles.firstIndex { title in
            guard let prefix = ["显示", "Show "].first(where: { title.hasPrefix($0) }) else { return false }
            let name = title.dropFirst(prefix.count).trimmingCharacters(in: quotes)
            return !name.isEmpty && (!mediaOnly || SystemIslandActivity.mediaNames.contains(name))
        }
    }

    func restore(cutout: CGPoint, onlyIfWeHid: Bool = false) {
        guard trusted else { return }
        queue.async { [weak self] in
            guard let self else { return }
            guard self.state.occupiedFrame == nil, self.state.hiddenCenter != nil || !onlyIfWeHid,
                  self.currentActivity() == nil else {
                slog("放回：系统的活动亮着或不是我们藏的，不点"); return
            }
            let cutout = self.state.hiddenCenter ?? cutout
            self.busy = true
            defer { self.busy = false }
            let sys = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(sys, 0.3)
            guard self.pid(at: cutout, sys) == self.agentPid, self.agentPid != 0 else {
                slog("放回：开孔下面不是系统灵动岛，不点"); return
            }
            let old = CGEvent(source: nil)?.location ?? cutout
            let src = CGEventSource(stateID: .hidSystemState)
            CGEvent(mouseEventSource: src, mouseType: .rightMouseDown, mouseCursorPosition: cutout, mouseButton: .right)?.post(tap: .cghidEventTap)
            CGEvent(mouseEventSource: src, mouseType: .rightMouseUp, mouseCursorPosition: cutout, mouseButton: .right)?.post(tap: .cghidEventTap)
            var done = false
            for _ in 0..<40 where !done {
                usleep(8_000)
                for dy in stride(from: 30.0, through: 90.0, by: 6.0) {
                    let p = CGPoint(x: cutout.x + 24, y: cutout.y + dy)
                    var el: AXUIElement?
                    guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let e = el else { continue }
                    var epid: pid_t = 0
                    AXUIElementGetPid(e, &epid)
                    guard epid == self.agentPid, (self.attr(e, kAXRoleAttribute) as? String) == "AXMenuItem",
                          let parentObj = self.attr(e, kAXParentAttribute) else { continue }
                    let menu = parentObj as! AXUIElement
                    guard (self.attr(menu, kAXRoleAttribute) as? String) == "AXMenu" else { continue }
                    let items = (self.attr(menu, kAXChildrenAttribute) as? [AXUIElement]) ?? []
                    let titles = items.map { (self.attr($0, kAXTitleAttribute) as? String) ?? "" }
                    if let i = Self.restoreItem(in: titles, mediaOnly: self.state.hiddenCenter != nil) {
                        if AXUIElementPerformAction(items[i], "AXPress" as CFString) == .success {
                            self.state.didRestore()
                        } else {
                            AXUIElementPerformAction(menu, "AXCancel" as CFString)
                        }
                    } else {
                        slog("放回：菜单里没有「显示…」")
                        AXUIElementPerformAction(menu, "AXCancel" as CFString)
                    }
                    done = true
                    break
                }
            }
            // 模拟右击后只在指针仍停在开孔时归位，避免把已经移走的鼠标拉回来。
            if let p = CGEvent(source: nil)?.location, hypot(p.x - cutout.x, p.y - cutout.y) < 2 {
                CGWarpMouseCursorPosition(old)
            }
            slog("放回：\(done ? "按到了" : "没等到菜单")")
        }
    }

    private func pid(at p: CGPoint, _ sys: AXUIElement) -> pid_t {
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let e = el else { return 0 }
        var pid: pid_t = 0
        AXUIElementGetPid(e, &pid)
        if agentPid == 0 { _ = agentApp() }
        return pid
    }
}
