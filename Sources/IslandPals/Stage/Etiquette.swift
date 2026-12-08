import AppKit
import ApplicationServices
import CoreAudio
import CoreMediaIO
import IOKit.pwr_mgt

/// 「现在出走合不合适」。每一项都是只读查询，不弹任何权限框。
///
/// 用法：出走前调一次 `Etiquette.evaluate(displayID:)`；出走过程中每 0.5 秒再调一次便宜的那几项
/// （`quickBlockers`），一旦不合适就让角色立刻收场回岛。
public enum Etiquette {

    public struct Signal: Equatable {
        public let key: String
        public let value: String
        /// 这一项是否足以否决出走。
        public let blocks: Bool
        public init(_ key: String, _ value: String, blocks: Bool) { self.key = key; self.value = value; self.blocks = blocks }
    }

    public struct Verdict: Equatable {
        public let signals: [Signal]
        public var blockers: [Signal] { signals.filter { $0.blocks } }
        public var allowed: Bool { blockers.isEmpty }
    }

    // MARK: 全屏

    /// 系统当前生效的呈现选项（公开 API，可 KVO）。最前面的 App 进了原生全屏、或自己隐藏了菜单栏 / 程序坞时会带上相应的位。
    public static func systemPresentation() -> NSApplication.PresentationOptions {
        NSApplication.shared.currentSystemPresentationOptions
    }

    /// 最前面的 App 的焦点窗口是否全屏（AXFullScreen）。需要辅助功能权限；没有权限或读不到返回 nil。
    public static func frontmostWindowFullScreenViaAX() -> Bool? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.2)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &win) == .success, let win else { return nil }
        var fs: CFTypeRef?
        // swiftlint:disable:next force_cast
        guard AXUIElementCopyAttributeValue(win as! AXUIElement, "AXFullScreen" as CFString, &fs) == .success else { return nil }
        return (fs as? Bool) ?? (fs as? NSNumber)?.boolValue
    }

    public struct CoverInfo: Equatable {
        /// 这块屏幕上是否看得到菜单栏那条窗口（layer 24，贴顶，和屏幕等宽）。
        public var menuBarVisible: Bool
        /// 把整块屏幕盖满的、layer 在 0...19 的窗口的主人（原生全屏的窗口就是这样）。
        public var fullCoverOwners: [String]
        /// 把整块屏幕盖满的、layer 很高（≥ 1000：屏保、被独占的屏幕、演示）的窗口的主人。
        public var shieldOwners: [String]
        public var looksFullScreen: Bool { (!menuBarVisible && !fullCoverOwners.isEmpty) || !shieldOwners.isEmpty }
    }

    /// 只看 CGWindowList 的几何来判断「这块屏幕现在是不是全屏状态」（纯函数，可单测；不需要任何权限）。
    /// 全屏空间里：菜单栏那条窗口不在屏上，并且有一个普通窗口把整块屏幕盖满。
    /// 全屏游戏 / 演示 / 屏保：有一个层级极高的窗口把整块屏幕盖满。
    public static func cover(windows: [WindowInfo], displayBounds d: CGRect, safeTop: CGFloat = 0,
                             ignoredPIDs: Set<pid_t> = []) -> CoverInfo {
        var menuBar = false
        var full: [String] = [], shield: [String] = []
        let passive: Set<String> = ["Dock", "Window Server", "WindowManager", "Wallpaper", "Control Center", "控制中心",
                                    "Notification Center", "通知中心", "MenuBarAgent", "SystemUIServer"]
        for w in windows {
            if ignoredPIDs.contains(w.pid) { continue }
            let b = w.bounds
            if w.layer == 24, abs(b.minY - d.minY) < 1, abs(b.width - d.width) < 2, b.height < 80, b.minX >= d.minX - 1, b.maxX <= d.maxX + 1 {
                menuBar = true
            }
            // 有开孔的屏幕上，不支持开孔的全屏窗口从开孔下沿开始
            let covers = b.minX <= d.minX + 1 && b.maxX >= d.maxX - 1 && b.maxY >= d.maxY - 1 && b.minY <= d.minY + safeTop + 1
            guard covers, w.alpha > 0.05, !passive.contains(w.owner) else { continue }
            if w.layer >= 0 && w.layer < 20 { full.append(w.owner) }
            else if w.layer >= 1000 && w.layer < 2_000_000_000 { shield.append(w.owner) }
        }
        return CoverInfo(menuBarVisible: menuBar, fullCoverOwners: full, shieldOwners: shield)
    }

    // MARK: 开会 / 录屏

    /// 正在用麦克风采集的进程（bundle id 或进程名）。macOS 14+ 的公开 CoreAudio 进程对象；不需要麦克风权限。
    /// 贵（本机约 21 ms / 次），而且系统进程会常驻报 true，所以不要直接用它当信号，用 `microphone()`。
    public static func processesCapturingAudio() -> [String]? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return nil }
        var out: [String] = []
        for id in ids {
            var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                               mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
            var running: UInt32 = 0
            var s = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &s, &running) == noErr, running != 0 else { continue }
            var pid: pid_t = 0
            var ps = UInt32(MemoryLayout<pid_t>.size)
            var pa = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            AudioObjectGetPropertyData(id, &pa, 0, nil, &ps, &pid)
            let name = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? processName(pid) ?? "pid \(pid)"
            out.append(name)
        }
        return out
    }

    /// 正在跑的输入设备数：`pure` 只有输入流（内建麦克风、USB 麦克风），`mixed` 输入输出一体（蓝牙耳机、虚拟声卡）。
    /// 设备级查询，一次约 0.05 ms，不需要权限。读不到返回 nil。
    public static func inputDevicesRunning() -> (pure: Int, mixed: Int)? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return nil }
        var pure = 0, mixed = 0
        for id in ids {
            var sa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                mScope: kAudioDevicePropertyScopeInput,
                                                mElement: kAudioObjectPropertyElementMain)
            var ss: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &sa, 0, nil, &ss) == noErr, ss > 0 else { continue }
            var ra = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            var running: UInt32 = 0
            var rs = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &ra, 0, nil, &rs, &running) == noErr, running != 0 else { continue }
            var oa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                mScope: kAudioDevicePropertyScopeOutput,
                                                mElement: kAudioObjectPropertyElementMain)
            var os: UInt32 = 0
            AudioObjectGetPropertyDataSize(id, &oa, 0, nil, &os)
            if os > 0 { mixed += 1 } else { pure += 1 }
        }
        return (pure, mixed)
    }

    /// 有没有纯输入设备正在被（任何进程）使用。
    public static func anyInputDeviceRunning() -> Bool? { inputDevicesRunning().map { $0.pure > 0 } }

    /// 这些系统进程的「正在采集」不算开会。实测本机 `com.apple.MediaRemoteUIService` 在没有任何设备运行时也报 runningInput=1。
    public static let audioSystemProcesses: Set<String> = [
        "com.apple.MediaRemoteUIService", "com.apple.controlcenter", "com.apple.corespeechd", "com.apple.assistantd",
        "com.apple.Siri", "com.apple.SiriNCService", "com.apple.audio.coreaudiod", "com.apple.CoreSpeech",
        "corespeechd", "coreaudiod", "audiomxd", "systemsoundserverd", "VoiceOver", "com.apple.VoiceOver",
        "com.apple.accessibility.heard", "heard", "com.apple.SpeechRecognitionCore.speechrecognitiond",
    ]

    public struct MicState: Equatable {
        /// nil = 判断不了
        public var inUse: Bool?
        public var how: String
    }

    /// 麦克风是不是正被某个普通 App 用着。
    /// 先问设备（0.05 ms）：没有任何输入设备在跑就直接是「没有」，绝大多数时候到此为止。
    /// 有设备在跑时再问「是哪个进程在采集」（约 20 ms），把系统自己的进程（Siri 唤醒词、听写、媒体控制）排除掉。
    public static func microphone() -> MicState {
        guard let dev = inputDevicesRunning() else {
            return MicState(inUse: nil, how: "CoreAudio 设备列表读不到")
        }
        if dev.pure == 0 && dev.mixed == 0 { return MicState(inUse: false, how: "没有输入设备在运行") }
        if let procs = processesCapturingAudio() {
            let real = procs.filter { !audioSystemProcesses.contains($0) }
            if !real.isEmpty { return MicState(inUse: true, how: "在采集：" + real.joined(separator: ",")) }
            return MicState(inUse: false, how: "有输入设备在运行（纯输入 \(dev.pure)，一体 \(dev.mixed)），但采集的只有系统进程")
        }
        // 老系统没有进程对象：纯输入设备在跑就当在用；一体设备分不清是在录还是在放
        return dev.pure > 0 ? MicState(inUse: true, how: "纯输入设备在运行") : MicState(inUse: nil, how: "只有一体设备在运行，分不清")
    }

    /// 有没有摄像头正在被使用（CoreMediaIO 公开属性；不需要摄像头权限，不会点亮摄像头）。
    public static func cameraInUse() -> Bool? {
        var addr = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                             mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                             mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let sys = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == 0 else { return nil }
        let n = Int(size) / MemoryLayout<CMIOObjectID>.size
        guard n > 0 else { return false }
        var ids = [CMIOObjectID](repeating: 0, count: n)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(sys, &addr, 0, nil, size, &used, &ids) == 0 else { return nil }
        for id in ids {
            var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                              mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                              mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var running: UInt32 = 0
            var u: UInt32 = 0
            if CMIOObjectGetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &u, &running) == 0, running != 0 {
                return true
            }
        }
        return false
    }

    /// 已知的会议 / 录屏 / 演示 App。值是给人看的名字。
    public static let meetingApps: [String: String] = [
        "com.tencent.meeting": "腾讯会议", "us.zoom.xos": "Zoom", "com.microsoft.teams2": "Teams", "com.microsoft.teams": "Teams",
        "com.apple.FaceTime": "FaceTime", "com.cisco.webexmeetingsapp": "Webex", "Cisco-Systems.Spark": "Webex",
        "com.electron.lark": "飞书", "com.bytedance.macos.feishu": "飞书", "com.alibaba.DingTalkMac": "钉钉",
        "com.tencent.WeWorkMac": "企业微信", "com.skype.skype": "Skype", "com.hnc.Discord": "Discord",
        "com.google.meet": "Google Meet", "com.tencent.voov": "VooV",
    ]
    public static let recorderApps: [String: String] = [
        "com.obsproject.obs-studio": "OBS", "com.apple.QuickTimePlayerX": "QuickTime Player",
        "com.apple.screencaptureui": "截屏工具条", "com.loom.desktop": "Loom", "pl.maketheweb.cleanshotx": "CleanShot X",
        "com.techsmith.camtasia2023": "Camtasia", "com.telestream.screenflow10": "ScreenFlow", "com.getkap.kap": "Kap",
    ]
    public static let presentationApps: [String: String] = [
        "com.apple.iWork.Keynote": "Keynote", "com.apple.Keynote": "Keynote", "com.microsoft.Powerpoint": "PowerPoint",
    ]
    /// 命令行进程名：系统自带的 `screencapture`（Cmd-Shift-5 录屏期间一直活着）。
    public static let recorderProcessNames: Set<String> = ["screencapture"]

    public struct AppPresence: Equatable {
        public var bundleID: String
        public var label: String
        public var pid: pid_t
        public var onScreenWindows: Int
        /// 这个 App 名下有没有 layer > 0 的在屏窗口（会议里的悬浮工具条、共享屏幕时的边框通常是这种）。
        public var floatingWindows: Int
    }

    public static func presence(of table: [String: String], windows: [WindowInfo]) -> [AppPresence] {
        var out: [AppPresence] = []
        for app in NSWorkspace.shared.runningApplications {
            guard let b = app.bundleIdentifier, let label = table[b] else { continue }
            let mine = windows.filter { $0.pid == app.processIdentifier && $0.alpha > 0.05 }
            out.append(AppPresence(bundleID: b, label: label, pid: app.processIdentifier,
                                   onScreenWindows: mine.filter { $0.layer == 0 }.count,
                                   floatingWindows: mine.filter { $0.layer > 0 && $0.layer < 1000 }.count))
        }
        return out
    }

    /// 正在跑的、名字在 `names` 里的进程（包含命令行进程）。libproc，公开，不需要权限。
    public static func runningProcesses(named names: Set<String>) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let bytes = proc_listallpids(&pids, Int32(MemoryLayout<pid_t>.size * pids.count))
        guard bytes > 0 else { return [] }
        var out: [pid_t] = []
        for pid in pids.prefix(Int(bytes)) where pid > 0 {
            if let n = processName(pid), names.contains(n) { out.append(pid) }
        }
        return out
    }

    public static func processName(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    /// 谁在阻止显示器休眠（放视频、演示、视频会议、游戏通常都会拿这个断言）。IOKit 公开 API，不需要权限。
    public static func displaySleepBlockers() -> [(pid: pid_t, process: String, name: String)]? {
        var dict: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&dict) == kIOReturnSuccess, let cf = dict?.takeRetainedValue() else { return nil }
        guard let d = cf as? [NSNumber: [[String: Any]]] else { return [] }
        var out: [(pid_t, String, String)] = []
        for (pidNum, list) in d {
            for a in list {
                let type = a["AssertType"] as? String ?? a["AssertionTrueType"] as? String ?? ""
                guard type == "PreventUserIdleDisplaySleep" || type == "NoDisplaySleepAssertion" else { continue }
                if let level = a["AssertLevel"] as? NSNumber, level.intValue == 0 { continue }
                let pid = pidNum.int32Value
                out.append((pid, processName(pid) ?? "pid \(pid)", a["AssertName"] as? String ?? ""))
            }
        }
        return out
    }

    // MARK: 显示器

    public static func isMirrored(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayIsInMirrorSet(id) != 0 || CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay
    }
    public static func anyDisplayMirrored() -> Bool {
        var n: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &n)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        CGGetOnlineDisplayList(n, &ids, &n)
        return ids.prefix(Int(n)).contains { isMirrored($0) }
    }
    public static func isAsleep(_ id: CGDirectDisplayID) -> Bool { CGDisplayIsAsleep(id) != 0 }

    // MARK: 会话 / 电源 / 辅助功能

    public static func screenLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }   // 拿不到会话说明不在图形会话里
        if (d["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true { return true }
        if let onConsole = d[kCGSessionOnConsoleKey as String] as? NSNumber, !onConsole.boolValue { return true }
        return false
    }
    public static func screenSaverRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSaver.Engine").isEmpty
    }
    public static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    public static var lowPower: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
    public static var thermal: ProcessInfo.ThermalState { ProcessInfo.processInfo.thermalState }

    /// 距离上一次键盘 / 鼠标输入过了多少秒（HID 空闲时间；公开，不需要权限）。
    public static func secondsSinceInput(_ type: CGEventType) -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
    }
    public static func secondsSinceAnyInput() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    // MARK: 汇总

    public struct Policy {
        /// 用户多久没碰电脑就认为「没人看」，不演（60 秒）。
        public var maxIdleSeconds: Double = 60
        /// 刚按过键盘（正在打字）就先等等。
        public var typingQuietSeconds: Double = 2.5
        /// 有人阻止显示器休眠是否否决（放视频 / 演示 / 会议）。
        public var blockOnDisplaySleepAssertion = true
        /// 自己这个进程也可能拿着断言，排除掉。
        public var ignoredPIDs: Set<pid_t> = [getpid()]
        /// 这些进程常年拿着「不让显示器休眠」的断言（防休眠小工具），不算数。
        public var assertionAllowlist: Set<String> = ["caffeinate", "Amphetamine", "KeepingYouAwake", "Lungo", "powerd"]
        public init() {}
    }

    /// 出走之前的完整检查。实测热的时候一次 2.7～7.5 ms，进程里第一次调用 80～134 ms。
    /// 放到后台队列算：在主线程读好 `systemPresentation()` 和 `mouseButtonsDown` 传进来，其余都可以在后台做。
    /// 不使用私有接口（CGSIsScreenWatcherPresent）和勿扰数据库（需要完全磁盘访问）。
    public static func evaluate(displayID: CGDirectDisplayID, displayBounds: CGRect, safeTop: CGFloat = 0,
                                windows: [WindowInfo]? = nil, policy: Policy = Policy(),
                                presentation: NSApplication.PresentationOptions? = nil,
                                mouseButtonsDown: Bool? = nil) -> Verdict {
        var s: [Signal] = []
        let wins = windows ?? WindowScanner.onScreen()

        let pres = presentation ?? systemPresentation()
        s.append(Signal("presentation.fullScreen", "\(pres.contains(.fullScreen))", blocks: pres.contains(.fullScreen)))
        let hidesBars = pres.contains(.hideMenuBar) || pres.contains(.hideDock)
        s.append(Signal("presentation.hidesMenuBarOrDock", "\(hidesBars)", blocks: hidesBars))

        if let ax = frontmostWindowFullScreenViaAX() {
            s.append(Signal("ax.frontWindowFullScreen", "\(ax)", blocks: ax))
        } else {
            s.append(Signal("ax.frontWindowFullScreen", "n/a", blocks: false))
        }

        let c = cover(windows: wins, displayBounds: displayBounds, safeTop: safeTop, ignoredPIDs: policy.ignoredPIDs)
        s.append(Signal("cg.menuBarVisible", "\(c.menuBarVisible)", blocks: false))
        s.append(Signal("cg.fullCover", c.fullCoverOwners.joined(separator: ","), blocks: !c.menuBarVisible && !c.fullCoverOwners.isEmpty))
        s.append(Signal("cg.shield", c.shieldOwners.joined(separator: ","), blocks: !c.shieldOwners.isEmpty))

        let mic = microphone()
        s.append(Signal("audio.microphoneInUse", (mic.inUse.map { "\($0)" } ?? "n/a") + "（\(mic.how)）", blocks: mic.inUse == true))
        let cam = cameraInUse()
        s.append(Signal("camera.inUse", cam.map { "\($0)" } ?? "n/a", blocks: cam == true))

        let meet = presence(of: meetingApps, windows: wins)
        // 会议 App 只是开着不算；有悬浮窗（会议工具条 / 共享边框）才算
        let meetFloating = meet.filter { $0.floatingWindows > 0 }
        s.append(Signal("apps.meeting", meet.map { "\($0.label)(win \($0.onScreenWindows), float \($0.floatingWindows))" }.joined(separator: ","),
                        blocks: !meetFloating.isEmpty))
        let rec = presence(of: recorderApps, windows: wins).filter { $0.bundleID != "com.apple.QuickTimePlayerX" || $0.floatingWindows > 0 }
        s.append(Signal("apps.recorder", rec.map { $0.label }.joined(separator: ","), blocks: !rec.isEmpty))
        let presApps = presence(of: presentationApps, windows: wins).filter { $0.onScreenWindows > 0 || $0.floatingWindows > 0 }
        s.append(Signal("apps.presentation", presApps.map { $0.label }.joined(separator: ","), blocks: !presApps.isEmpty))
        let recProc = runningProcesses(named: recorderProcessNames)
        s.append(Signal("proc.screencapture", recProc.map { "\($0)" }.joined(separator: ","), blocks: !recProc.isEmpty))

        if let blockers = displaySleepBlockers() {
            let real = blockers.filter { !policy.ignoredPIDs.contains($0.pid) && !policy.assertionAllowlist.contains($0.process) }
            s.append(Signal("power.displaySleepBlockers", real.map { "\($0.process)[\($0.name)]" }.joined(separator: ","),
                            blocks: policy.blockOnDisplaySleepAssertion && !real.isEmpty))
        }

        let mirrored = anyDisplayMirrored()
        s.append(Signal("display.mirrored", "\(mirrored)", blocks: mirrored))
        let asleep = isAsleep(displayID)
        s.append(Signal("display.asleep", "\(asleep)", blocks: asleep))
        let locked = screenLocked()
        s.append(Signal("session.locked", "\(locked)", blocks: locked))
        let saver = screenSaverRunning()
        s.append(Signal("session.screenSaver", "\(saver)", blocks: saver))
        let redMotion = reduceMotion
        s.append(Signal("a11y.reduceMotion", "\(redMotion)", blocks: redMotion))
        let lowPwr = lowPower
        s.append(Signal("power.lowPower", "\(lowPwr)", blocks: lowPwr))
        let hot = thermal == .serious || thermal == .critical
        s.append(Signal("power.thermal", "\(thermal.rawValue)", blocks: hot))

        let idle = secondsSinceAnyInput()
        s.append(Signal("input.idleSeconds", String(format: "%.1f", idle), blocks: idle > policy.maxIdleSeconds))
        let key = secondsSinceInput(.keyDown)
        s.append(Signal("input.secondsSinceKey", String(format: "%.1f", key), blocks: key < policy.typingQuietSeconds))
        let pressed = mouseButtonsDown ?? (NSEvent.pressedMouseButtons != 0)
        s.append(Signal("input.mouseButtonDown", "\(pressed)", blocks: pressed))

        return Verdict(signals: s)
    }

    /// 出走过程中每隔 0.5 秒查一次的便宜版本：只看会突然变的几项。
    public static func quickBlockers(displayID: CGDirectDisplayID,
                                     presentation: NSApplication.PresentationOptions? = nil,
                                     reduceMotionFlag: Bool? = nil) -> [String] {
        var out: [String] = []
        let pres = presentation ?? systemPresentation()
        if pres.contains(.fullScreen) { out.append("presentation.fullScreen") }
        if pres.contains(.hideMenuBar) || pres.contains(.hideDock) { out.append("presentation.hidesMenuBarOrDock") }
        if screenLocked() { out.append("session.locked") }
        if isAsleep(displayID) { out.append("display.asleep") }
        if anyDisplayMirrored() { out.append("display.mirrored") }
        if screenSaverRunning() { out.append("session.screenSaver") }
        if cameraInUse() == true { out.append("camera.inUse") }
        if microphone().inUse == true { out.append("audio.microphoneInUse") }
        if reduceMotionFlag ?? reduceMotion { out.append("a11y.reduceMotion") }
        if lowPower { out.append("power.lowPower") }
        // 出走到一半用户按了 Cmd-Shift-5 开始录屏：实测录屏期间一直有一个名叫 screencapture 的进程
        if !runningProcesses(named: recorderProcessNames).isEmpty { out.append("proc.screencapture") }
        return out
    }
}
