import SwiftUI
import WidgetKit
import PalsCore

// 把快照整理成排版要用的样子。只读现有字段；新增的可选字段缺了就退回到能算出来的东西。
// WidgetQuotaSnapshot 上线时来自 PalsCore 模块（渲染台里是 lab/PalsCore.swift 副本）。

/// 字：只有两级。标签 10~12pt 中等字重；数字 20pt 起半粗、等宽数字。
enum QW {
    static let space = "pals.root"
    static func label(_ s: CGFloat = 11) -> Font { .system(size: s, weight: .medium).monospacedDigit() }
    static func title(_ s: CGFloat = 12) -> Font { .system(size: s, weight: .semibold) }
    static func num(_ s: CGFloat, _ w: Font.Weight = .semibold) -> Font {
        .system(size: s, weight: w).monospacedDigit()
    }
}

struct QWindow: Identifiable {
    let id: Int
    let rawTitle: String
    /// 快照里写的剩余百分比（可能已经过了重置时间，不能直接显示）。
    let rawPercent: Double?
    let resetsAt: Date?
    /// 已经过了重置时间，而快照还是重置前的数：这个数肯定不对了。界面写「已重置 · 待刷新」，数字显示「--」。
    let expired: Bool

    init(id: Int, rawTitle: String, percent: Double?, resetsAt: Date?, now: Date) {
        self.id = id
        self.rawTitle = rawTitle
        rawPercent = percent
        self.resetsAt = resetsAt
        expired = resetsAt.map { $0 <= now } ?? false
    }

    /// 可以显示的剩余百分比：过了重置时间就是 nil（不冒充）。
    var percent: Double? { expired ? nil : rawPercent }
    /// 告急（< 20%）。
    var low: Bool { percent.map { $0 < 20 } ?? false }
    /// 用完了（≤ 0.5%）。
    var out: Bool { percent.map { $0 <= 0.5 } ?? false }
}

struct QAgent: Identifiable {
    let id: String            // agent id，也是 PalsTheme 的键
    let name: String
    let primary: QWindow
    let others: [QWindow]
    let rawMood: String
    let sessions: Int?
    let activity: String?
    let sessionTitle: String?
    let today: Int64?
    let d7: Int64?
    let d30: Int64?
    let life: Int64?
    let costToday: Double?
    let cost30: Double?
    let freshness: PalsFreshness

    /// 有效窗口 = 真正卡住它的那个窗口。平时是主窗口；某个次级窗口告急（< 20%）或用完、而且比主窗口还少时，
    /// 就是那个次级窗口（主窗口 100%、每周只剩 8%：大数字写「每周 8%」，主窗口降为副行）。
    var focus: QWindow {
        let p = primary.percent ?? 100
        let cand = others.filter { $0.low && ($0.percent ?? 100) < p }
        return cand.min { ($0.percent ?? 100) < ($1.percent ?? 100) } ?? primary
    }
    /// 大数字看的不是主窗口（要在数字旁写出窗口名）。
    var focusIsSecondary: Bool { focus.id != primary.id }
    /// 除了大数字那个窗口以外的窗口（主窗口在前）。
    var rest: [QWindow] { ([primary] + others).filter { $0.id != focus.id } }
    /// 除了大数字那个窗口以外的窗口，按剩余最少（最紧）排最前。
    var restByTightest: [QWindow] {
        rest.sorted { a, b in
            let pa = a.percent ?? 101
            let pb = b.percent ?? 101
            if pa != pb { return pa < pb }
            return a.id < b.id
        }
    }
    /// 全部窗口（用于 QWindowTag 区分缩写）。
    var allWindows: [QWindow] { [primary] + others }

    /// 有效窗口告急。
    var low: Bool { focus.low }
    /// 任何一个窗口告急：吉祥物冒汗、徽章出现。
    var anyLow: Bool { primary.low || others.contains { $0.low } }
    /// 副行里最紧的那个窗口（小号底部那一行用）。
    var tightest: QWindow? {
        rest.filter { $0.percent != nil }.min { ($0.percent ?? 100) < ($1.percent ?? 100) }
            ?? rest.first
    }
    /// 只有数据是新的，才说它此刻在干活。
    var working: Bool { freshness.isLive && (sessions ?? 0) > 0 }
    var knowsLive: Bool { sessions != nil }
    /// 所有窗口里最少的剩余。
    var minPercent: Double? { ([primary.percent] + others.map(\.percent)).compactMap { $0 }.min() }

    /// 快照里的 mood 是按主窗口算的；主窗口已过重置时间，这个 mood 也不作数了。
    var moodValid: Bool { !primary.expired }
    var mood: String { moodValid ? rawMood : "normal" }

    var state: PalState {
        if freshness.isOffline { return PalState(pose: .nap, zzz: true) }
        let out = mood == "exhausted" || focus.out
        if out { return PalState(pose: .exhausted, sweat: true) }
        let prop = working ? PalProp(activity: activity) : .none
        if mood == "tired" || anyLow { return PalState(pose: .tired, prop: prop, sweat: true) }
        if working { return PalState(pose: .work, prop: prop == .none ? .dots : prop) }
        if mood == "refreshed" { return PalState(pose: .stand, sparkle: true) }
        if freshness.isLive, sessions == 0 { return PalState(pose: .nap, zzz: true) }
        return PalState(pose: .stand)
    }

    init(_ e: WidgetQuotaSnapshot.AgentEntry, freshness: PalsFreshness, theme: PalsTheme, now: Date,
         sameDay: Bool = true) {
        id = e.agent
        name = theme.looks[e.agent]?.name ?? e.displayName
        var wins = e.windows.enumerated().map {
            QWindow(id: $0.offset, rawTitle: $0.element.title, percent: $0.element.remainingPercent,
                    resetsAt: $0.element.resetsAt, now: now)
        }
        if let i = wins.firstIndex(where: { $0.rawTitle == e.window }) {
            let w = wins.remove(at: i)
            primary = QWindow(id: w.id, rawTitle: w.rawTitle, percent: e.remainingPercent ?? w.rawPercent,
                              resetsAt: e.resetsAt ?? w.resetsAt, now: now)
        } else {
            primary = QWindow(id: -1, rawTitle: e.window, percent: e.remainingPercent, resetsAt: e.resetsAt, now: now)
        }
        others = wins
        rawMood = e.mood
        sessions = e.activeSessions
        activity = e.activity
        sessionTitle = e.sessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        // 「今日」是快照那一天的；快照不是今天的（App 停了几天、或跨了午夜），今日数值一律「—」。
        today = sameDay ? e.todayTokens : nil
        d7 = e.sevenDayTokens
        d30 = e.thirtyDayTokens
        life = e.lifetimeTokens ?? e.thirtyDayTokens
        costToday = sameDay ? e.todayCostUSD : nil
        cost30 = e.thirtyDayCostUSD
        self.freshness = freshness
    }

    /// 小伙伴口吻的一句状态，从长到短（交给 ViewThatFits 挑）。旧快照不知道此刻状态时返回空。
    func statusLines(_ l: QL, title: Bool) -> [String] {
        switch freshness {
        case .offline: return [l("在睡觉", "Asleep")]
        case .stale: return []        // 数据旧了：不说它此刻在干什么（界面另有「数据是 N 分钟前的」）
        default: break
        }
        if primary.out {
            return [l("额度用完了，等重置", "Out of quota, waiting"), l("用完了", "Out")]
        }
        if let w = others.first(where: { $0.out }) {
            let n = l.windowShort(w.rawTitle)
            return [l("\(n) 用完了，等重置", "\(n) is out, waiting"), l("\(n) 用完了", "\(n) is out"), l("有一项用完了", "One quota out")]
        }
        if mood == "exhausted" {
            return [l("快用完了，歇一会儿", "Almost out, resting"), l("快用完了", "Almost out")]
        }
        if working {
            let act = l.activity(activity)
            var out: [String] = []
            if title, let t = sessionTitle, !t.isEmpty { out.append("\(act) · \(t)") }
            if let n = sessions, n > 1 { out.append(l("\(act) · \(n) 个会话", "\(act) · \(n) sessions")) }
            out.append(act)
            return out
        }
        if mood == "tired" || anyLow { return [l("额度不多了", "Running low")] }
        if mood == "refreshed" { return [l("刚回满", "Recharged")] }
        if sessions == 0 { return [l("在打盹", "Napping")] }
        return []
    }
}

struct QDay {
    let date: Date?
    let tokens: Int64
    let cost: Double
    /// false = 快照里没有这一天（App 停着那几天补出来的空槽，一直补到今天）。
    var known: Bool = true
}

struct QBoard {
    let l: QL
    let now: Date
    let updatedAt: Date
    let freshness: PalsFreshness
    let config: PalsWidgetConfig
    let agents: [QAgent]
    /// 配置里选了某一家，但快照里没有它。
    let missingAgent: String?
    let days: [QDay]            // 旧→新，最后一格永远是今天；没有 dailySeries 时退回 recentDaily（7 天）
    /// 快照是今天的（心跳和此刻在同一个日历日）。
    let sameDay: Bool
    let hasSeries: Bool

    // 合计：所有家都没给这个字段时是 nil（界面写「—」，不冒充 0）。
    let today: Int64?
    let d7: Int64?
    let d30: Int64?
    let life: Int64?
    let costToday: Double?
    let cost30: Double?

    init(_ s: WidgetQuotaSnapshot?, now: Date, config: PalsWidgetConfig = .default, theme: PalsTheme = .standard) {
        l = QL(en: QL.isEnglish(s?.language))
        self.now = now
        self.config = config
        updatedAt = s?.updatedAt ?? now
        let fr = PalsFreshness.of(s, now: now)
        freshness = fr
        let cal = Calendar.current
        // 快照是哪一天的：心跳（没有就用 updatedAt）。不是今天的，所有「今日」都不能照搬。
        let asOf = s?.heartbeatAt ?? s?.updatedAt ?? now
        let same = cal.isDate(asOf, inSameDayAs: now)
        sameDay = same
        var items = s?.items ?? []
        if config.agent != .all {
            items = items.filter { $0.agent == config.agent.rawValue }
            missingAgent = items.isEmpty ? config.agent.rawValue : nil
        } else {
            missingAgent = nil
        }
        let ags = Array(items.prefix(3)).map { QAgent($0, freshness: fr, theme: theme, now: now, sameDay: same) }
        agents = ags
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        let src = (s?.dailySeries?.isEmpty == false) ? s!.dailySeries! : (s?.recentDaily ?? [])
        var ds = src.map { QDay(date: f.date(from: $0.day), tokens: $0.tokens, cost: $0.costUSD) }
        // 序列最后一天早于今天：把中间缺的天补成空槽，一直补到今天（「今天」永远指此刻的日历日）。
        let today0 = cal.startOfDay(for: now)
        if let lastDate = ds.last?.date {
            var d = cal.startOfDay(for: lastDate)
            var guardN = 0
            while d < today0, guardN < 400, let next = cal.date(byAdding: .day, value: 1, to: d) {
                d = next
                ds.append(QDay(date: d, tokens: 0, cost: 0, known: false))
                guardN += 1
            }
        }
        days = ds
        hasSeries = s?.dailySeries?.isEmpty == false

        func sumI(_ get: (QAgent) -> Int64?) -> Int64? {
            let v = ags.compactMap(get)
            return v.isEmpty ? nil : v.reduce(0, +)
        }
        func sumD(_ get: (QAgent) -> Double?) -> Double? {
            let v = ags.compactMap(get)
            return v.isEmpty ? nil : v.reduce(0, +)
        }
        today = sumI { $0.today }
        d30 = sumI { $0.d30 }
        life = sumI { $0.life }
        costToday = sumD { $0.costToday }
        cost30 = sumD { $0.cost30 }
        if !ags.isEmpty, ags.allSatisfy({ $0.d7 != nil }) {
            d7 = ags.reduce(0) { $0 + ($1.d7 ?? 0) }
        } else if days.count >= 7, config.agent == .all {
            d7 = days.suffix(7).reduce(0) { $0 + $1.tokens }      // 补出来的空槽是 0
        } else {
            d7 = nil
        }
    }

    /// 选了单独一家时，按天序列是所有家的合计，不能冒充这一家的：图表要标「全部」。
    var seriesIsTotal: Bool { config.agent != .all }

    /// 最近 n 天（不够就全给），旧→新。
    func lastDays(_ n: Int) -> [QDay] { Array(days.suffix(n)) }

    var peak: QDay? { days.max(by: { $0.tokens < $1.tokens }).flatMap { $0.tokens > 0 ? $0 : nil } }
    var activeDays: Int { days.filter { $0.tokens > 0 }.count }
    /// 柱图用：不知道的那天给 -1（画成虚位，不冒充 0）。
    static func tokenValues(_ d: [QDay]) -> [Double] { d.map { $0.known ? Double($0.tokens) : -1 } }
    static func costValues(_ d: [QDay]) -> [Double] { d.map { $0.known ? $0.cost : -1 } }

    /// 整块点击的去处：一键进入偏好设置的用量页（主 App 收到 islandpals://settings/usage 打开设置窗口）。
    var tapURL: URL { PalsLinks.settingsUsage }
}
