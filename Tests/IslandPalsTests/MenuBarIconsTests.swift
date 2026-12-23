import AppKit
import XCTest
@testable import IslandPals

/// 胶囊和小圆泡不能盖住菜单栏右侧的图标。
final class MenuBarIconsTests: XCTestCase {
    // 14 寸 PROLED 内屏实测：开孔 726.5–785.5，面板左边缘在 196，所以面板内坐标要减 196。
    private let panelMinX: CGFloat = 196
    private var geo: ScreenGeometry {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 993)
        return ScreenGeometry(screenFrame: screen, visibleFrame: screen,
                              cutout: CGRect(x: 726.5, y: 0, width: 59, height: 40), hasCutout: true, style: .island)
    }

    private func compact(_ geo: ScreenGeometry, sessions: Int = 2, icons: CGFloat?, system: CGRect? = nil,
                         peek: Bool = false) -> IslandLayout {
        IslandLayout.compute(geo: geo, settings: .shared, sessions: sessions, hasBurst: false, peek: peek,
                             peekHeight: 300, peekWidth: 420, system: system, iconsMinX: icons)
    }

    override func setUpWithError() throws {
        try XCTSkipIf(Settings.shared.placement.isCorner, "Corner placement never touches the menu bar")
    }

    func testCrowdedMenuBarNarrowsThePillAroundTheCutout() throws {
        let icons = 818 - panelMinX
        let cut = CGRect(x: 530.5, y: 0, width: 59, height: 40)
        let L = compact(geo, icons: icons)
        XCTAssertTrue(L.tight)
        XCTAssertEqual(L.rect.midX, cut.midX, "The pill stays centered on the cutout")
        XCTAssertEqual(L.anchorOffsetX, 0)
        XCTAssertLessThanOrEqual(L.rect.maxX, icons - IslandLayout.iconGap)
        XCTAssertEqual(cut.minX - L.rect.minX, IslandLayout.tightEar, "Room for the mascot")
        XCTAssertEqual(L.rect.maxX - cut.maxX, IslandLayout.tightEar, "Room for the short clock")
        let bubble = try XCTUnwrap(L.bubble)
        XCTAssertLessThan(bubble.maxX, L.rect.minX)
        XCTAssertGreaterThan(bubble.minX, 0)
    }

    func testShortClock() {
        XCTAssertEqual([-1, 41, 60, 641, 3599, 7300].map { shortClockText($0) }, ["0s", "41s", "1m", "10m", "59m", "2h"])
    }

    func testRoomyOrUnknownMenuBarKeepsTheCenteredPill() throws {
        let free = compact(geo, icons: nil)
        XCTAssertEqual(free.anchorOffsetX, 0)
        XCTAssertFalse(free.tight)
        XCTAssertGreaterThan(try XCTUnwrap(free.bubble).minX, free.rect.maxX)
        XCTAssertEqual(compact(geo, icons: free.bubble!.maxX + IslandLayout.iconGap), free)
        // 只差小圆泡放不下：胶囊不动，小圆泡换到左边。
        let tight = compact(geo, icons: free.bubble!.maxX)
        XCTAssertEqual(tight.rect, free.rect)
        XCTAssertLessThan(try XCTUnwrap(tight.bubble).maxX, tight.rect.minX)
    }

    func testNothingOverlapsAnyIconPosition() throws {
        var external = geo
        external.cutout = CGRect(x: 756, y: 0, width: 0, height: 30)
        external.hasCutout = false
        for g in [geo, external] {
            for sessions in 1...3 {
                for x in stride(from: CGFloat(g.hasCutout ? 601 : 400), through: 900, by: 1) {
                    let L = compact(g, sessions: sessions, icons: x)
                    XCTAssertLessThanOrEqual(L.rect.maxX, x - IslandLayout.iconGap, "icons at \(x)")
                    XCTAssertGreaterThanOrEqual(L.rect.width, g.cutout.width + 16, "icons at \(x)")
                    if g.hasCutout || x >= 600 { XCTAssertEqual(L.rect.midX, 560, accuracy: 0.01, "icons at \(x)") }
                    if let b = L.bubble {
                        XCTAssertLessThanOrEqual(b.maxX, x - IslandLayout.iconGap)
                        XCTAssertFalse(b.intersects(L.rect))
                    }
                }
            }
        }
    }

    func testExpandedPanelStaysCenteredAndSystemActivityKeepsItsOwnLayout() {
        XCTAssertEqual(compact(geo, icons: 622, peek: true).anchorOffsetX, 0)
        let system = CGRect(x: 500.5, y: 6, width: 119.5, height: 34)
        XCTAssertEqual(compact(geo, icons: 651, system: system), compact(geo, icons: nil, system: system))
    }

    func testIconsHiddenBehindTheOverflowArrowAreIgnored() {
        let hidden = CGRect(x: 791, y: 0, width: 44, height: 45), arrow = CGRect(x: 818, y: 1, width: 18, height: 42)
        let shown = CGRect(x: 843, y: 0, width: 35, height: 45), empty = CGRect(x: 0, y: 0, width: 0, height: 45)
        XCTAssertEqual(SystemIslandBridge.leadingIcon([(hidden, false), (shown, false), (arrow, true)]), arrow)
        XCTAssertEqual(SystemIslandBridge.leadingIcon([(shown.offsetBy(dx: 40, dy: 0), false), (empty, false), (shown, false)]), shown)
        XCTAssertNil(SystemIslandBridge.leadingIcon([]))
    }

    @MainActor
    func testIconsOnAnotherDisplayDoNotMoveThePill() throws {
        _ = NSApplication.shared
        let model = IslandModel()
        let island = IslandWindowController(store: SessionStore(), model: model)
        let height = try XCTUnwrap(NSScreen.screens.first?.frame.height)
        let report = try XCTUnwrap(island.system.onIconsChange)
        let laptop = CGRect(x: -1512, y: height - 993, width: 1512, height: 993)
        let external = CGRect(x: 0, y: 0, width: 1920, height: height)
        func move(to f: CGRect, cut: CGRect) {
            model.geo = ScreenGeometry(screenFrame: f, visibleFrame: f, cutout: cut, hasCutout: cut.width > 0, style: .island)
            island.reposition()
        }
        move(to: laptop, cut: geo.cutout)
        report([CGRect(x: 1300, y: 0, width: 30, height: 30), CGRect(x: 818 - 1512, y: 1, width: 18, height: 42)])
        XCTAssertEqual(try XCTUnwrap(model.iconsMinX), 622, accuracy: 0.01)
        move(to: external, cut: CGRect(x: 960, y: 0, width: 0, height: 30))
        XCTAssertEqual(try XCTUnwrap(model.iconsMinX), 900, accuracy: 0.01)
        report([CGRect(x: 818 - 1512, y: 1, width: 18, height: 42)])
        XCTAssertNil(model.iconsMinX)
    }
}
