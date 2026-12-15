import Foundation

// 岛外那只「知道」的事：额度、它那个会话在干什么、计划走到哪、后台还在不在跑。
// 宿主（岛）每 0.25 秒按同一套数据算一份给舞台，舞台上的角色按变化演（分镜 v2 的 S2、S13、S15、S17）。

struct OutingSignals: Equatable {
    enum Energy: Equatable { case normal, tired, empty }

    /// 和岛上额度环同一个数。额度在等刷新、没数据都按平常算，不拿旧数字演累。
    var energy: Energy = .normal
    /// 刚重置（心情 refreshed）。
    var refreshed = false
    /// 0…1，头顶 5 格条用；没数据或等刷新时 nil（不出条）。
    var quota: Double?
    /// 它那个会话正在干的活；nil = 没在干活（没会话、等你、后台跑）。
    var work: Activity?
    /// 它那个会话这一轮的计划；没计划时都是 0。
    var planDone = 0
    var planTotal = 0
    /// 一轮停了，但后台还有活在跑。
    var background = false
    /// 点它要跳去的会话。
    var sessionKey: String?

    /// 头顶 5 格条亮几格（1…5）。
    var quotaCells: Int? { quota.map { max(1, min(5, Int(($0 * 5).rounded(.up)))) } }
}

extension OutingSignals {
    /// 按岛上现成的数据算。`key` 给了就看那个会话（拖出来的那只），没给就挑这家最相关的一个（自动出岛那只）。
    static func derive(agent: AgentKind, key: String?, sessions: [PalSession], mood: PalMood,
                       quota: AgentQuota?, now: Date) -> OutingSignals {
        var s = OutingSignals()
        if let q = quota, !q.isAwaitingRefresh {
            s.quota = max(0, min(1, q.remainingPercent / 100))
            switch mood {
            case .tired: s.energy = .tired
            case .exhausted: s.energy = .empty
            case .refreshed: s.refreshed = true
            case .normal: break
            }
        }
        let mine = sessions.filter { $0.agent == agent }
        let session: PalSession? = key.flatMap { k in mine.first { $0.key == k } }
            ?? mine.filter { !$0.waiting }.max { $0.lastEventAt < $1.lastEventAt }
        guard let session, !session.waiting else { return s }
        s.sessionKey = session.key
        if let plan = session.plan, session.planInTask, plan.total > 0 {
            s.planDone = plan.doneCount
            s.planTotal = plan.total
        }
        if session.statusNote != nil {
            s.background = true
            return s
        }
        // 十分钟没一点动静的会话不算在干活（多半是那边退出了没告诉我们）
        guard now.timeIntervalSince(session.lastEventAt) < 600 else { return s }
        let fresh = now.timeIntervalSince(session.activityAt) < 8
        let act = fresh ? session.activity : .thinking
        s.work = Activity.play.contains(act) ? .thinking : act
        return s
    }
}

/// 把一帧帧的数据变成「该演一下」的时刻。纯逻辑，可单测。
enum OutingMoment: Equatable {
    /// 额度刚重置（一次出岛最多一次）。
    case refreshed
    /// 计划往前走了（连着几步合成一次）。
    case planStep(done: Int, total: Int)
    case backgroundOn
    case backgroundOff
    /// 正在干的活换了（稳定 0.6 秒才算，一串小工具调用不会闪来闪去）。
    case work(Activity?)
}

struct OutingMind: Equatable {
    static let workSettle: Double = 0.6
    static let planMerge: Double = 1.5

    private(set) var signals = OutingSignals()
    private(set) var shownWork: Activity?
    private var primed = false
    private var pendingWork: Activity?
    private var pendingSince = 0.0
    private var celebrated = false
    private var lastPlanStepAt = -Double.infinity
    private var heldPlanStep: (done: Int, total: Int)?

    static func == (a: OutingMind, b: OutingMind) -> Bool {
        a.signals == b.signals && a.shownWork == b.shownWork && a.primed == b.primed
    }

    mutating func update(_ s: OutingSignals, now: Double) -> [OutingMoment] {
        defer { signals = s }
        guard primed else {
            primed = true
            shownWork = s.work
            pendingWork = s.work
            pendingSince = now
            // 刚出来时已经是刚重置的状态：不补演（那是岛上的事）
            celebrated = s.refreshed
            return []
        }
        var out: [OutingMoment] = []
        let old = signals
        if s.refreshed, !old.refreshed, !celebrated {
            celebrated = true
            out.append(.refreshed)
        }
        // 计划刚建、重排（总步数变了、做完的没变多）不演；做完的变多才算往前走
        if s.planTotal > 0, old.planTotal > 0, s.planDone > old.planDone {
            if now - lastPlanStepAt >= Self.planMerge {
                lastPlanStepAt = now
                out.append(.planStep(done: s.planDone, total: s.planTotal))
            } else {
                heldPlanStep = (s.planDone, s.planTotal)
            }
        }
        if let h = heldPlanStep, now - lastPlanStepAt >= Self.planMerge {
            heldPlanStep = nil
            lastPlanStepAt = now
            out.append(.planStep(done: h.done, total: h.total))
        }
        if s.background != old.background { out.append(s.background ? .backgroundOn : .backgroundOff) }
        if s.work != pendingWork {
            pendingWork = s.work
            pendingSince = now
        }
        if pendingWork != shownWork, now - pendingSince >= Self.workSettle {
            shownWork = pendingWork
            out.append(.work(shownWork))
        }
        return out
    }
}
