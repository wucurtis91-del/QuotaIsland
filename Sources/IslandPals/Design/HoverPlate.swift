import SwiftUI

// MARK: - 悬停详情牌数据模型与视图（灵动岛面板与设置窗口共用）

struct HoverDetail: Equatable {
    struct Row: Equatable {
        var color: Color?
        var name: String
        var value: String
        var share: String?
    }

    var title: String          // 「12月3日 周四」「12月1日–7日」「截至 12月3日」
    var scope: String?         // 标题右边的小字：「本周合计」「近 30 天累计」「13 周累计」；每天模式为 nil
    var tokens: String         // 「915.7M」；没有用量时为空字符串
    var cost: String?          // 「$706.12」
    var note: String?          // 主数字下面一行小字：每周「日均 130.8M」；累计「当天 +915.7M · +$706.12」
    var agents: [Row]          // 按 AI 分
    var models: [Row]          // 按模型分
    var breakdown: String?     // 「输入 1.2M · 输出 2.1M · 缓存 912.4M」
}

struct HoverDetailPlate: View {
    let detail: HoverDetail

    private static let fill = Color(red: 11.0 / 255.0, green: 14.0 / 255.0, blue: 20.0 / 255.0).opacity(0.96)
    private static let ink = Color.white
    private static let ink2 = Color.white.opacity(0.64)
    private static let ink3 = Color.white.opacity(0.42)
    private static let hair = Color.white.opacity(0.08)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            // 标题行
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(detail.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Self.ink2)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let scope = detail.scope {
                    Text(scope)
                        .font(.system(size: 10))
                        .foregroundStyle(Self.ink3)
                        .lineLimit(1)
                }
            }

            if detail.tokens.isEmpty {
                Text(L("没有用量", "No usage"))
                    .font(.system(size: 11))
                    .foregroundStyle(Self.ink3)
                    .lineLimit(1)
            } else {
                // 主数字 + 成本
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        PlateMetricText(text: detail.tokens)
                        Spacer(minLength: 4)
                        if let cost = detail.cost {
                            Text(cost)
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(Self.ink)
                                .lineLimit(1)
                        }
                    }

                    if let note = detail.note {
                        Text(note)
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(Self.ink3)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }

                // 按 AI / 按模型明细
                if !detail.agents.isEmpty || !detail.models.isEmpty {
                    Rectangle()
                        .fill(Self.hair)
                        .frame(height: 0.5)

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(detail.agents.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 6) {
                                if let c = row.color {
                                    Rectangle()
                                        .fill(c)
                                        .frame(width: 4, height: 4)
                                }
                                Text(row.name)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Self.ink2)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 4)
                                Text(row.value)
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(Self.ink)
                                    .lineLimit(1)
                                if let share = row.share {
                                    Text(share)
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundStyle(Self.ink3)
                                        .lineLimit(1)
                                        .frame(width: 28, alignment: .trailing)
                                }
                            }
                        }

                        ForEach(Array(detail.models.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 6) {
                                Text(row.name)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Self.ink2)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 4)
                                Text(row.value)
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(Self.ink)
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                // 输入 / 输出 / 缓存构成
                if let breakdown = detail.breakdown {
                    Rectangle()
                        .fill(Self.hair)
                        .frame(height: 0.5)

                    Text(breakdown)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(Self.ink3)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
            }
        }
        .padding(10)
        .frame(width: 216, alignment: .leading)
        .background(shape.fill(Self.fill))
        .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 4)
        .allowsHitTesting(false)
    }
}

private struct PlateMetricText: View {
    let text: String

    private var split: (number: String, unit: String) {
        guard let last = text.last, last == "%" || last == "K" || last == "M" || last == "B" || last == "T" else {
            return (text, "")
        }
        return (String(text.dropLast()), String(last))
    }

    var body: some View {
        let parts = split
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(parts.number)
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white)
                .tracking(-0.2)
            if !parts.unit.isEmpty {
                Text(parts.unit)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.76))
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 预计算详情构造器（算快照时一次性拼好全部中英文文本，悬停时不扫描序列）

enum HoverDetailBuilder {
    static func build(
        title: String,
        scope: String?,
        totalTokens: Int64,
        costUSD: Double,
        note: String?,
        isAllScope: Bool,
        agentTokens: [(agent: AgentKind, tokens: Int64)],
        models: [ModelStat]?,
        input: Int64,
        output: Int64,
        cacheRead: Int64,
        cacheWrite: Int64,
        includeBreakdown: Bool,
        isEnglish: Bool
    ) -> HoverDetail {
        guard totalTokens > 0 else {
            return HoverDetail(
                title: title,
                scope: scope,
                tokens: "",
                cost: nil,
                note: nil,
                agents: [],
                models: [],
                breakdown: nil
            )
        }

        // 按 AI 分：仅在看「全部」且至少两家有数据时出现
        let activeAgents = agentTokens
            .filter { $0.tokens > 0 }
            .sorted { $0.tokens > $1.tokens }
        let agentRows: [HoverDetail.Row]
        if isAllScope && activeAgents.count >= 2 {
            let totalD = Double(totalTokens)
            agentRows = activeAgents.map { item in
                let pct = Int((Double(item.tokens) / totalD * 100).rounded())
                return HoverDetail.Row(
                    color: item.agent.accent,
                    name: item.agent.displayName,
                    value: formatTokens(item.tokens),
                    share: "\(pct)%"
                )
            }
        } else {
            agentRows = []
        }

        // 按模型分：出现了按 AI 分时最多 2 行，否则最多 3 行
        let modelLimit = agentRows.isEmpty ? 3 : 2
        let modelRows: [HoverDetail.Row]
        if let models {
            modelRows = models
                .filter { $0.tokens > 0 }
                .sorted { $0.tokens > $1.tokens }
                .prefix(modelLimit)
                .map { m in
                    HoverDetail.Row(
                        color: nil,
                        name: PalUsageFormat.modelName(m.model),
                        value: formatTokens(m.tokens),
                        share: nil
                    )
                }
        } else {
            modelRows = []
        }

        // 输入 / 输出 / 缓存构成
        let breakdown: String?
        if includeBreakdown && (input > 0 || output > 0 || cacheRead > 0 || cacheWrite > 0) {
            let cache = cacheRead + cacheWrite
            let inStr = formatTokens(input)
            let outStr = formatTokens(output)
            let cacheStr = formatTokens(cache)
            if isEnglish {
                breakdown = "In \(inStr) · Out \(outStr) · Cache \(cacheStr)"
            } else {
                let full = "输入 \(inStr) · 输出 \(outStr) · 缓存 \(cacheStr)"
                breakdown = full.count > 28
                    ? "入 \(inStr) · 出 \(outStr) · 缓存 \(cacheStr)"
                    : full
            }
        } else {
            breakdown = nil
        }

        return HoverDetail(
            title: title,
            scope: scope,
            tokens: formatTokens(totalTokens),
            cost: PalUsageFormat.exactUSD(costUSD),
            note: note,
            agents: agentRows,
            models: modelRows,
            breakdown: breakdown
        )
    }

    static func weeklyAverageNote(totalTokens: Int64, days: Int, isEnglish: Bool) -> String? {
        guard totalTokens > 0, days > 0 else { return nil }
        let avg = Int64((Double(totalTokens) / Double(days)).rounded())
        return isEnglish
            ? "Avg \(formatTokens(avg))/d"
            : "日均 \(formatTokens(avg))"
    }

    static func cumulativeDayNote(dayTokens: Int64, dayCost: Double, isEnglish: Bool) -> String {
        let tokStr = formatTokens(dayTokens)
        let costStr = PalUsageFormat.exactUSD(dayCost)
        return isEnglish
            ? "Day +\(tokStr) · +\(costStr)"
            : "当天 +\(tokStr) · +\(costStr)"
    }
}

// MARK: - 锚点上报与页面级浮层定位（悬停状态留在图表小视图内，不触发整页重算）

struct HoverPlatePayload: Equatable {
    var detail: HoverDetail
    var cellRect: CGRect
}

struct HoverPlateAnchor {
    var payload: HoverPlatePayload
    var chartAnchor: Anchor<CGRect>
}

struct HoverPlatePreferenceKey: PreferenceKey {
    static var defaultValue: HoverPlateAnchor? = nil
    static func reduce(value: inout HoverPlateAnchor?, nextValue: () -> HoverPlateAnchor?) {
        if let next = nextValue() {
            value = next
        }
    }
}

/// 单次布局内完成牌子测高、上方优先/上方放不下翻到下方、以及左右 8pt 边距推回。
private struct HoverPlatePlacementLayout: Layout {
    let targetRect: CGRect
    let gap: CGFloat
    let edgePadding: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let plate = subviews.first else { return }
        let plateSize = plate.sizeThatFits(.init(width: 216, height: nil))

        let minX = bounds.minX + edgePadding
        let maxX = max(minX, bounds.maxX - edgePadding - plateSize.width)
        let idealX = targetRect.midX - plateSize.width * 0.5
        let clampedX = min(max(minX, idealX), maxX)

        let minY = bounds.minY + edgePadding
        let maxY = max(minY, bounds.maxY - edgePadding - plateSize.height)
        let aboveY = targetRect.minY - gap - plateSize.height
        let belowY = targetRect.maxY + gap

        let chosenY: CGFloat
        if aboveY >= minY {
            chosenY = aboveY
        } else if belowY + plateSize.height <= bounds.maxY - edgePadding {
            chosenY = belowY
        } else {
            let spaceAbove = targetRect.minY - bounds.minY
            let spaceBelow = bounds.maxY - targetRect.maxY
            let rawY = spaceAbove >= spaceBelow ? aboveY : belowY
            chosenY = min(max(minY, rawY), maxY)
        }

        plate.place(
            at: CGPoint(x: clampedX, y: chosenY),
            anchor: .topLeading,
            proposal: ProposedViewSize(plateSize)
        )
    }
}

private struct HoverPlateOverlayHost: View {
    let detail: HoverDetail?
    let targetRect: CGRect?

    @State private var shownDetail: HoverDetail? = nil
    @State private var shownRect: CGRect = .zero
    @State private var plateOpacity: Double = 0

    private struct Trigger: Equatable {
        var detail: HoverDetail?
        var rect: CGRect?
    }

    private func applyChange() {
        if let d = detail, let r = targetRect {
            let wasHidden = plateOpacity < 0.01
            shownDetail = d
            shownRect = r
            if wasHidden {
                withAnimation(.easeOut(duration: 0.10)) {
                    plateOpacity = 1
                }
            } else {
                plateOpacity = 1
            }
        } else if plateOpacity > 0 {
            withAnimation(.easeOut(duration: 0.08)) {
                plateOpacity = 0
            }
        }
    }

    var body: some View {
        Group {
            if let d = shownDetail {
                HoverPlatePlacementLayout(targetRect: shownRect, gap: 8, edgePadding: 8) {
                    HoverDetailPlate(detail: d)
                }
                .transaction { $0.animation = nil }
                .opacity(plateOpacity)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { applyChange() }
        .onChange(of: Trigger(detail: detail, rect: targetRect)) { _, _ in
            applyChange()
        }
    }
}

extension View {
    /// 图表小视图调用：上报当前悬停格子的详情与局部 rect。
    func reportHoverDetailPlate(_ detail: HoverDetail?, cellRect: CGRect?) -> some View {
        anchorPreference(key: HoverPlatePreferenceKey.self, value: .bounds) { anchor in
            guard let detail, let cellRect else { return nil }
            return HoverPlateAnchor(
                payload: HoverPlatePayload(detail: detail, cellRect: cellRect),
                chartAnchor: anchor
            )
        }
    }

    /// 页面级容器调用：读取图表上报的锚点，在容器内绘制悬停详情牌（不触发页面本体重算）。
    func overlayHoverDetailPlate() -> some View {
        overlayPreferenceValue(HoverPlatePreferenceKey.self) { anchor in
            GeometryReader { proxy in
                let resolved: (detail: HoverDetail, rect: CGRect)? = anchor.map { a in
                    let chartFrame = proxy[a.chartAnchor]
                    let r = CGRect(
                        x: chartFrame.minX + a.payload.cellRect.minX,
                        y: chartFrame.minY + a.payload.cellRect.minY,
                        width: a.payload.cellRect.width,
                        height: a.payload.cellRect.height
                    )
                    return (a.payload.detail, r)
                }
                HoverPlateOverlayHost(detail: resolved?.detail, targetRect: resolved?.rect)
            }
            .allowsHitTesting(false)
        }
    }
}
