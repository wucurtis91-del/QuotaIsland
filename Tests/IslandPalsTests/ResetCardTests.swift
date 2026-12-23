import XCTest
import SwiftUI
@testable import IslandPals

final class ResetCardTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "reset-card-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    /// 每次 redeem 都记下编号，结果按 outcomes 依次给。
    private func center(_ outcomes: [ResetCardOutcome]) -> (ResetCardCenter, () -> [String]) {
        let c = ResetCardCenter(defaults: defaults)
        var keys = [String](), left = outcomes
        c.redeem = { _, key, done in keys.append(key); done(left.isEmpty ? .failed : left.removeFirst()) }
        return (c, { keys })
    }
    private let one: [AgentKind: ResetCard] = [.codex: ResetCard(count: 1, expiresAt: nil)]

    func testAutomaticUseRunsOnceThenTurnsItselfOff() {
        let (c, keys) = center([.reset, .reset])
        var told = [ResetCardUse]()
        c.notify = { _, use in told.append(use) }
        c.quotasUpdated(exhausted: [.codex], cards: one, now: t0)
        XCTAssertTrue(keys().isEmpty, "开关没开就不动")
        c.setArmed(true, for: .codex)
        c.quotasUpdated(exhausted: [], cards: one, now: t0)
        XCTAssertTrue(keys().isEmpty, "没用完就不动")
        for i in 0..<5 { c.quotasUpdated(exhausted: [.codex], cards: one, now: t0.addingTimeInterval(Double(i) * 60)) }
        XCTAssertEqual(keys().count, 1)
        XCTAssertFalse(c.armed.contains(.codex))
        XCTAssertEqual(told.map(\.outcome), [.reset])
        let reopened = ResetCardCenter(defaults: defaults)
        XCTAssertTrue(reopened.armed.isEmpty)
        XCTAssertEqual(reopened.lastUse[.codex]?.outcome, .reset)
    }

    func testSwitchSurvivesRelaunchAndSkipsWhenNoCardOrAgentHidden() {
        let (c, keys) = center([.reset])
        c.setArmed(true, for: .codex)
        c.quotasUpdated(exhausted: [.codex], cards: [.codex: ResetCard(count: 0, expiresAt: nil)], now: t0)
        c.isEnabled = { _ in false }
        c.quotasUpdated(exhausted: [.codex], cards: one, now: t0)
        XCTAssertTrue(keys().isEmpty)
        XCTAssertEqual(ResetCardCenter(defaults: defaults).armed, [.codex])
        c.setArmed(true, for: .antigravity)
        XCTAssertFalse(c.armed.contains(.antigravity))
    }

    func testUnconfirmedRetriesReuseTheSameRequestAndBackOff() {
        let (c, keys) = center([.unconfirmed, .unconfirmed, .reset])
        c.setArmed(true, for: .codex)
        let now = Date()
        c.quotasUpdated(exhausted: [.codex], cards: one, now: now)
        c.quotasUpdated(exhausted: [.codex], cards: one, now: now.addingTimeInterval(60))
        XCTAssertEqual(keys().count, 1, "5 分钟内不再试")
        c.quotasUpdated(exhausted: [.codex], cards: one, now: now.addingTimeInterval(400))
        c.quotasUpdated(exhausted: [.codex], cards: one, now: now.addingTimeInterval(1300))
        XCTAssertEqual(keys().count, 3)
        XCTAssertEqual(Set(keys()).count, 1, "没答复时一直用同一个编号")
        XCTAssertFalse(c.armed.contains(.codex))
        c.use(.codex, now: now.addingTimeInterval(1400))
        XCTAssertEqual(Set(keys()).count, 2, "有了结果之后换新编号")
    }

    func testQuotaComingBackAfterUnconfirmedCountsAsTheOneUse() {
        let (c, keys) = center([.unconfirmed, .reset])
        c.setArmed(true, for: .codex)
        c.quotasUpdated(exhausted: [.codex], cards: one, now: Date())
        c.quotasUpdated(exhausted: [], recovered: [.codex: Date().addingTimeInterval(-60)], cards: one, now: Date())
        XCTAssertTrue(c.armed.contains(.codex), "使用之前的旧读数不算")
        c.quotasUpdated(exhausted: [], recovered: [.codex: Date().addingTimeInterval(30)], cards: one, now: Date().addingTimeInterval(30))
        XCTAssertFalse(c.armed.contains(.codex))
        XCTAssertEqual(c.lastUse[.codex]?.outcome, .reset)
        XCTAssertEqual(keys().count, 1)
    }

    func testClaudeOnlyOpensTheOfficialPage() {
        let (c, keys) = center([.reset])
        var opened = [(URL, Bool)]()
        c.openPage = { opened.append(($0, $1)) }
        c.use(.claude, now: t0)
        XCTAssertEqual(opened.last?.1, true)
        c.setArmed(true, for: .claude)
        for _ in 0..<3 { c.quotasUpdated(exhausted: [.claude], cards: [:], now: t0) }
        XCTAssertEqual(opened.count, 2)
        XCTAssertEqual(opened.last?.0.absoluteString, "https://claude.ai/settings/usage")
        XCTAssertEqual(opened.last?.1, false, "自动打开时不抢当前窗口")
        XCTAssertTrue(keys().isEmpty)
        XCTAssertFalse(c.armed.contains(.claude))
    }

    func testButtonOnlyWorksWhenACardIsKnown() {
        func text(_ a: AgentKind, _ n: Int?) -> ResetCardText {
            ResetCardText(agent: a, card: n.map { ResetCard(count: $0, expiresAt: nil) }, use: nil)
        }
        XCTAssertFalse(text(.codex, nil).canUse)
        XCTAssertFalse(text(.codex, 0).canUse)
        XCTAssertTrue(text(.codex, 1).canUse)
        XCTAssertTrue(text(.claude, nil).canUse)
    }

    /// 设了 RESET_CARD_SHOTS=文件夹 时把卡片的几种样子画成图，平时跳过。
    @MainActor
    func testRenderShots() throws {
        guard let dir = ProcessInfo.processInfo.environment["RESET_CARD_SHOTS"] else { throw XCTSkip("no output folder") }
        let hub = MonitorHub(), c = ResetCardCenter(defaults: defaults)
        func quota(_ a: AgentKind, _ left: Double) -> [AgentQuota] {
            [AgentQuota(agent: a, window: "每周", remainingPercent: left, resetsAt: Date().addingTimeInterval(400_000), source: "x", fetchedAt: Date())]
        }
        hub.resetCards = [.codex: ResetCard(count: 1, expiresAt: Date().addingTimeInterval(200_000))]
        c.setArmed(true, for: .codex)
        let none = MonitorHub(); none.resetCards = [.codex: ResetCard(count: 0, expiresAt: nil)]
        let view = VStack(spacing: 10) {
            ResetCardView(agent: .claude, quotas: quota(.claude, 12), monitor: hub, center: c)
            ResetCardView(agent: .codex, quotas: quota(.codex, 42), monitor: hub, center: c)
            ResetCardView(agent: .codex, quotas: quota(.codex, 42), monitor: none, center: ResetCardCenter(defaults: UserDefaults(suiteName: suite + "-b")!))
        }
        .padding(10).frame(width: 440).background(Color(white: 0.11)).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(CGPoint(x: -5100, y: -5100))
        window.orderBack(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir).appendingPathComponent("cards.png"))
    }

    /// 自动打开页面时浏览器会自己跳到最前面，要把原来的 App 还回来；用户自己切过去的不动。
    func testQuietOpenGivesTheFrontBack() {
        func give(_ app: String?, previous: String? = "wechat", open: TimeInterval = 0.2, click: TimeInterval = 10, cmd: Bool = false) -> Bool {
            QuietPageOpener.shouldGiveBack(activated: app, browser: "chrome", previous: previous,
                                           sinceOpen: open, sinceClick: click, commandDown: cmd)
        }
        XCTAssertTrue(give("chrome"))
        XCTAssertFalse(give("finder"))
        XCTAssertFalse(give(nil))
        XCTAssertFalse(give("chrome", previous: "chrome"), "本来就在用浏览器")
        XCTAssertFalse(give("chrome", previous: nil))
        XCTAssertFalse(give("chrome", open: 2, click: 0.1), "用户自己点过去的")
        XCTAssertFalse(give("chrome", cmd: true), "⌘Tab 切过去的")
        XCTAssertFalse(give("chrome", open: 9), "过了观察时间")
    }
}
