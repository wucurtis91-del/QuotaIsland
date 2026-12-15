import XCTest
@testable import IslandPals

/// 岛外第一批（分镜 v2：S2 S8 S13 S15 S17 S19 S22 S24）。每个镜头既测「该演时演」，也测「不该打扰时不演」。
final class OutingActsTests: XCTestCase {
    let floor = Ledge(kind: .floor, y: 700, x0: 0, x1: 1000)

    // MARK: 数据

    private func session(_ key: String, agent: AgentKind = .claude, activity: Activity = .typing, ago: Double = 1,
                         waiting: Bool = false, note: String? = nil, plan: PlanTrack? = nil, now: Date) -> PalSession {
        var s = PalSession(key: key, agent: agent, sessionId: key, title: key, startedAt: now, enteredAt: now,
                           lastEventAt: now.addingTimeInterval(-ago), activity: activity,
                           activityAt: now.addingTimeInterval(-ago))
        s.waiting = waiting
        s.statusNote = note
        if let plan { s.plan = plan; s.planInTask = true }
        return s
    }

    private func quota(_ percent: Double, awaiting: Bool = false) -> AgentQuota {
        var q = AgentQuota(agent: .claude, window: "5h", remainingPercent: percent, resetsAt: nil, source: "test", fetchedAt: Date())
        q.isAwaitingRefresh = awaiting
        return q
    }

    func testSignalsUseTheRingQuotaButNeverActTiredOnStaleNumbers() {
        let now = Date()
        let tired = OutingSignals.derive(agent: .claude, key: nil, sessions: [], mood: .tired, quota: quota(12), now: now)
        XCTAssertEqual(tired.energy, .tired)
        XCTAssertEqual(tired.quotaCells, 1)
        let stale = OutingSignals.derive(agent: .claude, key: nil, sessions: [], mood: .tired, quota: quota(12, awaiting: true), now: now)
        XCTAssertEqual(stale.energy, .normal)
        XCTAssertNil(stale.quota)
        let empty = OutingSignals.derive(agent: .claude, key: nil, sessions: [], mood: .exhausted, quota: quota(2), now: now)
        XCTAssertEqual(empty.energy, .empty)
    }

    func testSignalsPickTheWorkingSessionAndReadBackgroundAndPlan() {
        let now = Date()
        var plan = PlanTrack(statuses: ["done", "done", "active", "pending"])
        let sessions = [
            session("old", activity: .reading, ago: 30, now: now),
            session("busy", activity: .typing, ago: 1, plan: plan, now: now),
            session("ask", ago: 0, waiting: true, now: now),
            session("other", agent: .codex, now: now),
        ]
        let s = OutingSignals.derive(agent: .claude, key: nil, sessions: sessions, mood: .normal, quota: nil, now: now)
        XCTAssertEqual(s.sessionKey, "busy")
        XCTAssertEqual(s.work, .typing)
        XCTAssertEqual(s.planDone, 2)
        XCTAssertEqual(s.planTotal, 4)
        // 拖出来的那只按它自己的会话；一阵没新动作就当在想
        let old = OutingSignals.derive(agent: .claude, key: "old", sessions: sessions, mood: .normal, quota: nil, now: now)
        XCTAssertEqual(old.work, .thinking)
        // 等你的不算在干活（那是岛上的事）；后台在跑的算守夜
        XCTAssertNil(OutingSignals.derive(agent: .claude, key: "ask", sessions: sessions, mood: .normal, quota: nil, now: now).work)
        let bg = OutingSignals.derive(agent: .claude, key: nil,
                                      sessions: [session("bg", note: "后台还在跑", now: now)], mood: .normal, quota: nil, now: now)
        XCTAssertTrue(bg.background)
        XCTAssertNil(bg.work)
        plan.completeAll()
        _ = plan
    }

    func testMindSettlesWorkAndOnlyCountsRealPlanSteps() {
        var mind = OutingMind()
        var s = OutingSignals()
        s.planTotal = 4
        s.planDone = 1
        XCTAssertEqual(mind.update(s, now: 0), [])
        // 一串小工具调用：0.6 秒内换来换去不算
        s.work = .typing
        XCTAssertEqual(mind.update(s, now: 0.1), [])
        s.work = .reading
        XCTAssertEqual(mind.update(s, now: 0.3), [])
        XCTAssertEqual(mind.update(s, now: 0.95), [.work(.reading)])
        // 计划重排（总数变了、做完的没变多）不演；做完的变多才演；1.5 秒内连着的合成一次
        s.planTotal = 6
        XCTAssertEqual(mind.update(s, now: 1.0), [])
        s.planDone = 2
        XCTAssertEqual(mind.update(s, now: 1.1), [.planStep(done: 2, total: 6)])
        s.planDone = 3
        XCTAssertEqual(mind.update(s, now: 1.3), [])
        XCTAssertEqual(mind.update(s, now: 2.7), [.planStep(done: 3, total: 6)])
        // 刚重置只演一次
        s.refreshed = true
        XCTAssertEqual(mind.update(s, now: 3), [.refreshed])
        s.refreshed = false
        _ = mind.update(s, now: 4)
        s.refreshed = true
        XCTAssertEqual(mind.update(s, now: 5), [])
    }

    func testFanNeedsBackAndForthRightAboveTheHeadWithNoButton() {
        let head = CGPoint(x: 200, y: 300)
        func sweep(y: CGFloat, buttons: Int = 0, oneWay: Bool = false) -> Bool {
            var fan = FanGesture()
            var fanned = false
            for i in 0..<60 {
                let t = Double(i) / 60
                let dir: CGFloat = oneWay ? 1 : (Int(t / 0.15) % 2 == 0 ? 1 : -1)
                fan.feed(pointer: PointerSample(t: t, p: CGPoint(x: 200, y: y), buttons: buttons),
                         velocity: CGVector(dx: dir * 600, dy: 0), head: head, now: t)
                fanned = fanned || fan.fanning
            }
            return fanned
        }
        XCTAssertTrue(sweep(y: 260))
        XCTAssertFalse(sweep(y: 260, oneWay: true), "passing by")
        XCTAssertFalse(sweep(y: 260, buttons: 1), "dragging a window / selecting text")
        XCTAssertFalse(sweep(y: 120), "too far above")
    }

    func testShakeNeedsThreeQuickVerticalReversals() {
        var shake = ShakeGesture()
        var hits = 0
        for i in 0..<60 {
            let t = Double(i) / 60
            let dir: CGFloat = Int(t / 0.12) % 2 == 0 ? 1 : -1
            if shake.feed(velocity: CGVector(dx: 0, dy: dir * 400), now: t) != nil { hits += 1 }
        }
        XCTAssertGreaterThanOrEqual(hits, 1)
        var sideways = ShakeGesture()
        for i in 0..<60 {
            let t = Double(i) / 60
            let dir: CGFloat = Int(t / 0.12) % 2 == 0 ? 1 : -1
            XCTAssertNil(sideways.feed(velocity: CGVector(dx: dir * 600, dy: dir * 200), now: t))
        }
    }

    // MARK: 角色

    private struct Run {
        var pal: PalBehavior
        var world: PhysicsWorld
        var signals = OutingSignals()
        var t = 0.0
        var modes: [PalBehavior.Mode] = []
        var frames: [PalFrame] = []
        var props: [[StageProp]] = []
        var events: [BehaviorEvent] = []

        mutating func hold(_ p: CGPoint, _ seconds: Double, buttons: Int = 0) {
            for _ in 0..<max(1, Int(seconds * 60)) { step(p, buttons: buttons) }
        }

        mutating func step(_ p: CGPoint, buttons: Int = 0) {
            t += 1 / 60
            pal.feed(signals: signals, now: t)
            let (frame, ev) = pal.tick(now: t, dt: 1 / 60, pointer: PointerSample(t: t, p: p, buttons: buttons), world: world, island: .zero)
            modes.append(pal.mode)
            frames.append(frame)
            props.append(pal.props)
            events += ev
        }

        mutating func claim() {
            let body = pal.rect
            hold(CGPoint(x: 950, y: 40), 0.1)
            step(CGPoint(x: body.midX, y: body.midY))
            hold(CGPoint(x: body.midX, y: body.midY), 0.6)
        }

        func ever(_ f: (PalBehavior.Mode) -> Bool) -> Bool { modes.contains(where: f) }
        func everProp(_ f: (PropArt) -> Bool) -> Bool { props.contains { $0.contains { f($0.art) } } }
    }

    private func run(_ agent: AgentKind = .claude, on ledge: Ledge? = nil, x: CGFloat = 300, strolls: Bool = false,
                     extra: [Ledge] = [], frames: [CGWindowID: CGRect] = [:]) -> Run {
        var config = PalBehavior.Config(agent: agent)
        config.strolls = strolls
        let l = ledge ?? floor
        var world = PhysicsWorld(size: CGSize(width: 1000, height: 700), ledges: [floor] + (ledge.map { [$0] } ?? []) + extra)
        world.windowFrames = frames
        return Run(pal: PalBehavior(body: .standing(on: l, x: x), now: 0, config: config, seed: 7), world: world)
    }

    private let far = CGPoint(x: 950, y: 40)

    func testWorkingPalPlaysTheSessionActivityAndAClickOnlyPetsIt() {
        for agent in AgentKind.allCases {
            var r = run(agent)
            r.signals.work = .typing
            r.signals.sessionKey = "k"
            r.hold(far, 1)
            guard case .working = r.pal.mode else { return XCTFail("\(agent) \(r.pal.mode)") }
            // 没停半秒就点：点击落到下面（不放命中小窗）
            XCTAssertFalse(r.pal.acceptsClicks)
            r.claim()
            let p = CGPoint(x: r.pal.rect.midX, y: r.pal.rect.midY)
            let ev = r.pal.input(.down(p: p, t: r.t), now: r.t) + r.pal.input(.up(p: p, t: r.t + 0.05), now: r.t + 0.05)
            // 点它只是摸它（不跳到会话，用户 12-15 不要这个）
            guard case .petted = r.pal.mode else { return XCTFail("\(agent) \(r.pal.mode)") }
            XCTAssertTrue(ev.contains { if case .fx(.heart, _) = $0 { return true }; return false }, "\(agent)")
            r.signals.work = nil
            r.hold(far, 1.5)
            if case .working = r.pal.mode { XCTFail("\(agent) still working") }
        }
    }

    func testRapidClicksCycleThroughDifferentReactionsWithoutCuttingThemShort() {
        for agent in AgentKind.allCases {
            let count = MascotPacks.pack(agent)?.variants(path: "mouse.fiveClicks")?.clips.count ?? 0
            XCTAssertGreaterThanOrEqual(count, 4, "\(agent)")
            var r = run(agent)
            r.claim()
            let p = CGPoint(x: r.pal.rect.midX, y: r.pal.rect.midY)
            func click(_ r: inout Run) {
                _ = r.pal.input(.down(p: p, t: r.t), now: r.t)
                _ = r.pal.input(.up(p: p, t: r.t + 0.03), now: r.t + 0.03)
                r.hold(p, 0.15)
            }
            var seen: [Int] = []
            var lastVariant = -1
            // 一直点：每 5 下一种，演的时候不被打断，演完马上接下一种
            for _ in 0..<(count * 5 + 40) {
                click(&r)
                for m in r.modes.suffix(10) {
                    if case .egg(_, let v) = m, v != lastVariant { seen.append(v); lastVariant = v }
                }
            }
            r.hold(p, 3)
            for m in r.modes.suffix(200) {
                if case .egg(_, let v) = m, v != lastVariant { seen.append(v); lastVariant = v }
            }
            XCTAssertEqual(Set(seen).count, count, "\(agent) \(seen)")
            XCTAssertTrue(zip(seen, seen.dropFirst()).allSatisfy { $0 != $1 }, "\(agent) repeats \(seen)")
            // 一段连击里不会插进「摸一下」
            var inCombo = false
            for m in r.modes {
                if case .egg = m { inCombo = true; continue }
                if inCombo, case .petted = m { XCTFail("\(agent): a click cut the combo short"); break }
                inCombo = false
            }
        }
    }

    func testPlanStepLaysABrickAndStepsOntoItAtMost12pt() {
        for agent in AgentKind.allCases {
            var r = run(agent)
            r.signals.planTotal = 4
            r.signals.planDone = 1
            r.hold(far, 0.5)
            let x0 = r.pal.body.pos.x
            r.signals.planDone = 2
            r.hold(far, 2.5)
            XCTAssertTrue(r.ever { if case .paving = $0 { return true }; return false }, "\(agent)")
            XCTAssertTrue(r.everProp { if case .brick = $0 { return true }; return false }, "\(agent)")
            let moved = abs(r.pal.body.pos.x - x0)
            XCTAssertGreaterThanOrEqual(moved, 4)
            XCTAssertLessThanOrEqual(moved, 12.01)
        }
    }

    func testBackgroundRunMakesItKeepWatchAndCrabGetsAnHourglass() {
        for agent in AgentKind.allCases {
            var r = run(agent)
            r.signals.background = true
            r.hold(far, 1)
            guard case .nightShift = r.pal.mode else { return XCTFail("\(agent) \(r.pal.mode)") }
            XCTAssertEqual(r.everProp { if case .hourglass = $0 { return true }; return false }, agent == .claude)
            XCTAssertEqual(r.everProp { $0 == .satellite }, agent == .antigravity)
            r.signals.background = false
            r.hold(far, 0.5)
            if case .nightShift = r.pal.mode { XCTFail("\(agent) still on night shift") }
        }
    }

    func testEmptyQuotaLiesDownAndStaysPutTiredWalksSlower() {
        var r = run(.claude, strolls: true)
        r.signals.energy = .empty
        let x0 = r.pal.body.pos.x
        r.hold(far, 20)
        XCTAssertEqual(r.pal.body.pos.x, x0)
        guard case .resting(_, let until) = r.pal.mode else { return XCTFail("\(r.pal.mode)") }
        XCTAssertEqual(until, .infinity)
        // 累了：走两段就坐下歇
        var tired = run(.claude, strolls: true)
        tired.signals.energy = .tired
        tired.hold(far, 40)
        XCTAssertTrue(tired.ever { if case .resting(_, let u) = $0 { return u != .infinity }; return false })
        XCTAssertTrue(tired.everProp { $0 == .sweat })
        XCTAssertFalse(tired.ever { if case .performing = $0 { return true }; return false }, "no signature tricks when tired")
    }

    func testQuotaBarOnlyShowsWhileThePointerRestsOnIt() {
        var r = run(.codex)
        r.signals.quota = 0.5
        r.hold(far, 0.5)
        let body = r.pal.rect
        // 在旁边晃：不出条
        for i in 0..<60 { r.step(CGPoint(x: body.maxX + 20 + CGFloat(i % 7), y: body.midY)) }
        XCTAssertFalse(r.everProp { if case .quotaBar = $0 { return true }; return false })
        r.claim()
        XCTAssertTrue(r.pal.props.contains { $0.art == .quotaBar(.codex, lit: 3) })
    }

    func testFanningOnlyWorksAfterYouPlayedWithIt() {
        func fan(_ r: inout Run, seconds: Double) {
            let head = CGPoint(x: r.pal.rect.midX, y: r.pal.rect.minY - 40)
            let n = Int(seconds * 60)
            for i in 0..<n {
                let k = Double(i) / 60
                let x = head.x + CGFloat(sin(k * 2 * .pi / 0.3)) * 60
                r.step(CGPoint(x: x, y: head.y))
            }
        }
        for agent in AgentKind.allCases {
            var passive = run(agent)
            passive.hold(far, 0.3)
            fan(&passive, seconds: 2)
            XCTAssertFalse(passive.ever { if case .fanned = $0 { return true }; return false }, "\(agent) passive")
            var engaged = run(agent)
            engaged.claim()
            fan(&engaged, seconds: 1.5)
            XCTAssertTrue(engaged.ever { if case .fanned = $0 { return true }; return false }, "\(agent) engaged")
            XCTAssertTrue(engaged.everProp { if case .wind = $0 { return true }; return false })
        }
    }

    func testShakingWhileHeldDropsItemsAndLettingGoEndsItAtOnce() {
        for agent in AgentKind.allCases {
            var r = run(agent)
            r.claim()
            let p = CGPoint(x: r.pal.rect.midX, y: r.pal.rect.midY)
            _ = r.pal.input(.down(p: p, t: r.t), now: r.t)
            r.hold(CGPoint(x: p.x, y: p.y - 30), 0.3, buttons: 1)
            XCTAssertTrue(r.pal.isHeld, "\(agent)")
            for i in 0..<72 {
                let y = p.y - 60 + CGFloat(sin(Double(i) / 60 * 2 * .pi / 0.25)) * 30
                r.step(CGPoint(x: p.x, y: y), buttons: 1)
            }
            XCTAssertTrue(r.everProp { if case .pocket = $0 { return true }; return false }, "\(agent)")
            r.step(CGPoint(x: p.x, y: p.y - 60), buttons: 0)
            r.step(CGPoint(x: p.x, y: p.y - 60), buttons: 0)
            XCTAssertFalse(r.pal.props.contains { if case .pocket = $0.art { return true }; return false }, "\(agent)")
        }
    }

    func testSitsOnATrueWindowEndWithLegsAtMost5ptBelowTheEdge() {
        let window = Ledge(kind: .windowTop(id: 1, pid: 1), y: 300, x0: 100, x1: 190)
        var sat = false
        for agent in AgentKind.allCases {
            var r = run(agent, on: window, x: 145, strolls: true, frames: [1: CGRect(x: 100, y: 300, width: 90, height: 300)])
            r.hold(far, 120)
            for (m, f) in zip(r.modes, r.frames) {
                guard case .edgeSitting = m else { continue }
                sat = true
                XCTAssertLessThanOrEqual(f.pos.y, window.y + 5, "\(agent)")
                XCTAssertTrue(f.pos.x <= 100 + 20 || f.pos.x >= 190 - 20, "\(agent) sits at an end")
            }
        }
        XCTAssertTrue(sat)
        // 被别的窗口挡住切出来的一端不是真的边：不坐
        let cut = Ledge(kind: .windowTop(id: 1, pid: 1), y: 300, x0: 100, x1: 190)
        var r = run(.claude, on: cut, x: 145, strolls: true, frames: [1: CGRect(x: 40, y: 300, width: 400, height: 300)])
        r.hold(far, 60)
        XCTAssertFalse(r.ever { if case .edgeSitting = $0 { return true }; return false })
    }

    func testHopsToTheNeighbourWindowButNeverNextToThePointer() {
        let a = Ledge(kind: .windowTop(id: 1, pid: 1), y: 300, x0: 100, x1: 300)
        let b = Ledge(kind: .windowTop(id: 2, pid: 2), y: 320, x0: 350, x1: 650)
        let frames: [CGWindowID: CGRect] = [1: CGRect(x: 100, y: 300, width: 200, height: 300),
                                            2: CGRect(x: 350, y: 320, width: 300, height: 300)]
        for agent in AgentKind.allCases {
            var r = run(agent, on: a, x: 200, strolls: true, extra: [b], frames: frames)
            r.hold(far, 150)
            let landed = r.frames.contains { abs($0.pos.y - b.y) < 0.5 && $0.pos.x > 350 }
            XCTAssertTrue(landed, "\(agent) never hopped")
            // 落点离红绿灯够远
            let landing = r.modes.indices.dropFirst().first { i in
                if case .hopping = r.modes[i - 1], !{ if case .hopping = r.modes[i] { return true }; return false }() { return true }
                return false
            }
            if let i = landing { XCTAssertGreaterThanOrEqual(r.frames[i].pos.x, 350 + 84 - 0.5, "\(agent)") }
            else { XCTFail("\(agent) no landing frame") }

            var blocked = run(agent, on: a, x: 200, strolls: true, extra: [b], frames: frames)
            blocked.hold(CGPoint(x: 440, y: 300), 150)
            XCTAssertFalse(blocked.ever { if case .hopping = $0 { return true }; return false }, "\(agent) hopped next to the pointer")
        }
    }
}
