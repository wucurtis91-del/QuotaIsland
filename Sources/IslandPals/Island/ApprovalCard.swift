import AppKit
import SwiftUI

/// 岛上的批准卡片正文：看清楚要做什么，再决定允许本次 / 总是允许 / 拒绝（可附一句话）。
/// 版式只用岛本身的玻璃和墨色；颜色只有吉祥物自己的强调色（新增内容）和警示红（删除、高风险）。
struct ApprovalCardBody: View {
    let request: PendingRequest
    @ObservedObject var store: SessionStore

    @State private var denyNote = ""
    @FocusState private var noteFocused: Bool
    /// 这块正文实际拿到的宽度。岛的高度（IslandModel.replyHeight）用面板宽度减同样的边距来算，两边量的是同一个宽度。
    @State private var contentWidth = ApprovalMetrics.contentWidth(panelWidth: ApprovalMetrics.defaultPanelWidth)
    /// 面板此刻是不是键盘窗口（鼠标在卡片上）。全局快捷键没在接的键，只有面板拿着键盘才到得了这里。
    @State private var panelIsKey = false
    /// 全局快捷键现在接着哪几个键（见 ApprovalHotkeys）：接着的不用把鼠标移过来就能按。
    @ObservedObject private var hotkeys = ApprovalHotkeys.shared
    /// 放不下、要滚的命令 / 补丁已经滚到底：到底了底边就不再淡出。
    @State private var scrolledToEnd = false
    /// 这张卡出现的时刻（系统开机以来的秒数）。onAppear 每个请求都会重设（视图按 request.id 重建）。
    @State private var appearedAt = ProcessInfo.processInfo.systemUptime

    private static let scrollSpace = "approvalBlockScroll"

    private var d: ApprovalDetail { request.approval ?? ApprovalDetail() }
    private var risky: Bool { d.risk != nil }
    private var accent: Color { request.agent.accent }

    var body: some View {
        let m = ApprovalMetrics.layout(request, contentWidth: contentWidth)
        VStack(alignment: .leading, spacing: ApprovalMetrics.gap) {
            detailCard(m)

            if let risk = d.risk {
                HStack(spacing: 6) {
                    PixelIcon(rows: PixelGlyph.bang, px: 1, color: .white)
                        .frame(width: 11, height: 11)
                        .background(RoundedRectangle(cornerRadius: 2.5).fill(Pal.alert))
                    Text(L("高风险：", "High risk: ") + risk)
                        .font(Pal.label(11.5))
                        .foregroundStyle(Pal.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: ApprovalMetrics.riskH)
                .background(Capsule().fill(Pal.alert.opacity(0.22)))
                .overlay(Capsule().strokeBorder(Pal.alert.opacity(0.55), lineWidth: 0.6))
            }

            TextField(L("拒绝时附一句话告诉它怎么改（可选，写完按回车就拒绝并发给它）",
                        "Optional: type a note, then press Return to deny with it"),
                      text: $denyNote)
                .textFieldStyle(.plain)
                .font(Pal.label(11.5))
                .foregroundStyle(Pal.ink)
                .focused($noteFocused)
                .padding(.horizontal, 12)
                .frame(height: ApprovalMetrics.noteH)
                .background(Capsule().fill(Pal.well).overlay(Capsule().strokeBorder(Pal.line, lineWidth: 0.5)))
                .onSubmit {
                    // 没写字时回车什么都不做：拒绝要么写了话按回车，要么点「拒绝」。
                    let t = denyNote.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { submit(.deny(t)) }
                }

            buttons

            footer
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            if w > 100, abs(w - contentWidth) >= 0.5 { contentWidth = w }
        }
        .onAppear {
            appearedAt = ProcessInfo.processInfo.systemUptime
            panelIsKey = NSApp.keyWindow is IslandPanel
            ApprovalHotkeys.shared.attach(id: request.id, allowEnabled: !risky)
        }
        .onDisappear {
            ApprovalHotkeys.shared.detach(id: request.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: ApprovalHotkeys.fired)) { n in
            guard let id = n.userInfo?["id"] as? String, id == request.id,
                  let raw = n.userInfo?["action"] as? UInt32, let action = ApprovalHotkeys.Action(rawValue: raw) else { return }
            submitFromHotkey(action)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { n in
            if n.object is IslandPanel { panelIsKey = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { n in
            if n.object is IslandPanel { panelIsKey = false }
        }
    }

    // MARK: 详情

    private func detailCard(_ m: ApprovalBlockLayout) -> some View {
        VStack(alignment: .leading, spacing: ApprovalMetrics.rowGap) {
            if let h = m.descH, let desc = d.description {
                Text(desc)
                    .font(ApprovalMetrics.descFont)
                    .foregroundStyle(Pal.ink2)
                    .lineLimit(ApprovalMetrics.descMaxLines)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, minHeight: h, maxHeight: h, alignment: .topLeading)
            }
            content(m)
                .frame(maxWidth: .infinity, minHeight: m.blockH, maxHeight: m.blockH, alignment: .topLeading)
            if let h = m.placeH, let place = placeLine {
                Text(place)
                    .font(ApprovalMetrics.placeFont)
                    .foregroundStyle(Pal.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, minHeight: h, maxHeight: h, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .palCard(radius: 14, padding: ApprovalMetrics.cardPad)
    }

    private var placeLine: String? { ApprovalMetrics.placeLine(d) }

    @ViewBuilder private func content(_ m: ApprovalBlockLayout) -> some View {
        if d.oldText != nil || d.newText != nil {
            VStack(alignment: .leading, spacing: ApprovalMetrics.diffPathGap) {
                if let p = d.path { pathLine(p) }
                diffLines(old: d.oldText, new: d.newText)
            }
        } else if let patch = d.patch {
            codeBlock(m) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(ApprovalMetrics.patchLines(patch).enumerated()), id: \.offset) { _, line in
                        Text(line.isEmpty ? " " : line)
                            .font(ApprovalMetrics.mono)
                            .foregroundStyle(line.hasPrefix("+") ? accent : (line.hasPrefix("-") ? Pal.alert : Pal.ink2))
                            .lineLimit(1)
                    }
                }
            }
        } else if let cmd = d.command {
            codeBlock(m) {
                Text(cmd)
                    .font(ApprovalMetrics.mono)
                    .foregroundStyle(Pal.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if !d.apps.isEmpty {
            Text(ApprovalMetrics.appsLine(d.apps)).font(ApprovalMetrics.appsFont).foregroundStyle(Pal.ink)
                .lineLimit(ApprovalMetrics.shortMaxLines)
        } else if let url = d.url {
            Text(url).font(ApprovalMetrics.mono).foregroundStyle(Pal.ink)
                .lineLimit(ApprovalMetrics.shortMaxLines).textSelection(.enabled)
        } else if let p = d.path {
            pathLine(p)
        } else if let args = d.args {
            Text(args).font(ApprovalMetrics.mono).foregroundStyle(Pal.ink2)
                .lineLimit(ApprovalMetrics.shortMaxLines).textSelection(.enabled)
        } else {
            Text(request.prompt).font(ApprovalMetrics.mono).foregroundStyle(Pal.ink)
                .lineLimit(ApprovalMetrics.shortMaxLines)
        }
    }

    private func pathLine(_ p: String) -> some View {
        Text(Approvals.shortPath(p))
            .font(ApprovalMetrics.pathFont)
            .foregroundStyle(Pal.ink)
            .lineLimit(1)
            .truncationMode(.head)
    }

    @ViewBuilder private func diffLines(old: String?, new: String?) -> some View {
        let olds = ApprovalMetrics.firstLines(old, ApprovalMetrics.diffOldMax)
        let news = ApprovalMetrics.firstLines(new, ApprovalMetrics.diffNewMax)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(olds.enumerated()), id: \.offset) { _, l in
                Text("− " + l).font(ApprovalMetrics.mono).foregroundStyle(Pal.alert.opacity(0.95)).lineLimit(1)
            }
            ForEach(Array(news.enumerated()), id: \.offset) { _, l in
                Text("+ " + l).font(ApprovalMetrics.mono).foregroundStyle(accent).lineLimit(1)
            }
        }
    }

    /// 命令 / 补丁：放得下就原样摆；放不下才进滚动区，滚动条出现时闪一下，没滚到底时底边淡出，看得出下面还有。
    @ViewBuilder private func codeBlock<C: View>(_ m: ApprovalBlockLayout, @ViewBuilder _ inner: () -> C) -> some View {
        if m.overflows {
            let frameH = m.blockH
            let fade = min(0.4, 18 / max(1, frameH))
            let space = Self.scrollSpace
            ScrollView(.vertical) {
                inner()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: Bool.self) { proxy in
                        proxy.frame(in: .named(space)).maxY <= frameH + 1
                    } action: { atEnd in
                        scrolledToEnd = atEnd
                    }
            }
            .coordinateSpace(.named(space))
            .scrollIndicators(.visible)
            .scrollIndicatorsFlash(onAppear: true)
            .mask {
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: scrolledToEnd ? 1 : 1 - fade),
                    .init(color: .black.opacity(scrolledToEnd ? 1 : 0.12), location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
        } else {
            inner().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 按钮

    private var buttons: some View {
        PalGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                if request.hostOnly {
                    // Claude 不认钩子对这种请求的「允许」：主按钮带你去它自己的框里点
                    choiceButton(L("去 \(request.agent.displayName) 里批准", "Approve in \(request.agent.displayName)"),
                                 emphasized: true, shortcut: "⌥⌘↩", shortcutLive: live(.allow)) {
                        if !keyboardSubmitBlocked { store.approveInHost(id: request.id) }
                    }
                    .keyboardShortcut(KeyboardShortcut(.return, modifiers: [.command, .option]))
                } else {
                    choiceButton(L("允许本次", "Allow Once"), emphasized: !risky, shortcut: risky ? nil : "⌥⌘↩",
                                 shortcutLive: live(.allow)) { submit(.allowOnce) }
                        .keyboardShortcut(risky ? nil : KeyboardShortcut(.return, modifiers: [.command, .option]))
                }
                if request.alwaysAllowLabel != nil {
                    choiceButton(L("总是允许", "Always Allow"), emphasized: false) { submit(.allowAlways) }
                }
                choiceButton(L("拒绝", "Deny"), emphasized: risky, shortcut: "⌥⌘−", shortcutLive: live(.deny)) {
                    let t = denyNote.trimmingCharacters(in: .whitespacesAndNewlines)
                    submit(.deny(t.isEmpty ? nil : t))
                }
                // ⌥⌘− 拒绝。不用 ⌘⌫：真按 ⌫ 时 AppKit 给的字符是 U+007F，SwiftUI 的 .delete（U+0008）对不上，按了没反应；
                // ⌘⌫ 在备注框里还是「删到行首」。⌥⌘− 不是编辑快捷键，写备注时也能直接按，拒绝时带上写的话。
                // 带 ⌥ 的原因见 ApprovalHotkeys：⌥⌘↩ / ⌥⌘− 会抢走别的应用的「发送」和「缩小」。
                .keyboardShortcut(KeyboardShortcut("-", modifiers: [.command, .option]))
            }
        }
    }

    /// 所有提交都带上这张卡的 id：卡片已经换成排队的下一张时，store 不会把这次点击算到下一张头上。
    private func submit(_ choice: SessionStore.ApprovalChoice) {
        if keyboardSubmitBlocked { return }
        store.submitApproval(choice, for: request.id)
    }

    /// 全局快捷键按下。按的时候你可能没在看卡片，所以卡片出来不久的按键不算数：
    /// 拒绝要满 0.4 秒；允许要满 0.8 秒，前一张是在别处处理掉、自己换成这一张的，要满 2 秒，
    /// 免得你给前一张按的 ⌥⌘↩ 把这张还没看过的允许掉。按住不放的连发在 ApprovalHotkeys 里已经滤掉了。
    private func submitFromHotkey(_ action: ApprovalHotkeys.Action) {
        let age = ProcessInfo.processInfo.systemUptime - appearedAt
        switch action {
        case .allow:
            guard !risky, age >= (store.arrivedUnseen(request.id) ? 2.0 : 0.8) else { return }
            if request.hostOnly {
                store.approveInHost(id: request.id)
            } else {
                store.submitApproval(.allowOnce, for: request.id)
            }
        case .deny:
            guard age >= 0.4 else { return }
            let t = denyNote.trimmingCharacters(in: .whitespacesAndNewlines)
            store.submitApproval(.deny(t.isEmpty ? nil : t), for: request.id)        default:
            break   // ⌥⌘1~4 只给提问卡片用
        }
    }

    /// 键盘触发的提交（⌥⌘↩ / ⌥⌘− / 备注框回车）不算数的情况：按住不放的连发，或卡片出来还不到 0.4 秒。
    /// 免得按住 ⌥⌘↩ 一路把后面排队的卡片全允许掉，或给上一张按的键落到刚换上来的这张。鼠标点击不受影响。
    private var keyboardSubmitBlocked: Bool {
        guard let e = NSApp.currentEvent, e.type == .keyDown else { return false }
        if e.isARepeat { return true }
        return ProcessInfo.processInfo.systemUptime - appearedAt < 0.4
    }

    /// shortcut：按钮上一直标着快捷键，让人知道能按。现在按得到就亮；按不到（前台是 VS Code、Xcode 这类自己用 ⌥⌘↩ 的应用，
    /// 或者当前键盘布局里找不到「-」）就暗一些，页脚说「鼠标移到卡片上就能用快捷键」。
    /// 提示里的「−」是减号键（U+2212 只为显示清楚）。
    private func choiceButton(_ title: String, emphasized: Bool, shortcut: String? = nil, shortcutLive: Bool = true,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(emphasized ? Pal.title(12.5) : Pal.label(12.5))
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11, weight: .regular))
                        .opacity(shortcutLive ? 0.72 : 0.38)
                        .animation(.easeOut(duration: 0.15), value: shortcutLive)
                }
            }
                .foregroundStyle(emphasized ? Pal.ink : Pal.ink2)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: ApprovalMetrics.buttonH)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(PalControlGlass(shape: Capsule(), selected: emphasized))
    }

    /// 现在按这个键能不能到这张卡：全局快捷键在接，或者面板正拿着键盘（鼠标在卡片上）。
    private func live(_ a: ApprovalHotkeys.Action) -> Bool { panelIsKey || hotkeys.live.contains(a) }

    /// 卡片上标着的快捷键有按不到的时候才出现。
    private var shortcutHint: String? {
        let missing = (!risky && !live(.allow)) || !live(.deny)
        return missing ? L("鼠标移到卡片上就能用快捷键", "Hover the card to use shortcuts") : nil
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let label = request.alwaysAllowLabel {
                Text(L("总是允许：", "Always: ") + label)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if request.hostOnly {
                Text(L("这类授权 \(request.agent.displayName) 只认它自己窗口里的点击，岛上只能拒绝",
                       "\(request.agent.displayName) only takes this grant in its own window; you can deny here"))
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if request.agent == .codex {
                Text(L("Codex 的钩子只支持允许本次或拒绝", "Codex hooks support Allow Once or Deny only"))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if let hint = shortcutHint {
                Text(hint)
                    .lineLimit(1)
                    .fixedSize()
            }
            if store.queuedRequestCount > 0 {
                Text(L("还有 \(store.queuedRequestCount) 个在等", "\(store.queuedRequestCount) more waiting"))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(Pal.micro())
        .foregroundStyle(Pal.ink3)
        .frame(height: ApprovalMetrics.footerH)
        // 面板四角是 30pt 的圆角：页脚贴着 panelPad 放会挤到弧线上。左右多缩 4（和额度页脚一样是 panelPad + 4），底下多留一点。
        .padding(.horizontal, ApprovalMetrics.footerInset)
        .padding(.bottom, ApprovalMetrics.footerBottom)
    }
}

/// 批准卡片里每一块的高度。视图按它定 frame，岛按它算面板高度；两边用同一个宽度量，所以对得上。
struct ApprovalBlockLayout: Equatable {
    /// 说明那一行（最多两行）；nil 表示没有说明。
    var descH: CGFloat?
    /// 主体（命令、改动、网址……）占的高度。
    var blockH: CGFloat
    /// 主体内容本身的高度；比 blockH 高就要在里面滚。
    var blockContentH: CGFloat
    /// 「在 某目录 · 共 N 处改动」那一行；nil 表示没有。
    var placeH: CGFloat?
    /// 详情卡片总高（含内边距）。
    var cardH: CGFloat
    /// 整个正文（不含卡片顶上那行头像和标题）的高度。
    var bodyH: CGFloat

    var overflows: Bool { blockContentH > blockH + 0.5 }
}

/// 批准卡片的尺寸：视图和岛的高度计算共用这一份，免得内容被裁掉或留空。
/// 字高按真实排版量（NSAttributedString 和 SwiftUI Text 用同一款字、同一个宽度，折行结果一致），不再按字数估。
enum ApprovalMetrics {
    // 视图用的字。下面的 *NS 是 AppKit 里的同一款，只用来量高度；改一个就要改另一个。
    static let mono = Font.system(size: 11.5, design: .monospaced)
    static let pathFont = Font.system(size: 11, weight: .medium, design: .monospaced)
    static let descFont = Pal.label(11.5)
    static let placeFont = Pal.micro()
    /// 「使用软件」授权里的软件名：系统字，比说明大一号。
    static let appsFont = Pal.title(13)
    static var monoNS: NSFont { .monospacedSystemFont(ofSize: 11.5, weight: .regular) }
    static var pathNS: NSFont { .monospacedSystemFont(ofSize: 11, weight: .medium) }
    static var descNS: NSFont { .systemFont(ofSize: 11.5, weight: .medium) }
    static var placeNS: NSFont { .systemFont(ofSize: 10, weight: .regular) }
    static var appsNS: NSFont { .systemFont(ofSize: 13, weight: .semibold) }

    static let gap: CGFloat = 8
    /// 详情卡片里各行之间的距离。
    static let rowGap: CGFloat = 6
    /// 改动卡片里文件路径和改动行之间的距离。
    static let diffPathGap: CGFloat = 2
    static let cardPad: CGFloat = 10
    static let riskH: CGFloat = 26
    static let noteH: CGFloat = 28
    static let buttonH: CGFloat = 32
    static let footerH: CGFloat = 14
    /// 页脚比按钮多缩进的左右距离、底下多留的距离（避开面板圆角）。
    static let footerInset: CGFloat = 4
    static let footerBottom: CGFloat = 4
    /// 命令 / 补丁最多直接显示几行，再多就在里面滚。
    static let commandMax = 7
    static let descMaxLines = 2
    /// 网址、参数、兜底文字最多几行。
    static let shortMaxLines = 3
    static let diffOldMax = 3
    static let diffNewMax = 4
    static let patchMaxLines = 80
    /// 还没量到实际宽度时按这个面板宽度算（角落和系统岛并排时的回复面板宽度）。
    static let defaultPanelWidth: CGFloat = 442

    /// 回复面板宽度 → 正文宽度（QuickReplyView 四周 Pal.panelPad 的内边距）。
    static func contentWidth(panelWidth: CGFloat) -> CGFloat { panelWidth - 2 * Pal.panelPad }
    /// 正文宽度 → 详情卡片里文字的宽度。
    static func textWidth(contentWidth: CGFloat) -> CGFloat { max(40, contentWidth - 2 * cardPad) }

    /// 按给定宽度折行后的高度。只用 usesLineFragmentOrigin：和 SwiftUI Text 的行高一致（再加 usesFontLeading 每行会少 1pt）。
    static func textHeight(_ s: String, _ font: NSFont, width: CGFloat) -> CGFloat {
        let r = NSAttributedString(string: s, attributes: [.font: font])
            .boundingRect(with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin])
        return ceil(r.height)
    }

    static func lineHeight(_ font: NSFont) -> CGFloat { textHeight("X", font, width: 1000) }

    static func firstLines(_ s: String?, _ n: Int) -> [String] {
        guard let s, !s.isEmpty else { return [] }
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out = Array(lines.prefix(n))
        if lines.count > n, var last = out.popLast() { last += "  …"; out.append(last) }
        return out
    }

    static func patchLines(_ s: String) -> [String] {
        s.split(separator: "\n", omittingEmptySubsequences: false).prefix(patchMaxLines).map(String.init)
    }

    static func appsLine(_ apps: [String]) -> String { apps.joined(separator: L("、", ", ")) }

    static func placeLine(_ d: ApprovalDetail) -> String? {
        var parts: [String] = []
        if let cwd = d.cwd { parts.append(L("在 ", "in ") + Approvals.shortPath(cwd)) }
        if let n = d.editCount, n > 1 { parts.append(L("共 \(n) 处改动，只显示第一处", "\(n) edits, showing the first")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 正文（不含卡片顶上那行头像和标题）的高度。contentWidth 是正文实际宽度，见 contentWidth(panelWidth:)。
    static func bodyHeight(_ req: PendingRequest, contentWidth: CGFloat) -> CGFloat {
        layout(req, contentWidth: contentWidth).bodyH
    }

    private struct CacheKey: Equatable {
        let id: String
        let width: CGFloat
        let prompt: String
        let approval: ApprovalDetail?
    }
    /// 岛每次算布局、视图每次重画都会问一次高度：同一张卡、同一个宽度只量一回。
    /// 留两条：视图量到的宽度和岛按面板算的宽度在小数上可能差一点，免得两边来回把对方挤掉。只在主线程用。
    private static var cache: [(key: CacheKey, value: ApprovalBlockLayout)] = []

    static func layout(_ req: PendingRequest, contentWidth: CGFloat) -> ApprovalBlockLayout {
        let key = CacheKey(id: req.id, width: contentWidth, prompt: req.prompt, approval: req.approval)
        if let hit = cache.first(where: { $0.key == key }) { return hit.value }
        let value = measure(req, contentWidth: contentWidth)
        cache = Array(([(key: key, value: value)] + cache).prefix(2))
        return value
    }

    private static func measure(_ req: PendingRequest, contentWidth: CGFloat) -> ApprovalBlockLayout {
        let d = req.approval ?? ApprovalDetail()
        let w = textWidth(contentWidth: contentWidth)
        let mono = monoNS
        let monoLine = lineHeight(mono)

        var descH: CGFloat? = nil
        if let desc = d.description {
            let full = max(lineHeight(descNS), textHeight(desc, descNS, width: w))
            descH = min(full, CGFloat(descMaxLines) * lineHeight(descNS))
        }

        var block: CGFloat
        var content: CGFloat
        if d.oldText != nil || d.newText != nil {
            let n = firstLines(d.oldText, diffOldMax).count + firstLines(d.newText, diffNewMax).count
            var h = CGFloat(n) * monoLine
            if d.path != nil { h += lineHeight(pathNS) + (n > 0 ? diffPathGap : 0) }
            block = h; content = h
        } else if let p = d.patch {
            let n = max(1, patchLines(p).count)
            content = CGFloat(n) * monoLine
            block = CGFloat(min(n, commandMax)) * monoLine
        } else if let c = d.command {
            content = max(monoLine, textHeight(c, mono, width: w))
            block = min(content, CGFloat(commandMax) * monoLine)
        } else if !d.apps.isEmpty {
            let line = lineHeight(appsNS)
            block = min(max(line, textHeight(appsLine(d.apps), appsNS, width: w)), CGFloat(shortMaxLines) * line); content = block
        } else if let u = d.url {
            block = min(max(monoLine, textHeight(u, mono, width: w)), CGFloat(shortMaxLines) * monoLine); content = block
        } else if d.path != nil {
            block = lineHeight(pathNS); content = block
        } else if let a = d.args {
            block = min(max(monoLine, textHeight(a, mono, width: w)), CGFloat(shortMaxLines) * monoLine); content = block
        } else {
            block = min(max(monoLine, textHeight(req.prompt, mono, width: w)), CGFloat(shortMaxLines) * monoLine); content = block
        }

        let placeH: CGFloat? = placeLine(d) == nil ? nil : lineHeight(placeNS)

        let rows = [descH, block, placeH].compactMap { $0 }
        let card = cardPad * 2 + rows.reduce(0, +) + CGFloat(max(0, rows.count - 1)) * rowGap

        var h = card
        if d.risk != nil { h += gap + riskH }
        h += gap + noteH
        h += gap + buttonH
        h += gap + footerH + footerBottom
        return ApprovalBlockLayout(descH: descH, blockH: block, blockContentH: content, placeH: placeH,
                                   cardH: card, bodyH: h)
    }
}
