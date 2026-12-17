import AppKit
import XCTest
@testable import IslandPals

final class SystemIslandTests: XCTestCase {
    private let hud = CGRect(x: -815.5, y: 6, width: 119.5, height: 34)

    func testTypingOrDraggingDefersAutomaticMenus() {
        XCTAssertFalse(IslandWindowController.canUseSystemMenu(keyIdle: 0.08, buttons: 0))
        XCTAssertFalse(IslandWindowController.canUseSystemMenu(keyIdle: 1.2, buttons: 0))
        XCTAssertFalse(IslandWindowController.canUseSystemMenu(keyIdle: 10, buttons: 1))
        XCTAssertTrue(IslandWindowController.canUseSystemMenu(keyIdle: 3, buttons: 0))
    }

    func testRestoringMediaCannotSelectAnUnrelatedHiddenIndicator() {
        XCTAssertEqual(SystemIslandBridge.restoreItem(in: ["显示其他活动", "显示“播放中”", "菜单栏设置…"],
                                                     mediaOnly: true), 1)
        XCTAssertEqual(SystemIslandBridge.restoreItem(in: ["Show Now Playing", "Menu Bar Settings…"],
                                                     mediaOnly: true), 0)
        XCTAssertNil(SystemIslandBridge.restoreItem(in: ["显示其他活动", "菜单栏设置…"], mediaOnly: true))
        XCTAssertNil(SystemIslandBridge.restoreItem(in: ["Show Now Playing", "Show All"], mediaOnly: false))
        XCTAssertEqual(SystemIslandBridge.restoreItem(in: ["显示其他活动", "菜单栏设置…"], mediaOnly: false), 0)
    }

    @MainActor
    func testStationaryHUDOnlyOccupiesItsOwnDisplayWhenIslandMoves() throws {
        _ = NSApplication.shared
        let model = IslandModel()
        let island = IslandWindowController(store: SessionStore(), model: model)
        let height = try XCTUnwrap(NSScreen.screens.first?.frame.height)
        let primary = CGRect(x: 0, y: 0, width: 1920, height: height)
        let laptop = CGRect(x: -1512, y: height - 993, width: 1512, height: 993)
        func move(to frame: CGRect) {
            let cutout = CGRect(x: frame.width / 2 - 24, y: 0, width: 48, height: 40)
            model.geo = ScreenGeometry(screenFrame: frame, visibleFrame: frame, cutout: cutout,
                                       hasCutout: frame == laptop, style: .island)
            island.reposition()
        }

        move(to: primary)
        let report = try XCTUnwrap(island.system.onActivityChange)
        report(hud)
        XCTAssertNil(model.systemActivity, "The built-in HUD must not displace an external island")
        model.peek = true
        let canHide = try XCTUnwrap(island.system.shouldHide)
        XCTAssertFalse(canHide(hud), "A panel on a different display never needs a menu")
        // The bridge only reports changed frames. Moving the panel must reproject the same HUD.
        move(to: laptop)
        XCTAssertEqual(model.systemActivity, CGRect(x: 500.5, y: 6, width: 119.5, height: 34))
        move(to: primary)
        XCTAssertNil(model.systemActivity)
        move(to: CGRect(x: -1512, y: height - 2073, width: 1512, height: 1080))
        XCTAssertNil(model.systemActivity, "Vertically stacked displays can share the same x coordinate")
    }

    @MainActor
    func testSwipeDoesNotReserveSpaceForAMissingCutoutOnAnotherDisplay() throws {
        let model = IslandModel()
        let store = SessionStore()
        let monitor = MonitorHub()
        model.presented = true
        model.systemFirst = true
        model.systemFirstSince = Date()
        model.systemVisible = true
        model.geo.style = .island
        model.geo.hasCutout = false
        let external = try XCTUnwrap(model.expandedLayout(store: store, monitor: monitor))
        XCTAssertFalse(external.detachedBelowSystem)
        XCTAssertEqual(external.rect.midX, IslandLayout.windowSize.width / 2)
        model.geo.hasCutout = true
        let builtIn = try XCTUnwrap(model.expandedLayout(store: store, monitor: monitor))
        XCTAssertTrue(builtIn.detachedBelowSystem)
    }

    private func activity(_ description: String?, role: String? = "AXLiveActivity",
                          height: CGFloat = 34) -> SystemIslandActivity {
        var frame = hud
        frame.size.height = height
        return SystemIslandActivity(frame: frame, subrole: role, description: description)
    }

    func testProtectionAndUnknownIndicatorsNeverOpenAMenu() {
        for item in [activity("系统与App保护覆盖"), activity("Background activity"),
                     activity(nil), activity("Now Playing", role: nil),
                     activity("Now Playing", height: 92)] {
            var state = SystemIslandState()
            var attempts = 0
            for tick in 0...120 {
                state.observe(item, at: Double(tick) / 4, shouldHide: { _ in true }) {
                    attempts += 1
                    return true
                }
            }
            XCTAssertEqual(attempts, 0)
            XCTAssertEqual(state.occupiedFrame, item.frame)
            XCTAssertNil(state.hiddenCenter)
        }
    }

    func testPersistentMediaStaysDockedEvenIfMenuReportsSuccess() {
        for accepted in [true, false] {
            var state = SystemIslandState()
            var attempts = 0
            var frames: [CGRect?] = []
            for tick in 0...120 {
                // Repeated probes, pointer changes and a single missing AX sample.
                let item = tick == 12 ? nil : activity("Now Playing")
                state.observe(item, at: Double(tick) / 4, shouldHide: { _ in tick % 3 != 1 }) {
                    attempts += 1
                    return accepted
                }
                frames.append(state.occupiedFrame)
            }
            XCTAssertEqual(attempts, 1)
            XCTAssertTrue(frames.allSatisfy { $0 == hud })
            XCTAssertNil(state.hiddenCenter)
        }
    }

    func testMediaIsRestorableOnlyAfterDisappearanceAndNextSessionCanHide() {
        var state = SystemIslandState()
        var attempts = 0
        let media = activity("播放中")
        func poll(_ item: SystemIslandActivity?, at time: TimeInterval, allowed: Bool = true) {
            state.observe(item, at: time, shouldHide: { _ in allowed }) {
                attempts += 1
                return true
            }
        }
        poll(media, at: 0, allowed: false)
        XCTAssertEqual(attempts, 0)
        XCTAssertEqual(state.occupiedFrame, hud)
        poll(media, at: 2)
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(state.hiddenCenter)
        poll(nil, at: 2.25)
        XCTAssertEqual(state.occupiedFrame, hud)
        poll(nil, at: 2.75)
        XCTAssertNil(state.occupiedFrame)
        XCTAssertEqual(state.hiddenCenter, CGPoint(x: -755.75, y: 23))
        poll(activity("正在播放"), at: 12)
        XCTAssertNil(state.hiddenCenter)
        XCTAssertEqual(attempts, 2)
    }

    func testLateOrUnrelatedDisappearanceDoesNotTriggerARightClick() {
        for next in [activity("Now Playing"), activity("系统与App保护覆盖")] {
            var state = SystemIslandState()
            state.observe(activity("Now Playing"), at: 0, shouldHide: { _ in true }) { true }
            let time: TimeInterval = next.isNowPlaying ? 10 : 0.25
            state.observe(next, at: time, shouldHide: { _ in true }) { true }
            state.observe(nil, at: time + 0.25, shouldHide: { _ in false }) { false }
            state.observe(nil, at: time + 1, shouldHide: { _ in false }) { false }
            XCTAssertNil(state.occupiedFrame)
            XCTAssertNil(state.hiddenCenter)
        }
    }
}
