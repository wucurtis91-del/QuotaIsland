import SwiftUI
import WidgetKit
import PalsCore

// 数据新鲜度：正常 / 数据旧了 / App 没在运行 / 没有数据。读不到数据时绝不显示编出来的数字。

enum PalsFreshness: Equatable {
    case live
    case stale(since: Date)      // 心跳超过 30 分钟：数字变淡，写明多久以前
    case offline(since: Date)    // 心跳超过 60 分钟，或有退出标记：再淡一档，提示点一下打开
    case noData                  // 没有快照 / 快照里一家都没有

    static let staleAfter: TimeInterval = 30 * 60
    static let offlineAfter: TimeInterval = 60 * 60

    static func of(_ s: WidgetQuotaSnapshot?, now: Date) -> PalsFreshness {
        guard let s, !s.items.isEmpty else { return .noData }
        if let exit = s.appExitedAt, exit >= (s.heartbeatAt ?? .distantPast) {
            return .offline(since: exit)
        }
        let last = s.heartbeatAt ?? s.updatedAt
        let age = now.timeIntervalSince(last)
        // 旧快照没有心跳字段：updatedAt 只表示「数据上次变化」，看不出 App 还在不在跑，所以最多判成「数据旧了」。
        if s.heartbeatAt != nil, age >= offlineAfter { return .offline(since: last) }
        if age >= staleAfter { return .stale(since: last) }
        return .live
    }

    /// 时间线该在什么时刻换一条条目（上线时由 TimelineProvider 放进 Timeline(entries:)；渲染台用 PALS_LAB_TIMELINE=1 打印检查）。
    /// - 变旧、离线两个时刻；
    /// - 24 小时内每个窗口的 resetsAt − 1 小时、− 10 分钟（倒计时从系统走字切到「1 小时内 / 10 分钟内」这种不带秒的写法）
    ///   和 resetsAt + 1 秒（过了重置时间立刻改写「已重置 · 待刷新」，不让 .relative 往上数）；
    /// - 倒计时的粗写法（「5 天多后」）在下一个整天边界换数；
    /// - 下一个午夜 + 1 秒（「今天 / 今日」跟着日历日走）。
    /// 最多 12 条，按时间排序；条目之外再用 .after(15 分钟) 兜底。
    static func transitions(_ s: WidgetQuotaSnapshot?, after now: Date) -> [Date] {
        guard let s else { return [] }
        var out: [Date] = []
        if s.appExitedAt == nil {
            let last = s.heartbeatAt ?? s.updatedAt
            out.append(last.addingTimeInterval(staleAfter))
            if s.heartbeatAt != nil { out.append(last.addingTimeInterval(offlineAfter)) }
        }
        let horizon = now.addingTimeInterval(24 * 3600)
        var resets: [Date] = []
        for it in s.items {
            resets += [it.resetsAt].compactMap { $0 } + it.windows.compactMap(\.resetsAt)
        }
        for r in Set(resets) where r > now.addingTimeInterval(-1) {
            if r <= horizon {
                out += [r.addingTimeInterval(-3600), r.addingTimeInterval(-600), r.addingTimeInterval(1)]
            }
            // 「N 天多后」这种粗写法在整天边界换一个数：边界落在 24 小时内就排一条
            let k = Int(r.timeIntervalSince(now)) / 86400
            if k >= 1 { out.append(r.addingTimeInterval(-Double(k) * 86400 + 1)) }
        }
        let cal = Calendar.current
        if let midnight = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) {
            out.append(midnight.addingTimeInterval(1))
        }
        let sorted = Array(Set(out.filter { $0 > now })).sorted()
        return Array(sorted.prefix(12))
    }

    var isLive: Bool { self == .live }
    var isOffline: Bool { if case .offline = self { return true }; return false }

    /// 数据部分的不透明度。
    var dim: Double {
        switch self {
        case .live, .noData: return 1
        case .stale: return 0.55
        case .offline: return 0.36
        }
    }

    var since: Date? {
        switch self {
        case .stale(let d), .offline(let d): return d
        default: return nil
        }
    }
}

/// 一行新鲜度提示：小像素图标 +「数据是 42 分钟前的」/「IslandPals 没在运行 · 点一下打开」。
/// 正常时显示「更新于 22:43」（只在调用方要求时）。
struct FreshnessNote: View {
    let freshness: PalsFreshness
    let updatedAt: Date
    let l: QL
    let now: Date
    var compact: Bool = false
    var showLiveTime: Bool = true
    var trailing: Bool = false
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let st = PalsStyle(mode, theme)
        switch freshness {
        case .live, .noData:
            if showLiveTime {
                QT(l("更新于 \(QFmt.clock(updatedAt))", "Updated \(QFmt.clock(updatedAt))"), QW.label(10.5), st.faint)
                    .fixedSize()
            }
        case .stale(let since):
            HStack(spacing: 5) {
                QGlyphView(rows: QGlyph.clock, color: st.sub, unit: 1)
                ViewThatFits(in: .horizontal) {
                    if !compact {
                        AgoLabel(date: since, now: now, l: l, prefix: l("数据是 ", "Data from "), suffix: l("的", ""),
                                 font: QW.label(10.5), color: st.sub)
                    }
                    AgoLabel(date: since, now: now, l: l, prefix: "", suffix: "", font: QW.label(10.5), color: st.sub)
                }
            }
            .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        case .offline(let since):
            // 一定写出多久以前（数字是那时候的），空间不够时先丢「点我打开」，再缩短说法，最后只留「3 天前」。
            HStack(spacing: 5) {
                QGlyphView(rows: QGlyph.moon, color: st.sub, unit: 1)
                ViewThatFits(in: .horizontal) {
                    if !compact {
                        AgoLabel(date: since, now: now, l: l, prefix: l("QuotaIsland 没在运行 · ", "QuotaIsland isn't running · "),
                                 suffix: l(" · 点一下打开", " · tap to open"), font: QW.label(10.5), color: st.name)
                        AgoLabel(date: since, now: now, l: l, prefix: l("App 没在运行 · ", "App not running · "),
                                 suffix: l(" · 点我打开", " · tap"), font: QW.label(10.5), color: st.name)
                    }
                    AgoLabel(date: since, now: now, l: l, prefix: l("App 没在运行 · ", "App not running · "),
                             font: QW.label(10.5), color: st.name)
                    AgoLabel(date: since, now: now, l: l, prefix: l("没在运行 · ", "Not running · "),
                             font: QW.label(10.5), color: st.name)
                    AgoLabel(date: since, now: now, l: l, font: QW.label(10.5), color: st.name)
                }
            }
            .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        }
    }
}
