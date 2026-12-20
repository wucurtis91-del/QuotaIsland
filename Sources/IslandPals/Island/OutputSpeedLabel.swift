import SwiftUI
import PalsCore

/// 任务行右侧的输出速度：小测速表 + 「43.1 tok/s」。悬停看最近一次、平均、峰值和计法。
struct OutputSpeedLabel: View {
    let summary: OutputSpeed.Summary

    /// 和 agy-powertools 一样分三档：≥ 60 快（薄荷绿），< 25 慢（橙），中间不上色。
    private var tint: Color {
        let v = summary.latest.tps
        if v >= 60 { return Pal.allAccent }
        if v < 25 { return Color.orange.opacity(0.9) }
        return Pal.ink2
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tint)
            Text("\(OutputSpeed.format(summary.latest.tps)) tok/s")
                .font(Pal.micro().monospacedDigit())
                .foregroundStyle(Pal.ink2)
        }
        .fixedSize()
        .help(Self.tooltip(summary))
    }

    static func tooltip(_ s: OutputSpeed.Summary, now: Date = Date()) -> String {
        let latest = OutputSpeed.format(s.latest.tps)
        let how = s.latest.streamed
            ? L("从第一个字算起", "from the first token")
            : L("含等首字的时间", "including the wait for the first token")
        var lines = [L("最近一次 \(latest) tok/s（\(s.latest.outputTokens) 个 token，\(how)）",
                       "Latest \(latest) tok/s (\(s.latest.outputTokens) tokens, \(how))")]
        var stats: [String] = []
        if let a = s.average { stats.append(L("平均 \(OutputSpeed.format(a))", "avg \(OutputSpeed.format(a))")) }
        if let p = s.peak { stats.append(L("最快 \(OutputSpeed.format(p))", "peak \(OutputSpeed.format(p))")) }
        if !stats.isEmpty {
            lines.append(L("最近 \(s.requests) 次请求：", "Last \(s.requests) requests: ") + stats.joined(separator: " · ") + " tok/s")
        }
        if s.latest.at > 0 {
            let ago = max(0, now.timeIntervalSince1970 - s.latest.at)
            if ago >= 60 {
                let m = Int(ago / 60)
                lines.append(m < 60 ? L("\(m) 分钟前", "\(m) min ago") : L("\(m / 60) 小时前", "\(m / 60) h ago"))
            }
        }
        if s.via == "cross-ai" {
            lines.append(L("cross-ai 调用：按它边跑边记的时间算", "cross-ai call: timed by cross-ai while it ran"))
        }
        return lines.joined(separator: "\n")
    }
}
