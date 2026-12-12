import SwiftUI

/// A single disclosure keeps the normal Usage view compact. Never launches a model or routes work.
struct QuotaInsightsView: View {
    let quotas: [AgentQuota]
    @ObservedObject private var monitor = QuotaTrendModel.shared
    @State private var selectedID: String?
    @State private var days = 1
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !quotas.isEmpty {
            let now = Date()
            let advice = QuotaAdvice.choose(quotas, now: now)
            let rows = quotas.sorted { $0.id < $1.id }
            let current = rows.first { $0.id == selectedID } ?? advice?.limiting ?? quotas[0]
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        expanded.toggle()
                        if expanded { selectedID = current.id }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if let advice {
                            PixelSprite(agent: advice.limiting.agent, px: 1)
                            recommendation(advice)
                        } else {
                            Image(systemName: "chart.xyaxis.line").foregroundStyle(Pal.ink2)
                            Text(L("订阅额度趋势", "Subscription history")).font(Pal.label()).foregroundStyle(Pal.ink)
                        }
                        Spacer(minLength: 2)
                        Text(expanded ? L("收起", "Hide") : L("查看趋势", "Trends"))
                            .font(Pal.label()).foregroundStyle(Pal.ink2).fixedSize()
                        Image(systemName: "chevron.right").font(Pal.micro()).foregroundStyle(Pal.ink2)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("按各家最近 20 分钟的读数比较最紧张的额度窗口。优先避开余额低于 20% 或预计提前用完的窗口，再比较余量和重置时间。仅供选择，不会自动分配任务。",
                        "Compares recent readings from the last 20 minutes. Avoids low balances and projected shortages, then favors remaining share and earlier resets. Never routes tasks."))
                if expanded {
                    PalHairline()
                    HStack(spacing: 6) {
                        if rows.count > 1 { cycle(-1, rows: rows, current: current) }
                        Text(current.agent.displayName + " · " + localizeWindow(current.window))
                            .font(Pal.label()).foregroundStyle(Pal.ink)
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .help(current.usageHelp)
                        if rows.count > 1 { cycle(1, rows: rows, current: current) }
                        Spacer(minLength: 0)
                        PalSegmented(items: [1, 7, 30], selection: $days, hPad: 7, vPad: 3) { day, on in
                            Text(day == 1 ? "24h" : L("\(day) 天", "\(day)d"))
                                .font(Pal.micro(10.5)).foregroundStyle(on ? Pal.ink : Pal.ink2)
                        }
                        .fixedSize()
                    }
                    let series = monitor.history.series(for: current.id, days: days, now: now)
                    QuotaTimeline(series: series, accent: current.agent.accent)
                        .id(current.id + "-" + String(days))
                    if monitor.saveFailed {
                        Text(L("暂时无法保存历史，当前读数仍可查看。", "Could not save history. Current readings remain available."))
                            .font(Pal.micro()).foregroundStyle(Pal.ink2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .palCard(padding: 12)
        }
    }

    private func cycle(_ step: Int, rows: [AgentQuota], current: AgentQuota) -> some View {
        Button {
            let i = rows.firstIndex { $0.id == current.id } ?? 0
            selectedID = rows[(i + step + rows.count) % rows.count].id
        } label: {
            Image(systemName: step > 0 ? "chevron.right" : "chevron.left")
                .font(Pal.label()).foregroundStyle(Pal.ink2)
                .frame(width: 18, height: 21).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(step > 0 ? L("下一个窗口", "Next window") : L("上一个窗口", "Previous window"))
    }

    private func recommendation(_ advice: QuotaAdvice) -> some View {
        let row = advice.limiting
        let name = row.agent.displayName
        let percent = Int(row.remainingPercent.rounded())
        let detail = localizeWindow(row.window) + L(" 剩 \(percent)%", " · \(percent)% left")
        let reason = advice.projectedShortage ? L("仍可能提前用完", "Still at risk")
            : advice.skippedShortage ? L("避开预计超额的窗口", "Avoids projected shortage")
            : row.resetsAt.map { PalUsageFormat.resetLabel($0) } ?? L("比较了 \(advice.compared) 家", "\(advice.compared) providers")
        return VStack(alignment: .leading, spacing: 3) {
            Text(L("建议用 \(name)", "Try \(name)"))
                .foregroundStyle(Pal.ink).font(Pal.title(12))
            Text(detail + " · " + reason)
                .font(Pal.micro(10.5).monospacedDigit()).foregroundStyle(Pal.ink2)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct QuotaTimeline: View {
    let series: QuotaTrendHistory.Series
    let accent: Color
    @State private var hovered: QuotaTrendHistory.Sample?

    private var reading: String {
        if let sample = hovered {
            return sample.time.formatted(date: .abbreviated, time: .shortened) +
                L(" · 剩余 ", " · Remaining ") + String(format: "%.1f%%", sample.remaining)
        }
        if let value = series.consumed {
            let amount = String(format: "%.1f", value)
            return L("记录到的消耗 · \(amount) 个百分点", "Observed use · \(amount) percentage points")
        }
        return L("等待连续读数", "Waiting for consecutive readings")
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text(L("剩余额度", "Remaining quota")).font(Pal.label()).foregroundStyle(Pal.ink2)
                Spacer()
                Text(reading).font(Pal.micro(10.5).monospacedDigit()).foregroundStyle(Pal.ink)
            }
            if series.samples.isEmpty {
                Text(L("还没有可用的读数，收到后会自动记录。", "No readings yet. Recording starts with the next update."))
                    .font(Pal.label()).foregroundStyle(Pal.ink2).frame(height: 50)
            } else {
                HStack(spacing: 7) {
                    VStack(alignment: .trailing) {
                        Text("100%")
                        Spacer()
                        Text("0%")
                    }
                    .font(Pal.micro().monospacedDigit()).foregroundStyle(Pal.ink3)
                    GeometryReader { proxy in
                        Canvas { gc, size in
                            draw(&gc, size: size)
                        }
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point):
                                let time = series.start.addingTimeInterval(series.end.timeIntervalSince(series.start) * point.x / max(1,proxy.size.width))
                                let nearest = series.samples.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
                                let tolerance = series.end.timeIntervalSince(series.start) * 10 / max(1,proxy.size.width)
                                hovered = nearest.flatMap { abs($0.time.timeIntervalSince(time)) <= tolerance ? $0 : nil }
                            case .ended: hovered = nil
                            }
                        }
                    }
                }
                .frame(height: 66)
                HStack {
                    Text(series.start.formatted(.dateTime.month(.twoDigits).day().hour().minute()))
                    Spacer()
                    Text(L("断点表示重置、回补或缺少读数", "Breaks mark resets, refills or gaps"))
                    Spacer()
                    Text(L("现在","Now"))
                }
                .foregroundStyle(Pal.ink3).font(Pal.micro()).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func draw(_ gc: inout GraphicsContext, size: CGSize) {
        func position(_ sample: QuotaTrendHistory.Sample) -> CGPoint {
            let x = sample.time.timeIntervalSince(series.start) / series.end.timeIntervalSince(series.start)
            return CGPoint(x: 3 + x * (size.width - 6), y: 3 + (1 - sample.remaining / 100) * (size.height - 6))
        }
        var grid = Path()
        for fraction in [0.0, 0.5, 1.0] {
            let y = 3 + fraction * (size.height - 6)
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
        }
        gc.stroke(grid, with: .color(Pal.line), lineWidth: 0.7)
        var line = Path(), dots = Path()
        var previous: QuotaTrendHistory.Sample?
        for sample in series.samples {
            let point = position(sample)
            if let previous, sample.follows(previous) {
                line.addLine(to: point)
            } else {
                line.move(to: point)
                dots.addEllipse(in: CGRect(x: point.x - 1.6, y: point.y - 1.6, width: 3.2, height: 3.2))
            }
            previous = sample
        }
        gc.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: 1.7, lineJoin: .round))
        gc.fill(dots, with: .color(accent))
        if let active = hovered ?? series.samples.last {
            let point = position(active)
            gc.fill(Path(ellipseIn: CGRect(x: point.x-2.8, y: point.y-2.8, width: 5.6, height: 5.6)),
                    with: .color(hovered == nil ? accent : .white))
        }
    }
}
