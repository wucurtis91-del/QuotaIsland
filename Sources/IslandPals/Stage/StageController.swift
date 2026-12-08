import AppKit
import QuartzCore

// 岛外舞台：一块铺满目标屏幕的透明、鼠标穿透、不抢焦点的面板。只在一次「出走」期间存在，演完销毁。
//
// 层级：岛面板在 mainMenu+3（= 27）。舞台放在它上面一级（28）：
//   普通窗口 0 < 程序坞 20 < 菜单栏 24 < 状态栏图标 25 < 系统灵动岛那层 26 < 岛面板 27 < 舞台 28 < 命中窗口 29 < 弹出菜单 101
// - 必须在岛面板之上：角色从岛里出来的那一帧要画在黑色胶囊的前面，否则会被胶囊挡住；
// - 在菜单栏之上：角色要从屏幕最顶上出来、回去；
// - 在弹出菜单之下：用户点开任何菜单，菜单都盖在角色上面，不碍事。

public final class StagePanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

public final class StageController: NSObject {

    public struct Config {
        public var level: NSWindow.Level = StageController.stageLevel
        /// .none：默认不出现在系统截图与录屏里；用户在设置里打开「允许出现在截图和录屏里」后才改 .readOnly。
        public var sharingType: NSWindow.SharingType = .none
        /// 帧率上限；nil = 跟着显示器的最高刷新率。
        public var fpsCap: Int? = nil
        public init() {}
    }

    /// IslandWindow.swift 里岛面板的层级：CGWindowLevelForKey(.mainMenuWindow) + 3。
    public static let islandPanelLevel = Int(CGWindowLevelForKey(.mainMenuWindow)) + 3
    public static let stageLevel = NSWindow.Level(rawValue: islandPanelLevel + 1)
    public static let hitLevel = NSWindow.Level(rawValue: islandPanelLevel + 2)

    public let space: StageSpace
    public let config: Config
    public private(set) var panel: StagePanel?
    /// 铺满屏幕的根图层（左下原点）。本身没有内容，不占显存；往里加小图层。
    public private(set) var root: CALayer?
    public private(set) var isOpen = false

    /// 每个显示帧回调一次。`now` 是这一帧将要上屏的时刻（CACurrentMediaTime 的时基），`dt` 是和上一帧的间隔。
    public var onFrame: ((_ now: CFTimeInterval, _ dt: CFTimeInterval) -> Void)?
    private var link: CADisplayLink?
    private var lastTarget: CFTimeInterval = 0
    private weak var screen: NSScreen?

    // 帧节奏统计
    public private(set) var frames = 0
    public private(set) var intervals: [Double] = []
    public var recordIntervals = false

    public init(screen: NSScreen, config: Config = Config()) {
        self.screen = screen
        self.space = StageSpace(screen: screen)
        self.config = config
        super.init()
    }

    public var windowNumber: Int { panel?.windowNumber ?? 0 }
    /// 最近一帧的上屏时刻（还没出过帧就是现在）。
    public var lastFrameTime: CFTimeInterval { lastTarget > 0 ? lastTarget : CACurrentMediaTime() }

    /// 建窗口并显示。不会激活 App，不会成为 key 窗口。
    /// `content`：默认是我们自己的图层宿主视图；传别的视图进来只是为了做渲染方式的对比实验。
    /// `show: false` 只建不显示（给不上屏的生命周期检查用）。
    public func open(content: NSView? = nil, show: Bool = true) {
        guard !isOpen else { return }
        // 包一层池：建窗口 / orderFront 会产生 autorelease 的引用。如果调用方不在运行循环的回调里
        // （比如 App 启动早期），这些引用会落进永远不清的最外层池，窗口关了以后还在窗口服务器里登记着（实测：data/leakcheck-offscreen*.txt）。
        autoreleasepool { build(content: content, show: show) }
    }

    private func build(content: NSView?, show: Bool) {
        let p = StagePanel(contentRect: space.screenFrame, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true                 // 整块永远穿透
        p.level = config.level
        // 所有桌面都在；不参与调度中心 / 窗口切换；允许出现在全屏空间（虽然全屏时我们根本不出走）
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovable = false
        p.worksWhenModal = true
        p.animationBehavior = .none
        p.isExcludedFromWindowsMenu = true
        p.sharingType = config.sharingType
        p.setFrame(space.screenFrame, display: false)

        if let content {
            content.frame = NSRect(origin: .zero, size: space.size)
            p.contentView = content
        } else {
            // 图层宿主视图：先给 layer 再开 wantsLayer，这个图层就归我们管
            let v = NSView(frame: NSRect(origin: .zero, size: space.size))
            let r = CALayer()
            r.frame = CGRect(origin: .zero, size: space.size)
            r.contentsScale = space.scale
            r.actions = ["sublayers": NSNull()]
            v.layer = r
            v.wantsLayer = true
            p.contentView = v
            root = r
        }
        if show { p.orderFrontRegardless() }

        panel = p
        isOpen = true
    }

    /// 开始按显示器的节奏回调 onFrame。
    public func startClock() {
        guard link == nil, let screen else { return }
        let l = screen.displayLink(target: self, selector: #selector(step(_:)))
        if let cap = config.fpsCap {
            let f = Float(cap)
            l.preferredFrameRateRange = CAFrameRateRange(minimum: f, maximum: f, preferred: f)
        }
        lastTarget = 0
        l.add(to: .main, forMode: .common)
        link = l
    }

    public func stopClock() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ l: CADisplayLink) {
        let now = l.targetTimestamp
        let dt = lastTarget > 0 ? now - lastTarget : l.duration
        lastTarget = now
        frames += 1
        if recordIntervals { intervals.append(dt) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        onFrame?(now, min(dt, 0.1))
        CATransaction.commit()
    }

    /// 关掉并销毁。之后这个对象不再持有任何窗口、定时器、图层。
    public func close() {
        stopClock()
        onFrame = nil
        guard let p = panel else { isOpen = false; return }
        root?.sublayers?.forEach { $0.removeAllAnimations(); $0.removeFromSuperlayer() }
        panel = nil
        root = nil
        isOpen = false
        autoreleasepool {
            p.orderOut(nil)
            p.contentView = nil
            p.close()
        }
    }

    deinit { link?.invalidate() }
}
