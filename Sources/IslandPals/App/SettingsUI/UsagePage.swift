import SwiftUI

// MARK: - 窗口短名与状态词

enum UsageNaming {
    /// 不截断成「…」的紧凑窗口短名。
    static func shortWindow(_ raw: String) -> String {
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var dupSuffix = ""
        if let r = base.range(of: #"（第\s*(\d+)\s*个）"#, options: .regularExpression) {
            let digits = base[r].filter(\.isNumber)
            if !digits.isEmpty { dupSuffix = " #\(digits)" }
            base = String(base[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
        }

        let lower = base.lowercased()
        let en = Settings.shared.language.isEnglish

        let mapped: String
        if lower.contains("gemini") {
            if lower.contains("5") { mapped = "Gemini 5h" }
            else if lower.contains("周") || lower.contains("week") { mapped = en ? "Gemini W" : "Gemini 周" }
            else if lower.contains("30") || lower.contains("月") || lower.contains("month") { mapped = "Gemini 30d" }
            else { mapped = "Gemini" }
        } else if lower.contains("claude/gpt") || lower.contains("claude and gpt") || lower.contains("c/gpt") {
            if lower.contains("5") { mapped = "C/GPT 5h" }
            else if lower.contains("周") || lower.contains("week") { mapped = en ? "C/GPT W" : "C/GPT 周" }
            else { mapped = "C/GPT" }
        } else if lower.contains("fable") {
            mapped = "Fable"
        } else if lower.contains("opus") {
            mapped = "Opus"
        } else if lower.contains("sonnet") {
            mapped = "Sonnet"
        } else if lower.contains("haiku") {
            mapped = "Haiku"
        } else if lower == "5 小时" || lower == "5小时" || lower == "5h" || lower == "five_hour" {
            mapped = "5h"
        } else if lower == "每周" || lower == "weekly" || lower == "7d" {
            mapped = en ? "Weekly" : "每周"
        } else if lower == "30 天" || lower == "30天" || lower == "30d" || lower == "每月" {
            mapped = "30d"
        } else if lower == "每天" || lower == "daily" {
            mapped = en ? "Daily" : "每天"
        } else {
            // "每周 · Claude design" -> "周 design" / "W design"; unknown scope: first word, at most 8 characters
            let parts = base.components(separatedBy: " · ")
            if parts.count == 2 {
                let head = parts[0]
                let b: String = head.hasPrefix("5") ? "5h"
                    : head.contains("周") ? (en ? "W" : "周")
                    : head.contains("30") ? "30d"
                    : head.contains("天") ? (en ? "D" : "天")
                    : String(localizeWindow(head).prefix(3))
                let scopeWord = parts[1]
                    .split(whereSeparator: { $0 == " " || $0 == "_" })
                    .first(where: { $0.lowercased() != "claude" })
                    .map(String.init) ?? parts[1]
                mapped = b + " " + String(scopeWord.prefix(8))
            } else {
                mapped = String(localizeWindow(base).prefix(8))
            }
        }
        return mapped + dupSuffix
    }

    static func statusWord(for remainingPercent: Double?) -> String {
        guard let pct = remainingPercent else { return L("等待数据", "Waiting") }
        let p = Int(pct.rounded())
        if p >= 60 { return L("充裕", "Plentiful") }
        if p >= 35 { return L("够用", "Comfortable") }
        if p >= 20 { return L("省着点", "Conserve") }
        return L("快见底", "Low")
    }

    static func agentColor(forModel model: String, focus: AgentKind?) -> Color {
        if let focus { return focus.accent }
        let m = model.lowercased()
        if m.contains("claude") || m.contains("opus") || m.contains("sonnet") || m.contains("haiku") || m.contains("fable") {
            return AgentKind.claude.accent
        }
        if m.contains("gemini") || m.contains("antigravity") {
            return AgentKind.antigravity.accent
        }
        if m.contains("codex") || m.contains("gpt") || m.contains("o1") || m.contains("o3") || m.contains("o4") {
            return AgentKind.codex.accent
        }
        return Night.mint
    }
}

// MARK: - 缓存快照模型（悬停详情牌在算快照时一次性拼好，鼠标移动不触发整页重算）

private struct UsagePageCacheKey: Equatable {
    var lastUpdated: Date?
    var focusAgent: AgentKind?
    var mode: UsageChartMode
    var disabledAgents: Set<String>
    var language: AppLanguage
}

private struct TerrainSegment: Equatable {
    var agent: AgentKind
    var tokens: Int64
}

private struct TerrainColumn: Equatable {
    var id: String
    var segments: [TerrainSegment]
    var totalTokens: Int64
    var costUSD: Double
    var isLatest: Bool
    var detail: HoverDetail
}

private struct UsagePageSnapshot {
    var summary: AgentUsageSummary
    var columns: [TerrainColumn]
    var subtitle: String
}

// MARK: - 用量页主视图

struct UsagePageView: View {
    let enabledAgents: [AgentKind]
    @Binding var focusAgent: AgentKind?
    let onOpenAgentsTab: () -> Void

    @ObservedObject var analytics = TokenAnalyticsStore.shared
    @ObservedObject var monitor = MonitorHub.shared
    @ObservedObject var settings = Settings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var chartMode: UsageChartMode = .daily
    @State private var cachedKey: UsagePageCacheKey? = nil
    @State private var cachedSnapshot: UsagePageSnapshot? = nil

    private var cacheKey: UsagePageCacheKey {
        UsagePageCacheKey(
            lastUpdated: analytics.lastUpdated,
            focusAgent: focusAgent,
            mode: chartMode,
            disabledAgents: settings.disabledAgents,
            language: settings.language
        )
    }

    private func quotas(for agent: AgentKind) -> [AgentQuota] {
        let live = monitor.quotas.filter { $0.agent == agent }
        guard live.isEmpty else { return live }
        return analytics.summary(for: agent).extraWindows.map { w in
            AgentQuota(agent: agent, window: w.title, remainingPercent: w.remainingPercent,
                       resetsAt: w.resetsAt, source: "CodexBar", fetchedAt: analytics.lastUpdated ?? .distantPast,
                       isAwaitingRefresh: w.resetsAt.map { $0 <= Date() } ?? false)
        }
    }

    private func computeSnapshot() -> UsagePageSnapshot {
        let activeAgents: [AgentKind] = focusAgent.map { [$0] } ?? enabledAgents
        let summary: AgentUsageSummary
        if let f = focusAgent {
            summary = analytics.summary(for: f)
        } else {
            summary = analytics.combinedSummary(for: enabledAgents)
        }
        let built = TerrainBuilder.build(
            agents: activeAgents,
            isAllScope: focusAgent == nil,
            analytics: analytics,
            mode: chartMode,
            isEnglish: settings.language.isEnglish
        )
        return UsagePageSnapshot(summary: summary, columns: built.columns, subtitle: built.subtitle)
    }

    private func refreshCacheIfNeeded() {
        let key = cacheKey
        guard cachedKey != key else { return }
        cachedSnapshot = computeSnapshot()
        cachedKey = key
    }

    var body: some View {
        let key = cacheKey
        let snap = cachedSnapshot ?? computeSnapshot()
        let isFocused = focusAgent != nil
        let compactCards = enabledAgents.count > 2
        let topHeight: CGFloat = isFocused ? 168 : (compactCards ? 256 : 242)
        let trafficHeight: CGFloat = max(
            230,
            Night.windowHeight - Night.dockBottom - Night.dockHeight - 12 - Night.contentTop - topHeight - Night.gap
        )
        let morphAnim: Animation = reduceMotion ? .easeOut(duration: 0.15) : PalMotion.morph

        VStack(alignment: .leading, spacing: Night.gap) {
            if enabledAgents.isEmpty {
                emptyAgentsCard
            } else if let f = focusAgent, enabledAgents.contains(f) {
                AgentQuotaBlockFocused(
                    agent: f,
                    quotas: quotas(for: f),
                    summary: analytics.summary(for: f),
                    minHeight: topHeight,
                    onToggleFocus: {
                        withAnimation(morphAnim) { focusAgent = nil }
                    }
                )
            } else {
                HStack(alignment: .top, spacing: Night.gap) {
                    ForEach(enabledAgents, id: \.self) { agent in
                        AgentQuotaBlock(
                            agent: agent,
                            quotas: quotas(for: agent),
                            summary: analytics.summary(for: agent),
                            compact: compactCards,
                            minHeight: topHeight,
                            onSelect: {
                                withAnimation(morphAnim) { focusAgent = agent }
                            }
                        )
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            TrafficPanelView(
                focusAgent: focusAgent,
                summary: snap.summary,
                columns: snap.columns,
                subtitle: snap.subtitle,
                chartMode: $chartMode,
                panelHeight: trafficHeight
            )
        }
        .overlayHoverDetailPlate()
        .onAppear { refreshCacheIfNeeded() }
        .onChange(of: key) { _, _ in refreshCacheIfNeeded() }
    }

    private var emptyAgentsCard: some View {
        HStack(spacing: 16) {
            PixelIcon(rows: NightGlyph.ai, px: 3, color: Night.ink3)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("还没有启用任何 AI", "No AI agents enabled"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Night.ink)
                Text(L("前往「AI」页开启至少一家以查看额度和用量", "Open the AI tab to enable at least one agent"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Night.ink3)
            }
            Spacer()
            Button(action: onOpenAgentsTab) {
                Text(L("前往开启", "Open AI Tab"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Night.ink)
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .modifier(PalControlGlass(shape: RoundedRectangle(cornerRadius: 9, style: .continuous), selected: false))
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .nightPanel()
    }
}

// MARK: - 窗口进度行

extension AgentQuota {
    var usageHelp: String {
        let title = agent.displayName + " · " + localizeWindow(window)
        let reset = isAwaitingRefresh ? L("已到重置时间，等待新的额度读数。", "Reset time has passed. Waiting for a new reading.")
            : resetsAt.map { PalUsageFormat.resetLabel($0) } ?? ""
        let date = fetchedAt == .distantPast ? L("时间未知", "Time unknown")
            : fetchedAt.formatted(date: .abbreviated, time: .standard)
        let origin: String
        switch source {
        case "Claude 官方接口": origin = L(source, "Claude API")
        case "Claude Code 缓存": origin = L(source, "Claude Code cache")
        case "Codex 对话记录": origin = L(source, "Codex session log")
        default: origin = String(source.prefix(72))
        }
        let asOf = L("来源 · \(origin)\n最后读数 · \(date)", "Source · \(origin)\nLast reading · \(date)")
        let detail = isAwaitingRefresh ? L("重置前剩余 \(Int(remainingPercent.rounded()))%", "Before reset · \(Int(remainingPercent.rounded()))% left")
            : QuotaRisk(self,at:Date())?.detail ?? outlookDetail
        let status: String
        switch issue {
        case .offline: status = L("当前离线，联网后重试。", "Offline. Will retry when connected.")
        case .disabled: status = L("实时查询已关闭。", "Live checks are off.")
        case .signIn: status = L("无法验证登录，请检查客户端登录和钥匙串权限。", "Check sign-in and Keychain permissions.")
        case .busy: status = L("正在刷新额度。", "Refreshing quota.")
        case .failed: status = L("实时查询失败，请检查客户端或稍后重试。", "Live check failed. Check the client or retry later.")
        case nil: status = ""
        }
        return [title,reset,asOf,status,detail].filter { !$0.isEmpty }.joined(separator:"\n")
    }

    var runsOutBeforeReset: Bool {
        guard !isAwaitingRefresh else { return false }
        switch outlook {
        case .empty: return true
        case .projection(let emptyAt, _, _): return resetsAt.map { emptyAt < $0 } ?? false
        default: return false
        }
    }

    var outlookText: String {
        if isAwaitingRefresh { return L("等待刷新", "Waiting") }
        switch outlook {
        case .collecting: return L("预测数据不足", "Gathering history")
        case .stale: return L("等待读数更新", "Awaiting fresh data")
        case .unknownReset: return L("重置时间未知", "Reset time unknown")
        case .empty: return L("额度已用完", "Quota exhausted")
        case .flat: return L("近期用量持平", "No recent drop")
        case .projection:
            return runsOutBeforeReset ? L("预计提前用完", "May run out early") : L("预计够用到重置", "On track for reset")
        }
    }

    var outlookDetail: String {
        switch outlook {
        case .flat:
            return L("近期额度没有下降，暂时无法估算耗尽时间。", "No recent drop in balance. A run-out time cannot be estimated yet.")
        case .collecting:
            return L("预测需要至少三次读数、两次下降，覆盖 30 分钟。", "Needs three readings and two drops over at least 30 minutes.")
        case .projection(let emptyAt, let rate, let minutes):
            let pace = String(format: "%.1f", rate)
            let basis = L("近 \(minutes) 分钟平均每小时消耗 \(pace) 个百分点。", "Over \(minutes) min, usage averaged \(pace) percentage points per hour.")
            if runsOutBeforeReset {
                let time = emptyAt.formatted(date: .abbreviated, time: .shortened)
                return basis + " " + L("按此速度，预计在 \(time) 用完。", "At this pace, quota runs out around \(time).")
            }
            return basis + " " + outlookText
        default: return outlookText
        }
    }
}

private struct AgentWindowRow: View {
    let quota: AgentQuota
    let accent: Color
    var tight: Bool = false
    var nameWidth: CGFloat = 66
    var resetWidth: CGFloat = 68
    var spacing: CGFloat = 10
    var twoLine: Bool = false
    var showOutlook = false

    var body: some View {
        let pct = max(0, min(100, Int(quota.remainingPercent.rounded())))
        let short = UsageNaming.shortWindow(quota.window)
        let resetText = quota.isAwaitingRefresh ? L("等待刷新","Waiting") : PalUsageFormat.shortReset(quota.resetsAt)
        let barColor = pct < 20 ? Night.red : accent

        HStack(spacing: spacing) {
            if twoLine {
                VStack(alignment: .leading, spacing: 0) {
                    Text(short)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Night.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(resetText)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(Night.ink4)
                        .lineLimit(1)
                }
                .frame(width: nameWidth, alignment: .leading)
            } else {
                Text(short)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Night.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: nameWidth, alignment: .leading)
            }

            NightFlexBar(value: quota.isAwaitingRefresh ? 0 : Double(pct) / 100.0, color: barColor, cellW: 2, gap: 3, height: 8, off: Night.tickOff)

            Text(quota.isAwaitingRefresh ? "—" : "\(pct)%")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(!quota.isAwaitingRefresh && pct < 20 ? Night.red : (tight ? Night.ink : Color.white.opacity(0.72)))
                .lineLimit(1)
                .frame(width: 34, alignment: .trailing)

            if !twoLine {
                Text(resetText)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Night.ink3)
                    .lineLimit(1)
                    .frame(width: resetWidth, alignment: .trailing)
            }
            if showOutlook {
                Text(quota.isAwaitingRefresh ? L("已到重置时间", "Reset due") : quota.outlookText)
                    .font(.system(size: 11))
                    .foregroundStyle(quota.runsOutBeforeReset ? Night.red : Night.ink3)
                    .lineLimit(1)
                    .frame(width: 110, alignment: .trailing)
            }
        }
        .frame(height: twoLine ? 24 : 18)
        .help(quota.usageHelp)
        .accessibilityElement(children: .combine)
        .accessibilityHint(quota.usageHelp)
    }
}

// MARK: - 单个 AI 额度块（全部视图，1–3 块等宽同高并排）

private struct AgentQuotaBlock: View {
    let agent: AgentKind
    let quotas: [AgentQuota]
    let summary: AgentUsageSummary
    var compact: Bool = false
    var minHeight: CGFloat = 242
    let onSelect: () -> Void

    @State private var isHovered = false

    private var tightest: AgentQuota? {
        quotas.filter { !$0.isAwaitingRefresh }.min { $0.remainingPercent < $1.remainingPercent }
    }

    private var tokenLine: String {
        let hasAny = summary.lifetimeTokens > 0 || summary.todayTokens > 0 || summary.thirtyDayTokens > 0
        if !hasAny {
            return L("没有本地 Token 记录", "No local token log")
        }
        return L(
            "今日 \(formatTokens(summary.todayTokens)) · 30 天 \(formatTokens(summary.thirtyDayTokens))",
            "Today \(formatTokens(summary.todayTokens)) · 30d \(formatTokens(summary.thirtyDayTokens))"
        )
    }

    var body: some View {
        let tight = tightest
        let pct = tight.map { max(0, min(100, Int($0.remainingPercent.rounded()))) }
        let pctStr = pct.map { "\($0)%" } ?? "—"
        let isLow = (pct ?? 100) < 20

        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 0) {
                // 吉祥物 + 名字 + 状态词
                HStack(alignment: .bottom, spacing: 12) {
                    NightStandingMascot(agent: agent, px: agent.nightBlockPx, horizonWidth: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(agent.displayName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Night.ink)
                            .lineLimit(1)
                        let risk = quotas.first(where: \.runsOutBeforeReset)
                        Text(risk.map { UsageNaming.shortWindow($0.window) + " · " + $0.outlookText }
                             ?? UsageNaming.statusWord(for: tight?.remainingPercent))
                            .font(.system(size: 11))
                            .foregroundStyle(risk != nil || isLow ? Night.red : Night.ink3)
                            .lineLimit(1)
                    }
                    .padding(.bottom, 2)
                    Spacer(minLength: 0)
                }
                .frame(height: 44, alignment: .bottom)

                Spacer().frame(height: compact ? 10 : 12)

                // 最紧窗口剩余百分比（系统字体 + 等宽数字）
                NightMetricText(
                    text: pctStr,
                    size: compact ? 28 : 30,
                    unitSize: compact ? 16 : 18,
                    weight: .bold,
                    color: isLow ? Night.red : Night.ink
                )

                Spacer().frame(height: 3)

                Text(
                    tight.map { "\(UsageNaming.shortWindow($0.window)) · \(PalUsageFormat.resetLabel($0.resetsAt))" }
                        ?? (quotas.isEmpty ? L("暂无官方额度数据", "No quota data yet") : L("等待刷新", "Waiting for refresh"))
                )
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Night.ink3)
                .lineLimit(1)

                Spacer().frame(height: compact ? 10 : 12)

                // 全部窗口行
                if quotas.isEmpty {
                    Text(L("等待额度刷新", "Waiting for quota refresh"))
                        .font(.system(size: 11))
                        .foregroundStyle(Night.ink4)
                        .frame(height: 18)
                } else {
                    VStack(spacing: compact ? 5 : 3) {
                        ForEach(quotas) { q in
                            AgentWindowRow(
                                quota: q,
                                accent: agent.accent,
                                tight: q.id == tight?.id,
                                nameWidth: compact ? 60 : 66,
                                resetWidth: 68,
                                spacing: compact ? 8 : 10,
                                twoLine: compact
                            )
                        }
                    }
                }

                Spacer(minLength: 8)

                // 底部本家 Token 摘要行（发丝线 + 今日 / 30 天）
                Rectangle().fill(Night.hair).frame(height: 1)
                Spacer().frame(height: 8)
                Text(tokenLine)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Night.ink3)
                    .lineLimit(1)
            }
            .padding(.horizontal, compact ? 16 : 20)
            .padding(.top, compact ? 16 : 18)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, minHeight: minHeight, maxHeight: .infinity, alignment: .topLeading)
            .nightPanel(highlighted: isHovered)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - 聚焦态整宽 AI 块（与普通块同一套结构，不重复账本大数字，高度 ≤ 240pt）

private struct AgentQuotaBlockFocused: View {
    let agent: AgentKind
    let quotas: [AgentQuota]
    let summary: AgentUsageSummary
    var minHeight: CGFloat = 168
    let onToggleFocus: () -> Void

    @State private var isHovered = false

    private var tightest: AgentQuota? {
        quotas.filter { !$0.isAwaitingRefresh }.min { $0.remainingPercent < $1.remainingPercent }
    }

    private var tokenLine: String {
        let hasAny = summary.lifetimeTokens > 0 || summary.todayTokens > 0 || summary.thirtyDayTokens > 0
        if !hasAny {
            return L("没有本地 Token 记录", "No local token log")
        }
        return L(
            "今日 \(formatTokens(summary.todayTokens)) · 30 天 \(formatTokens(summary.thirtyDayTokens))",
            "Today \(formatTokens(summary.todayTokens)) · 30d \(formatTokens(summary.thirtyDayTokens))"
        )
    }

    var body: some View {
        let tight = tightest
        let pct = tight.map { max(0, min(100, Int($0.remainingPercent.rounded()))) }
        let pctStr = pct.map { "\($0)%" } ?? "—"
        let isLow = (pct ?? 100) < 20

        Button(action: onToggleFocus) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 20) {
                    // 左列：放大吉祥物 + 名字 + 状态词
                    VStack(alignment: .leading, spacing: 0) {
                        NightStandingMascot(agent: agent, px: agent.nightFocusedPx, horizonWidth: 76)
                        Spacer().frame(height: 8)
                        Text(agent.displayName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Night.ink)
                            .lineLimit(1)
                        Spacer().frame(height: 2)
                        Text(UsageNaming.statusWord(for: tight?.remainingPercent))
                            .font(.system(size: 11))
                            .foregroundStyle(isLow ? Night.red : Night.ink3)
                            .lineLimit(1)
                    }
                    .frame(width: 132, alignment: .leading)

                    // 中列：大百分比 + 「窗口短名 · 倒计时」
                    VStack(alignment: .leading, spacing: 4) {
                        NightMetricText(
                            text: pctStr,
                            size: 34,
                            unitSize: 19,
                            weight: .bold,
                            color: isLow ? Night.red : Night.ink
                        )
                        Text(
                            tight.map { "\(UsageNaming.shortWindow($0.window)) · \(PalUsageFormat.resetLabel($0.resetsAt))" }
                                ?? (quotas.isEmpty ? L("暂无官方额度数据", "No quota data yet") : L("等待刷新", "Waiting for refresh"))
                        )
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Night.ink3)
                        .lineLimit(1)
                    }
                    .frame(width: 184, alignment: .leading)

                    // 右列：全部窗口的刻度条
                    VStack(alignment: .leading, spacing: 4) {
                        if quotas.isEmpty {
                            Text(L("暂无官方额度数据", "No official quota data yet"))
                                .font(.system(size: 11))
                                .foregroundStyle(Night.ink4)
                                .frame(height: 20)
                        } else {
                            ForEach(quotas) { q in
                                AgentWindowRow(
                                    quota: q,
                                    accent: agent.accent,
                                    tight: q.id == tight?.id,
                                    nameWidth: 68,
                                    resetWidth: 74,
                                    spacing: 8,
                                    showOutlook: true
                                )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer(minLength: 10)

                Rectangle().fill(Night.hair).frame(height: 1)
                Spacer().frame(height: 8)
                Text(tokenLine)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Night.ink3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .nightPanel(highlighted: isHovered)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(L("点击回到全部", "Click to show all"))
    }
}

// MARK: - 流量面板（左静态账本 + 右地形图悬停详情牌 + 主力模型份额条）

private struct TrafficPanelView: View {
    let focusAgent: AgentKind?
    let summary: AgentUsageSummary
    let columns: [TerrainColumn]
    let subtitle: String
    @Binding var chartMode: UsageChartMode
    let panelHeight: CGFloat

    private var defaultTodayLabel: String {
        if let f = focusAgent {
            return L("\(f.displayName) · 今日 Tokens", "\(f.displayName) · Today Tokens")
        }
        return L("全部 · 今日 Tokens", "All · Today Tokens")
    }

    var body: some View {
        let innerH = max(180, panelHeight - 36)
        let terrainMaxRows = max(10, min(26, Int((innerH - 110) / 6)))
        let hasTokens = summary.lifetimeTokens > 0 || summary.todayTokens > 0 || summary.thirtyDayTokens > 0

        HStack(alignment: .top, spacing: 0) {
            // 左列：静态账本（鼠标悬停由详情牌接管，不随悬停替换数字）
            VStack(alignment: .leading, spacing: 0) {
                Text(defaultTodayLabel)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Night.ink3)
                    .lineLimit(1)
                    .frame(height: 18, alignment: .leading)

                Spacer().frame(height: 4)

                NightMetricText(
                    text: hasTokens ? formatTokens(summary.todayTokens) : "—",
                    size: 28,
                    unitSize: 17,
                    weight: .bold,
                    color: Night.ink
                )

                Spacer(minLength: 10)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L("30 天", "30 Days"))
                        .font(.system(size: 11))
                        .foregroundStyle(Night.ink3)
                    NightMetricText(
                        text: hasTokens ? formatTokens(summary.thirtyDayTokens) : "—",
                        size: 19,
                        unitSize: 12,
                        weight: .semibold
                    )
                }

                Spacer(minLength: 8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L("累计", "Lifetime"))
                        .font(.system(size: 11))
                        .foregroundStyle(Night.ink3)
                    NightMetricText(
                        text: hasTokens ? formatTokens(summary.lifetimeTokens) : "—",
                        size: 19,
                        unitSize: 12,
                        weight: .semibold
                    )
                }

                Spacer(minLength: 10)

                Rectangle().fill(Night.hair).frame(height: 1)
                Spacer().frame(height: 8)

                costSummaryLine(hasTokens: hasTokens)
                Spacer().frame(height: 2)
                Text(L("估算值 · 非账单", "Est. · Not billed"))
                    .font(.system(size: 10))
                    .foregroundStyle(Night.ink4)
                    .lineLimit(1)
            }
            .frame(width: 214, height: innerH, alignment: .leading)

            Spacer().frame(width: 26)

            // 右列：地形图 + 主力模型
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Night.ink3)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    NightWordSwitch(items: UsageChartMode.allCases, selection: $chartMode) { $0.label }
                }
                .frame(height: 22, alignment: .top)

                Spacer(minLength: 8)

                NightTerrainChart(
                    columns: columns,
                    maxRows: terrainMaxRows
                )

                Spacer().frame(height: 10)

                // 主力模型 · 30 天（色块 · 易读短名 · 份额条 · Tokens · 占比%）
                HStack(alignment: .top, spacing: 0) {
                    Text(L("主力模型 · 30 天", "Top Models · 30d"))
                        .font(.system(size: 11))
                        .foregroundStyle(Night.ink3)
                        .lineLimit(1)
                        .frame(width: 106, height: 15, alignment: .leading)

                    if summary.topModels.isEmpty {
                        Text(L("暂无本地模型明细", "No local model breakdown"))
                            .font(.system(size: 11))
                            .foregroundStyle(Night.ink4)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    } else {
                        let denom = max(Int64(1), summary.thirtyDayTokens)
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(summary.topModels.prefix(3)) { m in
                                let share = min(1, max(0, Double(m.tokens) / Double(denom)))
                                let pct = Int((share * 100).rounded())
                                let color = UsageNaming.agentColor(forModel: m.model, focus: focusAgent)
                                HStack(spacing: 8) {
                                    Rectangle()
                                        .fill(color)
                                        .frame(width: 4, height: 4)
                                    Text(PalUsageFormat.modelName(m.model))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(Night.ink2)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(width: 118, alignment: .leading)
                                    NightFlexBar(
                                        value: share,
                                        color: color,
                                        cellW: 2,
                                        gap: 2,
                                        height: 6,
                                        off: Night.tickOff
                                    )
                                    Text(formatTokens(m.tokens))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(Night.ink2)
                                        .lineLimit(1)
                                        .frame(width: 48, alignment: .trailing)
                                    Text("\(pct)%")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(Night.ink3)
                                        .lineLimit(1)
                                        .frame(width: 32, alignment: .trailing)
                                }
                                .frame(height: 15)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: innerH, alignment: .topLeading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .frame(height: panelHeight, alignment: .top)
        .nightPanel()
    }

    private func costSummaryLine(hasTokens: Bool) -> some View {
        let primaryCost = hasTokens ? PalUsageFormat.exactUSD(summary.todayCostUSD) : "—"
        let primaryTag = L("今日", "today")
        let thirtyCost = hasTokens ? PalUsageFormat.exactUSD(summary.thirtyDayCostUSD) : "—"
        let thirtyTag = L(" / 30 天", " / 30d")

        return (
            Text("≈ ").foregroundStyle(Night.ink3)
            + Text(primaryCost).foregroundStyle(Night.ink).fontWeight(.semibold)
            + Text(" \(primaryTag) · ").foregroundStyle(Night.ink3)
            + Text(thirtyCost).foregroundStyle(Night.ink).fontWeight(.semibold)
            + Text(thirtyTag).foregroundStyle(Night.ink3)
        )
        .font(.system(size: 11.5).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.82)
    }
}

// MARK: - 像素地形图（悬停状态完全局部在此视图内，通过 anchorPreference 上报详情牌）

private struct TerrainLayout {
    let count: Int
    let size: CGSize
    let colGap: CGFloat
    let colW: CGFloat
    let rowH: CGFloat
    let rowGap: CGFloat
    let maxRows: Int
    let scale: CGFloat

    var pitch: CGFloat { rowH + rowGap }
    var waterY: CGFloat { CGFloat(maxRows) * pitch }

    init(count: Int, size: CGSize, colGap: CGFloat = 2, rowH: CGFloat = 4, rowGap: CGFloat = 2, maxRows: Int, scale: CGFloat) {
        self.count = count
        self.size = size
        self.colGap = colGap
        self.rowH = rowH
        self.rowGap = rowGap
        self.maxRows = maxRows
        self.scale = max(1, scale)
        let n = max(1, count)
        self.colW = max(3, (size.width - CGFloat(n - 1) * colGap) / CGFloat(n))
    }

    func span(at index: Int) -> (x0: CGFloat, width: CGFloat)? {
        guard index >= 0, index < count, size.width > 0 else { return nil }
        let x0 = snap(CGFloat(index) * (colW + colGap), scale)
        let x1 = snap(CGFloat(index) * (colW + colGap) + colW, scale)
        return (x0, max(2, x1 - x0))
    }

    func columnRect(at index: Int, tokens: Int64, unit: Double) -> CGRect? {
        guard let sp = span(at: index) else { return nil }
        if tokens <= 0 {
            return CGRect(x: sp.x0, y: waterY - 2, width: sp.width, height: 2)
        }
        let n = max(1, min(maxRows, Int((Double(tokens) / unit).rounded())))
        let topY = waterY - CGFloat(n) * pitch + rowGap
        return CGRect(x: sp.x0, y: topY, width: sp.width, height: waterY - topY)
    }

    /// 左上原点坐标 -> 命中的列索引（列间缝隙归属最近的一列）。
    func hitIndex(at point: CGPoint) -> Int? {
        guard count > 0, size.width > 0, size.height > 0 else { return nil }
        guard point.x >= 0, point.x <= size.width, point.y >= 0, point.y <= size.height else { return nil }
        let step = colW + colGap
        guard step > 0 else { return nil }
        let raw = min(count - 1, max(0, Int(floor((point.x + colGap * 0.5) / step))))
        var best = raw
        var bestDist = CGFloat.greatestFiniteMagnitude
        for candidate in max(0, raw - 1)...min(count - 1, raw + 1) {
            if let s = span(at: candidate) {
                let mid = s.x0 + s.width * 0.5
                let d = abs(point.x - mid)
                if d < bestDist {
                    bestDist = d
                    best = candidate
                }
            }
        }
        return best
    }
}

private struct NightTerrainChart: View {
    let columns: [TerrainColumn]
    let maxRows: Int
    @Environment(\.displayScale) private var scale

    @State private var hoveredIndex: Int? = nil
    @State private var hoveredRect: CGRect? = nil

    private let rowH: CGFloat = 4
    private let rowGap: CGFloat = 2
    private var pitch: CGFloat { rowH + rowGap }
    private var totalHeight: CGFloat { CGFloat(maxRows) * pitch + 2 + 3 * pitch }

    private var activeDetail: HoverDetail? {
        guard let i = hoveredIndex, i >= 0, i < columns.count else { return nil }
        return columns[i].detail
    }

    var body: some View {
        let peak = max(Int64(1), columns.map(\.totalTokens).max() ?? 0)
        let unit = Double(peak) / Double(max(1, maxRows))

        Canvas(rendersAsynchronously: false) { gc, size in
            guard size.width > 0, size.height > 0, !columns.isEmpty else { return }
            let layout = TerrainLayout(count: columns.count, size: size, maxRows: maxRows, scale: scale)
            let hasHover = hoveredIndex != nil

            for (i, col) in columns.enumerated() {
                guard let sp = layout.span(at: i) else { continue }
                let isHovered = (hoveredIndex == i)
                let dimFactor: Double = (hasHover && !isHovered) ? 0.48 : 1.0

                if col.totalTokens <= 0 {
                    // 空列：今天或悬停列在水线上画一条清晰基线
                    if isHovered {
                        gc.fill(
                            Path(CGRect(x: sp.x0, y: layout.waterY - 2, width: sp.width, height: 2)),
                            with: .color(Color.white.opacity(0.85))
                        )
                    } else if col.isLatest {
                        gc.fill(
                            Path(CGRect(x: sp.x0, y: layout.waterY - 2, width: sp.width, height: 2)),
                            with: .color(Night.mint.opacity(0.75 * dimFactor))
                        )
                    }
                    continue
                }

                let n = max(1, min(maxRows, Int((Double(col.totalTokens) / unit).rounded())))
                var cells: [Color] = []
                cells.reserveCapacity(n)
                var acc: Int64 = 0
                let totalD = Double(col.totalTokens)
                for seg in col.segments where seg.tokens > 0 {
                    let upto = Int((Double(acc + seg.tokens) / totalD * Double(n)).rounded())
                    let have = cells.count
                    if upto > have {
                        for _ in have..<min(n, upto) {
                            cells.append(seg.agent.accent)
                        }
                    }
                    acc += seg.tokens
                }
                let fallbackColor = col.segments.first?.agent.accent ?? Night.mint
                while cells.count < n { cells.append(fallbackColor) }
                if col.isLatest && !cells.isEmpty {
                    cells[cells.count - 1] = Night.mint
                }

                for (k, c) in cells.enumerated() {
                    let y = layout.waterY - CGFloat(k + 1) * layout.pitch + rowGap
                    let r = CGRect(x: sp.x0, y: y, width: sp.width, height: rowH)
                    gc.fill(Path(r), with: .color(c.opacity(dimFactor)))
                    if isHovered {
                        gc.fill(Path(r), with: .color(Color.white.opacity(0.24)))
                    }
                }

                // 悬停列加 1 物理像素白描边，不发光不放大
                if isHovered, !cells.isEmpty {
                    let topY = layout.waterY - CGFloat(cells.count) * layout.pitch + rowGap
                    let px = 1 / layout.scale
                    let box = CGRect(x: sp.x0, y: topY, width: sp.width, height: layout.waterY - topY)
                        .insetBy(dx: px * 0.5, dy: px * 0.5)
                    gc.stroke(Path(box), with: .color(Color.white.opacity(0.88)), lineWidth: px)
                }

                // 水线下极淡倒影（最多 3 格）
                let reflCount = min(3, cells.count)
                let alphas: [Double] = [0.10, 0.06, 0.03]
                for k in 0..<reflCount {
                    let y = layout.waterY + 2 + CGFloat(k) * layout.pitch
                    gc.fill(
                        Path(CGRect(x: sp.x0, y: y, width: sp.width, height: rowH)),
                        with: .color(cells[k].opacity(alphas[k] * dimFactor))
                    )
                }
            }

            // 水线
            gc.fill(
                Path(CGRect(x: 0, y: layout.waterY, width: size.width, height: 1)),
                with: .color(Color.white.opacity(0.16))
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: totalHeight)
        .overlay {
            HoverTracker { point, size in
                guard let point else {
                    if hoveredIndex != nil { hoveredIndex = nil }
                    if hoveredRect != nil { hoveredRect = nil }
                    return
                }
                let layout = TerrainLayout(count: columns.count, size: size, maxRows: maxRows, scale: scale)
                let nextIdx = layout.hitIndex(at: point)
                let nextRect: CGRect? = nextIdx.flatMap { i in
                    guard i >= 0, i < columns.count else { return nil }
                    return layout.columnRect(at: i, tokens: columns[i].totalTokens, unit: unit)
                }
                if hoveredIndex != nextIdx || hoveredRect != nextRect {
                    hoveredIndex = nextIdx
                    hoveredRect = nextRect
                }
            }
        }
        .reportHoverDetailPlate(activeDetail, cellRect: hoveredRect)
        .onChange(of: columns) { _, _ in
            if hoveredIndex != nil { hoveredIndex = nil }
            if hoveredRect != nil { hoveredRect = nil }
        }
        .onDisappear {
            if hoveredIndex != nil { hoveredIndex = nil }
            if hoveredRect != nil { hoveredRect = nil }
        }
    }
}

// MARK: - 地形图数据构造器（每天 30 天 / 每周 26 周 / 近 30 天累计）

private enum TerrainBuilder {
    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let enMonthFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM"
        return f
    }()

    private static let enWeekdayFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE"
        return f
    }()

    private static let zhWeekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    private struct DayMetrics {
        var segments: [TerrainSegment]
        var total: Int64
        var cost: Double
        var input: Int64
        var output: Int64
        var cacheRead: Int64
        var cacheWrite: Int64
        var models: [ModelStat]
    }

    static func build(
        agents: [AgentKind],
        isAllScope: Bool,
        analytics: TokenAnalyticsStore,
        mode: UsageChartMode,
        isEnglish: Bool
    ) -> (columns: [TerrainColumn], subtitle: String) {
        // 堆叠顺序固定：Claude 在底，Codex 在中，Antigravity 在顶（视觉稳定）
        let orderedAgents: [AgentKind] = [.claude, .codex, .antigravity].filter { agents.contains($0) }
        var byAgentDay: [AgentKind: [String: DailyPoint]] = [:]
        var referenceDays: [String] = []

        for a in orderedAgents {
            let series = analytics.summary(for: a).dailySeries
            var map: [String: DailyPoint] = [:]
            for p in series { map[p.day] = p }
            byAgentDay[a] = map
            if series.count > referenceDays.count {
                referenceDays = series.map(\.day)
            }
        }

        if referenceDays.isEmpty {
            let cal = Calendar.current
            let today = cal.startOfDay(for: Date())
            referenceDays = (0..<182).reversed().compactMap { off in
                cal.date(byAdding: .day, value: -off, to: today).map { dayFmt.string(from: $0) }
            }
        }

        func dayMetrics(_ dayKey: String) -> DayMetrics {
            var segs: [TerrainSegment] = []
            var total: Int64 = 0
            var cost: Double = 0
            var input: Int64 = 0
            var output: Int64 = 0
            var cacheRead: Int64 = 0
            var cacheWrite: Int64 = 0
            var modelMap: [String: (tokens: Int64, cost: Double)] = [:]
            for a in orderedAgents {
                if let p = byAgentDay[a]?[dayKey] {
                    if p.tokens > 0 { segs.append(TerrainSegment(agent: a, tokens: p.tokens)) }
                    total += p.tokens
                    cost += p.costUSD
                    input += p.input
                    output += p.output
                    cacheRead += p.cacheRead
                    cacheWrite += p.cacheWrite
                    for m in p.models where m.tokens > 0 {
                        var cur = modelMap[m.model] ?? (0, 0)
                        cur.tokens += m.tokens
                        cur.cost += m.costUSD
                        modelMap[m.model] = cur
                    }
                }
            }
            let models = modelMap
                .map { ModelStat(model: $0.key, tokens: $0.value.tokens, costUSD: $0.value.cost) }
                .sorted { $0.tokens > $1.tokens }
            return DayMetrics(
                segments: segs,
                total: total,
                cost: cost,
                input: input,
                output: output,
                cacheRead: cacheRead,
                cacheWrite: cacheWrite,
                models: models
            )
        }

        switch mode {
        case .daily:
            let last30 = Array(referenceDays.suffix(30))
            let cols: [TerrainColumn] = last30.enumerated().map { idx, key in
                let m = dayMetrics(key)
                let d = PixelHeatmap.parseDay(key)
                let title = formatDayWithWeekday(d, fallback: key, isEnglish: isEnglish)
                let detail = HoverDetailBuilder.build(
                    title: title,
                    scope: nil,
                    totalTokens: m.total,
                    costUSD: m.cost,
                    note: nil,
                    isAllScope: isAllScope,
                    agentTokens: m.segments.map { ($0.agent, $0.tokens) },
                    models: m.models,
                    input: m.input,
                    output: m.output,
                    cacheRead: m.cacheRead,
                    cacheWrite: m.cacheWrite,
                    includeBreakdown: true,
                    isEnglish: isEnglish
                )
                return TerrainColumn(
                    id: key,
                    segments: m.segments,
                    totalTokens: m.total,
                    costUSD: m.cost,
                    isLatest: idx == last30.count - 1,
                    detail: detail
                )
            }
            return (cols, isEnglish ? "Last 30 days" : "最近 30 天")

        case .weekly:
            let lastDate = referenceDays.last.flatMap { PixelHeatmap.parseDay($0) } ?? Date()
            let lastW = PixelHeatmap.weekdayIndex(for: lastDate)
            let needed = PixelHeatmap.days(forWeeks: 26, lastWeekday: lastW)
            let slice = Array(referenceDays.suffix(needed))
            var cols: [TerrainColumn] = []
            var cursor = 0
            let totalWeeks = 26
            let weekScope = isEnglish ? "Week total" : "本周合计"
            for w in 0..<totalWeeks {
                let len = (w == totalWeeks - 1) ? (lastW + 1) : 7
                let end = min(slice.count, cursor + len)
                guard cursor < end else { break }
                let weekKeys = Array(slice[cursor..<end])
                cursor = end

                var perAgent: [AgentKind: Int64] = [:]
                var total: Int64 = 0
                var cost: Double = 0
                var wIn: Int64 = 0
                var wOut: Int64 = 0
                var wCacheR: Int64 = 0
                var wCacheW: Int64 = 0
                var modelMap: [String: (tokens: Int64, cost: Double)] = [:]
                for k in weekKeys {
                    let m = dayMetrics(k)
                    for s in m.segments { perAgent[s.agent, default: 0] += s.tokens }
                    total += m.total
                    cost += m.cost
                    wIn += m.input
                    wOut += m.output
                    wCacheR += m.cacheRead
                    wCacheW += m.cacheWrite
                    for mod in m.models where mod.tokens > 0 {
                        var cur = modelMap[mod.model] ?? (0, 0)
                        cur.tokens += mod.tokens
                        cur.cost += mod.costUSD
                        modelMap[mod.model] = cur
                    }
                }
                let segs = orderedAgents.compactMap { a -> TerrainSegment? in
                    let t = perAgent[a] ?? 0
                    return t > 0 ? TerrainSegment(agent: a, tokens: t) : nil
                }
                let models = modelMap
                    .map { ModelStat(model: $0.key, tokens: $0.value.tokens, costUSD: $0.value.cost) }
                let rangeLabel = formatWeekRange(
                    start: weekKeys.first.flatMap { PixelHeatmap.parseDay($0) },
                    end: weekKeys.last.flatMap { PixelHeatmap.parseDay($0) },
                    fallback: weekKeys.first ?? "",
                    isEnglish: isEnglish
                )
                let detail = HoverDetailBuilder.build(
                    title: rangeLabel,
                    scope: weekScope,
                    totalTokens: total,
                    costUSD: cost,
                    note: HoverDetailBuilder.weeklyAverageNote(totalTokens: total, days: weekKeys.count, isEnglish: isEnglish),
                    isAllScope: isAllScope,
                    agentTokens: segs.map { ($0.agent, $0.tokens) },
                    models: models,
                    input: wIn,
                    output: wOut,
                    cacheRead: wCacheR,
                    cacheWrite: wCacheW,
                    includeBreakdown: true,
                    isEnglish: isEnglish
                )
                cols.append(TerrainColumn(
                    id: "w-\(w)-\(weekKeys.first ?? "")",
                    segments: segs,
                    totalTokens: total,
                    costUSD: cost,
                    isLatest: w == totalWeeks - 1,
                    detail: detail
                ))
            }
            return (cols, isEnglish ? "Last 26 weeks" : "最近 26 周")

        case .cumulative:
            let last30 = Array(referenceDays.suffix(30))
            var runningByAgent: [AgentKind: Int64] = [:]
            var runningTotal: Int64 = 0
            var runningCost: Double = 0
            let cumScope = isEnglish ? "30d total" : "近 30 天累计"
            let cols: [TerrainColumn] = last30.enumerated().map { idx, key in
                let m = dayMetrics(key)
                for s in m.segments { runningByAgent[s.agent, default: 0] += s.tokens }
                runningTotal += m.total
                runningCost += m.cost
                let segs = orderedAgents.compactMap { a -> TerrainSegment? in
                    let t = runningByAgent[a] ?? 0
                    return t > 0 ? TerrainSegment(agent: a, tokens: t) : nil
                }
                let d = PixelHeatmap.parseDay(key)
                let shortD = formatShortDay(d, fallback: key, isEnglish: isEnglish)
                let thru = isEnglish ? "Through \(shortD)" : "截至 \(shortD)"
                let detail = HoverDetailBuilder.build(
                    title: thru,
                    scope: cumScope,
                    totalTokens: runningTotal,
                    costUSD: runningCost,
                    note: HoverDetailBuilder.cumulativeDayNote(dayTokens: m.total, dayCost: m.cost, isEnglish: isEnglish),
                    isAllScope: isAllScope,
                    agentTokens: segs.map { ($0.agent, $0.tokens) },
                    models: nil,
                    input: 0,
                    output: 0,
                    cacheRead: 0,
                    cacheWrite: 0,
                    includeBreakdown: false,
                    isEnglish: isEnglish
                )
                return TerrainColumn(
                    id: "cum-\(key)",
                    segments: segs,
                    totalTokens: runningTotal,
                    costUSD: runningCost,
                    isLatest: idx == last30.count - 1,
                    detail: detail
                )
            }
            return (cols, isEnglish ? "30d Cumulative" : "近 30 天累计")
        }
    }

    private static func formatShortDay(_ date: Date?, fallback: String, isEnglish: Bool) -> String {
        guard let date else { return fallback }
        let cal = Calendar.current
        let m = cal.component(.month, from: date)
        let d = cal.component(.day, from: date)
        if isEnglish {
            return "\(enMonthFmt.string(from: date)) \(d)"
        }
        return "\(m)月\(d)日"
    }

    private static func formatDayWithWeekday(_ date: Date?, fallback: String, isEnglish: Bool) -> String {
        guard let date else { return fallback }
        let base = formatShortDay(date, fallback: fallback, isEnglish: isEnglish)
        if isEnglish {
            return "\(base) \(enWeekdayFmt.string(from: date))"
        }
        let wd = Calendar.current.component(.weekday, from: date)
        let wdStr = zhWeekdays[max(0, min(6, wd - 1))]
        return "\(base) \(wdStr)"
    }

    private static func formatWeekRange(start: Date?, end: Date?, fallback: String, isEnglish: Bool) -> String {
        guard let start, let end else { return fallback }
        let cal = Calendar.current
        let sm = cal.component(.month, from: start), sd = cal.component(.day, from: start)
        let em = cal.component(.month, from: end), ed = cal.component(.day, from: end)
        if sm == em && sd == ed {
            return formatShortDay(start, fallback: fallback, isEnglish: isEnglish)
        }
        if isEnglish {
            if sm == em {
                return "\(enMonthFmt.string(from: start)) \(sd)–\(ed)"
            }
            return "\(enMonthFmt.string(from: start)) \(sd)–\(enMonthFmt.string(from: end)) \(ed)"
        } else {
            if sm == em {
                return "\(sm)月\(sd)日–\(ed)日"
            }
            return "\(sm)月\(sd)日–\(em)月\(ed)日"
        }
    }
}
