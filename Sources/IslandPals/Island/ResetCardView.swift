import SwiftUI

extension PixelGlyph {
    /// 一张票：左边是撕口，右边的票面上镂空一个向上的箭头（额度回升）。
    static let resetCard = [
        "XXXXXXXXXXXXX",
        "XXXX.XXXXXXXX",
        "XXXXXXXX.XXXX",
        "XXXX.XX...XXX",
        ".XXXXX.....X.",
        "XXXX.XXX.XXXX",
        "XXXXXXXX.XXXX",
        "XXXX.XXXXXXXX",
        "XXXXXXXXXXXXX",
    ]
}

/// 重置卡的文字。和界面分开，方便单独测。
struct ResetCardText {
    let agent: AgentKind
    let card: ResetCard?
    let use: ResetCardUse?
    var busy = false
    var now = Date()

    private var isPage: Bool { ResetCardRoute.of(agent) != .direct }
    var canUse: Bool { !busy && (isPage || (card?.count ?? 0) > 0) }

    var button: String {
        if busy { return L("使用中…", "Using…") }
        if isPage { return L("去使用", "Open page") }
        switch card?.count {
        case nil: return L("查不到", "Unknown")
        case 0: return L("没有卡", "None left")
        default: return L("立即使用", "Use now")
        }
    }

    var status: String { result ?? stock }

    private var stock: String {
        if isPage {
            return L("在官方页面点 Reset for free，要你本人点", "Click “Reset for free” on the official page yourself")
        }
        guard let card else {
            return L("还没从 \(agent.displayName) 查到", "Not reported by \(agent.displayName) yet")
        }
        guard card.count > 0 else { return L("现在没有可用的卡，有了会显示在这里", "No resets available right now") }
        let count = L("\(card.count) 张可用", card.count == 1 ? "1 available" : "\(card.count) available")
        guard let end = card.expiresAt else { return count }
        return count + L(" · \(Self.time(end)) 到期", " · expires \(Self.time(end))")
    }

    /// 最近一天内用过的结果。没成的那几种，等卡和额度有新消息后不再有意义，只留一小时。
    private var result: String? {
        guard let use, !busy else { return nil }
        let age = now.timeIntervalSince(use.at)
        let when = Self.time(use.at)
        switch use.outcome {
        case .reset where age < 86400:
            return use.automatic ? L("\(when) 额度用完，已自动用掉 1 张", "Used automatically at \(when)")
                                 : L("\(when) 已用掉 1 张", "Used at \(when)")
        case .openedPage where use.automatic && age < 86400:
            return L("\(when) 额度用完，已打开页面等你点", "Page opened at \(when), waiting for your click")
        case .unconfirmed where age < 3600:
            return L("没收到确认，先看额度有没有回满", "Not confirmed. Check whether your quota refilled")
        case .failed where age < 3600:
            return L("没用成，卡还在，稍后再试", "Didn't go through. Your reset is untouched")
        case .nothingToReset where age < 3600:
            return L("现在没有能重置的额度，卡还在", "Nothing to reset. Your reset is untouched")
        default:
            return nil
        }
    }

    var autoTitle: String {
        isPage ? L("用完时自动打开页面", "Open page when quota runs out")
               : L("用完时自动使用", "Use automatically when quota runs out")
    }

    var autoDetail: String {
        isPage ? L("每周额度到 0% 时在浏览器打开，只开一次", "Opens in your browser at 0% weekly, once")
               : L("每周额度到 0% 时用掉 1 张，只用一次", "Uses one at 0% weekly, once")
    }

    var autoHelp: String {
        let common = L("只看每周总额度，5 小时和单个模型（比如 Fable）的额度用完不算。离自动重置不到 1 小时也不会动。触发一次后开关自动关上。",
                       "Watches the overall weekly quota only, not 5-hour or per-model limits. Skips when a normal reset is under an hour away. Turns itself off after one use.")
        guard isPage else { return common }
        return L("Claude 只让本人在官方页面使用重置，没有给其他软件用的接口，所以最后一下要你自己点。",
                 "Claude only lets you use a reset yourself on its own page, so the last click is yours.") + "\n" + common
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.month(.defaultDigits).day().hour(.twoDigits(amPM: .omitted)).minute())
    }
}

/// 用量页里的「重置卡」：上面一行看有几张、直接用掉，下面一行开关管「用完时自动用一次」。
struct ResetCardView: View {
    let agent: AgentKind
    let quotas: [AgentQuota]
    @ObservedObject var monitor = MonitorHub.shared
    @ObservedObject var center = ResetCardCenter.shared
    @State private var confirming = false

    /// 总账窗口还剩多少（没有就不提）。
    private var remaining: Int? {
        let names = ["weekly", "30d"].map { QuotaNaming.displayName(windowKey: $0, group: nil) }
        return quotas.first { $0.agent == agent && !$0.isAwaitingRefresh && names.contains($0.window) }
            .map { Int($0.remainingPercent.rounded()) }
    }

    var body: some View {
        let text = ResetCardText(agent: agent, card: monitor.resetCards[agent], use: center.lastUse[agent],
                                 busy: center.busy.contains(agent))
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PixelIcon(rows: PixelGlyph.resetCard, px: 1.5, color: text.canUse ? agent.accent : Pal.ink3)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("重置卡", "Limit reset")).font(Pal.title(12)).foregroundStyle(Pal.ink)
                    Text(confirming ? confirmText : text.status)
                        .font(Pal.micro(10.5).monospacedDigit())
                        .foregroundStyle(confirming ? Color.orange : Pal.ink2)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Button { tap() } label: {
                    HStack(spacing: 4) {
                        Text(confirming ? L("确定用掉", "Confirm") : text.button)
                        if ResetCardRoute.of(agent) != .direct {
                            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                        }
                    }
                    .font(Pal.label(11.5))
                    .foregroundStyle(text.canUse ? Pal.ink : Pal.ink3)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .modifier(PalControlGlass(shape: Capsule(), selected: confirming))
                .disabled(!text.canUse)
            }
            .padding(.horizontal, Pal.cardPad)
            .padding(.vertical, 9)

            PalHairline()

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text.autoTitle).font(Pal.label()).foregroundStyle(Pal.ink)
                    Text(text.autoDetail).font(Pal.micro(10.5)).foregroundStyle(Pal.ink2)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(get: { center.armed.contains(agent) }, set: { on in
                    center.setArmed(on, for: agent)
                    if on { MonitorModule.refreshNow() }
                }))
                .labelsHidden()
                .toggleStyle(NightMintToggleStyle())
                .accessibilityLabel(text.autoTitle)
            }
            .padding(.horizontal, Pal.cardPad)
            .padding(.vertical, 8)
            .help(text.autoHelp)
        }
        .palCard(padding: 0)
        .task(id: confirming) {
            guard confirming else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { confirming = false }
        }
    }

    private var confirmText: String {
        L("每周还剩 \(remaining ?? 0)%，用了不能撤回", "\(remaining ?? 0)% still left. This can't be undone")
    }

    /// 额度已经用完时一下就用；还有剩就先问一次，免得误点浪费。打开页面不花卡，不用问。
    private func tap() {
        if ResetCardRoute.of(agent) == .direct, !confirming, (remaining ?? 0) > 0 {
            confirming = true
            return
        }
        confirming = false
        center.use(agent)
    }
}
