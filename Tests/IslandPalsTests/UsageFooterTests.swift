import XCTest
import SwiftUI
@testable import IslandPals

final class UsageFooterTests: XCTestCase {
    @MainActor
    func testBottomOfLongUsagePageLeavesFooterBackgroundUntinted() throws {
        let monitor = MonitorHub()
        let now = Date()
        // Supply enough rows for overflow with even a single enabled provider.
        for agent in AgentKind.allCases {
            for n in 1...7 {
                monitor.quotas.append(.init(agent:agent,window:"Week \(n)",remainingPercent:42,
                    resetsAt:now.addingTimeInterval(3600),source:"sample",fetchedAt:now))
            }
        }
        let model = IslandModel()
        model.peekTab = .usage
        model.presented = true
        model.pinned = true
        let width: CGFloat = 440, height = IslandModel.maxUsagePeekHeight - 60
        // A transparent surface exposes any fixed gradient above the footer. Sample the
        // empty space between labels instead of depending on a font, locale or screenshot.
        let host = NSHostingView(rootView: IslandUsageView(monitor:monitor,model:model)
            .frame(width:width,height:height).padding(.bottom,10)
            .environment(\.colorScheme,.dark))
        let window = NSWindow(contentRect:NSRect(x:-5000,y:-5000,width:width,height:height+10),
                              styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(white:0.11,alpha:1)
        window.contentView = host
        defer { window.close() }
        window.setFrameOrigin(CGPoint(x:-5100,y:-5100))
        window.orderBack(nil)
        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until:Date().addingTimeInterval(0.2))
            host.displayIfNeeded()
        }
        func scrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let found = scrollView(child) { return found }
            }
            return nil
        }
        settle()
        let scroll = try XCTUnwrap(scrollView(host))
        let doc = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(doc.bounds.height, height)
        doc.scrollToVisible(NSRect(x:0,y:doc.bounds.maxY-1,width:1,height:1))
        settle()
        XCTAssertEqual(scroll.contentView.bounds.maxY,doc.bounds.maxY,accuracy:1)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in:host.bounds))
        host.cacheDisplay(in:host.bounds,to:rep)
        for offset: CGFloat in [2,6,10] {
            let y = Int((height-offset) * CGFloat(rep.pixelsHigh) / host.bounds.height)
            let center = try XCTUnwrap(rep.colorAt(x:rep.pixelsWide/2,y:y))
            XCTAssertEqual(center.alphaComponent,0,accuracy:0.01)
        }
    }
}
