import XCTest
@testable import IslandPals

final class MascotPlayTests: XCTestCase {
    let floor = Ledge(kind: .floor, y: 400, x0: 0, x1: 700)

    /// 跳起来够指针只在你跟它玩过之后（停在它身上半秒认领它）才有；没碰过它就只看不跳。
    func testCrabJumpsToAStillPointerOverItsHeadOnlyAfterYouClaimIt() {
        for claimFirst in [false, true] {
            var config = PalBehavior.Config(agent: .claude)
            config.strolls = false
            var crab = PalBehavior(body: .standing(on: floor, x: 200), now: 0, config: config, seed: 1)
            let world = PhysicsWorld(size: CGSize(width: 700, height: 400), ledges: [floor])
            var t = 0.0
            func hold(_ p: CGPoint, _ seconds: Double) -> CGFloat {
                var highest = floor.y
                let end = t + seconds
                while t < end {
                    t += 1 / 60
                    let (frame, _) = crab.tick(now: t, dt: 1 / 60, pointer: PointerSample(t: t, p: p), world: world, island: .zero)
                    highest = min(highest, frame.pos.y)
                }
                return highest
            }
            _ = hold(CGPoint(x: 600, y: 60), 0.2)
            if claimFirst {
                let body = crab.rect
                _ = hold(CGPoint(x: body.midX, y: body.midY), 0.7)
                XCTAssertTrue(crab.acceptsClicks)
            }
            let highest = hold(CGPoint(x: 200, y: 340), 1.8)
            if claimFirst { XCTAssertLessThan(highest, floor.y - 12) } else { XCTAssertEqual(highest, floor.y) }
        }
    }
}

extension MascotPlayTests {
    private func row(_ agents: [AgentKind], x: CGFloat = 120) -> [MascotEnsemble.Member] {
        agents.enumerated().map { i, agent in
            .init(key: String(i), agent: agent, feet: CGPoint(x: x + CGFloat(i) * 50, y: floor.y),
                  size: PalFrame.bodySize(agent: agent, cell: 3), ledge: floor)
        }
    }

    private func pointer(_ t: Double, _ x: CGFloat = 170, _ y: CGFloat = 325, _ buttons: Int = 0) -> PointerSample {
        .init(t: t, p: CGPoint(x: x, y: y), buttons: buttons)
    }

    func testEveryPairGreetsFaceToFaceOncePerEncounter() throws {
        let agents: [AgentKind] = [.claude, .codex, .antigravity]
        for a in agents {
            for b in agents {
                var ensemble = MascotEnsemble()
                let pair = row([a, b])
                XCTAssertTrue(ensemble.update(pair, pointer: pointer(0), enabled: true).isEmpty)
                _ = ensemble.update(pair, pointer: pointer(1), enabled: true)
                let meeting = ensemble.update(pair, pointer: pointer(1.6), enabled: true)
                let first = try XCTUnwrap(meeting["0"]), second = try XCTUnwrap(meeting["1"])
                XCTAssertEqual(first.path, "stage.greet")
                XCTAssertFalse(first.faceLeft)
                XCTAssertTrue(second.faceLeft)
                XCTAssertGreaterThan(first.offset.dx, 0)
                XCTAssertLessThan(second.offset.dx, 0)
                _ = ensemble.update(pair, pointer: pointer(3), enabled: true)
                XCTAssertTrue(ensemble.update(pair, pointer: pointer(8), enabled: true).isEmpty)
            }
        }
    }

    func testWaveTravelsInSwipeDirectionForThreeToSix() throws {
        for count in 3...6 {
            for reverse in [false, true] {
                let members = row(Array(repeating: .codex, count: count))
                var group = MascotEnsemble()
                let x0 = members.first!.feet.x, x1 = members.last!.feet.x
                _ = group.update(members, pointer: pointer(0, reverse ? x1 : x0), enabled: true)
                _ = group.update(members, pointer: pointer(0.3, (x0 + x1) / 2), enabled: true)
                let finish = reverse ? x0 : x1
                _ = group.update(members, pointer: pointer(0.5, finish), enabled: true)
                let wave = group.update(members, pointer: pointer(0.76, finish), enabled: true)
                XCTAssertEqual(wave.count, count)
                let first = try XCTUnwrap(wave[reverse ? String(count-1) : "0"])
                let last = try XCTUnwrap(wave[reverse ? "0" : String(count-1)])
                XCTAssertEqual(first.path, "stage.wave")
                XCTAssertGreaterThan(first.beat, last.beat)
            }
        }
    }

    func testTowerLanesAndDroppingUnsupportedLevels() throws {
        for count in 3...6 {
            for mixed in [true, false] {
                let agents: [AgentKind] = mixed ? [.antigravity, .claude, .codex] : [.codex, .codex, .codex]
                let members = row(agents + Array(repeating: mixed ? .claude : .codex, count: count - 3))
                var group = MascotEnsemble()
                _ = group.update(members, pointer: pointer(0), enabled: true)
                _ = group.update(members, pointer: pointer(0.6), enabled: true)
                let tower = group.update(members, pointer: pointer(2), enabled: true)
                XCTAssertEqual(tower.count, count)
                var occupied: [CGRect] = []
                for m in members {
                    let cue = try XCTUnwrap(tower[m.key])
                    let x = m.feet.x + cue.offset.dx, y = m.feet.y + cue.offset.dy
                    let rect = CGRect(x: x-m.size.width/2, y: y-m.size.height, width: m.size.width, height: m.size.height)
                    XCTAssertFalse(occupied.contains { $0.contains(CGPoint(x: x, y: rect.midY)) })
                    occupied.append(rect)
                }
                let airborne = members.filter { tower[$0.key]!.offset.dy < -1 }.sorted {
                    tower[$0.key]!.offset.dy < tower[$1.key]!.offset.dy
                }
                XCTAssertEqual(airborne.count, 2)
                if mixed { XCTAssertEqual(airborne[0].agent, .antigravity) }
                let middle = airborne[1], top = airborne[0]
                let remaining = members.filter { $0.key != middle.key }
                let cues = group.update(remaining, pointer: pointer(2.1), enabled: true)
                XCTAssertNil(cues[top.key])
                XCTAssertEqual(cues.count, count - 2)
            }
        }
    }

    func testGestureRequiresSharedPlatformNoButtonAndEnabledSetting() {
        var group = MascotEnsemble()
        var members = row([.codex, .claude, .antigravity])
        let third = members[2]
        members[2] = .init(key: third.key, agent: third.agent, feet: third.feet, size: third.size,
                           ledge: Ledge(kind: .dockTop, y: floor.y, x0: 0, x1: 700))
        for t in [0.0, 0.6] { XCTAssertTrue(group.update(members, pointer: pointer(t), enabled: true).isEmpty) }
        members = row([.codex, .claude, .antigravity])
        for t in [1.0, 1.6] { XCTAssertTrue(group.update(members, pointer: pointer(t, 170, 325, 2), enabled: true).isEmpty) }
        for t in [2.0, 2.6] { XCTAssertTrue(group.update(members, pointer: pointer(t), enabled: false).isEmpty) }
        // 没跟其中任何一只玩过：指针停在一排上面不叠罗汉
        var passive = MascotEnsemble()
        for t in [3.0, 3.6, 5.0] {
            XCTAssertTrue(passive.update(members, pointer: pointer(t), enabled: true, pointerGestures: false).isEmpty)
        }
    }

    func testGrabbingFromTowerUsesVisibleFeetAndFallingKeepsSpeciesPhysics() {
        let world = PhysicsWorld(size: CGSize(width: 700, height: 400), ledges: [floor])
        let cue = MascotCue(path: "stage.reach", beat: 0.5, offset: CGVector(dx: 40, dy: -60))
        var descent: [CGFloat] = []
        for agent: AgentKind in [.claude, .antigravity] {
            var pal = PalBehavior(body: .standing(on: floor, x: 200), now: 0, config: .init(agent: agent))
            let (perched, _) = pal.tick(now: 1, dt: 1/60, pointer: pointer(1), world: world, island: .zero, ensembleCue: cue)
            XCTAssertTrue(pal.rect.contains(CGPoint(x: 240, y: 333)))
            var grabbed = pal
            let down = CGPoint(x: 240, y: 331)
            _ = grabbed.input(.down(p: down, t: 1.01), now: 1.01)
            let (pressed, _) = grabbed.tick(now: 1.02, dt: 1/60, pointer: pointer(1.02, 240, 331, 1), world: world, island: .zero)
            XCTAssertEqual(pressed.pos, perched.pos)
            _ = grabbed.input(.move(p: CGPoint(x: 248, y: 331), t: 1.04), now: 1.04)
            XCTAssertTrue(grabbed.isHeld)
            XCTAssertEqual(grabbed.body.pos, perched.pos)
            let (falling, _) = pal.tick(now: 1.05, dt: 0.05, pointer: pointer(1.05), world: world, island: .zero)
            XCTAssertTrue(pal.isAirborne)
            XCTAssertEqual(falling.pos.x, perched.pos.x, accuracy: 1)
            XCTAssertLessThan(falling.pos.y, floor.y-45)
            descent.append(pal.body.vel.dy)
        }
        XCTAssertLessThan(descent[1], descent[0])
    }
    func testAllSpeciesShipEveryStageAnimation() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for animal in ["crab", "robot", "star"] {
            let file = root.appendingPathComponent("Resources/Mascots/").appendingPathComponent(animal + ".json")
            let pack = try CompiledPack.compile(Data(contentsOf: file))
            var seen: Set<Int32> = []
            for gesture in ["reach", "greet", "wave", "brace"] {
                let variants = try XCTUnwrap(pack.variants(path: "stage." + gesture))
                let id = try XCTUnwrap(PackMath.pick(variants, in: pack, roomL: 24, roomR: 24, allowed: [.stage], rotate: 0))
                XCTAssertTrue(seen.insert(id).inserted)
                XCTAssertGreaterThan(pack.clips[Int(id)].frames.count, 3)
            }
        }
    }

    func testStationaryPointerTriggersOnlyOnceUntilItLeaves() {
        var dwell = PointerDwell()
        XCTAssertFalse(dwell.sample(pointer(0), inside: true))
        XCTAssertFalse(dwell.sample(pointer(0.3, 171), inside: true))
        XCTAssertTrue(dwell.sample(pointer(0.56), inside: true))
        XCTAssertFalse(dwell.sample(pointer(5), inside: true))
        XCTAssertFalse(dwell.sample(pointer(5.1), inside: false))
        XCTAssertFalse(dwell.sample(pointer(6), inside: true))
        XCTAssertTrue(dwell.sample(pointer(6.6), inside: true))
    }
}
