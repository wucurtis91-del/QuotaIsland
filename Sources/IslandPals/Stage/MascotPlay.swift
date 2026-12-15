import CoreGraphics

/// A stage cue is relative to the feet on the ledge, so it rides a moving window.
struct MascotCue {
    var path: String
    var beat: Double
    var offset: CGVector = .zero
    var faceLeft = false
    /// 几只自己凑在一起演的（S9 抛接、S10 一起坐、S25 分电）：不算你在跟它玩，不延长它在外面的时间。
    var passive = false
}

private func ramp(_ t: Double) -> Double {
    let x = min(1, max(0, t))
    return x * x * (3 - 2 * x)
}

/// Fires once per visit, allowing a little natural hand jitter.
struct PointerDwell {
    private var anchor: CGPoint?
    private var since = 0.0
    private var fired = false

    mutating func sample(_ p: PointerSample, inside: Bool) -> Bool {
        guard inside, p.buttons == 0 else { self = PointerDwell(); return false }
        guard !fired else { return false }
        if let anchor, hypot(anchor.x - p.p.x, anchor.y - p.p.y) <= 7 {
            if p.t - since >= 0.55 { fired = true }
        } else {
            anchor = p.p
            since = p.t
        }
        return fired
    }
}

struct SoloReach {
    private var dwell = PointerDwell()
    private var start: Double?
    private var height: CGFloat = 0
    private var left = false

    mutating func frame(pointer: PointerSample, feet: CGPoint, size: CGSize, agent: AgentKind) -> MascotCue? {
        let gap = feet.y - size.height - pointer.p.y
        let overhead = abs(pointer.p.x - feet.x) <= size.width * 0.65 && (3...65).contains(gap)
        if dwell.sample(pointer, inside: overhead), start == nil {
            start = pointer.t
            left = pointer.p.x < feet.x
            height = min(gap, 36)
        }
        guard let start else { return nil }
        let beat = (pointer.t - start) / 1.1
        guard beat < 1 else { self.start = nil; return nil }
        let lift: CGFloat
        switch agent {
        case .claude: lift = height * sin(.pi * ramp((beat - 0.31) / 0.55))
        case .codex: lift = 0  // Its antenna telescopes while both feet stay planted.
        case .antigravity: lift = height * ramp(beat / 0.42) * (1 - ramp((beat - 0.61) / 0.39))
        }
        return MascotCue(path: "stage.reach", beat: beat, offset: CGVector(dx: 0, dy: -lift), faceLeft: left)
    }
}

struct MascotEnsemble {
    struct Member {
        let key: String
        let agent: AgentKind
        let feet: CGPoint
        let size: CGSize
        let ledge: Ledge
    }

    private enum Play { case greeting, wave, tower }
    private struct Scene {
        let play: Play
        let start: Double
        let cast: [Member] // gesture order; for towers, bottom, middle, top, then spotters
        let offsets: [CGVector]
        var released: Set<String> = []

        var duration: Double {
            switch play {
            case .greeting: return 1.6
            case .wave: return 0.65 + 0.16 * Double(cast.count - 1)
            case .tower: return 3.0
            }
        }

        func cue(at i: Int, elapsed t: Double) -> MascotCue {
            let member = cast[i]
            let target = offsets[i]
            switch play {
            case .greeting:
                let travel = ramp(t / 0.38) * (1 - ramp((t - 1.15) / 0.45))
                let beat = min(1, max(0, (t - 0.25 - 0.12 * Double(i)) / 0.95))
                return MascotCue(path: "stage.greet", beat: beat,
                                 offset: CGVector(dx: target.dx * travel, dy: 0), faceLeft: i == 1)
            case .wave:
                let beat = min(1, max(0, (t - 0.16 * Double(i)) / 0.65))
                let amplitude: CGFloat = member.agent == .antigravity ? 18 : (member.agent == .claude ? 7 : 0)
                return MascotCue(path: "stage.wave", beat: beat,
                                 offset: CGVector(dx: 0, dy: -amplitude * sin(.pi * beat)),
                                 faceLeft: cast[0].feet.x > cast[cast.count - 1].feet.x)
            case .tower:
                let level = i < 3 ? Double(i) : 0
                let up = ramp((t - level * 0.22) / 0.53)
                let down = ramp((t - (2.02 + (2 - level) * 0.18)) / 0.57)
                let travel = up * (1 - down)
                let hop = i == 1 || i == 2 ? 9 * (sin(.pi * up) + sin(.pi * down)) : 0
                let beat = min(1, max(0, (t - 0.64) / 1.65))
                return MascotCue(path: i == 2 ? "stage.reach" : "stage.brace", beat: beat,
                                 offset: CGVector(dx: target.dx * travel, dy: target.dy * travel - hop),
                                 faceLeft: i > 2 && target.dx + member.feet.x > cast[0].feet.x + offsets[0].dx)
            }
        }
    }

    private var scene: Scene?
    private var focus: Set<String> = []
    private var dwell = PointerDwell()
    private var swipeStart: PointerSample?
    private var pairsSince: [Set<String>: Double] = [:]
    private var greeted: Set<Set<String>> = []
    private(set) var groupGestureMembers: Set<String> = []

    /// `pointerGestures`：指针划过一排挥手、停在一排上面叠罗汉，要你最近跟其中一只玩过才有；两只碰面打招呼不用。
    mutating func update(_ members: [Member], pointer: PointerSample, enabled: Bool,
                         pointerGestures: Bool = true) -> [String: MascotCue] {
        guard enabled else { self = MascotEnsemble(); return [:] }
        let groups = Self.groups(members)
        let pairs = groups.filter { $0.count == 2 }
        let presentPairs = Set(pairs.map { Set($0.map(\.key)) })
        pairsSince = pairsSince.filter { presentPairs.contains($0.key) }
        greeted.formIntersection(presentPairs)
        for pair in presentPairs where pairsSince[pair] == nil { pairsSince[pair] = pointer.t }

        let group = !pointerGestures ? [] : groups.first { row in
            guard row.count >= 3, let first = row.first, let last = row.last else { return false }
            let head = row.map { $0.feet.y - $0.size.height }.min()!
            return (first.feet.x - 28...last.feet.x + 28).contains(pointer.p.x)
                && (head - 95...head + 9).contains(pointer.p.y)
        } ?? []
        let keys = Set(group.map(\.key))
        groupGestureMembers = keys
        if keys != focus || pointer.buttons != 0 {
            focus = keys
            dwell = PointerDwell()
            swipeStart = nil
        }

        if scene == nil, pointer.buttons == 0 {
            if !group.isEmpty {
                if let ordered = swipe(group, pointer: pointer) {
                    scene = Scene(play: .wave, start: pointer.t, cast: ordered,
                                  offsets: ordered.map { _ in .zero })
                } else if dwell.sample(pointer, inside: true) {
                    scene = Self.tower(group, pointer: pointer)
                }
            }
            if scene == nil, let pair = pairs.first(where: {
                let keys = Set($0.map(\.key))
                return !greeted.contains(keys) && pointer.t - (pairsSince[keys] ?? pointer.t) >= 0.85
            }) {
                let a = pair[0], b = pair[1]
                let halfGap = (a.size.width + b.size.width) / 4
                if a.ledge.width >= halfGap * 4 {
                    let x = a.ledge.clamp(x: (a.feet.x + b.feet.x) / 2, margin: halfGap * 2)
                    scene = Scene(play: .greeting, start: pointer.t, cast: pair,
                                  offsets: [CGVector(dx: x - halfGap - a.feet.x, dy: 0),
                                            CGVector(dx: x + halfGap - b.feet.x, dy: 0)])
                    greeted.insert(Set(pair.map(\.key)))
                }
            }
        }
        guard var active = scene else { return [:] }
        // A changed/split platform or a grabbed actor stops supporting the levels above it.
        let live = Dictionary(uniqueKeysWithValues: members.map { ($0.key, $0.ledge) })
        let support = active.cast.compactMap { actor -> Ledge? in
            guard let ledge = live[actor.key], actor.ledge.kind == ledge.kind else { return nil }
            return ledge
        }.first
        for (i, actor) in active.cast.enumerated() where live[actor.key] == nil || live[actor.key] != support {
            active.released.insert(actor.key)
            if active.play == .greeting { scene = nil; return [:] }
            if active.play == .tower, i < 3 {
                for upper in active.cast[i..<3] { active.released.insert(upper.key) }
                if i == 0 { scene = nil; return [:] }
            }
        }
        let elapsed = pointer.t - active.start
        scene = elapsed < active.duration ? active : nil
        swipeStart = nil
        var cues: [String: MascotCue] = [:]
        for (i, actor) in active.cast.enumerated() where !active.released.contains(actor.key) {
            cues[actor.key] = active.cue(at: i, elapsed: min(elapsed, active.duration))
        }
        return cues
    }

    private static func groups(_ members: [Member]) -> [[Member]] {
        var rows: [[Member]] = []
        for m in members.sorted(by: { ($0.feet.x, $0.key) < ($1.feet.x, $1.key) }) {
            if let i = rows.firstIndex(where: { row in
                guard let last = row.last else { return false }
                return last.ledge == m.ledge && m.feet.x - last.feet.x <= 105
            }) { rows[i].append(m) } else { rows.append([m]) }
        }
        return rows
    }

    private mutating func swipe(_ row: [Member], pointer p: PointerSample) -> [Member]? {
        let left = row[0].feet.x, right = row[row.count - 1].feet.x
        let span = right - left
        guard span >= 35 else { return nil }
        let edge = min(32, span * 0.24)
        if let start = swipeStart, p.t - start.t <= 0.8, abs(p.p.y - start.p.y) <= 24 {
            if start.p.x <= left + edge && p.p.x >= right - edge { return row }
            if start.p.x >= right - edge && p.p.x <= left + edge { return Array(row.reversed()) }
        } else { swipeStart = nil }
        if p.p.x <= left + edge || p.p.x >= right - edge { swipeStart = p }
        return nil
    }

    private static func tower(_ row: [Member], pointer: PointerSample) -> Scene? {
        var rest = row.sorted { abs($0.feet.x - pointer.p.x) < abs($1.feet.x - pointer.p.x) }
        let bottom = rest.remove(at: rest.firstIndex { $0.agent == .codex } ?? 0)
        let top = rest.remove(at: rest.firstIndex { $0.agent == .antigravity } ?? (rest.count - 1))
        let middle = rest.remove(at: rest.firstIndex { $0.agent == .claude } ?? 0)
        let cast = [bottom, middle, top] + rest.sorted { $0.feet.x < $1.feet.x }
        let stride = (row.map(\.size.width).max() ?? 33) + 3
        let sideSlots: [CGFloat] = rest.count == 3 ? [-1.9, -0.9, 1] : (rest.count == 2 ? [-1, 1] : [-1])
        let lanes = [CGFloat](repeating: 0, count: 3) + sideSlots.prefix(rest.count).map { $0 * stride }
        let leftRoom = -(lanes.min() ?? 0) + stride / 2, rightRoom = (lanes.max() ?? 0) + stride / 2
        guard bottom.ledge.width >= leftRoom + rightRoom,
              bottom.ledge.y >= bottom.size.height + middle.size.height + top.size.height + 16 else { return nil }
        let x = min(max(pointer.p.x, bottom.ledge.x0 + leftRoom), bottom.ledge.x1 - rightRoom)
        let levels: [CGFloat] = [0, -bottom.size.height, -bottom.size.height - middle.size.height]
        let offsets = cast.enumerated().map { i, m in CGVector(dx: x + lanes[i] - m.feet.x,
                                                               dy: i < 3 ? levels[i] : 0) }
        return Scene(play: .tower, start: pointer.t, cast: cast, offsets: offsets)
    }
}
