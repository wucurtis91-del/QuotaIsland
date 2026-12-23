import AppKit

/// 不打断用户地打开一个网页：等他停手再开，浏览器跳到最前面时马上把原来的 App 还回来。
/// Chrome 收到链接会自己跳到最前面，NSWorkspace 的 activates = false 拦不住（2026-12-23 实测约 0.2 秒后抢到），只能还回去。
final class QuietPageOpener {
    static let shared = QuietPageOpener()

    /// 停手多久算「没在打字」；最多等多久，到点照开。
    static let pause: TimeInterval = 3
    static let longestWait: TimeInterval = 30
    /// 打开后这段时间内浏览器跳出来都算是它自己跳的（没开着的浏览器启动要几秒）。
    static let watch: TimeInterval = 8

    private var observer: NSObjectProtocol?
    private var givenBack = 0

    func open(_ url: URL) { waitThenOpen(url, until: Date().addingTimeInterval(Self.longestWait)) }

    /// 浏览器跳到最前面时，要不要把原来的 App 还回来。用户自己点过鼠标或正按着 ⌘（⌘Tab）就是他自己切的，不动。
    static func shouldGiveBack(activated: String?, browser: String?, previous: String?,
                               sinceOpen: TimeInterval, sinceClick: TimeInterval, commandDown: Bool) -> Bool {
        guard let activated, activated == browser, let previous, previous != browser else { return false }
        return sinceOpen <= watch && sinceClick > sinceOpen && !commandDown
    }

    private func waitThenOpen(_ url: URL, until deadline: Date) {
        let busy = Self.ago(.keyDown) < Self.pause || NSEvent.pressedMouseButtons != 0
        guard busy, Date() < deadline else { return openNow(url) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.waitThenOpen(url, until: deadline) }
    }

    private func openNow(_ url: URL) {
        let previous = NSWorkspace.shared.frontmostApplication
        let browser = NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
        let openedAt = Date()
        stopWatching()
        givenBack = 0
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let previous, self.givenBack < 2 else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard Self.shouldGiveBack(activated: app?.bundleIdentifier, browser: browser, previous: previous.bundleIdentifier,
                                      sinceOpen: Date().timeIntervalSince(openedAt), sinceClick: Self.ago(.leftMouseDown),
                                      commandDown: CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand))
            else { return }
            self.givenBack += 1
            self.giveBack(to: previous)
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.open(url, configuration: config)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.watch) { [weak self] in self?.stopWatching() }
    }

    /// 先直接请它回到前面；系统没答应（后台 App 发起的切换会被忽略）就经由 LaunchServices 再请一次。
    private func giveBack(to app: NSRunningApplication) {
        guard !app.isTerminated else { return }
        app.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier,
                  let url = app.bundleURL else { return }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func stopWatching() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }

    private static func ago(_ type: CGEventType) -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
    }
}
