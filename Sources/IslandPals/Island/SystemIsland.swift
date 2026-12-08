import AppKit
import ApplicationServices
import os

/// 和系统灵动岛打交道的日志（只有动作和结果，不含任何内容）。看：/usr/bin/log stream --predicate 'subsystem == "IslandPals"'
let sysLog = Logger(subsystem: "IslandPals", category: "system-island")
func slog(_ s: String) { sysLog.notice("\(s, privacy: .public)") }

/// 和系统灵动岛打交道（只在灵动岛样式下用）。
///
/// 系统灵动岛由 MenuBarAgent 画在一个特殊的叠加层上，任何普通窗口都盖不住它。
/// - 默认「智能避让 (smartDodge)」模式：绝不抢位、不弹右键菜单、不闪鼠标，只要检测到系统音乐/实时活动，立刻回传它的位置让我们的胶囊平滑并排到左侧。
/// - 可选「小伙伴优先 (palFirst)」模式：尝试通过辅助功能请它隐藏实时活动；若没立刻隐藏，立刻回传位置避让，彻底消除重叠。
final class SystemIslandBridge {
    /// 系统实时活动的位置（全局 CG 坐标，左上为原点）；没有就是 nil。主线程回调。
    var onActivityChange: ((CGRect?) -> Void)?
    /// 辅助功能权限变了（主线程回调）。
    var onTrustChange: ((Bool) -> Void)?

    private(set) var trusted = false
    private(set) var hiddenByUs = false
    private var lastHide = Date.distantPast
    private var lastAttempt = Date.distantPast
    private var failures = 0
    private var lastSeen: CGRect?
    private let queue = DispatchQueue(label: "islandpals.system-island", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var agentPid: pid_t = 0
    private var busy = false

    /// 每轮读完之后问一下：现在要不要把系统的藏起来（仅 palFirst 模式返回 true）。由岛窗口提供（主线程）。
    var shouldHide: (() -> Bool)?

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

    private func poll(forced: Bool = false) {
        guard !busy else { return }
        tick += 1
        if !forced && !fast && tick % 4 != 0 { return }
        if !trusted { trusted = AXIsProcessTrusted() }
        if trusted != lastTrust {
            lastTrust = trusted
            let t = trusted
            DispatchQueue.main.async { self.onTrustChange?(t) }
        }
        if !trusted { publish(nil); return }

        guard let la = currentActivity() else {
            failures = 0
            publish(nil)
            return
        }

        // 先判断是否需要尝试隐藏（仅 palFirst 模式会返回 true）
        var wantHide = false
        if la.frame.height <= 44 {
            DispatchQueue.main.sync { wantHide = self.shouldHide?() ?? false }
        }

        if wantHide {
            let now = Date()
            // 刚成功请系统声音胶囊让开的 1.0 秒内，它正在缩回去：不要把我们的岛往左挤，直接保持居中即可
            if hiddenByUs && now.timeIntervalSince(lastHide) < 1.0 {
                publish(nil)
                return
            }
            let gap: TimeInterval = failures >= 3 ? 5 : 0.35
            if now.timeIntervalSince(lastHide) > 1.8, now.timeIntervalSince(lastAttempt) > gap {
                lastAttempt = now
                let ok = hide(la.element)
                slog("藏：\(ok ? "成功" : "失败") 第 \(failures + 1) 次")
                if ok {
                    lastHide = now
                    hiddenByUs = true
                    failures = 0
                    publish(nil)
                    return
                }
                failures += 1
            }
            // 前两次重试刚冒头时（< 0.7s）先不乱跳；实在藏不住再立刻上报位置避让，保证绝不叠字
            if failures < 2 && now.timeIntervalSince(lastHide) > 1.8 {
                return
            }
        } else {
            failures = 0
        }

        // 零重叠兜底：没隐藏掉时，立刻上报真实位置让我们的岛无缝滑到左侧并排
        hiddenByUs = false
        publish(la.frame)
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
    private func currentActivity() -> (element: AXUIElement, frame: CGRect)? {
        guard let app = agentApp(),
              let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement],
              let hud = windows.first(where: { (attr($0, kAXIdentifierAttribute) as? String) == "ax-center-hud-window" }),
              let kids = attr(hud, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for k in kids where (attr(k, kAXRoleAttribute) as? String) == "AXMenuBarItem" {
            guard let f = frame(k), f.width > 0 else { continue }
            if (attr(k, kAXSubroleAttribute) as? String) == "AXLiveActivity" || f.width >= 76 { return (k, f) }
        }
        return nil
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

    func restore(cutout: CGPoint, onlyIfWeHid: Bool = false) {
        guard trusted else { return }
        queue.async { [weak self] in
            guard let self else { return }
            guard self.hiddenByUs || (!onlyIfWeHid && self.lastSeen == nil) else {
                slog("放回：系统的活动亮着或不是我们藏的，不点"); return
            }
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
                    let ours = titles.contains { t in Self.settingsPrefixes.contains { t.hasPrefix($0) } }
                    if ours, let i = titles.firstIndex(where: { ($0.hasPrefix("显示") && $0.count > 2) || $0.hasPrefix("Show ") }) {
                        AXUIElementPerformAction(items[i], "AXPress" as CFString)
                        self.hiddenByUs = false
                    } else {
                        slog("放回：菜单里没有「显示…」")
                        AXUIElementPerformAction(menu, "AXCancel" as CFString)
                    }
                    done = true
                    break
                }
            }
            CGWarpMouseCursorPosition(old)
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
