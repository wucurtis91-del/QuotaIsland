import AppKit
import QuartzCore

// 鼠标和角色的直接互动：点（摸一下）、连点（彩蛋）、拎起、拖着走、松手抛出。
//
// 分两层：
// 1. PointerPlay —— 纯状态机。喂「按下 / 移动 / 抬起」，吐「摸了 / 拎起来了 / 拖到哪 / 以多快甩出去」。不碰 AppKit，可单测。
// 2. HitWindowController —— 一个只比角色大一点点的小窗口，专门替角色接鼠标事件。
//    铺满屏幕的舞台层永远 ignoresMouseEvents = true；只有这个小窗口接事件，
//    所以「哪里能点到我们」完全由窗口服务器按这个小窗口的矩形判定，别处的点击不会经过我们的进程。

public enum PlayInput: Equatable {
    case down(p: CGPoint, t: Double)
    case move(p: CGPoint, t: Double)
    case up(p: CGPoint, t: Double)
}

public enum PlayOutput: Equatable {
    /// 开始拎。`at` 是按下的位置。
    case grabbed(at: CGPoint)
    case dragged(to: CGPoint)
    /// 松手，带着这个速度飞出去（pt/s，舞台坐标，y 向下）。
    case thrown(velocity: CGVector)
    /// 点了一下（没拖）。`count` 是连点到第几下。
    case petted(count: Int)
    /// 快速连点满了：彩蛋。
    case combo
}

public struct PointerPlay: Equatable {
    public struct Config: Equatable {
        /// 按下后移动超过这么多才算拖（不然是点）。
        public var dragThreshold: CGFloat = 4
        /// 按住不动超过这么久也算拎起来。
        public var holdToGrab: Double = 0.32
        /// 两次点击间隔不超过这么久才算连点。
        public var comboGap: Double = 0.45
        public var comboCount: Int = 5
        /// 估计松手速度用最近多长时间的采样。
        public var velocityWindow: Double = 0.08
        public var maxThrowSpeed: CGFloat = 4200
        /// 松手速度低于它就当作轻轻放下（速度清零，直接往下掉）。
        public var dropSpeed: CGFloat = 90
        public init() {}
    }
    public enum State: Equatable { case idle, pressed, dragging }

    public var cfg = Config()
    public private(set) var state: State = .idle
    private var pressAt: CGPoint = .zero
    private var pressTime: Double = 0
    private var samples: [Sample] = []
    private var clicks = 0
    private var lastClick = -Double.infinity
    struct Sample: Equatable { var t: Double; var p: CGPoint }

    public init() {}

    public var isHolding: Bool { state == .dragging }
    public var isPressed: Bool { state != .idle }

    public mutating func handle(_ input: PlayInput) -> [PlayOutput] {
        switch input {
        case let .down(p, t):
            state = .pressed
            pressAt = p
            pressTime = t
            samples = [Sample(t: t, p: p)]
            return []

        case let .move(p, t):
            guard state != .idle else { return [] }
            push(p, t)
            if state == .pressed {
                let d = ((p.x - pressAt.x) * (p.x - pressAt.x) + (p.y - pressAt.y) * (p.y - pressAt.y)).squareRoot()
                if d > cfg.dragThreshold || t - pressTime > cfg.holdToGrab {
                    state = .dragging
                    return [.grabbed(at: pressAt), .dragged(to: p)]
                }
                return []
            }
            return [.dragged(to: p)]

        case let .up(p, t):
            guard state != .idle else { return [] }
            push(p, t)
            let was = state
            state = .idle
            if was == .dragging {
                var v = PalPhysics.releaseVelocity(samples: samples.map { ($0.t, $0.p) },
                                                   window: cfg.velocityWindow, maxSpeed: cfg.maxThrowSpeed)
                if (v.dx * v.dx + v.dy * v.dy).squareRoot() < cfg.dropSpeed { v = .zero }
                samples = []
                return [.thrown(velocity: v)]
            }
            samples = []
            clicks = (t - lastClick <= cfg.comboGap) ? clicks + 1 : 1
            lastClick = t
            if clicks >= cfg.comboCount {
                clicks = 0
                return [.petted(count: cfg.comboCount), .combo]
            }
            return [.petted(count: clicks)]
        }
    }

    /// 每帧调一次：按住不动够久就转成拎起。
    public mutating func tick(now: Double) -> [PlayOutput] {
        if state == .pressed, now - pressTime > cfg.holdToGrab {
            state = .dragging
            return [.grabbed(at: pressAt)]
        }
        return []
    }

    /// 强制放手（比如舞台要关了）。
    public mutating func cancel() { state = .idle; samples = [] }

    /// 直接进入「拎着」：鼠标是在别处（展开面板里）按下的，角色一出现就已经在手上。之后照常喂移动 / 抬起。
    public mutating func beginDrag(at p: CGPoint, t: Double) {
        state = .dragging
        pressAt = p
        pressTime = t
        samples = [Sample(t: t, p: p)]
        clicks = 0
    }

    private mutating func push(_ p: CGPoint, _ t: Double) {
        if let l = samples.last, t <= l.t { samples[samples.count - 1] = Sample(t: l.t, p: p); return }
        samples.append(Sample(t: t, p: p))
        if samples.count > 64 { samples.removeFirst(samples.count - 64) }
    }
}

// MARK: - 岛内的「摸一下」

/// 角色还在岛里的时候，一次按下算什么。纯函数。
///
/// 现有逻辑：收起态下整块面板是穿透的，鼠标在胶囊上停 0.18 秒展开面板；展开后点卡片是跳转。
/// 不冲突的规则：只有按下的位置落在角色那一小块（外扩 3pt）里才算摸它，而且只在「收起」和「展开后顶上那条吉祥物条」
/// 这两种状态下算；卡片区域、回复面板、大动画期间一律按原来的走。
public enum IslandPetting {
    public enum Mode: Equatable { case hidden, compact, expanded, peek, reply }
    public enum Outcome: Equatable {
        /// 摸它（面板不展开、不跳转）。
        case pet
        /// 不归我们管：按原来的逻辑走（穿透 / 悬停展开 / 卡片跳转）。
        case passThrough
    }

    public static func hitRect(mascot: CGRect) -> CGRect { mascot.insetBy(dx: -3, dy: -3) }

    public static func decide(mode: Mode, point: CGPoint, mascot: CGRect?, headerBarVisible: Bool) -> Outcome {
        guard let m = mascot, hitRect(mascot: m).contains(point) else { return .passThrough }
        switch mode {
        case .compact: return .pet
        case .peek: return headerBarVisible ? .pet : .passThrough
        case .hidden, .expanded, .reply: return .passThrough
        }
    }

    /// 面板的鼠标穿透开关多一个条件：指针在角色那一小块里时不穿透（现有的 30Hz 轮询里加这一条）。
    public static func panelShouldAcceptMouse(mode: Mode, point: CGPoint, mascot: CGRect?, headerBarVisible: Bool) -> Bool {
        decide(mode: mode, point: point, mascot: mascot, headerBarVisible: headerBarVisible) == .pet
    }
}

// MARK: - 命中窗口什么时候在、什么时候跟

/// 实测（data/bench-ext240-*.txt）：每帧挪一次窗口很贵 —— 240Hz 下进程 CPU 从约 2% 涨到 12～13%，
/// 每帧多占主线程约 1 ms，掉过帧（最大帧间隔 34.5 ms）。
/// 而指针离角色很远时根本没人点得到它。所以：
/// - 指针离角色超过 `showRadius` 就把命中窗口收起来（不在屏，零开销）；
/// - 被拎着的时候不跟（拖拽 / 抬起事件本来就一直发给按下时的那个窗口）；
/// - 其余时候跟，但最多每 `minInterval` 挪一次，除非已经偏出 `slack`。
/// 纯逻辑，可单测。
public struct HitGate: Equatable {
    public enum Action: Equatable {
        case hide
        case keep
        /// 把命中块放到这个矩形（舞台坐标，已经含外扩）。
        case place(CGRect)
    }
    public var showRadius: CGFloat = 90
    public var hideRadius: CGFloat = 130
    public var minInterval: Double = 1.0 / 60
    public var slack: CGFloat = 3
    public var padding: CGFloat = 4
    public private(set) var shown = false
    private var lastMove = -Double.infinity
    private var lastRect = CGRect.null

    public init() {}

    /// `pointerDistance`：指针到角色身体矩形的最近距离（PointerSense.distance）。
    public mutating func decide(now: Double, pal: CGRect, pointerDistance: CGFloat, held: Bool, interactive: Bool = true) -> Action {
        guard interactive, !pal.isNull, pal.width > 0 else {
            shown = false
            lastRect = .null
            return .hide
        }
        if held, shown { return .keep }
        guard pointerDistance <= (shown ? hideRadius : showRadius) else {
            shown = false
            lastRect = .null
            return .hide
        }
        let want = pal.insetBy(dx: -padding, dy: -padding)
        if !shown {
            shown = true
            lastRect = want
            lastMove = now
            return .place(want)
        }
        let d = max(abs(want.minX - lastRect.minX), abs(want.minY - lastRect.minY),
                    abs(want.maxX - lastRect.maxX), abs(want.maxY - lastRect.maxY))
        if d == 0 { return .keep }
        if d > slack || now - lastMove >= minInterval {
            lastRect = want
            lastMove = now
            return .place(want)
        }
        return .keep
    }
}

// MARK: - 命中窗口

/// 不能成为 key / main 的无边框面板。配合 .nonactivatingPanel：点它不会激活我们的 App，
/// 也不会让下面那个 App 的窗口失去 key（它本来就不参与 key 窗口的竞争）。
public final class HitPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

public final class HitView: NSView {
    /// 事件 → 舞台坐标。默认用事件自己的窗口内坐标换算；拖拽过程中窗口在跟着角色动，
    /// 所以拎起之后真正的位置以每帧轮询 NSEvent.mouseLocation 为准，这里的坐标只用于「按下 / 抬起」。
    public var locate: ((NSEvent, NSView) -> CGPoint)?
    public var onInput: ((PlayInput) -> Void)?
    public private(set) var received = 0

    /// 面板永远不是 key 窗口，所以每一下都是「第一下点击」：必须收，不然点了没反应。
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }
    public override var acceptsFirstResponder: Bool { false }

    private func point(_ e: NSEvent) -> CGPoint { locate?(e, self) ?? .zero }
    private func time(_ e: NSEvent) -> Double { e.timestamp > 0 ? e.timestamp : CACurrentMediaTime() }

    public override func mouseDown(with e: NSEvent) { received += 1; onInput?(.down(p: point(e), t: time(e))) }
    public override func mouseDragged(with e: NSEvent) { received += 1; onInput?(.move(p: point(e), t: time(e))) }
    public override func mouseUp(with e: NSEvent) { received += 1; onInput?(.up(p: point(e), t: time(e))) }
}

/// 跟着角色走的小命中窗口。
public final class HitWindowController {
    public let space: StageSpace
    public private(set) var panel: HitPanel?
    public private(set) var view: HitView?
    public var onInput: ((PlayInput) -> Void)? { didSet { view?.onInput = onInput } }
    /// 命中块比角色身体每边多出多少。
    public var padding: CGFloat = 4
    /// 屏幕顶上这么高的一条（菜单栏）不放命中块：角色站在贴近菜单栏的窗口上时，不挡菜单栏的点击。
    public var keepOutTop: CGFloat = 0
    public private(set) var moves = 0
    private var lastRect = CGRect.null

    public init(space: StageSpace) { self.space = space }

    public var windowNumber: Int { panel?.windowNumber ?? 0 }

    public func open(level: NSWindow.Level, sharingType: NSWindow.SharingType = .none) {
        guard panel == nil else { return }
        autoreleasepool { build(level: level, sharingType: sharingType) }   // 理由同 StageController.open
    }

    private func build(level: NSWindow.Level, sharingType: NSWindow.SharingType) {
        let p = HitPanel(contentRect: NSRect(x: space.screenFrame.midX, y: space.screenFrame.midY, width: 40, height: 32),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = level
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovable = false
        p.isMovableByWindowBackground = false
        p.worksWhenModal = true
        p.animationBehavior = .none
        p.isExcludedFromWindowsMenu = true
        p.becomesKeyOnlyIfNeeded = true
        p.sharingType = sharingType            // 这个窗口本来就什么都不画
        // 关键：显式设成 false。全透明的窗口如果不显式设，窗口服务器会按「透明处穿透」把整块都让出去。
        p.ignoresMouseEvents = false
        let v = HitView(frame: NSRect(x: 0, y: 0, width: 40, height: 32))
        v.autoresizingMask = [.width, .height]
        let sp = space
        v.locate = { e, view in
            guard let w = view.window else { return .zero }
            return sp.fromAppKit(w.convertPoint(toScreen: e.locationInWindow))
        }
        v.onInput = onInput
        p.contentView = v
        panel = p
        view = v
    }

    /// 把命中块挪到角色身上（`rect` 是角色的身体矩形，舞台坐标）。只在位置变了的时候才真的动窗口。
    /// 每帧都调它 = 每帧挪窗口，贵；正式用法是走 `apply(HitGate.Action)`。
    public func follow(_ rect: CGRect, visible: Bool = true) {
        guard visible, !rect.isNull, rect.width > 0 else { return hide() }
        place(rect.insetBy(dx: -padding, dy: -padding))
    }

    public func apply(_ a: HitGate.Action) {
        switch a {
        case .hide: hide()
        case .keep: break
        case .place(let r): place(r)
        }
    }

    public var isShown: Bool { panel?.isVisible ?? false }

    public func hide() {
        guard let p = panel else { return }
        if p.isVisible { autoreleasepool { p.orderOut(nil) }; hides += 1 }
        lastRect = .null
    }
    public private(set) var hides = 0
    public private(set) var shows = 0

    /// `rect`：命中块的矩形（舞台坐标，已经含外扩）。
    public func place(_ rect: CGRect) {
        guard let p = panel else { return }
        var r = rect
        if r.minY < keepOutTop {
            let cut = keepOutTop - r.minY
            r = CGRect(x: r.minX, y: keepOutTop, width: r.width, height: r.height - cut)
        }
        guard r.height >= 6, r.width >= 6 else { return hide() }
        if r != lastRect {
            if r.size == lastRect.size {
                p.setFrameOrigin(space.toAppKit(r).origin)
            } else {
                p.setFrame(space.toAppKit(r), display: false)
            }
            lastRect = r
            moves += 1
        }
        if !p.isVisible { autoreleasepool { p.orderFrontRegardless() }; shows += 1 }
    }

    public func close() {
        guard let p = panel else { return }
        view?.onInput = nil
        panel = nil
        view = nil
        autoreleasepool {
            p.orderOut(nil)
            p.contentView = nil
            p.close()
        }
    }
}
