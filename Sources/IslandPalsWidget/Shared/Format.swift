import SwiftUI
import WidgetKit

// 文案（中英）和数字格式。

struct QL {
    let en: Bool
    func callAsFunction(_ zh: String, _ english: String) -> String { en ? english : zh }
    /// 小组件根视图设成 \.locale：Text(date, style: .relative) 这类系统走字的文字跟着快照的语言，不跟系统语言。
    var locale: Locale { Locale(identifier: en ? "en_US" : "zh_CN") }

    static func isEnglish(_ lang: String?) -> Bool {
        if let lang { return lang == "en" }
        return !(Locale.preferredLanguages.first?.lowercased() ?? "zh").hasPrefix("zh")
    }

    func window(_ raw: String) -> String {
        guard en else { return raw }
        return raw
            .replacingOccurrences(of: "每周", with: "Weekly")
            .replacingOccurrences(of: "每月", with: "Monthly")
            .replacingOccurrences(of: "5 小时", with: "5h")
            .replacingOccurrences(of: "5小时", with: "5h")
            .replacingOccurrences(of: "30 天", with: "30d")
            .replacingOccurrences(of: "额度", with: "Quota")
    }

    /// 窗口标题太长放不下时的短写：「Claude/GPT · 每周」→「Claude/GPT」。
    func windowShort(_ raw: String) -> String {
        let full = window(raw)
        if let r = full.range(of: " · ") { return String(full[..<r.lowerBound]) }
        return full
    }

    /// 小伙伴口吻的动作词（方案3）。
    func activity(_ raw: String?) -> String {
        switch raw ?? "" {
        case "thinking": return self("正在想", "Thinking")
        case "typing": return self("敲代码", "Coding")
        case "reading": return self("读文件", "Reading")
        case "writing": return self("写文件", "Writing")
        case "searching": return self("在搜索", "Searching")
        case "browsing": return self("看网页", "Browsing")
        case "planning": return self("做计划", "Planning")
        case "tinkering": return self("跑命令", "Running tools")
        case "subagent": return self("派小弟", "Delegating")
        case "waiting": return self("等你回话", "Waiting for you")
        default: return self("在干活", "Working")
        }
    }
}

enum QFmt {
    /// Token：K / M / B / T，一位小数，最长 6 个字符（999.95K 进到下一个单位，不出现 1000.0K）。
    static func tok(_ n: Int64?) -> String {
        guard let n else { return "—" }
        if n < 1_000 { return "\(max(0, n))" }
        let units: [(Double, String)] = [(1e3, "K"), (1e6, "M"), (1e9, "B"), (1e12, "T")]
        let v = Double(n)
        for (i, u) in units.enumerated() {
            let x = v / u.0
            if x < 999.95 || i == units.count - 1 {
                return x >= 999.95 ? String(format: "%.0f%@", x, u.1) : String(format: "%.1f%@", x, u.1)
            }
        }
        return "\(n)"
    }

    /// 美元：最长 6 个字符。≥1 万缩成 K / M；≥1000 带千分位不带小数；≥100 不带小数；其余两位小数。
    static func usd(_ v: Double?) -> String {
        guard let v else { return "—" }
        if v >= 9_999.5 {
            func short(_ x: Double, _ unit: String) -> String {
                if x < 9.995 { return String(format: "$%.2f%@", x, unit) }
                if x < 99.95 { return String(format: "$%.1f%@", x, unit) }
                return String(format: "$%.0f%@", x, unit)
            }
            if v >= 999_500_000 { return short(v / 1_000_000_000, "B") }
            if v >= 999_500 { return short(v / 1_000_000, "M") }
            return short(v / 1_000, "K")
        }
        if v >= 999.5 {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.maximumFractionDigits = 0
            f.groupingSeparator = ","
            f.usesGroupingSeparator = true
            return "$" + (f.string(from: NSNumber(value: v.rounded())) ?? String(format: "%.0f", v))
        }
        if v >= 99.995 { return String(format: "$%.0f", v) }
        if v <= 0 { return "$0" }
        if v < 0.005 { return "<$0.01" }
        return String(format: "$%.2f", v)
    }

    static func pct(_ p: Double) -> String {
        if p > 0, p < 0.5 { return "<1" }
        return "\(Int(max(0, min(100, p)).rounded()))"
    }

    /// 倒计时：「6天22小时」「4小时17分」「17分钟」；英文 6d 22h / 4h 17m / 17m。
    /// nil = 没有重置时间；"" = 已经过了重置时间。
    static func countdown(_ date: Date?, now: Date, en: Bool) -> String? {
        guard let date else { return nil }
        let secs = Int(date.timeIntervalSince(now))
        if secs <= 0 { return "" }
        let d = secs / 86400, h = (secs % 86400) / 3600, m = (secs % 3600) / 60
        if d > 0 {
            if h == 0 { return en ? "\(d)d" : "\(d)天" }
            return en ? "\(d)d \(h)h" : "\(d)天\(h)小时"
        }
        if h > 0 {
            if m == 0 { return en ? "\(h)h" : "\(h)小时" }
            return en ? "\(h)h \(m)m" : "\(h)小时\(m)分"
        }
        return en ? "\(max(1, m))m" : "\(max(1, m))分钟"
    }

    /// 「42 分钟前」「3 小时前」「2 天前」。
    static func ago(_ date: Date, now: Date, en: Bool) -> String {
        let secs = max(0, Int(now.timeIntervalSince(date)))
        let m = secs / 60, h = secs / 3600, d = secs / 86400
        if m < 1 { return en ? "just now" : "刚刚" }
        if h < 1 { return en ? "\(m) min ago" : "\(m) 分钟前" }
        if d < 1 { return en ? "\(h) hr ago" : "\(h) 小时前" }
        return en ? "\(d) day\(d == 1 ? "" : "s") ago" : "\(d) 天前"
    }

    static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    /// 把「423.4M」拆成数字「423.4」和单位「M」，单位小一号显示（v2 的做法，用系统字体实现）。
    static func splitUnit(_ s: String) -> (String, String) {
        guard let last = s.last, "KMBT".contains(last), s.count > 1 else { return (s, "") }
        return (String(s.dropLast()), String(last))
    }
}
