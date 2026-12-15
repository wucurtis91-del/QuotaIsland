import XCTest
@testable import IslandPals

/// 岛外第二批（分镜 v2：S1 S3 S4 S5 S14 S16 S18 S23 S9 S10 S21 S25）。每个镜头既测「该演时演」，也测「不该打扰时不演」。
final class OutingActs2Tests: XCTestCase {
    let floor = Ledge(kind: .floor, y: 700, x0: 0, x1: 1000)
    private let far = CGPoint(x: 950, y: 40)
    private let dockNone = DockInfo(edge: .hidden, thickness: 0, autohide: false, shelf: nil, shelfSource: "none")

    // MARK: 数据

    func testMindTurnsSessionChangesIntoMomentsAndMergesRepeats() {
        var mind = OutingMind()
        var s = OutingSignals()
        s.sessionKey = "k"
        XCTAssertEqual(mind.update(s, now: 0), [])
        // S16 派出两只子代理；回来一只、紧接着又回来一只：合成一次
        s.subagents = 2
        XCTAssertEqual(mind.update(s, now: 1), [.clonesOut(2)])
        s.subagents = 1
        XCTAssertEqual(mind.update(s, now: 2), [.clonesBack])
        s.subagents = 0
        XCTAssertEqual(mind.update(s, now: 2.5), [])
        // S18 新交付文件：30 秒内的合成一次
        s.outputs = 1
        XCTAssertEqual(mind.update(s, now: 3), [.deliverable])
        s.outputs = 2
        XCTAssertEqual(mind.update(s, now: 10), [])
        s.outputs = 3
        XCTAssertEqual(mind.update(s, now: 40), [.deliverable])
        // S23 上下文到 85%；岛上的「正在压缩」一分钟内和它合成一次
        s.contextHigh = true
        XCTAssertEqual(mind.update(s, now: 41), [.compact])
        XCTAssertFalse(mind.noteCompacting(now: 50))
        XCTAssertTrue(mind.noteCompacting(now: 102))
        // S1 等你的那件事处理掉了
        s.waiting = true
        XCTAssertEqual(mind.update(s, now: 103), [])
        s.waiting = false
        XCTAssertEqual(mind.update(s, now: 104), [.waitingResolved])
        // 换了会话：当刚开始看，不演
        s.sessionKey = "other"
        s.subagents = 3
        XCTAssertEqual(mind.update(s, now: 105), [])
    }

    func testMindSeesTheForecastFlipAndYouWalkingAway() {
        var mind = OutingMind()
        var s = OutingSignals()
        let cycle = Date(timeIntervalSince1970: 1000)
        s.cycle = cycle
        XCTAssertEqual(mind.update(s, now: 0), [])
        s.runsShort = true
        XCTAssertEqual(mind.update(s, now: 1), [.tide(cycle: cycle)])
        XCTAssertEqual(mind.update(s, now: 2), [])
        s.idle = 299
        XCTAssertEqual(mind.update(s, now: 3), [])
        s.idle = 301
        XCTAssertEqual(mind.update(s, now: 4), [.away(true)])
        s.idle = 0.5
        XCTAssertEqual(mind.update(s, now: 5), [.away(false)])
    }

    func testSignalsReadOutputsContextAndWaitingWithoutTheFileName() {
        let now = Date()
        var s = PalSession(key: "k", agent: .claude, sessionId: "k", title: "k", startedAt: now, enteredAt: now,
                           lastEventAt: now, activity: .typing, activityAt: now)
        s.outputs = ["/tmp/a/report.md", "/tmp/a/shot.png"]
        s.contextUsed = 180_000
        s.contextLimit = 200_000
        s.subagents = 2
        let sig = OutingSignals.derive(agent: .claude, key: "k", sessions: [s], mood: .normal, quota: nil, now: now)
        XCTAssertEqual(sig.outputs, 2)
        XCTAssertEqual(sig.lastOutput, .image)
        XCTAssertTrue(sig.contextHigh)
        XCTAssertEqual(sig.subagents, 2)
        XCTAssertFalse(sig.waiting)
        s.waiting = true
        let waiting = OutingSignals.derive(agent: .claude, key: "k", sessions: [s], mood: .normal, quota: nil, now: now)
        XCTAssertTrue(waiting.waiting)
        XCTAssertEqual(waiting.subagents, 0)
        XCTAssertEqual(OutputKind.of("x/notes.md"), .document)
        XCTAssertEqual(OutputKind.of("x/main.swift"), .code)
    }

    // MARK: 角色

    private struct Run {
        var pal: PalBehavior
        var world: PhysicsWorld
        var signals = OutingSignals()
        var t = 0.0
        var modes: [PalBehavior.Mode] = []
        var props: [[StageProp]] = []
        var events: [BehaviorEvent] = []

        mutating func hold(_ p: CGPoint, _ seconds: Double, buttons: Int = 0) {
            for _ in 0..<max(1, Int(seconds * 60)) { step(p, buttons: buttons) }
        }

        mutating func step(_ p: CGPoint, buttons: Int = 0) {
            t += 1 / 60
            pal.feed(signals: signals, now: t)
            let (_, ev) = pal.tick(now: t, dt: 1 / 60, pointer: PointerSample(t: t, p: p, buttons: buttons), world: world, island: .zero)
            modes.append(pal.mode)
            props.append(pal.props)
            events += ev
        }

        mutating func claim() {
            let body = pal.rect
            hold(CGPoint(x: 950, y: 40), 0.1)
            step(CGPoint(x: body.midX, y: body.midY))
            hold(CGPoint(x: body.midX, y: body.midY), 0.6)
        }

        func skits() -> [String] {
            var out: [String] = []
            for m in modes {
                if case .skit(let k, _, _, _) = m, out.last != k.name { out.append(k.name) }
            }
            return out
        }
        func ever(_ f: (PalBehavior.Mode) -> Bool) -> Bool { modes.contains(where: f) }
        func everProp(_ f: (PropArt) -> Bool) -> Bool { props.contains { $0.contains { f($0.art) } } }
        func fx(_ f: (FXKind) -> Bool) -> Int {
            events.filter { if case .fx(let k, _) = $0 { return f(k) }; return false }.count
        }
        var wantsHome: Bool { events.contains(.goHome) }
    }

    private func run(_ agent: AgentKind = .claude, x: CGFloat = 300, canNap: Bool = true) -> Run {
        var config = PalBehavior.Config(agent: agent)
        config.strolls = false
        config.canNap = canNap
        let world = PhysicsWorld(size: CGSize(width: 1000, height: 700), ledges: [floor])
        var r = Run(pal: PalBehavior(body: .standing(on: floor, x: x), now: 0, config: config, seed: 7), world: world)
        r.signals.sessionKey = "k"
        r.hold(CGPoint(x: 950, y: 40), 0.2)
        return r
    }

    func testPushAlternatesRocketAndFireworksInPlaceWithoutLeaving() {
        OutingMemory.launches = [:]
        for agent in AgentKind.allCases {
            var r = run(agent)
            let x0 = r.pal.body.pos.x
            r.pal.launch(now: r.t)
            r.hold(far, 2.3)
            r.pal.launch(now: r.t)
            r.hold(far, 2.3)
            XCTAssertEqual(r.skits(), ["rocket", "fireworks"], "\(agent)")
            XCTAssertEqual(r.fx { $0 == .rocket }, 1, "\(agent)")
            XCTAssertEqual(r.fx { if case .fireworks = $0 { return true }; return false }, 1, "\(agent)")
            // 原地演，不走动；演完回到闲着
            XCTAssertEqual(r.pal.body.pos.x, x0, accuracy: 0.5, "\(agent)")
            guard case .idle = r.pal.mode else { return XCTFail("\(agent) \(r.pal.mode)") }
            XCTAssertNotNil(StageSpriteCache.stageClip(for: agent, path: "stage.watchUp"), "\(agent)")
        }
    }

    func testCommitDropsOneCoinPerBurstAndShowsTodaysCoinsWhenClaimed() {
        OutingMemory.coins = [:]
        var r = run(.claude)
        XCTAssertEqual(r.pal.noteCommit(now: r.t).count, 1)
        XCTAssertEqual(r.pal.noteCommit(now: r.t + 3).count, 0)
        XCTAssertEqual(r.pal.noteCommit(now: r.t + 21).count, 1)
        XCTAssertEqual(OutingMemory.coinsToday(.claude), 2)
        XCTAssertFalse(r.everProp { if case .coinRow = $0 { return true }; return false })
        r.claim()
        XCTAssertTrue(r.everProp { $0 == .coinRow(2) })
    }

    func testDeliverableIsStampedOnceAndClaimShowsItsKindOnly() {
        for agent in AgentKind.allCases {
            var r = run(agent)
            r.signals.outputs = 1
            r.signals.lastOutput = .document
            r.hold(far, 2.8)
            XCTAssertEqual(r.skits(), ["stamp"], "\(agent)")
            XCTAssertTrue(r.everProp { $0 == .paper(agent, 2) }, "\(agent) stamped")
            XCTAssertTrue(r.everProp { $0 == .paper(agent, 3) }, "\(agent) folded")
            r.claim()
            XCTAssertTrue(r.props.last?.contains { $0.art == .fileIcon(.document) } ?? false, "\(agent)")
        }
    }

    func testContextFillingUpPacksPapersIntoACubeAndComesBackToTheSameSpot() {
        for agent in AgentKind.allCases {
            var r = run(agent)
            let x0 = r.pal.body.pos.x
            r.signals.contextHigh = true
            r.hold(far, 3.2)
            XCTAssertEqual(r.skits(), ["compact"], "\(agent)")
            XCTAssertTrue(r.everProp { $0 == .stack(4) }, "\(agent)")
            XCTAssertTrue(r.everProp { $0 == .cube(agent) }, "\(agent)")
            XCTAssertEqual(r.pal.body.pos.x, x0, accuracy: 0.5, "\(agent)")
        }
    }

    func testTideRisesOncePerQuotaCycle() {
        OutingMemory.tideCycles = [:]
        let cycle = Date(timeIntervalSince1970: 5000)
        var r = run(.claude)
        r.signals.cycle = cycle
        r.signals.runsShort = true
        r.hold(far, 3.5)
        XCTAssertEqual(r.skits(), ["tide"])
        XCTAssertTrue(r.everProp { $0 == .stone })
        XCTAssertTrue(r.everProp { if case .water = $0 { return true }; return false })
        // 同一个周期又翻回来、再翻过去：不再演
        r.signals.runsShort = false
        r.hold(far, 0.3)
        r.signals.runsShort = true
        r.hold(far, 3.5)
        XCTAssertEqual(r.skits(), ["tide"])
        // 别的出岛（新的一只）同一个周期也不演
        var again = run(.claude)
        again.signals.cycle = cycle
        again.signals.runsShort = true
        again.hold(far, 3.5)
        XCTAssertEqual(again.skits(), [])
    }

    func testSubagentsTrailAsClonesAndShowFaintlyWhenClaimed() {
        var r = run(.claude)
        r.signals.subagents = 2
        r.hold(far, 2.8)
        XCTAssertEqual(r.skits(), ["clonesOut2"])
        XCTAssertTrue(r.everProp { if case .clone(.claude, _) = $0 { return true }; return false })
        r.claim()
        let faint = r.props.last?.filter { if case .clone = $0.art { return true }; return false } ?? []
        XCTAssertEqual(faint.count, 2)
        XCTAssertTrue(faint.allSatisfy { $0.opacity < 0.5 })
        r.hold(far, 2)
        r.signals.subagents = 0
        r.hold(far, 2)
        XCTAssertEqual(r.skits(), ["clonesOut2", "clonesBack"])
        XCTAssertTrue(r.everProp { $0 == .cargo(.claude) })
        // 子代理结束不等于成功：不放庆祝
        XCTAssertEqual(r.fx { $0 == .sparkle }, 0)
    }

    func testKnockWaitsAndKnocksSoftlyOnceThenGoesHomeWhenYouAnswer() {
        for agent in AgentKind.allCases {
            var r = run(agent)
            r.signals.waiting = true
            r.hold(far, 0.2)
            r.pal.planKnock(now: r.t)
            r.hold(far, 4)
            XCTAssertEqual(r.skits(), ["knock"], "\(agent)")
            guard case .watching(_, false) = r.pal.mode else { return XCTFail("\(agent) \(r.pal.mode)") }
            // 90 秒后再轻敲一下，之后安静坐着
            r.hold(far, 88)
            XCTAssertEqual(r.skits(), ["knock", "knockSoft"], "\(agent)")
            r.hold(far, 60)
            XCTAssertEqual(r.skits(), ["knock", "knockSoft"], "\(agent)")
            XCTAssertFalse(r.wantsHome)
            // 你处理掉了：松口气，回岛
            r.signals.waiting = false
            r.hold(far, 3)
            XCTAssertEqual(r.skits().last, "relieved", "\(agent)")
            XCTAssertTrue(r.wantsHome, "\(agent)")
        }
    }

    func testKnockIsSkippedWhenTheWaitEndedOnTheWay() {
        var r = run(.codex)
        r.signals.waiting = false
        r.hold(far, 0.2)
        r.pal.planKnock(now: r.t)
        r.hold(far, 3)
        XCTAssertEqual(r.skits(), ["relieved"])
        XCTAssertTrue(r.wantsHome)
    }

    func testNoteSitsFifteenSecondsOpensOnHoverAndNeverJumps() {
        var r = run(.antigravity)
        r.pal.planNote(now: r.t)
        r.hold(far, 1)
        XCTAssertTrue(r.everProp { $0 == .note(.antigravity, open: false) })
        // 指针停在纸条上半秒：翘起来
        let noteProp = r.props.last!.first { if case .note = $0.art { return true }; return false }!
        r.hold(noteProp.center, 0.7)
        XCTAssertTrue(r.props.last?.contains { $0.art == .note(.antigravity, open: true) } ?? false)
        XCTAssertFalse(r.wantsHome)
        r.hold(far, 14)
        XCTAssertTrue(r.wantsHome)
    }

    func testWalkingAwaySleepsAfterAYawnAndWakesQuietly() {
        var r = run(.robotLike)
        r.signals.idle = 400
        r.hold(far, 3)
        XCTAssertEqual(r.skits(), ["yawn"])
        guard case .sleeping = r.pal.mode else { return XCTFail("\(r.pal.mode)") }
        r.signals.idle = 0.2
        r.hold(far, 1.5)
        XCTAssertEqual(r.skits(), ["yawn", "wake"])
        XCTAssertFalse(r.ever { if case .stunned = $0 { return true }; return false })
    }

    func testNoNapOnShortStaysOrWhileTheSessionIsWorking() {
        var short = run(.claude, canNap: false)
        short.signals.idle = 400
        short.hold(far, 3)
        XCTAssertEqual(short.skits(), [])
        var busy = run(.claude)
        busy.signals.work = .typing
        busy.hold(far, 1)
        busy.signals.idle = 400
        busy.hold(far, 3)
        XCTAssertFalse(busy.ever { if case .sleeping = $0 { return true }; return false })
        // 短停留快到点：打个哈欠再回岛
        var yawn = run(.claude, canNap: false)
        yawn.pal.yawnThenHome(now: yawn.t)
        yawn.hold(far, 2.5)
        XCTAssertEqual(yawn.skits(), ["yawn"])
        XCTAssertTrue(yawn.wantsHome)
    }

    func testSkitsStepAsideForAPassingPointerUnlessYouAreInvolved() {
        var r = run(.claude)
        r.signals.outputs = 1
        r.hold(far, 0.3)
        guard case .skit = r.pal.mode else { return XCTFail("\(r.pal.mode)") }
        // 指针以 200pt/s 朝它过来：让路，不挡你（这一段就不演了）
        let body = r.pal.rect
        for i in 0..<120 {
            r.step(CGPoint(x: body.minX - 120 + CGFloat(i) * 2.4, y: body.midY))
        }
        XCTAssertTrue(r.ever { if case .yielding = $0 { return true }; return false })
    }

    // MARK: 落脚点

    func testKnockSpotNeedsExactlyOneVisibleWindowOfThatApp() {
        let w1 = Ledge(kind: .windowTop(id: 11, pid: 500), y: 300, x0: 100, x1: 800)
        let w2 = Ledge(kind: .windowTop(id: 12, pid: 500), y: 420, x0: 200, x1: 700)
        let other = Ledge(kind: .windowTop(id: 13, pid: 600), y: 200, x0: 100, x1: 600)
        var world = World(size: CGSize(width: 1000, height: 800), menuBarHeight: 37, cutout: .zero, dock: dockNone, windowLedges: [w1, other], dockLedge: nil, floor: floor,
                          windowFrames: [11: CGRect(x: 100, y: 300, width: 700, height: 400),
                                         13: CGRect(x: 100, y: 200, width: 500, height: 300)])
        let spot = EscapeScript.knockSpot(world: world, pids: [500], safeTop: 37, halfWidth: 16)
        XCTAssertNotNil(spot)
        if let spot {
            XCTAssertEqual(spot.y, 300)
            // 中间偏右，离两头的按钮都远
            XCTAssertGreaterThan(spot.x, 100 + 90)
            XCTAssertLessThan(spot.x, 800 - 40)
        }
        // 同一个 App 两个窗口：认不准，不去
        world.windowLedges.append(w2)
        world.windowFrames[12] = CGRect(x: 200, y: 420, width: 500, height: 300)
        XCTAssertNil(EscapeScript.knockSpot(world: world, pids: [500], safeTop: 37, halfWidth: 16))
        // 贴顶最大化：不去
        let maxed = Ledge(kind: .windowTop(id: 21, pid: 700), y: 40, x0: 0, x1: 1000)
        let top = World(size: CGSize(width: 1000, height: 800), menuBarHeight: 37, cutout: .zero, dock: dockNone, windowLedges: [maxed], dockLedge: nil, floor: floor,
                        windowFrames: [21: CGRect(x: 0, y: 40, width: 1000, height: 760)])
        XCTAssertNil(EscapeScript.knockSpot(world: top, pids: [700], safeTop: 37, halfWidth: 16))
        XCTAssertNil(EscapeScript.knockSpot(world: world, pids: [], safeTop: 37, halfWidth: 16))
    }

    // MARK: 几只一起（S9 S10 S21 S25）

    private func member(_ key: String, _ agent: AgentKind, x: CGFloat, on ledge: Ledge, quota: Double? = 0.8) -> MascotCrew.Member {
        MascotCrew.Member(key: key, agent: agent, feet: CGPoint(x: x, y: ledge.y), size: CGSize(width: 33, height: 30),
                          ledge: ledge, quota: quota)
    }

    private func runCrew(_ crew: inout MascotCrew, _ ms: [MascotCrew.Member], from t0: Double, seconds: Double,
                         pointer: CGPoint = CGPoint(x: 950, y: 40), held: MascotCrew.Held? = nil,
                         frontPid: pid_t? = nil) -> [MascotCrew.Output] {
        var outs: [MascotCrew.Output] = []
        var t = t0
        while t < t0 + seconds {
            t += 1 / 30
            outs.append(crew.update(ms, held: held, pointer: PointerSample(t: t, p: pointer, buttons: 0), now: t,
                                    frontPid: frontPid, reserved: [], enabled: true))
        }
        return outs
    }

    func testTwoIdlePalsOnAWindowThrowOnceAndNeverOnTheWindowYouUse() {
        let win = Ledge(kind: .windowTop(id: 5, pid: 42), y: 300, x0: 100, x1: 900)
        let ms = [member("a", .claude, x: 300, on: win), member("b", .codex, x: 450, on: win)]
        var crew = MascotCrew()
        let outs = runCrew(&crew, ms, from: 0, seconds: 7)
        XCTAssertTrue(outs.contains { $0.started == "rally claude→codex x1" })
        XCTAssertTrue(outs.contains { $0.props["a"]?.contains { $0.art == .ball(.claude) } ?? false })
        XCTAssertTrue(outs.allSatisfy { $0.cues.values.allSatisfy { $0.passive } })
        // 你正在用的就是这个窗口：不扔
        var busy = MascotCrew()
        let none = runCrew(&busy, ms, from: 0, seconds: 7, frontPid: 42)
        XCTAssertFalse(none.contains { $0.started?.hasPrefix("rally") ?? false })
    }

    func testBallBouncesOffThePointerWithoutAClick() {
        let win = Ledge(kind: .windowTop(id: 5, pid: 42), y: 300, x0: 100, x1: 900)
        let ms = [member("a", .claude, x: 300, on: win), member("b", .codex, x: 450, on: win)]
        var crew = MascotCrew()
        var outs = runCrew(&crew, ms, from: 0, seconds: 4.3)
        guard let start = outs.firstIndex(where: { $0.started != nil }) else { return XCTFail("no rally") }
        XCTAssertNotNil(start)
        // 先看一眼球半路会经过哪儿（照抄一份往后演），再把指针提前放在那儿等着
        var peek = crew
        let ahead = runCrew(&peek, ms, from: 4.3, seconds: 0.3)
        guard let mid = ahead.last?.props["a"]?.first?.center else { return XCTFail("no ball") }
        outs = runCrew(&crew, ms, from: 4.3, seconds: 1.0, pointer: mid)
        XCTAssertFalse(outs.contains { $0.cues["b"]?.path == "stage.catch" })
        // 没挡的那一份照常接住
        XCTAssertTrue(runCrew(&peek, ms, from: 4.6, seconds: 0.7).contains { $0.cues["b"]?.path == "stage.catch" })
    }

    func testTiredPalWalksOverAndGetsAShareOfEnergy() {
        let ms = [member("a", .claude, x: 300, on: floor, quota: 0.1), member("b", .antigravity, x: 420, on: floor, quota: 0.9)]
        var crew = MascotCrew()
        let outs = runCrew(&crew, ms, from: 0, seconds: 7)
        XCTAssertTrue(outs.contains { $0.started == "share antigravity→claude" })
        XCTAssertTrue(outs.contains { $0.props["b"]?.contains { $0.art == .spark(.antigravity) } ?? false })
        let walked = outs.compactMap { $0.cues["a"]?.offset.dx }.max() ?? 0
        XCTAssertGreaterThan(walked, 60)
        // 两只都不累：不分
        var calm = MascotCrew()
        let fine = [member("a", .claude, x: 300, on: floor, quota: 0.6), member("b", .codex, x: 420, on: floor, quota: 0.9)]
        XCTAssertFalse(runCrew(&calm, fine, from: 0, seconds: 7).contains { $0.started?.hasPrefix("share") ?? false })
    }

    func testPalsOnTheDockSitInARowAndCloseTheGapWhenOneIsTaken() {
        let dock = Ledge(kind: .dockTop, y: 640, x0: 200, x1: 800)
        let ms = [member("a", .claude, x: 300, on: dock), member("b", .codex, x: 380, on: dock), member("c", .antigravity, x: 520, on: dock)]
        var crew = MascotCrew()
        var outs = runCrew(&crew, ms, from: 0, seconds: 14)
        XCTAssertTrue(outs.contains { $0.started == "bench claude,codex,antigravity" })
        guard let seated = outs.last?.cues else { return XCTFail() }
        let xs = ms.map { $0.feet.x + (seated[$0.key]?.offset.dx ?? 0) }.sorted()
        XCTAssertEqual(xs[1] - xs[0], 37, accuracy: 0.5)
        XCTAssertEqual(xs[2] - xs[1], 37, accuracy: 0.5)
        // 被动坐着：不算你在玩，不延长停留
        XCTAssertTrue(seated.values.allSatisfy { $0.passive })
        // 拎走中间那只：剩下两只往中间挪
        outs = runCrew(&crew, [ms[0], ms[2]], from: 14, seconds: 1.5)
        guard let after = outs.last?.cues, let a = after["a"], let c = after["c"] else { return XCTFail() }
        XCTAssertEqual((ms[2].feet.x + c.offset.dx) - (ms[0].feet.x + a.offset.dx), 37, accuracy: 0.5)
    }

    func testHoldingOneOverAnotherMakesItMimicAndHoldThePoseAMoment() {
        let ms = [member("a", .claude, x: 400, on: floor)]
        var crew = MascotCrew()
        let over = MascotCrew.Held(key: "b", agent: .codex, rect: CGRect(x: 384, y: 560, width: 33, height: 30))
        var outs = runCrew(&crew, ms, from: 0, seconds: 0.4, held: over)
        XCTAssertFalse(outs.contains { $0.cues["a"] != nil })
        outs = runCrew(&crew, ms, from: 0.4, seconds: 1, held: over)
        XCTAssertTrue(outs.contains { $0.started == "mimic codex→claude" })
        XCTAssertEqual(outs.last?.cues["a"]?.path, "stage.mimic")
        // 猛地拎走：下面那只保持半秒，才发现你走了
        let away = MascotCrew.Held(key: "b", agent: .codex, rect: CGRect(x: 800, y: 100, width: 33, height: 30))
        outs = runCrew(&crew, ms, from: 1.4, seconds: 0.3, held: away)
        XCTAssertEqual(outs.last?.cues["a"]?.path, "stage.mimic")
        outs = runCrew(&crew, ms, from: 1.7, seconds: 0.5, held: away)
        XCTAssertNil(outs.last?.cues["a"])
    }

    func testBatchTwoClipsExistForEveryMascot() {
        let paths = ["stage.watchUp", "stage.sleep", "stage.wake", "stage.yawn", "stage.squash", "stage.stamp", "stage.tide",
                     "stage.relieved", "stage.note", "stage.throw", "stage.catch", "stage.give", "stage.droop", "stage.perk",
                     "stage.sitRow", "stage.lean", "stage.mimic", "stage.knock"]
        for agent in AgentKind.allCases {
            for p in paths {
                XCTAssertNotNil(StageSpriteCache.stageClip(for: agent, path: p), "\(agent) \(p)")
            }
        }
    }
}

private extension AgentKind {
    static let robotLike: AgentKind = .codex
}
