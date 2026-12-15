import XCTest
@testable import IslandPals

/// 「你不主动碰，它就不挡你」：没主动时点击全部落到下面的 App，指针过来它让开，不追不夹不挥手。
final class CourtesyTests: XCTestCase {
    let floor = Ledge(kind: .floor, y: 400, x0: 0, x1: 700)
    lazy var world = PhysicsWorld(size: CGSize(width: 700, height: 400), ledges: [floor])

    private struct Run {
        var pal: PalBehavior
        var t = 0.0
        var modes: [PalBehavior.Mode] = []
        var clicks: [Bool] = []
        let world: PhysicsWorld

        mutating func move(from a: CGPoint, to b: CGPoint, over seconds: Double) {
            let n = max(1, Int(seconds * 60))
            for i in 1...n {
                let u = CGFloat(i) / CGFloat(n)
                step(CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u))
            }
        }

        mutating func hold(_ p: CGPoint, _ seconds: Double) {
            for _ in 0..<max(1, Int(seconds * 60)) { step(p) }
        }

        mutating func step(_ p: CGPoint, buttons: Int = 0) {
            t += 1 / 60
            _ = pal.tick(now: t, dt: 1 / 60, pointer: PointerSample(t: t, p: p, buttons: buttons), world: world, island: .zero)
            modes.append(pal.mode)
            clicks.append(pal.acceptsClicks)
        }
    }

    private func run(_ agent: AgentKind, x: CGFloat = 300) -> Run {
        var config = PalBehavior.Config(agent: agent)
        config.strolls = false
        var r = Run(pal: PalBehavior(body: .standing(on: floor, x: x), now: 0, config: config, seed: 3), world: world)
        r.hold(CGPoint(x: 650, y: 40), 0.3)
        return r
    }

    func testClicksPassThroughUntilThePointerRestsOnItForHalfASecond() {
        for agent in AgentKind.allCases {
            var r = run(agent)
            let body = r.pal.rect
            // 一下甩到它身上（太快，不让路），停 0.3 秒：还不接点击
            r.step(CGPoint(x: body.midX, y: body.midY))
            r.hold(CGPoint(x: body.midX, y: body.midY), 0.3)
            XCTAssertFalse(r.clicks.contains(true), "\(agent)")
            // 停满半秒：认领，开始接点击
            r.hold(CGPoint(x: body.midX + 1, y: body.midY), 0.3)
            XCTAssertTrue(r.pal.acceptsClicks, "\(agent)")
            XCTAssertTrue(r.pal.isEngaged(at: r.t), "\(agent)")
        }
    }

    func testPointerNearbyButNotOnItNeverTakesClicks() {
        var r = run(.claude)
        let body = r.pal.rect
        // 指针一直在它旁边 20pt 处晃（比如在点它旁边的按钮），从不接点击
        for i in 0..<240 {
            let wobble = CGFloat(i % 20) * 0.5
            r.step(CGPoint(x: body.maxX + 20 + wobble, y: body.midY))
        }
        XCTAssertFalse(r.clicks.contains(true))
    }

    func testPalWalkingUnderAStillPointerDoesNotClaim() {
        var claim = HoverClaim()
        let p = CGPoint(x: 100, y: 100)
        for i in 0..<120 {
            // 指针不动，角色从 30pt 外走到指针底下
            let d = max(0, 30 - CGFloat(i))
            XCTAssertFalse(claim.feed(PointerSample(t: Double(i) / 60, p: p), distance: d))
        }
        XCTAssertFalse(claim.claimed)
    }

    func testPassivePalNeverChasesPinchesWavesOrFlinches() {
        for agent in AgentKind.allCases {
            var r = run(agent)
            let body = r.pal.rect
            // 指针从远处挥过来、快速掠过、停在旁边、再快速离开（以前会挥手、吓一跳、夹、追）
            r.move(from: CGPoint(x: 650, y: 40), to: CGPoint(x: body.maxX + 30, y: body.midY), over: 0.25)
            r.hold(CGPoint(x: body.maxX + 2, y: body.midY), 1.0)
            r.move(from: CGPoint(x: body.maxX + 2, y: body.midY), to: CGPoint(x: 680, y: 380), over: 0.15)
            r.hold(CGPoint(x: 680, y: 380), 1.5)
            for m in r.modes {
                switch m {
                case .chasing, .pinching, .waving, .flinching:
                    XCTFail("\(agent) reacted while passive: \(m)")
                default: break
                }
            }
        }
    }

    func testPointerHeadingIntoItMakesItStepAsideOnceAndPassingThroughDoesNotClaim() {
        for agent in AgentKind.allCases {
            var r = run(agent)
            let start = r.pal.body.pos.x
            let body = r.pal.rect
            // 指针以 200pt/s 从左边朝它直直地过来，一直走过去
            r.move(from: CGPoint(x: body.minX - 120, y: body.midY), to: CGPoint(x: body.maxX + 160, y: body.midY), over: 2.0)
            r.hold(CGPoint(x: body.maxX + 160, y: body.midY), 0.5)
            let yields = zip(r.modes, r.modes.dropFirst()).filter { prev, cur in
                if case .yielding = cur, !(prev.isYielding) { return true }
                return false
            }.count
            XCTAssertEqual(yields, 1, "\(agent)")
            XCTAssertGreaterThan(abs(r.pal.body.pos.x - start), body.width * 0.6, "\(agent)")
            XCTAssertFalse(r.clicks.contains(true), "\(agent)")
        }
    }

    func testFollowingItAfterItStepsAsideClaimsItRightAway() {
        var r = run(.codex)
        let body = r.pal.rect
        r.move(from: CGPoint(x: body.minX - 80, y: body.midY), to: CGPoint(x: body.minX - 10, y: body.midY), over: 0.35)
        r.hold(CGPoint(x: body.minX - 10, y: body.midY), 0.4)
        XCTAssertNotEqual(r.pal.body.pos.x, body.midX, "should have stepped aside")
        let moved = r.pal.rect
        r.move(from: CGPoint(x: body.minX - 10, y: body.midY), to: CGPoint(x: moved.midX, y: moved.midY), over: 0.2)
        r.hold(CGPoint(x: moved.midX, y: moved.midY), 0.25)
        XCTAssertTrue(r.pal.acceptsClicks)
    }

    func testYieldPolicyIgnoresFlicksAndRearmsAfterThePointerLeaves() {
        var y = YieldPolicy()
        let body = CGRect(x: 100, y: 100, width: 40, height: 40)
        let p = PointerSample(t: 0, p: CGPoint(x: 80, y: 120))
        XCTAssertNil(y.decide(pointer: p, velocity: CGVector(dx: 900, dy: 0), distance: 20, body: body, now: 0), "flick")
        XCTAssertNil(y.decide(pointer: p, velocity: CGVector(dx: 0, dy: 200), distance: 20, body: body, now: 0), "sideways")
        XCTAssertNil(y.decide(pointer: p, velocity: CGVector(dx: 200, dy: 0), distance: 20, body: body, now: 0)
                        .flatMap { _ in y.decide(pointer: p, velocity: CGVector(dx: 200, dy: 0), distance: 20, body: body, now: 3) },
                     "only once per approach")
        _ = y.decide(pointer: p, velocity: .zero, distance: 200, body: body, now: 3)
        XCTAssertEqual(y.decide(pointer: p, velocity: CGVector(dx: 200, dy: 0), distance: 20, body: body, now: 3.1), 1)
    }
}

private extension PalBehavior.Mode {
    var isYielding: Bool { if case .yielding = self { return true }; return false }
}
