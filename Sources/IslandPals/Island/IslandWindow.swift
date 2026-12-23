import AppKit
import SwiftUI
import Combine
import os

private let islandDragLog = Logger(subsystem: "IslandPals", category: "dragout")

/// 透明、跨所有桌面与全屏空间的浮层面板。
final class IslandPanel: NSPanel {
    var allowKey = false
    override var canBecomeKey: Bool { allowKey }
    override var canBecomeMain: Bool { false }
}

final class IslandWindowController: IslandMascotHost, DragOutHost {
    let store: SessionStore
    let model: IslandModel
    private let panel: IslandPanel
    private let host: NSHostingView<IslandView>
    let system = SystemIslandBridge()
    // 系统胶囊不动时桥接层不会再回调。保留全局坐标，换屏时重新判断是否同屏。
    private var systemFrameCG: CGRect?
    /// 每块屏幕最左边那个菜单栏图标（全局坐标）。换屏时同样要重新挑。
    private var iconFramesCG: [CGRect] = []
    private let gap = MenuBarGap()
    private var escapeDirector: EscapeDirector?
    /// 用户亲手拖到屏幕上的吉祥物（从任务行，或者直接从岛上）。
    private var dragOut: DragOutDirector?
    /// 在任务行的吉祥物小格上按下了（还没松手）：拖动超过 4pt 就拖出来，没拖就当点了这一行（跳回会话）。
    private var tilePress: (key: String, start: CGPoint, dragging: Bool)?
    /// 在岛上那只（收起态 / 展开面板顶栏）身上按下了：没拖就是摸一下，拖动超过 4pt 就把它拎出岛。
    private var pettingDownAgent: AgentKind?
    /// 按下的位置：start 是全局坐标（量拖了多远），local 是面板内坐标（认是哪一只）。
    private var pettingDownAt: (start: CGPoint, local: CGPoint)?
    /// 岛上那只已经被拎出去、鼠标还没松：这期间的拖动和松手都归拖出管，不展开面板。
    private var islandDragging = false
    /// 是从岛上（不是任务行）拎出去的那几只：面板开着时回任务上方它原来站的地方，而不是任务行的小格。
    private var islandOriginKeys: Set<String> = []
    /// 拿着吉祥物靠近岛时自动展开面板（见 updateCarrySpring）。
    private var springWork: DispatchWorkItem?
    /// 这次拿着时指针离开过岛：刚从岛上拎起来指针本来就在岛上，不算「靠近」。
    private var springArmed = false
    /// 面板是被「拿着靠近」打开的：拿着离开就收回去。
    private var springOpened = false
    private var petClickTimes: [AgentKind: [Double]] = [:]
    /// 岛上连击反应：轮到第几种、这一段演到什么时候、演的时候又点满一轮没有
    private var comboTurn: [AgentKind: Int] = [:]
    private var comboUntil: [AgentKind: Double] = [:]
    private var comboQueued: Set<AgentKind> = []
    private var lastUserAppClickAt: Double = -Double.infinity
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var hoverWork: DispatchWorkItem?
    private var hoverWorkOnMascot = false
    private var leaveWork: DispatchWorkItem?
    private var suppressHoverExpandUntil: Double = -Double.infinity
    private var petSuppressWork: DispatchWorkItem?
    private var demoOutingWork: DispatchWorkItem?
    private var bag = Set<AnyCancellable>()
    private var scrollMonitor: Any?
    private var localScrollMonitor: Any?
    private var swipeAcc = CGSize.zero
    private var swipeLast = Date.distantPast
    private var swipeFired = false
    private var lastToggle = Date.distantPast
    private var hideNowUntil = Date.distantPast
    private var wasActive = false
    private var hidePanelWork: DispatchWorkItem?
    private var presentPanelWork: DispatchWorkItem?
    private var lastPointerCheck = Date.distantPast
    /// 面板为什么拿着键盘：鼠标移进批准卡片（.hover）还是在面板里点过（.click）。
    private enum KeyReason { case none, hover, click }
    private var keyReason: KeyReason = .none
    /// 鼠标在这张批准卡片（request id）出现之后到过卡片外面：之后再移进来才算「要用这张卡」。
    /// 卡片弹出来正好压在停着的鼠标下面时还没「上膛」，手一抖也不会拿键盘。
    private var hoverArmedFor: String?
    /// 鼠标进卡片后的停留检查：停够时间、移动够距离才拿键盘。
    private var hoverDwellWork: DispatchWorkItem?
    private var hoverEnteredAt: CFTimeInterval = 0
    private var hoverLastPoint: CGPoint?
    private var hoverTravel: CGFloat = 0
    private static let hoverDwell: CFTimeInterval = 0.28
    private static let hoverMinTravel: CGFloat = 4

    private var ourIslandActive: Bool {
        !store.visibleSessions.isEmpty || store.quietCompletions > 0 || store.displayedBurst != nil || store.pendingRequest != nil
    }
    private var shouldShowPanel: Bool { ourIslandActive || model.peek || model.pinned || store.jumpNotice != nil }
    /// 只有弹窗可交互 AND 鼠标此刻真的落在可见卡片矩形内时，才关闭鼠标穿透；
    /// 鼠标在卡片外的任何地方，透明大窗口 100% 穿透，绝不挡住桌面和其他应用的点击！
    private var panelCanAcceptClicks: Bool {
        model.peek || model.pinned || store.pendingRequest != nil || store.displayedBurst != nil
    }

    private func updateMousePassthrough(local: CGPoint? = nil) {
        let p = local ?? mouseLocal()
        let current = model.layout(store: store, monitor: MonitorHub.shared)
        var insideCard = false
        if panelCanAcceptClicks && current.mode != .hidden {
            if current.rect.insetBy(dx: -4, dy: -4).contains(p) {
                insideCard = true
            } else if let b = current.bubble, b.insetBy(dx: -4, dy: -4).contains(p) {
                insideCard = true
            }
        }
        if !insideCard && current.mode != .hidden && pettableMascot(at: p, layout: current) != nil {
            insideCard = true
        }
        let wantIgnore = !insideCard
        if panel.ignoresMouseEvents != wantIgnore {
            panel.ignoresMouseEvents = wantIgnore
        }
        let cardShown = current.mode == .reply && store.pendingRequest?.kind == .permission
        syncApprovalKey(cardShown: cardShown, pointerInCard: cardShown && current.rect.contains(p),
                        pointerMoved: local != nil, at: p)
    }

    /// 批准卡片的键盘：鼠标移进卡片才让面板拿键盘（好在拒绝备注框里打字），移出去就还给原来在用的应用，
    /// 免得你回去打字时按键被卡片吞掉。⌥⌘↩ / ⌥⌘− 不靠这个：卡片在岛上时它们是全局快捷键（ApprovalHotkeys），
    /// 只有全局快捷键注册不上时才要靠面板拿键盘。非激活面板拿键盘不会把 App 切到前台。
    /// 要看得出是有意来用这张卡才拿：这张卡出现后鼠标先到过外面（上膛），再移进来、停够约 0.28 秒、
    /// 一共移动了至少 4pt。卡片弹出来压在停着的鼠标下面、手一抖，都不会拿，你在别的应用里打的字不会落到卡片上。
    /// 在面板里点一下还是马上拿（AppKit 自己处理）。只管批准卡片；提问面板还是点了输入框才拿键盘、收起时交还。
    private func syncApprovalKey(cardShown: Bool, pointerInCard: Bool, pointerMoved: Bool, at p: CGPoint) {
        let req = store.pendingRequest
        // 悬停拿到的键盘：排队换成了提问卡片、卡片没了、或鼠标已经出去了，都马上交还。
        if panel.isKeyWindow, keyReason == .hover, req?.kind != .permission || !pointerInCard {
            cancelHoverDwell()
            if cardShown, !pointerInCard, let req { hoverArmedFor = req.id }
            giveUpKey()
            return
        }
        guard panel.allowKey, let req, req.kind == .permission else { cancelHoverDwell(); return }
        if !pointerInCard {
            cancelHoverDwell()
            if cardShown { hoverArmedFor = req.id }
        }
        guard NSEvent.pressedMouseButtons == 0 else { return }   // 正在拖选文字或从别处拖东西过来：不动键盘
        if pointerInCard {
            guard pointerMoved, !panel.isKeyWindow, hoverArmedFor == req.id else { return }
            if hoverLastPoint == nil {
                // 刚移进来：开始计时，停够时间后再看一次
                hoverEnteredAt = CACurrentMediaTime()
                hoverLastPoint = p
                hoverTravel = 0
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.hoverDwellWork = nil
                    self.takeKeyIfHoverDwelled()
                }
                hoverDwellWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDwell, execute: work)
            } else if let last = hoverLastPoint {
                hoverTravel += hypot(p.x - last.x, p.y - last.y)
                hoverLastPoint = p
                // 计时已到、只是之前移得不够：够了就在这次移动时拿
                if hoverDwellWork == nil { takeKeyIfHoverDwelled() }
            }
        } else if panel.isKeyWindow {
            // 点进备注框正在写的，鼠标移开也别打断。
            if keyReason == .click, panel.firstResponder is NSText { return }
            giveUpKey()
        }
    }

    private func cancelHoverDwell() {
        hoverDwellWork?.cancel()
        hoverDwellWork = nil
        hoverLastPoint = nil
        hoverTravel = 0
    }

    /// 停留检查到点：重新确认鼠标还在这张卡上、卡还是上膛的那张、停够了也移够了，才拿键盘。
    private func takeKeyIfHoverDwelled() {
        guard let req = store.pendingRequest, req.kind == .permission, hoverArmedFor == req.id,
              panel.allowKey, !panel.isKeyWindow, NSEvent.pressedMouseButtons == 0,
              CACurrentMediaTime() - hoverEnteredAt >= Self.hoverDwell - 0.01,
              hoverTravel >= Self.hoverMinTravel else { return }
        let cur = model.layout(store: store, monitor: MonitorHub.shared)
        guard cur.mode == .reply, cur.rect.contains(mouseLocal()) else { cancelHoverDwell(); return }
        cancelHoverDwell()
        keyReason = .hover
        panel.makeKey()
        // 拿到键盘时 SwiftUI 可能顺手把焦点放进拒绝备注框：鼠标只是经过，不算要打字，焦点退回面板本身。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.keyReason == .hover, self.panel.isKeyWindow,
                  self.panel.firstResponder is NSText else { return }
            self.panel.makeFirstResponder(nil)
        }
    }

    /// 真正交出键盘。resignKey() 只是 AppKit 的通知回调，直接调它什么都不会变；
    /// 非激活面板要先 orderOut 再立刻 orderFrontRegardless，窗口服务器才把键盘还给前台应用。
    /// 两步在同一轮里做完，面板一直常驻（隐藏态本来就是全透明），岛上看不到闪动。
    private func giveUpKey() {
        keyReason = .none
        guard panel.isKeyWindow else { return }
        panel.makeFirstResponder(nil)
        let allow = panel.allowKey
        panel.allowKey = false   // 放回来时不能又变成键盘窗口
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        panel.allowKey = allow
    }

    init(store: SessionStore, model: IslandModel) {
        self.store = store
        self.model = model
        let size = IslandLayout.panelSize(for: Settings.shared.placement)
        panel = IslandPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.worksWhenModal = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        host = NSHostingView(rootView: IslandView(store: store, model: model))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host

        Settings.shared.$style.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.model.refresh(); self?.reposition() }
        }.store(in: &bag)
        Settings.shared.$placement.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.escapeDirector?.abort("placement changed")
                self?.cancelHoverTimers()
                self?.petSuppressWork?.cancel()
                self?.petSuppressWork = nil
                self?.suppressHoverExpandUntil = -Double.infinity
                self?.model.peek = false
                self?.model.pinned = false
                self?.model.refresh()
                self?.reposition()
            }
        }.store(in: &bag)
        Settings.shared.$followPointerDisplay.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.model.refresh(); self?.reposition() }
        }.store(in: &bag)

        // 拿着吉祥物回岛时面板开合的时刻记一笔（和 dragout 的松手、回家日志对时间）
        model.$peek.removeDuplicates().dropFirst().sink { [weak self] v in
            let carrying = self?.dragOut?.isCarrying ?? false
            let buttons = NSEvent.pressedMouseButtons
            if carrying || self?.dragOut != nil {
                islandDragLog.notice("panel peek → \(v) carrying=\(carrying) buttons=\(buttons)")
            }
        }.store(in: &bag)

        Settings.shared.$tidyMenuBar.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncGap() }
        }.store(in: &bag)
        store.$quietCompletions.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.reposition() }
        }.store(in:&bag)
        store.$sessions
            .combineLatest(
                store.$workConsentCard.combineLatest(store.$burst).map { $0 ?? $1 },
                model.$peek.removeDuplicates().combineLatest(model.$pinned.removeDuplicates()),
                store.$pendingRequest
            )
            .sink { [weak self] _, _, _, req in
                guard let self else { return }
                DispatchQueue.main.async {
                    let active = self.ourIslandActive
                    self.system.fast = active && !Settings.shared.placement.isCorner
                    if !active && self.model.systemFirst { self.model.systemFirst = false }
                    if self.wasActive != active { slog(active ? "岛出来了" : "岛收起了") }
                    if self.wasActive && !active && !Settings.shared.placement.isCorner && Settings.shared.coexistence == .palFirst {
                        self.giveBackLater(tries: 12)
                    }
                    self.wasActive = active
                    self.syncGap()
                    if req != nil {
                        if self.model.peek { self.model.peek = false }
                        if self.model.pinned { self.model.pinned = false }
                    }
                    if self.model.peek || self.model.pinned || self.store.displayedBurst != nil || req != nil || !active {
                        self.escapeDirector?.abort("island expanded or hidden")
                    }
                    if !self.model.peek && !self.model.pinned && !self.model.mascotSelection.isEmpty {
                        self.model.mascotSelection.removeAll()
                    }
                    self.syncPanelState()
                    if self.canStartEscape {
                        self.escapeDirector?.islandBecameCompact()
                    }
                }
            }.store(in: &bag)

        store.$jumpNotice
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.syncPanelState() }
            }.store(in: &bag)

        model.$peekTab.dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateMousePassthrough() }
            }.store(in: &bag)

        model.$usageContentHeight.dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateMousePassthrough() }
            }.store(in: &bag)

        Publishers.Merge4(model.$expandedDeliveryID.map { _ in () }, model.$briefingExpanded.map { _ in () },
                          store.$briefing.map { _ in () }, store.$collisions.map { _ in () })
            .dropFirst(4).sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateMousePassthrough() }
            }.store(in: &bag)

        model.$crossAITeams.combineLatest(model.$expandedTeamID).dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateMousePassthrough() }
            }.store(in:&bag)

        store.$finished.dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateMousePassthrough() }
            }.store(in: &bag)

        system.onActivityChange = { [weak self] r in
            self?.systemFrameCG = r
            self?.updateSystemActivity()
        }
        system.onIconsChange = { [weak self] frames in
            guard let self else { return }
            self.iconFramesCG = frames
            if let x = self.iconsLeadCG { self.gap.iconsMoved(to: x) }
            self.updateMenuBarIcons()
        }
        gap.measure = { [weak self] done in
            self?.system.measureIcons { frames in
                guard let self else { return }
                if !frames.isEmpty { self.iconFramesCG = frames }
                done(frames.isEmpty ? nil : self.iconsLeadCG)
            }
        }
        gap.onStateChange = { [weak self] in self?.updateMenuBarIcons() }
        system.onTrustChange = { [weak self] t in self?.model.systemVisible = t }
        system.shouldHide = { [weak self] frame in
            guard let self else { return false }
            guard let local = self.localSystemFrame(frame) else { return false }
            guard Settings.shared.coexistence == .palFirst else { return false }
            guard !self.model.systemFirst else { return false }
            guard self.shouldShowPanel, Self.canUseSystemMenu() else { return false }
            if Date() < self.hideNowUntil { return true }
            return !local.insetBy(dx: -12, dy: -12).contains(self.mouseLocal())
        }

        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleSpaceOrScreenChange()
        }
        wnc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleSpaceOrScreenChange()
        }

        let director = EscapeDirector(host: self, store: store)
        self.escapeDirector = director
        self.dragOut = DragOutDirector(host: self)
        // 吉祥物在岛外时，它那家的推送、开工不在岛上弹（不把它叫回来），改由岛外那只演
        store.isOutside = { [weak self] agent in
            self?.escapeDirector?.outsideAgent == agent || self?.dragOut?.hasPal(agent: agent) == true
        }
        store.onOutsideBurst = { [weak self] b in
            self?.escapeDirector?.perform(b)
            self?.dragOut?.perform(b)
        }
        store.onShowTab = { [weak self] tab in
            guard let self else { return }
            self.cancelHoverTimers()
            self.model.peekTab = tab
            if tab == .tasks, !self.store.briefing.isEmpty { self.model.briefingExpanded = true }
            self.model.peek = true
            // 从菜单栏点开时，给鼠标留出移到面板的时间。只有图钉按钮能固定面板。
            self.handlePointerEvent(leaveDelay: 1.5)
        }
        store.onTaskCelebrated = { [weak director] agent, note in
            director?.noteTaskCompleted(agent: agent, note: note)
        }
        store.onOutsideCommit = { [weak self] agent, key in
            self?.escapeDirector?.noteCommit(agent: agent)
            self?.dragOut?.noteCommit(agent: agent, key: key)
        }
    }

    deinit {
        cancelHoverTimers()
        petSuppressWork?.cancel()
        demoOutingWork?.cancel()
        hidePanelWork?.cancel()
        presentPanelWork?.cancel()
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = scrollMonitor { NSEvent.removeMonitor(m) }
        if let m = localScrollMonitor { NSEvent.removeMonitor(m) }
    }

    func show() {
        reposition()
        // 参考 Coucou：面板常驻屏幕（隐藏态为全透明零绘制），绝不 orderOut，确保在所有桌面与全屏空间 100% 跟随！
        panel.orderFrontRegardless()
        syncPanelState()
        let mouseMask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseUp, .rightMouseUp, .otherMouseUp
        ]
        let localMask: NSEvent.EventTypeMask = mouseMask.union([.leftMouseDown])
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseMask) { [weak self] event in
            if event.type == .leftMouseUp {
                self?.pettingDownAgent = nil
                self?.pettingDownAt = nil
                self?.islandDragging = false
                self?.tilePress = nil
                self?.endCarrySpring()
            }
            self?.handlePointerEvent()
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: localMask) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalMouseEvent(event)
        }
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] e in self?.handleScroll(e) }
        localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            if let self, e.window === self.panel, !self.panelCanAcceptClicks {
                self.handleScroll(e)
            }
            return e
        }
        system.start(promptForPermission: true)
    }

    private func handleSpaceOrScreenChange() {
        if model.refresh() { reposition() }
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.orderFrontRegardless()
        if !Settings.shared.placement.isCorner {
            system.forceReprobe()
        }
    }

    private func syncPanelState() {
        hidePanelWork?.cancel()
        hidePanelWork = nil

        let wantsKey = store.pendingRequest != nil
        if panel.allowKey != wantsKey { panel.allowKey = wantsKey }
        // 卡片 / 提问面板收起了：面板还拿着键盘的话真正交出去，后面打的字才回到原来的应用。
        if !wantsKey { giveUpKey() }
        if model.pinned || store.displayedBurst != nil || store.pendingRequest != nil {
            cancelHoverTimers()
        }
        updateMousePassthrough()

        if shouldShowPanel {
            if model.refresh() { reposition() }
            if !panel.isVisible { panel.orderFrontRegardless() }
            if !model.presented {
                presentPanelWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.shouldShowPanel else { return }
                    if !self.model.presented { self.model.presented = true }
                }
                presentPanelWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
            }
        } else {
            presentPanelWork?.cancel()
            presentPanelWork = nil
            if model.presented { model.presented = false }
            giveUpKey()
        }
    }

    // MARK: 坐标换算

    private func mouseLocal() -> CGPoint {
        let m = NSEvent.mouseLocation
        let f = panel.frame
        return CGPoint(x: m.x - f.minX, y: f.maxY - m.y)
    }

    private func localSystemFrame(_ r: CGRect) -> CGRect? {
        guard !Settings.shared.placement.isCorner, model.geo.style == .island else { return nil }
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let center = CGPoint(x: r.midX, y: primaryH - r.midY)
        guard model.geo.screenFrame.contains(center) else { return nil }
        let f = panel.frame
        let topCG = primaryH - f.maxY
        return CGRect(x: r.minX - f.minX, y: r.minY - topCG, width: r.width, height: r.height)
    }

    private func updateSystemActivity() {
        let local = systemFrameCG.flatMap(localSystemFrame)
        if model.systemActivity != local { model.systemActivity = local }
        syncGap()
    }

    /// 岛所在屏幕最左边那个菜单栏图标的左边缘（全局坐标）。
    private var iconsLeadCG: CGFloat? {
        iconFramesCG.lazy.compactMap(localSystemFrame).first.map { $0.minX + panel.frame.minX }
    }

    /// 岛亮着、而且就在开孔两边时，才让菜单栏图标让位。
    private func syncGap() {
        let geo = model.geo
        guard ourIslandActive, Settings.shared.tidyMenuBar, geo.hasCutout, geo.style == .island,
              !Settings.shared.placement.isCorner, model.systemActivity == nil, !model.systemFirst else {
            gap.hide()
            return
        }
        let wide = IslandLayout.compute(geo: geo, settings: .shared, sessions: 2, hasBurst: false,
                                        peek: false, peekHeight: 0, peekWidth: 0, system: nil)
        gap.show(need: panel.frame.minX + (wide.bubble ?? wide.rect).maxX + 6,
                 cutMaxX: panel.frame.minX + wide.cut.maxX, screenMaxX: geo.screenFrame.maxX, lead: iconsLeadCG)
    }

    private func updateMenuBarIcons() {
        // 图标正在让位，岛先按原来的宽度排，不先收窄再放宽。
        let x = gap.state == .searching ? nil : iconFramesCG.lazy.compactMap(localSystemFrame).first?.minX
        if model.iconsMinX != x { model.iconsMinX = x }
    }

    private func cutoutCenterCG() -> CGPoint {
        let g = model.geo
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let x = g.screenFrame.minX + g.cutout.midX
        let y = (primaryH - g.screenFrame.maxY) + max(10, g.cutout.height / 2)
        return CGPoint(x: x, y: y)
    }

    // MARK: 划一下切换（仅顶部灵动岛模式）

    private func handleScroll(_ e: NSEvent) {
        guard !Settings.shared.placement.isCorner, model.geo.style == .island else { return }
        if !e.momentumPhase.isEmpty { return }
        let now = Date()
        if e.phase == .began || now.timeIntervalSince(swipeLast) > 0.35 { swipeAcc = .zero; swipeFired = false }
        swipeLast = now
        guard inSwipeZone(mouseLocal()) else { return }
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
        swipeAcc.width += e.scrollingDeltaX * k
        swipeAcc.height += e.scrollingDeltaY * k
        guard !swipeFired, max(abs(swipeAcc.width), abs(swipeAcc.height)) >= 24,
              now.timeIntervalSince(lastToggle) > 0.8 else { return }
        swipeFired = true
        lastToggle = now
        toggleSystemFirst()
    }

    private func inSwipeZone(_ p: CGPoint) -> Bool {
        let L = model.layout(store: store, monitor: MonitorHub.shared)
        let top = CGFloat(6 + Settings.shared.pillOffset), pillH = CGFloat(Settings.shared.pillHeight)
        guard p.y >= 0, p.y <= top + pillH + 8 else { return false }
        var spans: [CGRect] = []
        let W = IslandLayout.windowSize.width
        spans.append(CGRect(x: W / 2 - 80, y: 0, width: 160, height: 1))
        if L.mode != .hidden { spans.append(L.rect) }
        if let b = L.bubble { spans.append(b) }
        if let a = model.systemActivity { spans.append(a) }
        return spans.contains { p.x >= $0.minX - 6 && p.x <= $0.maxX + 6 }
    }

    // 只看上次按键距今多久，不读取按键内容。自动藏和自动放回都等输入停下来。
    static func canUseSystemMenu(keyIdle: TimeInterval = Etiquette.secondsSinceInput(.keyDown),
                                 buttons: Int = NSEvent.pressedMouseButtons) -> Bool {
        buttons == 0 && keyIdle >= Etiquette.Policy().typingQuietSeconds
    }

    private func giveBackLater(tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, !self.ourIslandActive, tries > 0 else { return }
            if !Self.canUseSystemMenu() { self.giveBackLater(tries: tries - 1); return }
            slog("岛收起了，把我们藏的还回去")
            self.system.restore(cutout: self.cutoutCenterCG(), onlyIfWeHid: true)
        }
    }

    func toggleSystemFirst() {
        let ourIsland = ourIslandActive
        slog("划一下 → \(model.systemFirst || !ourIsland ? "小伙伴优先/放回系统的" : "系统优先")")
        if model.systemFirst || !ourIsland {
            if ourIsland { model.systemFirst = false; hideNowUntil = Date().addingTimeInterval(2) }
            else { system.restore(cutout: cutoutCenterCG()) }
        } else {
            model.systemFirst = true
            model.systemFirstSince = Date()
            if Settings.shared.coexistence == .palFirst {
                system.restore(cutout: cutoutCenterCG())
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in self?.model.objectWillChange.send() }
        }
        model.peek = false
        model.pinned = false
        cancelHoverTimers()
        petSuppressWork?.cancel()
        petSuppressWork = nil
        suppressHoverExpandUntil = -Double.infinity
        escapeDirector?.abort("systemFirst toggled")
    }

    func reposition() {
        let placement = Settings.shared.placement
        let size = IslandLayout.panelSize(for: placement)
        let origin = model.geo.panelOrigin(placement: placement, panelSize: size)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        host.frame = NSRect(origin: .zero, size: size)
        updateSystemActivity()
        updateMenuBarIcons()
    }

    // MARK: 悬停展开逻辑（事件驱动，鼠标静止时零轮询，支持顶部灵动岛 + 四角悬浮岛）

    private func cancelHoverTimers() {
        hoverWork?.cancel()
        hoverWork = nil
        leaveWork?.cancel()
        leaveWork = nil
    }

    private func interactionZones(for current: IslandLayout) -> [CGRect] {
        let placement = Settings.shared.placement
        var zones: [CGRect] = []

        if placement.isCorner {
            let ps = IslandLayout.cornerPanelSize
            switch current.mode {
            case .hidden:
                // 角落无任务时：鼠标滑进该角落 48x38 小热区也能偷看
                let hx: CGFloat = placement.isRight ? (ps.width - 64) : 0
                let hy: CGFloat = placement.isBottom ? (ps.height - 46) : 0
                zones = [CGRect(x: hx, y: hy, width: 64, height: 46)]
            case .compact:
                zones = [current.rect.insetBy(dx: -8, dy: -8)]
            case .peek:
                zones = [current.rect.insetBy(dx: -14, dy: -14)]
            default:
                zones = [current.rect.insetBy(dx: -8, dy: -8)]
            }
        } else {
            switch current.mode {
            case .hidden:
                // 没有 AI 在跑时：PROLED 灵动岛绝不拦截鼠标，把顶部开孔两侧完全留给菜单栏图标（小螃蟹、» 展开等）和系统灵动岛！
                // 老款刘海屏也仅限刘海纯黑区域内侧，绝不外扩盖住旁边图标。
                if current.style == .notch && current.cut.width >= 120 {
                    zones = [current.cut.insetBy(dx: 8, dy: 2)]
                }
            case .compact:
                // 有任务时仅命中胶囊本体，不往外扩边侵占旁边菜单栏图标
                zones = [current.rect]
            case .peek:
                let expandedZone = current.rect.insetBy(dx: -10, dy: -10)
                let topBridge = CGRect(x: expandedZone.minX, y: 0, width: expandedZone.width, height: expandedZone.maxY)
                zones = [expandedZone, topBridge]
            default:
                zones = [current.rect]
            }
        }
        if let b = current.bubble { zones.append(b) }
        return zones
    }

    private func handlePointerEvent(leaveDelay: TimeInterval = 0.30) {
        let now = Date()
        let local = mouseLocal()

        // 实时按鼠标是否在可见卡片内切换鼠标穿透：卡片外 100% 不挡任何桌面/应用点击！
        updateMousePassthrough(local: local)

        if Settings.shared.followPointerDisplay,
           NSEvent.pressedMouseButtons == 0,
           store.pendingRequest == nil,
           !model.peek, !model.pinned,
           !model.geo.screenFrame.contains(NSEvent.mouseLocation),
           now.timeIntervalSince(lastPointerCheck) > 0.30 {
            lastPointerCheck = now
            if model.refresh() {
                reposition()
                if shouldShowPanel { panel.orderFrontRegardless() }
            }
        }

        if model.pinned {
            cancelHoverTimers()
            return
        }
        // 关闭悬停展开时，点击打开的面板仍要能交互，并在移出后收起。
        guard model.peek || Settings.shared.hoverPeek, store.displayedBurst == nil, store.pendingRequest == nil else {
            if model.peek { model.peek = false }
            cancelHoverTimers()
            return
        }

        let current = model.layout(store: store, monitor: MonitorHub.shared)
        let inside = interactionZones(for: current).contains { $0.contains(local) }

        if model.peek {
            hoverWork?.cancel()
            hoverWork = nil
            if inside {
                leaveWork?.cancel()
                leaveWork = nil
            } else if NSEvent.pressedMouseButtons == 0, leaveWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.leaveWork = nil
                    guard self.model.peek, !self.model.pinned,
                          NSEvent.pressedMouseButtons == 0 else { return }
                    let cur = self.model.layout(store: self.store, monitor: MonitorHub.shared)
                    let stillInside = self.interactionZones(for: cur).contains { $0.contains(self.mouseLocal()) }
                    if !stillInside {
                        self.model.peek = false
                        self.model.peekTab = .tasks
                        self.updateMousePassthrough()
                    }
                }
                leaveWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + leaveDelay, execute: work)
            }
        } else if inside {
            leaveWork?.cancel()
            leaveWork = nil
            if CACurrentMediaTime() < suppressHoverExpandUntil {
                hoverWork?.cancel()
                hoverWork = nil
                return
            }
            let onMascot = (current.mode == .compact && pettableMascot(at: local, layout: current) != nil)
            let delay: Double = onMascot ? 0.8 : 0.18
            if hoverWork != nil && hoverWorkOnMascot != onMascot {
                hoverWork?.cancel()
                hoverWork = nil
            }
            if hoverWork == nil {
                hoverWorkOnMascot = onMascot
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.hoverWork = nil
                    guard CACurrentMediaTime() >= self.suppressHoverExpandUntil,
                          !self.islandDragging, !(self.dragOut?.isCarrying ?? false),
                          !self.model.peek, !self.model.pinned,
                          Settings.shared.hoverPeek,
                          self.store.displayedBurst == nil, self.store.pendingRequest == nil else { return }
                    let cur = self.model.layout(store: self.store, monitor: MonitorHub.shared)
                    let stillInside = self.interactionZones(for: cur).contains { $0.contains(self.mouseLocal()) }
                    if stillInside {
                        self.model.peek = true
                        self.updateMousePassthrough()
                    }
                }
                hoverWork = work
                // 停在收起态可摸吉祥物上时延时 0.8 秒；停在岛上别处仍为 0.18 秒
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        } else {
            hoverWork?.cancel()
            hoverWork = nil
        }
    }

    // MARK: 岛内摸一摸与连点彩蛋（IslandPetting）

    private func pettingMode(for mode: IslandMode) -> IslandPetting.Mode {
        switch mode {
        case .hidden: return .hidden
        case .compact: return .compact
        case .expanded: return .expanded
        case .peek: return .peek
        case .reply: return .reply
        }
    }

    private func headerBarVisible(for layout: IslandLayout) -> Bool {
        let hasSessions = !store.visibleSessions.isEmpty
        if layout.mode == .compact { return hasSessions }
        return hasSessions && !layout.detachedBelowSystem
            && (layout.mode == .peek || layout.mode == .reply)
            && (layout.placement.isCorner || layout.style == .island)
    }

    private func pettableMascot(at panelLocal: CGPoint, layout: IslandLayout) -> AgentKind? {
        guard Settings.shared.mouseInteractionEnabled,
              let stageView = PixelStageView.primaryStageView else { return nil }
        let mode = pettingMode(for: layout.mode)
        let headerVis = headerBarVisible(for: layout)
        let rects = stageView.panelMascotRects(in: panel)
        for (agent, r) in rects {
            if layout.mode == .peek {
                guard headerVis else { continue }
                // 预览态下摸头命中只往上和两侧扩，不往脚下扩，避免吞掉分段控件上沿的点击
                let h = IslandPetting.hitRect(mascot: r)
                let clipped = CGRect(x: h.minX, y: h.minY, width: h.width, height: max(0, r.maxY - h.minY))
                if clipped.contains(panelLocal) {
                    return agent
                }
            } else if IslandPetting.decide(mode: mode, point: panelLocal, mascot: r, headerBarVisible: headerVis) == .pet {
                return agent
            }
        }
        return nil
    }

    private func handleLocalMouseEvent(_ event: NSEvent) -> NSEvent? {
        if event.type == .leftMouseDragged { updateCarrySpring() }
        if event.type == .leftMouseUp { endCarrySpring() }
        if handleTileMouseEvent(event) { return nil }
        if event.type == .leftMouseDown {
            // 在面板里点过：AppKit 会让面板拿键盘，记成「点的」，鼠标移开时正在写的备注不被打断。
            if event.window === panel, panel.allowKey { keyReason = .click }
            if event.window === panel, Settings.shared.mouseInteractionEnabled {
                let p = event.locationInWindow
                let local = CGPoint(x: p.x, y: panel.frame.height - p.y)
                let cur = model.layout(store: store, monitor: MonitorHub.shared)
                if let agent = pettableMascot(at: local, layout: cur) {
                    pettingDownAgent = agent
                    pettingDownAt = (NSEvent.mouseLocation, local)
                    islandDragging = false
                    cancelHoverTimers()
                    return nil
                }
            }
            lastUserAppClickAt = CACurrentMediaTime()
            return event
        }
        if event.type == .leftMouseDragged {
            if islandDragging { return nil }
            if let agent = pettingDownAgent, let down = pettingDownAt {
                let m = NSEvent.mouseLocation
                guard hypot(m.x - down.start.x, m.y - down.start.y) > 4 else { return nil }
                // 按住岛上那只拖开了：拎出岛。拎不了（比如正在出岛的就是它）也不再算摸。
                pettingDownAgent = nil
                pettingDownAt = nil
                if startIslandDragOut(agent: agent, near: down.local) {
                    islandDragging = true
                    cancelHoverTimers()
                }
                return nil
            }
        }
        if event.type == .leftMouseUp {
            if islandDragging {
                islandDragging = false
                if !model.peek { suppressHoverExpand(for: 1.0) }
                updateMousePassthrough()
                return nil
            }
            if let agent = pettingDownAgent {
                pettingDownAgent = nil
                pettingDownAt = nil
                recordIslandPet(agent: agent)
                if !model.peek { suppressHoverExpand(for: 2.0) }
                updateMousePassthrough()
                return nil
            }
            handlePointerEvent()
            return event
        }
        handlePointerEvent()
        return event
    }

    /// 摸完、或者把岛上那只拎出去松手后，鼠标还停在岛上：这一会儿先别悬停展开面板。
    private func suppressHoverExpand(for seconds: Double) {
        hoverWork?.cancel()
        hoverWork = nil
        suppressHoverExpandUntil = CACurrentMediaTime() + seconds
        petSuppressWork?.cancel()
        let suppressWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.petSuppressWork = nil
            self.suppressHoverExpandUntil = -Double.infinity
            self.handlePointerEvent()
        }
        petSuppressWork = suppressWork
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: suppressWork)
    }

    // MARK: 拿着吉祥物回岛

    /// 拿着吉祥物（刚从岛上 / 任务行拎出来，或者在屏幕上又抓起来的）靠近岛：面板自己展开，
    /// 看得见任务上方它的位子和任务行，松手就放回去；拿着又离开了，由这里打开的面板再收回去。
    /// 刚从岛上拎起来时指针本来就在岛上，要先离开一次才算「靠近」。悬停展开关掉时也不自动展开（放回去照样算）。
    private func updateCarrySpring() {
        guard let dragOut, dragOut.isCarrying, !model.pinned, Settings.shared.hoverPeek,
              store.displayedBurst == nil, store.pendingRequest == nil else {
            if !(dragOut?.isCarrying ?? false) { springArmed = false }
            springWork?.cancel()
            springWork = nil
            return
        }
        let inZone = dropBackZoneContains(NSEvent.mouseLocation)
        if !inZone { springArmed = true }
        if model.peek {
            springWork?.cancel()
            springWork = nil
            if springOpened, !inZone {
                springOpened = false
                model.peek = false
                model.peekTab = .tasks
                updateMousePassthrough()
            }
            return
        }
        guard springArmed, inZone else {
            springWork?.cancel()
            springWork = nil
            return
        }
        guard springWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.springWork = nil
            guard self.dragOut?.isCarrying == true, !self.model.peek, !self.model.pinned,
                  self.dropBackZoneContains(NSEvent.mouseLocation) else { return }
            self.cancelHoverTimers()
            self.springOpened = true
            self.model.peek = true
            self.updateMousePassthrough()
        }
        springWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    private func endCarrySpring() {
        springWork?.cancel()
        springWork = nil
        springArmed = false
        springOpened = false
    }

    /// 这个位置（AppKit 全局坐标）算不算「岛上」：拿着经过时决定要不要展开面板，松手时决定是不是放回去。
    /// 看得见的岛四周留宽（收起时药丸和小气泡 28pt，展开时面板 10pt）；收起时再加上面板展开后会占的那块，
    /// 因为用户是照着展开后的样子（任务上方、任务行）去放的。
    private func dropBackZoneContains(_ p: CGPoint) -> Bool {
        guard model.presented else { return false }
        let cur = model.layout(store: store, monitor: MonitorHub.shared)
        guard cur.mode != .hidden else { return false }
        let f = panel.frame
        let local = CGPoint(x: p.x - f.minX, y: f.maxY - p.y)
        let pad: CGFloat = cur.mode == .compact ? 28 : 10
        if cur.mode == .compact { lastCompactDropRect = cur.rect }
        if cur.rect.insetBy(dx: -pad, dy: -pad).contains(local) { return true }
        if let b = cur.bubble, b.insetBy(dx: -pad, dy: -pad).contains(local) { return true }
        if cur.mode == .compact, let ex = model.expandedLayout(store: store, monitor: MonitorHub.shared),
           ex.rect.insetBy(dx: -10, dy: -10).contains(local) { return true }
        if cur.mode != .compact {
            // 展开着：岛原来那截（药丸自己的位置）照样算；面板上沿到屏幕顶那一条也算（和悬停判定一样），
            // 不然拿着它停在药丸上时面板一开反而「不在岛上」了，面板开了又关、松手也放不回去
            if let c = lastCompactDropRect, c.insetBy(dx: -28, dy: -28).contains(local) { return true }
            if !Settings.shared.placement.isCorner {
                let z = cur.rect.insetBy(dx: -10, dy: -10)
                if CGRect(x: z.minX, y: 0, width: z.width, height: z.maxY).contains(local) { return true }
            }
        }
        return false
    }
    /// 最近一次收起时药丸的位置（面板局部坐标）：展开着的时候，放在药丸原来那里也算放回岛上。
    private var lastCompactDropRect: CGRect?

    // MARK: 把吉祥物拖到屏幕上：从任务行的小格，或者直接从岛上那只（⌘ 点可多选）

    /// 返回 true：这个事件归拖出管，不再交给面板（面板里那一行的按钮收不到，就不会误跳转）。
    private func handleTileMouseEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            guard event.window === panel else { return false }
            let p = event.locationInWindow
            let local = CGPoint(x: p.x, y: panel.frame.height - p.y)
            guard let s = draggableTile(at: local) else { return false }
            lastUserAppClickAt = CACurrentMediaTime()
            if event.modifierFlags.contains(.command) {
                if !model.mascotsOut.contains(s.key) {
                    if model.mascotSelection.contains(s.key) {
                        model.mascotSelection.remove(s.key)
                    } else {
                        model.mascotSelection.insert(s.key)
                    }
                }
                return true
            }
            tilePress = (s.key, NSEvent.mouseLocation, false)
            return true

        case .leftMouseDragged:
            guard var press = tilePress else { return false }
            if !press.dragging {
                let m = NSEvent.mouseLocation
                if hypot(m.x - press.start.x, m.y - press.start.y) > 4 {
                    press.dragging = true
                    tilePress = press
                    startDragOut(grabbedKey: press.key)
                }
            }
            return true

        case .leftMouseUp:
            guard let press = tilePress else { return false }
            tilePress = nil
            if !press.dragging, let s = store.visibleSessions.first(where: { $0.key == press.key }) {
                // 没拖就是点了这一行：和点行里别处一样跳回会话
                model.mascotSelection.removeAll()
                model.peek = false
                model.pinned = false
                store.jump(to: s)
            }
            handlePointerEvent()
            return true

        default:
            return false
        }
    }

    private func draggableTile(at local: CGPoint) -> PalSession? {
        guard Settings.shared.mouseInteractionEnabled,
              model.peek || model.pinned, model.peekTab == .tasks,
              store.pendingRequest == nil,
              !model.taskCardRect.isNull, model.taskCardRect.contains(local) else { return nil }
        return store.visibleSessions.first { s in
            model.mascotTileRects[s.key]?.contains(local) ?? false
        }
    }

    /// `lead`：抓的那只不在任务行里、而是从岛上拎的（给出它在岛上的位置和大小）；nil = 从任务行小格拎。
    @discardableResult
    private func startDragOut(grabbedKey: String, lead: DragOutDirector.Member? = nil) -> Bool {
        guard let dragOut, let screen = panel.screen else { return false }
        let sessions = store.visibleSessions
        var keys = [grabbedKey]
        if model.mascotSelection.contains(grabbedKey) {
            keys += sessions.map(\.key).filter { $0 != grabbedKey && model.mascotSelection.contains($0) }
        }
        model.mascotSelection.removeAll()
        let members: [DragOutDirector.Member] = keys.compactMap { key in
            guard !model.mascotsOut.contains(key),
                  let s = sessions.first(where: { $0.key == key }) else { return nil }
            if let lead, lead.key == key {
                islandOriginKeys.insert(key)
                return lead
            }
            guard let r = model.mascotTileRects[key] else { return nil }
            islandOriginKeys.remove(key)
            return DragOutDirector.Member(key: key, agent: s.agent, tileRect: panelLocalToScreen(r))
        }
        guard !members.isEmpty else { return false }
        escapeDirector?.abort("drag-out")
        dragOut.begin(members: members, screen: screen, pointer: NSEvent.mouseLocation)
        return true
    }

    /// 把岛上那只（收起态或展开面板顶栏）直接拎出岛。⌘ 选中了它，选中的任务行那几只也一起出去。
    /// 返回 false：现在拎不了（审批卡在岛上、它已经在外面了……）。
    private func startIslandDragOut(agent: AgentKind, near local: CGPoint) -> Bool {
        guard store.pendingRequest == nil, store.displayedBurst == nil,
              let sv = PixelStageView.primaryStageView,
              let key = islandSessionKey(agent: agent, near: local, stage: sv),
              let box = sv.screenMascotBox(forSession: key, agent: agent) else { return false }
        let lead = DragOutDirector.Member(key: key, agent: agent, tileRect: box.rect, cell: box.cell)
        return startDragOut(grabbedKey: key, lead: lead)
    }

    /// 岛上按住的是哪个任务：这一家在岛上的几只里，站位离按下的地方最近的那只（岛样式只画第一只）。
    private func islandSessionKey(agent: AgentKind, near local: CGPoint, stage: PixelStageView) -> String? {
        let homes = stage.panelSessionRects(in: panel)
        let candidates = store.visibleSessions.compactMap { s -> (key: String, rect: CGRect)? in
            guard s.agent == agent, !model.mascotsOut.contains(s.key), let r = homes[s.key] else { return nil }
            return (s.key, r)
        }
        return candidates.min { abs($0.rect.midX - local.x) < abs($1.rect.midX - local.x) }?.key
    }

    /// 面板内坐标（左上原点）→ AppKit 全局坐标。
    private func panelLocalToScreen(_ r: CGRect) -> CGRect {
        let f = panel.frame
        return CGRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
    }

    // MARK: DragOutHost

    func dragOutHome(for key: String, agent: AgentKind) -> StageMascotBox? {
        guard let screen = panel.screen else { return nil }
        let displayID = StageSpace(screen: screen).displayID
        if model.peek || model.pinned {
            // 从岛上拎走的：回任务上方它原来站的地方（顶栏里画着它的话）
            if islandOriginKeys.contains(key), let sv = PixelStageView.primaryStageView,
               let box = sv.screenMascotBox(forSession: key, agent: agent) {
                return box
            }
            // 从任务行拎走的（或顶栏里没画它）：这一行看得见就回任务行的小格里
            guard model.peekTab == .tasks, let r = model.mascotTileRects[key], !model.taskCardRect.isNull,
                  model.taskCardRect.intersection(r).height >= r.height * 0.6 else { return nil }
            let body = PalFrame.bodySize(agent: agent, cell: DragOutDirector.tileCell)
            let tile = panelLocalToScreen(r)
            let sc = screen.backingScaleFactor
            func snap(_ v: CGFloat) -> CGFloat { (v * sc).rounded() / sc }
            let rect = CGRect(x: snap(tile.midX - body.width / 2), y: snap(tile.midY - body.height / 2),
                              width: body.width, height: body.height)
            return StageMascotBox(agent: agent, rect: rect, cell: DragOutDirector.tileCell, displayID: displayID)
        }
        // 收起态：回到岛上它自己的位置；岛样式只画第一只，没画出来的回到岛上那只旁边
        guard model.presented, store.displayedBurst == nil, store.pendingRequest == nil,
              let sv = PixelStageView.primaryStageView else { return nil }
        return sv.screenMascotBox(forSession: key, agent: agent) ?? sv.anyScreenMascotBox(agent: agent)
    }

    func dragOutSessionAlive(_ key: String) -> Bool {
        store.visibleSessions.contains { $0.key == key }
    }

    func dragOutDropsIntoPanel(_ p: CGPoint) -> Bool {
        dropBackZoneContains(p)
    }

    func dragOutIslandRect() -> CGRect? {
        guard model.presented else { return nil }
        let cur = model.layout(store: store, monitor: MonitorHub.shared)
        guard cur.mode != .hidden else { return nil }
        let f = panel.frame
        return CGRect(x: f.minX + cur.rect.minX, y: f.maxY - cur.rect.maxY, width: cur.rect.width, height: cur.rect.height)
    }

    func dragOutSetHidden(_ key: String, _ hidden: Bool) {
        MascotDirector.shared.setDetached(session: key, hidden)
        if hidden {
            model.mascotsOut.insert(key)
        } else {
            model.mascotsOut.remove(key)
            islandOriginKeys.remove(key)
        }
    }

    func dragOutSetFrozen(_ key: String, _ frozen: Bool) {
        MascotDirector.shared.setFrozen(session: key, frozen)
    }

    private func recordIslandPet(agent: AgentKind) {
        let now = CACurrentMediaTime()
        var times = (petClickTimes[agent] ?? []).filter { now - $0 <= 2.0 }
        times.append(now)
        let playing = now < (comboUntil[agent] ?? 0)
        if times.count >= 5 {
            petClickTimes[agent] = []
            if playing {
                // 正在演连击：不打断，这段演完接着演下一种
                guard !comboQueued.contains(agent) else { return }
                comboQueued.insert(agent)
                DispatchQueue.main.asyncAfter(deadline: .now() + ((comboUntil[agent] ?? now) - now)) { [weak self] in
                    guard let self, self.comboQueued.remove(agent) != nil else { return }
                    self.playIslandCombo(agent)
                }
            } else {
                playIslandCombo(agent)
            }
        } else {
            petClickTimes[agent] = times
            // 演连击的时候点一下只计数，不换成「摸一下」把它打断
            if !playing { _ = MascotDirector.shared.request(agent, path: "mouse.pet") }
        }
    }

    /// 连击反应换下一种（几种轮着来，不连着重复）。
    private func playIslandCombo(_ agent: AgentKind) {
        let count = MascotPacks.pack(agent)?.variants(path: "mouse.fiveClicks")?.clips.count ?? 1
        let turn = ((comboTurn[agent] ?? -1) + 1) % max(1, count)
        comboTurn[agent] = turn
        guard MascotDirector.shared.request(agent, path: "mouse.fiveClicks", rotate: turn) else { return }
        let length = StageSpriteCache.clipDuration(for: agent, path: "mouse.fiveClicks", rotate: turn) ?? 1.5
        comboUntil[agent] = CACurrentMediaTime() + length
    }

    func noteUserActivation() {
        lastUserAppClickAt = CACurrentMediaTime()
    }

    func demoOuting(tier: EscapeDirector.OutingTier) {
        guard let director = escapeDirector, !director.isOut, !Etiquette.reduceMotion else { return }
        let wasExpanded = model.peek || model.pinned
        if model.peek { model.peek = false }
        if model.pinned { model.pinned = false }
        if wasExpanded { cancelHoverTimers() }
        if store.visibleSessions.isEmpty {
            store.demo(kind: "start", agent: .claude)
            scheduleDemoOuting(tier: tier, retriesRemaining: 8, delay: 0.75)
        } else {
            scheduleDemoOuting(tier: tier, retriesRemaining: 5, delay: wasExpanded ? 0.25 : 0)
        }
    }

    private func scheduleDemoOuting(tier: EscapeDirector.OutingTier, retriesRemaining: Int, delay: Double) {
        demoOutingWork?.cancel()
        demoOutingWork = nil
        let run: () -> Void = { [weak self] in
            guard let self else { return }
            self.demoOutingWork = nil
            guard let director = self.escapeDirector, !director.isOut, !Etiquette.reduceMotion else { return }
            if self.canStartEscape,
               let agent = self.candidateEscapeAgent(),
               self.mascotBox(for: agent) != nil {
                director.demoOuting(tier: tier)
                return
            }
            guard retriesRemaining > 0 else { return }
            self.scheduleDemoOuting(tier: tier, retriesRemaining: retriesRemaining - 1, delay: 0.1)
        }
        if delay <= 0 {
            run()
        } else {
            let work = DispatchWorkItem(block: run)
            demoOutingWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    // MARK: OutingSignalSource（岛外那只「知道」的事，两个导演共用）

    func outingSignals(for agent: AgentKind, key: String?) -> OutingSignals {
        let hub = MonitorHub.shared
        var s = OutingSignals.derive(agent: agent, key: key, sessions: store.visibleSessions,
                                     mood: hub.mood(for: agent), quota: hub.ringQuota(for: agent), now: Date())
        s.idle = Etiquette.secondsSinceAnyInput()
        return s
    }

    // MARK: IslandMascotHost（供 EscapeDirector 读写岛内实测坐标与交接）

    var canStartEscape: Bool {
        model.presented
            && !model.peek
            && !model.pinned
            && store.displayedBurst == nil
            && store.pendingRequest == nil
            && !store.visibleSessions.isEmpty
            && !(dragOut?.isActive ?? false)
    }

    var isUserInteractingWithApp: Bool {
        if CACurrentMediaTime() - lastUserAppClickAt < 1.2 { return true }
        return NSApp.windows.contains { w in
            w.isVisible && w !== panel && !(w is StagePanel) && !(w is HitPanel) && (w.isKeyWindow || w.isMainWindow)
        }
    }

    func mascotBox(for agent: AgentKind) -> StageMascotBox? {
        guard canStartEscape, let stageView = PixelStageView.primaryStageView else { return nil }
        return stageView.screenMascotBox(for: agent)
    }

    func candidateEscapeAgent() -> AgentKind? {
        guard canStartEscape, let stageView = PixelStageView.primaryStageView else { return nil }
        let onStageAgents = Set(stageView.mascotHomes.keys)
        guard !onStageAgents.isEmpty else { return nil }
        let now = Date()
        let sessions = store.visibleSessions
        var working: [AgentKind] = []
        var idle: [AgentKind] = []
        for (i, s) in sessions.enumerated() where onStageAgents.contains(s.agent) {
            let act = store.currentActivity(s, now: now, index: i)
            let isPlay = (act == .walk || act == .ball || act == .dance || act == .signature)
            if !s.waiting && !isPlay {
                if !working.contains(s.agent) { working.append(s.agent) }
            } else {
                if !idle.contains(s.agent) { idle.append(s.agent) }
            }
        }
        if let firstWorking = working.first { return firstWorking }
        if !idle.isEmpty { return idle.randomElement() }
        return onStageAgents.randomElement()
    }

    func freezeMascot(_ agent: AgentKind, frozen: Bool) {
        MascotDirector.shared.setFrozen(agent, frozen)
    }

    func setMascotHidden(_ agent: AgentKind, hidden: Bool) {
        MascotDirector.shared.setDetached(agent, hidden)
    }
}
