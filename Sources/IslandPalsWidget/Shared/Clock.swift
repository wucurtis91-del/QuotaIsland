import SwiftUI
import WidgetKit

// 会走字的时间文字。上线时倒计时和「多久以前」都用 Text(date, style: .relative)，系统自己走字，不耗刷新预算；
// 渲染台为了每次出图一致，把 \.palsFrozenClock 设成 true，改成按场景里固定的「现在」算出来的静态文字。

private struct PalsFrozenClockKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 线上一律 false。
    var palsFrozenClock: Bool {
        get { self[PalsFrozenClockKey.self] }
        set { self[PalsFrozenClockKey.self] = newValue }
    }
}

/// 「数据是 42 分钟前的」。
struct AgoLabel: View {
    let date: Date
    let now: Date
    let l: QL
    var prefix: String = ""
    var suffix: String = ""
    let font: Font
    let color: Color
    @Environment(\.palsFrozenClock) private var frozen

    var body: some View {
        if frozen {
            QT(prefix + QFmt.ago(date, now: now, en: l.en) + suffix, font, color)
        } else {
            let t = (Text(prefix) + Text(date, style: .relative) + Text(l(" 前", " ago")) + Text(suffix))
                .font(font).foregroundStyle(color)
            t.lineLimit(1).modifier(ProbeModifier(s: "[relative] " + prefix + QFmt.ago(date, now: now, en: l.en) + suffix, text: t))
        }
    }
}

/// 重置倒计时。三种写法：full「每周 · 6天22小时后重置」、mid「6天22小时后重置」、short「6天22小时后」。
/// 不输出裸的时长（「6天22小时」读起来像已经过去了多久），短写也带「后」/「in」。
/// - 离重置 ≥ 1 小时：线上用 Text(date, style: .relative) 系统走字（跟随根视图设的 \.locale，不跟系统语言）；
/// - 不到 1 小时：「1 小时内重置」，不到 10 分钟：「10 分钟内重置」——静态、分钟粒度、不显示秒、宽度不变；
///   时间线在 resetsAt − 1 小时、− 10 分钟各有一条条目来切换（PalsFreshness.transitions）；
/// - 过了重置时间：「已重置 · 待刷新」（时间线在 resetsAt + 1 秒有条目，.relative 不会往上数）。
struct CountdownLabel: View {
    /// tiny：最窄的地方用的最后一档，≥ 1 天只写到天（「5天多后」「in 5d+」），不到 1 天同 short。
    enum Style { case full, mid, short, tiny }
    let date: Date?
    let now: Date
    let l: QL
    var title: String? = nil
    var style: Style = .full
    var font: Font = QW.label(10.5)
    let color: Color
    @Environment(\.palsFrozenClock) private var frozen

    static func staticText(_ date: Date?, now: Date, l: QL, title: String?, style: Style) -> String {
        let head = (title != nil && !title!.isEmpty) ? "\(title!) · " : ""
        if style == .tiny {
            if let date, date.timeIntervalSince(now) >= 86400 { return coarseText(date, now: now, l: l, title: title, style: .short) }
            return staticText(date, now: now, l: l, title: title, style: .short)
        }
        let prefix = (style == .full || (style == .short && title != nil)) ? head : ""
        guard let date else {
            return prefix + (style == .short ? "—" : l("等待刷新", "Awaiting refresh"))
        }
        let secs = date.timeIntervalSince(now)
        if secs <= 0 {
            return prefix + (style == .short ? l("待刷新", "Refreshing") : l("已重置 · 待刷新", "Reset · refreshing"))
        }
        if secs < 600 {
            return prefix + (style == .short ? l("10分钟内", "<10m") : l("10 分钟内重置", "Resets within 10m"))
        }
        if secs < 3600 {
            return prefix + (style == .short ? l("1小时内", "<1h") : l("1 小时内重置", "Resets within 1h"))
        }
        let c = QFmt.countdown(date, now: now, en: l.en) ?? ""
        switch style {
        case .short: return prefix + l("\(c)后", "in \(c)")
        default: return prefix + l("\(c)后重置", "Resets in \(c)")
        }
    }

    /// 粗粒度、不用走字也一直成立的写法：≥ 1 天写「N 天多」，不到 1 天写「1 天内」。
    static func coarseText(_ date: Date, now: Date, l: QL, title: String?, style: Style) -> String {
        let head = (title != nil && !title!.isEmpty) ? "\(title!) · " : ""
        let prefix = (style == .full || (style == .short && title != nil)) ? head : ""
        let d = Int(date.timeIntervalSince(now)) / 86400
        if d >= 1 {
            return style == .short ? prefix + l("\(d)天多后", "in \(d)d+") : prefix + l("\(d) 天多后重置", "Resets in \(d)d+")
        }
        return style == .short ? prefix + l("1天内", "<1d") : prefix + l("1 天内重置", "Resets within 1d")
    }

    var body: some View {
        if frozen || style == .tiny || date == nil || date!.timeIntervalSince(now) < 3600 {
            QT(Self.staticText(date, now: now, l: l, title: title, style: style), font, color)
        } else {
            let head = (title != nil && !title!.isEmpty && (style == .full || style == .short)) ? "\(title!) · " : ""
            let t: Text = {
                switch style {
                case .short, .tiny:
                    return l.en ? Text(head + "in ") + Text(date!, style: .relative) : Text(head) + Text(date!, style: .relative) + Text("后")
                default:
                    return l.en ? Text(head + "Resets in ") + Text(date!, style: .relative)
                                : Text(head) + Text(date!, style: .relative) + Text("后重置")
                }
            }()
            let styled = t.font(font).foregroundStyle(color)
            // 英文 .relative 很宽（「in 5 days, 1 hr」）。放不下就退到粗粒度的静态写法（「in 5d+」「5天多后」），
            // 它在整天边界之前一直成立（时间线在 resetsAt − N 天有条目，见 PalsFreshness.transitions）。
            ViewThatFits(in: .horizontal) {
                styled.lineLimit(1).fixedSize()
                    .modifier(ProbeModifier(s: "[relative] " + Self.staticText(date, now: now, l: l, title: title, style: style), text: styled))
                QT(Self.coarseText(date!, now: now, l: l, title: title, style: style), font, color)
            }
        }
    }
}
