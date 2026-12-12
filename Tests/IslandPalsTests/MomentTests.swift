import XCTest
import AppKit
@testable import IslandPals

final class MomentTests:XCTestCase {
    func testCodexFallbackRetainsTheOriginalBluePose() throws {
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let pack = try CompiledPack.compile(Data(contentsOf:root.appendingPathComponent("Resources/Mascots/robot.json")))
        let original = PackIndex(pack).standGrid
        XCTAssertEqual(Sprites.robotFrames.count,3)
        for frame in Sprites.robotFrames {
            XCTAssertTrue(frame == original,"Fallback Codex must match the shipped 11×10 blue terminal robot")
        }
        XCTAssertTrue(Sprites.frames(.codex).first == original)
    }

    @MainActor
    func testOpeningTasksAndUsageDoesNotChangeThePin() throws {
        _ = NSApplication.shared
        let store = SessionStore()
        let model = IslandModel()
        let island = IslandWindowController(store: store, model: model)
        try withExtendedLifetime(island) {
            let open = try XCTUnwrap(store.onShowTab)

            for tab in [PeekTab.tasks, .usage] {
                open(tab)
                XCTAssertEqual(model.peekTab, tab)
                XCTAssertTrue(model.peek)
                XCTAssertFalse(model.pinned)
                model.peek = false
            }

            model.pinned = true
            open(.tasks)
            XCTAssertTrue(model.pinned)
        }
    }

    func testActivityAndForecastRoutesUseOnlyTasksAndUsage() {
        XCTAssertEqual(PeekTab.allCases,[.tasks,.usage])
        XCTAssertEqual(IslandMoment.quota.destination,.usage)
        for item in [IslandMoment.briefing([.claude]),.context,.ensemble([.claude,.codex]),.collision([.codex,.antigravity])] {
            XCTAssertEqual(item.destination,.tasks)
        }
        XCTAssertNil(IslandMoment.safeMode.destination)
        let size = IslandModel.peekSize(tab:.tasks,taskRows:24,showQuotaBar:true)
        XCTAssertLessThanOrEqual(size.height,IslandModel.maxUsagePeekHeight)
        XCTAssertLessThanOrEqual(size.width,460)
    }
    func testGroupChoreographyUsesBoundedDistinctPixelFrames() throws {
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var packs = [AgentKind:CompiledPack]()
        for (agent,name) in [(AgentKind.claude,"crab"),(.codex,"robot"),(.antigravity,"star")] {
            packs[agent] = try CompiledPack.compile(Data(contentsOf:root.appendingPathComponent("Resources/Mascots/\(name).json")))
        }
        let agents = AgentKind.allCases
        let moments: [IslandMoment] = [.briefing(agents),.collision([.claude,.codex]),.ensemble(agents),.ensemble([.claude,.antigravity])]
        let ctx = try XCTUnwrap(CGContext(data:nil,width:146,height:100,bitsPerComponent:8,bytesPerRow:146*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x:6,y:94);ctx.scaleBy(x:1,y:-1)
        for moment in moments {
            var frames = Set<Data>()
            for step in 0..<40 {
                ctx.clear(CGRect(x:-6,y:-6,width:146,height:100))
                XCTAssertTrue(ProjectMoments.draw(Painter(cg:ctx),moment:moment,age:Double(step)*0.1,reduceMotion:false,pack:{ packs[$0] }))
                let bytes = Data(bytes:try XCTUnwrap(ctx.data),count:146*100*4)
                for row in 0..<100 {
                    let range = row*146*4..<(row+1)*146*4
                    let pad = row < 6 || row >= 94 ? 146*4 : 6*4
                    if bytes[range].prefix(pad).contains(where: { $0 != 0 }) || bytes[range].suffix(pad).contains(where: { $0 != 0 }) {
                        XCTFail("Frame \(step) overflow at row \(row)"); return
                    }
                }
                XCTAssertTrue(bytes.contains(where:{ $0 != 0 }))
                frames.insert(bytes)
            }
            XCTAssertGreaterThan(frames.count,10)
        }
    }
}
