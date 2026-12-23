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

    /// 按本机实测的排序数和图标左边缘，模拟占位项插在不同位置后「«」落在哪。
    private func lead(at position: Double) -> CGFloat {
        let bar: [(Double, CGFloat)] = [(517, 856), (479, 894), (447, 926), (409, 964), (377, 997), (345, 1029), (305, 1069), (251, 1125)]
        return bar.last { $0.0 > position }?.1 ?? 818
    }

    func testGapSearchStopsOnceTheIslandFits() {
        for start in stride(from: 130.0, through: 700, by: 7) {
            var s = GapSearch(position: start), rounds = 0, v = GapSearch.Verdict.moved
            while v == .moved, rounds < 30 { v = s.observe(leadX: lead(at: s.position), need: 953); rounds += 1 }
            XCTAssertEqual(v, .settled, "start \(start)")
            XCTAssertGreaterThanOrEqual(lead(at: s.position), 953, "start \(start)")
            XCTAssertLessThanOrEqual(lead(at: s.position), 953 + GapSearch.looseSlack + 60, "start \(start)")
            XCTAssertLessThanOrEqual(rounds, 16, "start \(start)")
        }
    }

    func testGapSearchGivesUpWhenIconsNeverMove() {
        var s = GapSearch(position: 420), rounds = 0, v = GapSearch.Verdict.moved
        while v == .moved, rounds < 30 { v = s.observe(leadX: 818, need: 953); rounds += 1 }
        XCTAssertEqual(v, .gaveUp)
        XCTAssertLessThanOrEqual(rounds, 16)
    }

    /// 模拟系统菜单栏：占位项放得下，图标就全回来（从 818 开始）；放不下，它左边的才收进「«」。
    private final class FakeBar: MenuBarGapItem {
        var position: Double?, length: CGFloat = 0, badge: CGFloat = 0, placed = 0
        let pushed: (Double) -> CGFloat
        init(_ pushed: @escaping (Double) -> CGFloat) { self.pushed = pushed }
        func place(position: Double, length: CGFloat) { self.position = position; self.length = length; placed += 1 }
        func resize(_ length: CGFloat) { self.length = length }
        func remove() { position = nil }
        var lead: CGFloat {
            guard let position else { return 818 }
            let x = pushed(position) + badge
            return length + 16 <= x - 793 ? 818 : x
        }
    }

    func testIconsStayPutOnceTucked() {
        UserDefaults.standard.removeObject(forKey: MenuBarGap.key)
        let bar = FakeBar(lead(at:)), gap = MenuBarGap(bar: bar)
        gap.measure = { $0(bar.lead) }
        gap.show(need: 953, cutMaxX: 785.5, screenMaxX: 1512, lead: 818)
        XCTAssertEqual(gap.state, .settled)
        XCTAssertGreaterThanOrEqual(bar.lead, 953)
        let placed = bar.placed
        // 角标变宽变窄、每两秒量一次，都不该再动菜单栏。
        for badge in [CGFloat(0), 18, -10, 18, 0, 18] {
            bar.badge = badge
            gap.iconsMoved(to: bar.lead)
            gap.show(need: 953, cutMaxX: 785.5, screenMaxX: 1512, lead: bar.lead)
        }
        XCTAssertEqual(bar.placed, placed)
        XCTAssertEqual(gap.state, .settled)
    }

    func testStopsTouchingTheMenuBarWhenIconsKeepComingBack() {
        UserDefaults.standard.removeObject(forKey: MenuBarGap.key)
        let bar = FakeBar(lead(at:)), gap = MenuBarGap(bar: bar)
        gap.measure = { $0(bar.lead) }
        gap.show(need: 953, cutMaxX: 785.5, screenMaxX: 1512, lead: 818)
        for _ in 0..<20 { gap.iconsMoved(to: 818) }
        XCTAssertEqual(gap.state, .failed)
        XCTAssertNil(bar.position)
        let placed = bar.placed
        gap.show(need: 990, cutMaxX: 785.5, screenMaxX: 1512, lead: 818)
        gap.iconsMoved(to: 818)
        XCTAssertEqual(bar.placed, placed)
    }

    func testArrowIsRecognizedWhileItsIconsAreOpen() {
        XCTAssertTrue(SystemIslandBridge.isOverflowArrow("menu-bar-overflow-indicator"))
        XCTAssertTrue(SystemIslandBridge.isOverflowArrow("menu-bar-overflow-indicator-expanded"))
        XCTAssertFalse(SystemIslandBridge.isOverflowArrow(nil))
        // 点开时藏着的图标排在开孔左边，仍以箭头为准。
        let open = [(CGRect(x: 184, y: 1, width: 38, height: 42), false), (CGRect(x: 470, y: 1, width: 236, height: 42), false),
                    (CGRect(x: 982, y: 1, width: 18, height: 42), true), (CGRect(x: 1042, y: 1, width: 33, height: 42), false)]
        XCTAssertEqual(SystemIslandBridge.leadingIcon(open)?.minX, 982)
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
