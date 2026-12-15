import CoreGraphics

/// 拖出来的几只自己凑在一起演的（分镜 v2 第二批）：S9 抛接、S10 一起坐程序坞、S25 分电、S21 学影子。
/// 和 MascotEnsemble 一样只出 MascotCue（相对脚底的偏移 + 片段 + 进度），外加共用的道具（飞着的球、递过去的电）。
/// 纯逻辑，可单测。飞的东西永远不接点击；指针靠近、有一只被叫去干活就收。
struct MascotCrew {
    struct Member {
        let key: String
        let agent: AgentKind
        let feet: CGPoint
        let size: CGSize
        let ledge: Ledge
        /// 0…1，没数据 nil。
        var quota: Double?
        /// 你最近 10 秒里跟它玩过。
        var engaged = false
        /// 指针停在它身上认领了。
        var claimed = false
        /// 它那个会话在干活 / 后台在跑：要去演干活，不凑热闹。
        var busy = false
    }

    struct Held {
        let key: String
        let agent: AgentKind
        /// 拎着的那只的身体矩形（舞台坐标）。
        let rect: CGRect
    }

    struct Output {
        var cues: [String: MascotCue] = [:]
        /// 挂在哪只身上一起画的道具。
        var props: [String: [StageProp]] = [:]
        /// S25：被认领的那只的搭档，也亮额度条。
        var peerBars: Set<String> = []
        /// 刚开演的那一幕（日志用）。
        var started: String?
    }

    static let rallyCooldown: Double = 300
    static let shareCooldown: Double = 240
    static let benchSettle: Double = 10
    static let mimicDwell: Double = 0.6

    private enum Act {
        case rally(thrower: String, catcher: String, volleys: Int, start: Double, bounce: (at: Double, from: CGPoint)?)
        case share(giver: String, taker: String, start: Double, shift: CGFloat)
        case bench(keys: [String], from: [String: CGFloat], to: [String: CGFloat], since: Double, leanKey: String?, leanAt: Double)
    }

    private var act: Act?
    private var still: [String: (feet: CGPoint, since: Double)] = [:]
    private var lastRally = -Double.infinity
    private var lastShare = -Double.infinity
    private var lastBenchEnd = -Double.infinity
    /// 分过电的那一对，之后一分钟里认领一只，另一只也亮额度条。
    private var sharedPair: (a: String, b: String, until: Double)?
    // S21 学影子
    private var shadowSince: (key: String, under: String, t: Double)?
    private var mimic: (under: String, held: String, start: Double, dx: CGFloat, faceLeft: Bool, lostAt: Double?, lastBeat: Double)?

    var isActing: Bool { act != nil || mimic != nil }

    mutating func update(_ members: [Member], held: Held?, pointer: PointerSample, now: Double,
                         frontPid: pid_t?, reserved: Set<String>, enabled: Bool) -> Output {
        var out = Output()
        guard enabled else { self = MascotCrew(); return out }
        let byKey = Dictionary(uniqueKeysWithValues: members.map { ($0.key, $0) })
        for m in members {
            if let s = still[m.key], hypot(s.feet.x - m.feet.x, s.feet.y - m.feet.y) < 2 { continue }
            still[m.key] = (m.feet, now)
        }
        still = still.filter { byKey[$0.key] != nil }
        func stillFor(_ k: String) -> Double { now - (still[k]?.since ?? now) }
        func pointerNear(_ m: Member, _ r: CGFloat) -> Bool {
            hypot(pointer.p.x - m.feet.x, pointer.p.y - (m.feet.y - m.size.height / 2)) < r
        }

        // S25 分过电的一对：认领一只，另一只也亮额度条
        if let pair = sharedPair {
            if now > pair.until { sharedPair = nil }
            else {
                if byKey[pair.a]?.claimed == true { out.peerBars.insert(pair.b) }
                if byKey[pair.b]?.claimed == true { out.peerBars.insert(pair.a) }
            }
        }

        stepMimic(byKey, held: held, now: now, out: &out)

        // 正在演的那一幕
        if let a = act {
            if let cues = step(a, byKey, pointer: pointer, now: now, reserved: reserved, out: &out) {
                out.cues.merge(cues) { a, _ in a }
            }
        }
        guard act == nil, mimic == nil, pointer.buttons == 0 else { return out }

        // 挑一幕开演：两只在同一平台、都闲着、都站稳了
        let calm = members.filter { !$0.busy && !reserved.contains($0.key) && !$0.claimed }
        // S10 一起坐程序坞：几只都在程序坞（或屏幕底）、本来就离得不远、都坐稳 10 秒
        if now - lastBenchEnd >= 30 {
            var ledges: [Ledge] = []
            for m in calm where (m.ledge.kind == .dockTop || m.ledge.kind == .floor) && !ledges.contains(m.ledge) {
                ledges.append(m.ledge)
            }
            for ledgeKey in ledges {
                let row = calm.filter { $0.ledge == ledgeKey }.sorted { $0.feet.x < $1.feet.x }
                guard row.count >= 2, let first = row.first, let last = row.last, last.feet.x - first.feet.x <= 320,
                      row.allSatisfy({ stillFor($0.key) >= Self.benchSettle && !pointerNear($0, 70) }) else { continue }
                let slots = Self.benchSlots(row)
                act = .bench(keys: row.map(\.key), from: Dictionary(uniqueKeysWithValues: row.map { ($0.key, 0) }),
                             to: slots, since: now, leanKey: nil, leanAt: now + 7)
                out.started = "bench \(row.map(\.agent.rawValue).joined(separator: ","))"
                return out
            }
        }
        let pairs = Self.pairs(calm)
        // S25 分电：一只累（20% 以下）、一只充足（50% 以上），相距 200pt 内
        if now - lastShare >= Self.shareCooldown {
            for (a, b) in pairs where abs(a.feet.x - b.feet.x) <= 200 {
                guard stillFor(a.key) >= 3, stillFor(b.key) >= 3, !pointerNear(a, 90), !pointerNear(b, 90),
                      let qa = a.quota, let qb = b.quota else { continue }
                let (giver, taker): (Member, Member)
                if qa <= 0.2, qb >= 0.5 { (giver, taker) = (b, a) }
                else if qb <= 0.2, qa >= 0.5 { (giver, taker) = (a, b) }
                else { continue }
                let gap = (giver.size.width + taker.size.width) / 2 + 4
                let toX = taker.feet.x < giver.feet.x ? giver.feet.x - gap : giver.feet.x + gap
                let shift = taker.ledge.clamp(x: toX, margin: taker.size.width / 2) - taker.feet.x
                act = .share(giver: giver.key, taker: taker.key, start: now, shift: shift)
                lastShare = now
                out.started = "share \(giver.agent.rawValue)→\(taker.agent.rawValue)"
                return out
            }
        }
        // S9 抛接：相距 40–220pt，不在你正用的那个 App 的窗口上沿
        if now - lastRally >= Self.rallyCooldown {
            for (a, b) in pairs where (40...220).contains(abs(a.feet.x - b.feet.x)) {
                if case .windowTop(_, let pid) = a.ledge.kind, pid == frontPid { continue }
                guard stillFor(a.key) >= 4, stillFor(b.key) >= 4, !pointerNear(a, 80), !pointerNear(b, 80) else { continue }
                let (thrower, catcher) = b.agent == .claude ? (b, a) : (a, b)
                // 平常扔一次就停；你刚跟其中一只玩过才来回扔几次
                let volleys = (a.engaged || b.engaged) ? 3 : 1
                act = .rally(thrower: thrower.key, catcher: catcher.key, volleys: volleys, start: now, bounce: nil)
                lastRally = now
                out.started = "rally \(thrower.agent.rawValue)→\(catcher.agent.rawValue) x\(volleys)"
                return out
            }
        }
        return out
    }

    // MARK: 各幕

    static let volleySeconds: Double = 1.2

    private mutating func step(_ a: Act, _ byKey: [String: Member], pointer: PointerSample, now: Double,
                               reserved: Set<String>, out: inout Output) -> [String: MascotCue]? {
        switch a {
        case .rally(let tk, let ck, let volleys, let start, let bounce):
            guard let t0 = byKey[tk], let c0 = byKey[ck], t0.ledge == c0.ledge,
                  !reserved.contains(tk), !reserved.contains(ck), !t0.busy, !c0.busy else { act = nil; return nil }
            let u = now - start
            let v = Int(u / Self.volleySeconds)
            guard v < volleys else { act = nil; return nil }
            let t = u - Double(v) * Self.volleySeconds
            let (thrower, catcher) = v % 2 == 0 ? (t0, c0) : (c0, t0)
            let dir: CGFloat = catcher.feet.x > thrower.feet.x ? 1 : -1
            let from = CGPoint(x: thrower.feet.x + dir * thrower.size.width * 0.35, y: thrower.feet.y - thrower.size.height - 2)
            let to = CGPoint(x: catcher.feet.x - dir * catcher.size.width * 0.3, y: catcher.feet.y - catcher.size.height - 2)
            var cues: [String: MascotCue] = [
                thrower.key: MascotCue(path: "stage.throw", beat: min(1, t / 0.7), faceLeft: dir < 0, passive: true),
                catcher.key: MascotCue(path: t >= 0.75 ? "stage.catch" : "stage.watchUp", beat: t >= 0.75 ? min(1, (t - 0.75) / 0.45) : 0,
                                       faceLeft: dir > 0, passive: true),
            ]
            if let b = bounce {
                // 球碰到你的指针弹回扔的那只，这一回合就收
                let k = min(1, (now - b.at) / 0.35)
                cues[catcher.key] = MascotCue(path: "stage.watchUp", beat: 0, faceLeft: dir > 0, passive: true)
                guard k < 1 else { act = nil; return cues }
                let p = CGPoint(x: b.from.x + (from.x - b.from.x) * k, y: b.from.y + (from.y - b.from.y) * k - 10 * sin(.pi * k))
                out.props[thrower.key, default: []].append(StageProp(art: .ball(t0.agent), center: p, cell: 2))
                return cues
            }
            if t >= 0.3, t < 0.8 {
                let k = CGFloat((t - 0.3) / 0.5)
                let peak = min(from.y, to.y) - 26
                let p = CGPoint(x: from.x + (to.x - from.x) * k,
                                y: (1 - k) * (1 - k) * from.y + 2 * (1 - k) * k * peak + k * k * to.y)
                out.props[thrower.key, default: []].append(StageProp(art: .ball(t0.agent), center: p, cell: 2))
                // 指针放在球路上：球弹回去，不用点
                if pointer.buttons == 0, hypot(pointer.p.x - p.x, pointer.p.y - p.y) <= 10 {
                    act = .rally(thrower: tk, catcher: ck, volleys: volleys, start: start, bounce: (now, p))
                    cues[catcher.key] = MascotCue(path: "stage.watchUp", beat: 0, faceLeft: dir > 0, passive: true)
                }
            }
            return cues

        case .share(let gk, let tk, let start, let shift):
            guard let giver = byKey[gk], let taker = byKey[tk], giver.ledge == taker.ledge,
                  !reserved.contains(gk), !reserved.contains(tk) else { act = nil; return nil }
            let u = now - start
            // 指针靠近就停（累的那只停在挪到的地方）
            let near = [giver, taker].contains { hypot(pointer.p.x - $0.feet.x, pointer.p.y - ($0.feet.y - $0.size.height / 2)) < 60 }
            guard u < 3.2, !near else {
                sharedPair = (gk, tk, now + 60)
                act = nil
                return nil
            }
            if giver.claimed { out.peerBars.insert(tk) }
            if taker.claimed { out.peerBars.insert(gk) }
            let walk = CGFloat(Self.ramp(u / 1.0))
            let offset = CGVector(dx: shift * walk, dy: 0)
            let takerFacesLeft = giver.feet.x < taker.feet.x
            var cues: [String: MascotCue] = [:]
            switch u {
            case ..<1.8:
                cues[tk] = MascotCue(path: "stage.droop", beat: u.truncatingRemainder(dividingBy: 1), offset: offset,
                                     faceLeft: takerFacesLeft, passive: true)
            case ..<2.4:
                cues[tk] = MascotCue(path: "stage.perk", beat: (u - 1.8) / 0.6, offset: offset, faceLeft: takerFacesLeft, passive: true)
            default:
                cues[tk] = MascotCue(path: "stage.sitRow", beat: ((u - 2.4) / 0.8).truncatingRemainder(dividingBy: 1), offset: offset,
                                     faceLeft: takerFacesLeft, passive: true)
            }
            if u >= 1.0, u < 1.8 {
                cues[gk] = MascotCue(path: "stage.give", beat: (u - 1.0) / 0.8, faceLeft: !takerFacesLeft, passive: true)
            } else if u >= 2.4 {
                cues[gk] = MascotCue(path: "stage.sitRow", beat: ((u - 2.4) / 0.8).truncatingRemainder(dividingBy: 1),
                                     faceLeft: !takerFacesLeft, passive: true)
            } else {
                cues[gk] = MascotCue(path: "stage.lookAround", beat: 0, faceLeft: !takerFacesLeft, passive: true)
            }
            // 1.2–1.8 秒：一颗它家颜色的电从满的那只飞到累的那只
            if u >= 1.2, u < 1.8 {
                let k = CGFloat((u - 1.2) / 0.6)
                let a = CGPoint(x: giver.feet.x, y: giver.feet.y - giver.size.height - 2)
                let b = CGPoint(x: taker.feet.x + offset.dx, y: taker.feet.y - taker.size.height / 2)
                let p = CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k - 14 * sin(.pi * k))
                out.props[gk, default: []].append(StageProp(art: .spark(giver.agent), center: p, cell: 2))
            }
            return cues

        case .bench(let keys, let from, let to, let since, let leanKey, let leanAt):
            // 有一只被拎走 / 被叫去干活：剩下的往中间挪；剩一只就散了
            let present = keys.compactMap { byKey[$0] }.filter { !$0.busy && !reserved.contains($0.key) }
            guard present.count >= 2, present.allSatisfy({ $0.ledge == present[0].ledge }) else {
                act = nil
                lastBenchEnd = now
                return nil
            }
            let u = now - since
            if present.count < keys.count {
                var current: [String: CGFloat] = [:]
                let k = CGFloat(Self.ramp(u / 0.9))
                for m in present { current[m.key] = (from[m.key] ?? 0) + ((to[m.key] ?? 0) - (from[m.key] ?? 0)) * k }
                let moved = present.map { m -> Member in
                    Member(key: m.key, agent: m.agent, feet: CGPoint(x: m.feet.x + (current[m.key] ?? 0), y: m.feet.y),
                           size: m.size, ledge: m.ledge)
                }
                let slots = Self.benchSlots(moved.sorted { $0.feet.x < $1.feet.x })
                var target: [String: CGFloat] = [:]
                for m in moved { target[m.key] = (slots[m.key] ?? 0) + (current[m.key] ?? 0) }
                act = .bench(keys: present.map(\.key), from: current, to: target, since: now, leanKey: nil, leanAt: now + 7)
                return step(act!, byKey, pointer: pointer, now: now, reserved: reserved, out: &out)
            }
            // 偶尔一只歪头靠着旁边那只
            var lean = leanKey
            var nextLean = leanAt
            if now >= leanAt {
                if lean == nil { lean = keys[Int(now * 7) % keys.count] ; nextLean = now + 1.6 }
                else { lean = nil; nextLean = now + 7 + Double(Int(now * 13) % 3) }
                act = .bench(keys: keys, from: from, to: to, since: since, leanKey: lean, leanAt: nextLean)
            }
            let k = CGFloat(Self.ramp(u / 0.9))
            // 都朝同一个方向（朝着屏幕中间那边）
            let mid = present.map(\.feet.x).reduce(0, +) / CGFloat(present.count)
            let facesLeft = mid > (present[0].ledge.x0 + present[0].ledge.x1) / 2
            var cues: [String: MascotCue] = [:]
            for m in present {
                let dx = (from[m.key] ?? 0) + ((to[m.key] ?? 0) - (from[m.key] ?? 0)) * k
                if u < 0.9, abs((to[m.key] ?? 0) - (from[m.key] ?? 0)) > 1 {
                    cues[m.key] = MascotCue(path: "stage.walk", beat: (u / 0.5).truncatingRemainder(dividingBy: 1),
                                            offset: CGVector(dx: dx, dy: 0), faceLeft: (to[m.key] ?? 0) < (from[m.key] ?? 0), passive: true)
                } else if m.key == lean {
                    // 靠向旁边那只
                    let neighborLeft = present.contains { $0.key != m.key && $0.feet.x + ((to[$0.key] ?? 0)) < m.feet.x + dx }
                    cues[m.key] = MascotCue(path: "stage.lean", beat: 0.5, offset: CGVector(dx: dx, dy: 0),
                                            faceLeft: neighborLeft, passive: true)
                } else {
                    cues[m.key] = MascotCue(path: "stage.sitRow", beat: ((u - 0.9) / 2.4).truncatingRemainder(dividingBy: 1),
                                            offset: CGVector(dx: dx, dy: 0), faceLeft: facesLeft, passive: true)
                }
            }
            return cues
        }
    }

    /// S21：拎着一只悬在另一只头顶上方停 0.6 秒，下面那只抬头学它；左右挪，下面那只慢半拍跟着；
    /// 猛地拎走，下面那只保持那个姿势半秒才发现你走了。
    private mutating func stepMimic(_ byKey: [String: Member], held: Held?, now: Double, out: inout Output) {
        func overhead(_ h: Held, _ m: Member) -> Bool {
            let gap = (m.feet.y - m.size.height) - h.rect.maxY
            return abs(h.rect.midX - m.feet.x) <= m.size.width * 0.9 + 6 && (6...220).contains(gap)
        }
        if var mm = mimic {
            guard let under = byKey[mm.under] else { mimic = nil; return }
            let u = now - mm.start
            if let h = held, h.key == mm.held, overhead(h, under), mm.lostAt == nil {
                let want = max(-22, min(22, h.rect.midX - under.feet.x))
                let room = under.ledge.clamp(x: under.feet.x + want, margin: under.size.width / 2) - under.feet.x
                mm.dx += (room - mm.dx) * 0.08  // 慢半拍
                mm.faceLeft = h.rect.midX < under.feet.x + mm.dx
                mm.lastBeat = (u / 1.2).truncatingRemainder(dividingBy: 1)
            } else if mm.lostAt == nil {
                mm.lostAt = now
            }
            if let lost = mm.lostAt, now - lost >= 0.5 { mimic = nil; return }
            mimic = mm
            out.cues[mm.under] = MascotCue(path: "stage.mimic", beat: mm.lastBeat, offset: CGVector(dx: mm.dx, dy: 0),
                                           faceLeft: mm.faceLeft, passive: false)
            return
        }
        guard let h = held, let under = byKey.values.filter({ $0.key != h.key && !$0.busy && overhead(h, $0) })
                .min(by: { abs($0.feet.x - h.rect.midX) < abs($1.feet.x - h.rect.midX) }) else {
            shadowSince = nil
            return
        }
        if shadowSince?.key != h.key || shadowSince?.under != under.key { shadowSince = (h.key, under.key, now) }
        guard let s = shadowSince, now - s.t >= Self.mimicDwell else { return }
        act = nil
        mimic = (under.key, h.key, now, 0, h.rect.midX < under.feet.x, nil, 0)
        out.started = "mimic \(h.agent.rawValue)→\(under.agent.rawValue)"
    }

    // MARK: 小工具

    private static func ramp(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return x * x * (3 - 2 * x)
    }

    /// 同一平台上两两一对（从左到右相邻的）。
    private static func pairs(_ ms: [Member]) -> [(Member, Member)] {
        var out: [(Member, Member)] = []
        let rows = Dictionary(grouping: ms) { $0.ledge.y.rounded() }
        for (_, row) in rows {
            let sorted = row.sorted { $0.feet.x < $1.feet.x }
            for i in sorted.indices.dropLast() where sorted[i].ledge == sorted[i + 1].ledge {
                out.append((sorted[i], sorted[i + 1]))
            }
        }
        return out.sorted { ($0.0.feet.x, $0.0.key) < ($1.0.feet.x, $1.0.key) }
    }

    /// 一排坐下的位子：以它们现在的中点为中心，一个身位挨一个身位，不出平台。返回每只要挪多少。
    static func benchSlots(_ row: [Member]) -> [String: CGFloat] {
        guard let ledge = row.first?.ledge else { return [:] }
        let spacing = (row.map(\.size.width).max() ?? 33) + 4
        let half = spacing * CGFloat(row.count - 1) / 2
        let mid = row.map(\.feet.x).reduce(0, +) / CGFloat(row.count)
        let center = min(max(mid, ledge.x0 + half + spacing / 2), ledge.x1 - half - spacing / 2)
        var out: [String: CGFloat] = [:]
        for (i, m) in row.enumerated() {
            out[m.key] = center - half + CGFloat(i) * spacing - m.feet.x
        }
        return out
    }
}
