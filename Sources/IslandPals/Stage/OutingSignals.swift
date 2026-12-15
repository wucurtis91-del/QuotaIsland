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
    /// 它看着的那个会话（只用来认事件，点它不跳会话）。
    var sessionKey: String?
    // 第二批（分镜 v2）
    /// S1 它看着的那个会话在等你批准或回答。
    var waiting = false
    /// S16 那个会话派出去还没回来的子代理。
    var subagents = 0
    /// S18 那个会话确认过的交付文件有几份、最近那份是什么类型。
    var outputs = 0
    var lastOutput: OutputKind?
    /// S23 那个会话的上下文用到 85% 以上。
    var contextHigh = false
    /// S14 照现在的用法撑不到重置；cycle 是这个额度周期（重置时间），一个周期只演一次。
    var runsShort = false
    var cycle: Date?
    /// S5 键盘鼠标多久没动了（秒）。
    var idle: Double = 0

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
            s.runsShort = q.runsOutBeforeReset
            s.cycle = q.resetsAt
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
        guard let session else { return s }
        s.sessionKey = session.key
        s.waiting = session.waiting
        s.outputs = session.outputs.count
        s.lastOutput = session.outputs.last.map(OutputKind.of)
        if let used = session.contextUsed, let limit = session.contextLimit, limit > 0 {
            s.contextHigh = Double(used) / Double(limit) >= 0.85
        }
        guard !session.waiting else { return s }
        s.subagents = max(0, session.subagents)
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

/// S18 交付文件的大类（只看扩展名，不看名字和内容）。
enum OutputKind: Equatable {
    case image, document, code

    static func of(_ path: String) -> OutputKind {
        let ext = (path as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "heic", "webp", "svg", "tiff", "bmp", "ico", "icns", "psd", "mp4", "mov"].contains(ext) {
            return .image
        }
        if ["md", "txt", "pdf", "doc", "docx", "rtf", "pages", "key", "ppt", "pptx", "xls", "xlsx", "csv", "numbers",
            "html", "tex", "epub"].contains(ext) {
            return .document
        }
        return .code
    }
}

/// 在原地演的一小段（分镜 v2 第二批）。动静都留在原地，2–3 秒演完（规矩 6）。
enum Skit: Equatable {
    /// S4 推送：原地放小火箭或者放烟花，轮着来。
    case launch(fireworks: Bool)
    /// S18 盖章。
    case stamp
    /// S23 压箱子。
    case compact
    /// S14 涨潮。
    case tide
    /// S16 派出小分身（几只，最多 3）；回来一只。
    case clonesOut(Int)
    case clonesBack
    /// S1 敲两下；soft = 90 秒后再轻敲一下。
    case knock(soft: Bool)
    /// S1 你处理掉了：松口气。
    case relieved
    /// S5 打哈欠（之后睡或者回岛）；你一动就醒。
    case yawn
    case wake

    /// 身体演哪段（舞台片段名）。
    var clip: String {
        switch self {
        case .launch: return "stage.watchUp"
        case .stamp: return "stage.stamp"
        case .compact: return "stage.squash"
        case .tide: return "stage.tide"
        case .clonesOut: return "stage.lookAround"
        case .clonesBack: return "stage.catch"
        case .knock: return "stage.knock"
        case .relieved: return "stage.relieved"
        case .yawn: return "stage.yawn"
        case .wake: return "stage.wake"
        }
    }

    /// 固定长度的几段；敲门、松口气、打哈欠、醒来跟着片段走（nil）。
    var seconds: Double? {
        switch self {
        case .launch: return 2.0
        case .stamp: return 2.4
        case .compact: return 2.8
        case .tide: return 3.2
        case .clonesOut: return 2.6
        case .clonesBack: return 1.5
        case .knock, .relieved, .yawn, .wake: return nil
        }
    }

    var name: String {
        switch self {
        case .launch(let f): return f ? "fireworks" : "rocket"
        case .stamp: return "stamp"
        case .compact: return "compact"
        case .tide: return "tide"
        case .clonesOut(let n): return "clonesOut\(n)"
        case .clonesBack: return "clonesBack"
        case .knock(let soft): return soft ? "knockSoft" : "knock"
        case .relieved: return "relieved"
        case .yawn: return "yawn"
        case .wake: return "wake"
        }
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
    /// S16 子代理多了（现在几只）/ 少了。
    case clonesOut(Int)
    case clonesBack
    /// S18 多了一份交付文件（30 秒内合成一次）。
    case deliverable
    /// S23 上下文快满了（或者正在压缩）。
    case compact
    /// S14 预测刚从「撑得到重置」变成「会提前用完」。
    case tide(cycle: Date?)
    /// S1 等你的那件事处理掉了。
    case waitingResolved
    /// S5 你走开了 5 分钟 / 你回来了。
    case away(Bool)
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
    fileprivate var lastStampAt = -Double.infinity
    fileprivate var lastCompactAt = -Double.infinity
    private var lastClonesBackAt = -Double.infinity
    private(set) var isAway = false
    static let awayAfter: Double = 300
    static let stampMerge: Double = 30
    static let compactMerge: Double = 60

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
            isAway = s.idle >= Self.awayAfter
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
        // 第二批：只认同一个会话里的变化（换了会话就当刚开始看）
        if s.sessionKey == old.sessionKey, s.sessionKey != nil {
            if s.subagents > old.subagents {
                out.append(.clonesOut(min(3, s.subagents)))
            } else if s.subagents < old.subagents, now - lastClonesBackAt >= 1.2 {
                // 几只同时回来合成一次
                lastClonesBackAt = now
                out.append(.clonesBack)
            }
            if s.outputs > old.outputs, now - lastStampAt >= Self.stampMerge {
                lastStampAt = now
                out.append(.deliverable)
            }
            if s.contextHigh, !old.contextHigh, now - lastCompactAt >= Self.compactMerge {
                lastCompactAt = now
                out.append(.compact)
            }
            if old.waiting, !s.waiting { out.append(.waitingResolved) }
        }
        if s.runsShort, !old.runsShort { out.append(.tide(cycle: s.cycle)) }
        if !isAway, s.idle >= Self.awayAfter {
            isAway = true
            out.append(.away(true))
        } else if isAway, s.idle < 2 {
            isAway = false
            out.append(.away(false))
        }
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

extension OutingMind {
    /// 岛上那边的压缩提醒改由它在外面演：和「上下文到 85%」合成一次。
    mutating func noteCompacting(now: Double) -> Bool {
        guard now - lastCompactAt >= Self.compactMerge else { return false }
        lastCompactAt = now
        return true
    }
}
