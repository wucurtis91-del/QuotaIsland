import AppKit
import SwiftUI
import QuartzCore
import IOSurface

// 像素舞台：吉祥物动画不走 SwiftUI 的 TimelineView + Canvas。
//
// 只要常驻视图树里存在间隔 ≤ 0.25 秒的 TimelineView 或 repeatForever 动画，
// NSHostingView 就会以每秒 230–360 次空转整树排版。
// 这里用每个窗口共享一个 CADisplayLink（60fps）的 NSView：
//   每帧把场景画进小位图（CGContext），与上一帧 memcmp 比较，
//   像素真变了才写入轮换的三张 IOSurface 之一，通过隐式事务赋给 layer.contents。

/// 同一个窗口内的多个 PixelStageView 共享一个 60fps CADisplayLink。
private final class WindowStageClock: NSObject {
    private final class WeakStage {
        weak var view: PixelStageView?
        init(_ view: PixelStageView) { self.view = view }
    }

    private static var clocks: [ObjectIdentifier: WindowStageClock] = [:]

    private let windowID: ObjectIdentifier
    private weak var window: NSWindow?
    private var link: CADisplayLink?
    private var entries: [ObjectIdentifier: WeakStage] = [:]

    private init(window: NSWindow) {
        self.windowID = ObjectIdentifier(window)
        self.window = window
        super.init()
    }

    static func register(_ view: PixelStageView, in window: NSWindow) {
        let wid = ObjectIdentifier(window)
        let clock = clocks[wid] ?? {
            let c = WindowStageClock(window: window)
            clocks[wid] = c
            return c
        }()
        clock.entries[ObjectIdentifier(view)] = WeakStage(view)
        clock.ensureLink()
    }

    static func unregister(viewID: ObjectIdentifier, windowID: ObjectIdentifier) {
        guard let clock = clocks[windowID] else { return }
        clock.entries.removeValue(forKey: viewID)
        clock.pruneAndStopIfEmpty()
    }

    private func ensureLink() {
        guard link == nil, let window else { return }
        let l = window.displayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func pruneAndStopIfEmpty() {
        entries = entries.filter { $0.value.view != nil }
        if entries.isEmpty || window == nil {
            link?.invalidate()
            link = nil
            Self.clocks.removeValue(forKey: windowID)
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        let ahead = max(0, min(0.1, l.targetTimestamp - CACurrentMediaTime()))
        let date = Date(timeIntervalSinceReferenceDate: CFAbsoluteTimeGetCurrent() + ahead)
        var live: [PixelStageView] = []
        live.reserveCapacity(entries.count)
        var hasDead = false
        for box in entries.values {
            if let v = box.view {
                live.append(v)
            } else {
                hasDead = true
            }
        }
        if hasDead { pruneAndStopIfEmpty() }
        for v in live where v.active && v.window != nil {
            v.renderFrame(date)
        }
    }
}

final class PixelStageView: NSView {
    var label = "stage"
    /// 画一帧：画笔、舞台大小（点）、目标上屏时刻、本帧要记录的吉祥物矩形（左上原点，单位点）。
    var scene: ((Painter, CGSize, Date, inout [AgentKind: CGRect]) -> Void)?
    var active = true {
        didSet {
            if active != oldValue {
                if !active {
                    mascotRects.removeAll()
                    mascotHomes.removeAll()
                    sessionHomes.removeAll()
                    if Self.primaryStageView === self { Self.primaryStageView = nil }
                }
                syncLink()
            }
        }
    }
    struct MascotHomeSlot {
        var rect: CGRect
        var cell: CGFloat
    }

    /// 当前帧舞台内各只吉祥物的实际矩形（舞台视图坐标系，左上原点，单位点；主线程读写，供后续「出岛」使用）。
    var mascotRects: [AgentKind: CGRect] = [:]
    /// 当前帧各只吉祥物的 stand 基准槽位与格子大小（即便已出岛隐藏也保留，供回岛对准用）。
    var mascotHomes: [AgentKind: MascotHomeSlot] = [:]
    /// 同上，按会话记（每个画出来的会话都有，不只每家第一只）：从面板拖出去的那几只回岛时对准自己的位置。
    var sessionHomes: [String: MascotHomeSlot] = [:]
    /// 主紧凑舞台视图引用（label == "stage"），供出岛与岛内摸一摸查询实测坐标。
    static weak var primaryStageView: PixelStageView?
    /// 正在绘制的舞台视图在屏幕坐标系（AppKit 左下原点）下的矩形，供看鼠标与出岛使用。
    static var drawingScreenRect: CGRect = .zero
    fileprivate static var drawingHomes: [AgentKind: MascotHomeSlot] = [:]
    fileprivate static var drawingSessionHomes: [String: MascotHomeSlot] = [:]

    private var registeredWindowID: ObjectIdentifier?
    private var ctx: CGContext?
    private var cur: UnsafeMutableRawPointer?
    private var prev: UnsafeMutableRawPointer?
    private var bufW = 0, bufH = 0, bufScale: CGFloat = 0
    /// 交给图层的三张轮换共享表面（渲染服务器直接读取，避免每帧整图拷贝）。
    private var surfaces: [IOSurface] = []
    private var surfIndex = 0

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .bottomLeft
        layer?.magnificationFilter = .nearest
        layer?.minificationFilter = .nearest
        layer?.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull()]
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if Self.primaryStageView === self { Self.primaryStageView = nil }
        if let wid = registeredWindowID {
            let vid = ObjectIdentifier(self)
            if Thread.isMainThread {
                WindowStageClock.unregister(viewID: vid, windowID: wid)
            } else {
                DispatchQueue.main.async {
                    WindowStageClock.unregister(viewID: vid, windowID: wid)
                }
            }
        }
        cur?.deallocate()
        prev?.deallocate()
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncLink()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if active, window != nil {
            renderFrame(Date())
        }
    }

    private func syncLink() {
        let wantID = (active && window != nil) ? window.map(ObjectIdentifier.init) : nil
        if registeredWindowID != wantID {
            if let oldID = registeredWindowID {
                WindowStageClock.unregister(viewID: ObjectIdentifier(self), windowID: oldID)
                registeredWindowID = nil
            }
            if let win = window, active {
                if label == "stage" { Self.primaryStageView = self }
                WindowStageClock.register(self, in: win)
                registeredWindowID = ObjectIdentifier(win)
                renderFrame(Date())
            } else if Self.primaryStageView === self {
                Self.primaryStageView = nil
            }
        }
    }

    fileprivate func renderFrame(_ date: Date) {
        guard let layer, let scene, let window else { return }
        let scale = window.backingScaleFactor
        let size = bounds.size
        let pw = Int((size.width * scale).rounded(.up))
        let ph = Int((size.height * scale).rounded(.up))
        guard pw > 0, ph > 0, pw < 4096, ph < 4096 else { return }
        let n = pw * ph * 4

        if pw != bufW || ph != bufH || scale != bufScale || ctx == nil {
            cur?.deallocate()
            prev?.deallocate()
            cur = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16)
            prev = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16)
            memset(prev!, 0xFF, n)       // 保证首帧一定算「变了」
            bufW = pw; bufH = ph; bufScale = scale
            ctx = CGContext(data: cur, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                            space: PixelStageView.space, bitmapInfo: PixelStageView.bitmapInfo)
            surfaces.removeAll()
            surfIndex = 0
            for _ in 0..<3 {
                if let sf = IOSurface(properties: [.width: pw, .height: ph, .bytesPerElement: 4,
                                                   .pixelFormat: UInt32(0x42475241)]) { // 'BGRA'
                    // 色彩空间用名字标，避免渲染服务器每帧重新解析属性表。
                    IOSurfaceSetValue(unsafeBitCast(sf, to: IOSurfaceRef.self), "IOSurfaceColorSpace" as CFString, CGColorSpace.sRGB)
                    surfaces.append(sf)
                }
            }
        }

        guard let ctx, let cur, let prev else { return }
        memset(cur, 0, n)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale) // 与 SwiftUI Canvas 一致：原点左上，y 朝下，单位点
        var rects: [AgentKind: CGRect] = [:]
        PixelStageView.drawingHomes.removeAll(keepingCapacity: true)
        PixelStageView.drawingSessionHomes.removeAll(keepingCapacity: true)
        PixelStageView.drawingScreenRect = window.convertToScreen(convert(bounds, to: nil))
        scene(Painter(cg: ctx), size, date, &rects)
        ctx.restoreGState()
        mascotRects = rects
        if label == "stage" {
            Self.primaryStageView = self
            mascotHomes = PixelStageView.drawingHomes
            sessionHomes = PixelStageView.drawingSessionHomes
        }

        if memcmp(cur, prev, n) == 0 { return }
        memcpy(prev, cur, n)

        if surfaces.count == 3 {
            let sf = surfaces[surfIndex]
            surfIndex = (surfIndex + 1) % 3
            sf.lock(options: [], seed: nil)
            let stride = sf.bytesPerRow
            let base = sf.baseAddress
            if stride == pw * 4 {
                memcpy(base, cur, n)
            } else {
                for row in 0..<ph {
                    memcpy(base + row * stride, cur + row * pw * 4, pw * 4)
                }
            }
            sf.unlock(options: [], seed: nil)
            // 走本轮 runloop 隐式事务（layer.actions 已关闭 contents/contentsScale 隐式动画）。
            if layer.contentsScale != scale { layer.contentsScale = scale }
            layer.contents = sf
            return
        }

        guard let data = CFDataCreate(nil, cur.assumingMemoryBound(to: UInt8.self), n),
              let provider = CGDataProvider(data: data),
              let img = CGImage(width: pw, height: ph, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pw * 4,
                                space: PixelStageView.space, bitmapInfo: CGBitmapInfo(rawValue: PixelStageView.bitmapInfo),
                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return }
        if layer.contentsScale != scale { layer.contentsScale = scale }
        layer.contents = img
    }

    /// 把某只吉祥物在舞台里的实测矩形换算为 AppKit 全局屏幕坐标并对齐设备像素，供出岛舞台同帧交接使用。
    func screenMascotBox(for agent: AgentKind) -> StageMascotBox? {
        guard active, let window, let screen = window.screen ?? NSScreen.main else { return nil }
        guard let slot = mascotHomes[agent], slot.rect.width > 0, slot.rect.height > 0 else { return nil }
        let bufHpt = (bufH > 0 && bufScale > 0) ? (CGFloat(bufH) / bufScale) : bounds.height
        let viewRect = NSRect(x: slot.rect.minX, y: bufHpt - slot.rect.maxY, width: slot.rect.width, height: slot.rect.height)
        let winRect = convert(viewRect, to: nil)
        let raw = window.convertToScreen(winRect)
        let s = screen.backingScaleFactor
        func snap(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }
        let snapped = CGRect(x: snap(raw.minX), y: snap(raw.minY), width: snap(raw.width), height: snap(raw.height))
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        return StageMascotBox(agent: agent, rect: snapped, cell: slot.cell, displayID: displayID)
    }

    /// 同 `screenMascotBox(for:)`，按会话取：这个会话在岛上画在哪（AppKit 全局坐标）。没画出来返回 nil。
    func screenMascotBox(forSession key: String, agent: AgentKind) -> StageMascotBox? {
        guard let slot = sessionHomes[key] else { return nil }
        return screenBox(slot: slot, agent: agent)
    }

    /// 岛上随便哪一只的位置：这个会话没画在岛上（岛样式只画第一只）时，往这里回去。
    func anyScreenMascotBox(agent: AgentKind) -> StageMascotBox? {
        guard let slot = sessionHomes.values.min(by: { $0.rect.minX < $1.rect.minX }) else { return nil }
        return screenBox(slot: slot, agent: agent)
    }

    private func screenBox(slot: MascotHomeSlot, agent: AgentKind) -> StageMascotBox? {
        guard active, let window, let screen = window.screen ?? NSScreen.main else { return nil }
        guard slot.rect.width > 0, slot.rect.height > 0 else { return nil }
        let bufHpt = (bufH > 0 && bufScale > 0) ? (CGFloat(bufH) / bufScale) : bounds.height
        let viewRect = NSRect(x: slot.rect.minX, y: bufHpt - slot.rect.maxY, width: slot.rect.width, height: slot.rect.height)
        let raw = window.convertToScreen(convert(viewRect, to: nil))
        let s = screen.backingScaleFactor
        func snap(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }
        let snapped = CGRect(x: snap(raw.minX), y: snap(raw.minY), width: snap(raw.width), height: snap(raw.height))
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        return StageMascotBox(agent: agent, rect: snapped, cell: slot.cell, displayID: displayID)
    }

    /// 把当前未出岛的可见吉祥物矩形换算成目标窗口内的左上原点坐标，供岛内摸一摸命中判定使用。
    func panelMascotRects(in targetWindow: NSWindow) -> [AgentKind: CGRect] {
        guard active, let window, window === targetWindow else { return [:] }
        let bufHpt = (bufH > 0 && bufScale > 0) ? (CGFloat(bufH) / bufScale) : bounds.height
        let winH = targetWindow.frame.height
        var out: [AgentKind: CGRect] = [:]
        for (agent, r) in mascotRects where r.width > 0 && r.height > 0 {
            let viewRect = NSRect(x: r.minX, y: bufHpt - r.maxY, width: r.width, height: r.height)
            let winRect = convert(viewRect, to: nil)
            out[agent] = CGRect(x: winRect.minX, y: winH - winRect.maxY, width: winRect.width, height: winRect.height)
        }
        return out
    }

    /// 同上，按会话取各只的站位（stand 姿势的身体框；拖出去的也保留），换成目标窗口内的左上原点坐标：
    /// 岛上同一家有好几只时，用来认出按住的是哪一只。
    func panelSessionRects(in targetWindow: NSWindow) -> [String: CGRect] {
        guard active, let window, window === targetWindow else { return [:] }
        let bufHpt = (bufH > 0 && bufScale > 0) ? (CGFloat(bufH) / bufScale) : bounds.height
        let winH = targetWindow.frame.height
        var out: [String: CGRect] = [:]
        for (key, slot) in sessionHomes where slot.rect.width > 0 && slot.rect.height > 0 {
            let r = slot.rect
            let winRect = convert(NSRect(x: r.minX, y: bufHpt - r.maxY, width: r.width, height: r.height), to: nil)
            out[key] = CGRect(x: winRect.minX, y: winH - winRect.maxY, width: winRect.width, height: winRect.height)
        }
        return out
    }
}

struct PixelStage: NSViewRepresentable {
    var label: String = "stage"
    var active: Bool = true
    private let renderScene: (Painter, CGSize, Date, inout [AgentKind: CGRect]) -> Void

    init(label: String = "stage", active: Bool = true, scene: @escaping (Painter, CGSize, Date) -> Void) {
        self.label = label
        self.active = active
        self.renderScene = { P, size, now, _ in scene(P, size, now) }
    }

    init(label: String = "stage", active: Bool = true, scene: @escaping (Painter, CGSize, Date, inout [AgentKind: CGRect]) -> Void) {
        self.label = label
        self.active = active
        self.renderScene = scene
    }

    func makeNSView(context: Context) -> PixelStageView {
        let v = PixelStageView(frame: .zero)
        v.label = label
        v.scene = renderScene
        v.active = active
        return v
    }

    func updateNSView(_ v: PixelStageView, context: Context) {
        v.label = label
        v.scene = renderScene
        v.active = active
    }
}

/// 各处舞台画什么（GraphicsContext / CGContext 双后端画笔通用）。
enum StageScenes {
    /// 收起态 / 展开态顶栏左耳的吉祥物；返回每只吉祥物在舞台视图内的矩形（左上原点，单位点）。
    @discardableResult
    /// barH：药丸的高度（舞台视图可以比药丸高，好让吉祥物落到面板里）；baseY：脚线，不给就站在药丸里原来的位置。
    static func compact(_ P: Painter, size: CGSize, now: Date, store: SessionStore, monitor: MonitorHub, single: Bool,
                        barH: CGFloat? = nil, baseY groundY: CGFloat? = nil) -> [AgentKind: CGRect] {
        let sessions = store.visibleSessions
        let onStage = single ? Array(sessions.prefix(1)) : Array(sessions.prefix(4))
        let t = now.timeIntervalSinceReferenceDate
        let slotW = size.width / CGFloat(max(1, onStage.count))
        let barH = barH ?? size.height
        let baseY = groundY ?? StageScenes.restBaseY(barH: barH)
        var rects: [AgentKind: CGRect] = [:]
        func slotHomeX(_ idx: Int) -> CGFloat {
            let s = onStage[idx]
            let sx = 8 + CGFloat(idx) * slotW
            if let pack = MascotPacks.pack(s.agent) {
                let st = pack.poses[Int(pack.stand)]
                let h = CGFloat(pack.standVisibleH)
                let c: CGFloat = h * 2 > barH - 6 ? (barH - 6) / h : 2
                return sx + c + CGFloat(st.ax) * c
            }
            let (gw, gh) = Sprites.size(s.agent)
            let c: CGFloat = CGFloat(gh) * 2 > barH - 6 ? (barH - 6) / CGFloat(gh) : 2
            return sx + c + CGFloat(gw / 2) * c
        }
        for (i, s) in onStage.enumerated() {
            let act = store.currentActivity(s, now: now, index: i)
            let e = CGFloat(min(1, now.timeIntervalSince(s.enteredAt) / 0.7))
            let ease = 1 - pow(1 - e, 3)
            let slotX = 8 + CGFloat(i) * slotW
            let slide = (1 - ease) * max(0, size.width - slotX)
            let opacity = Double(0.3 + 0.7 * ease)
            let mood = monitor.mood(for: s.agent)
            let box: MascotBox
            if let pack = MascotPacks.pack(s.agent) {
                let st = pack.poses[Int(pack.stand)]
                let h = CGFloat(pack.standVisibleH)
                let cell: CGFloat = h * 2 > barH - 6 ? (barH - 6) / h : 2
                let homeX = slotX + cell + CGFloat(st.ax) * cell
                let isPrimary = PixelStageView.drawingHomes[s.agent] == nil
                let sb = PackPainterMath.poseBox(st, homeX: homeX + slide, baseY: baseY, cell: cell)
                let slot = PixelStageView.MascotHomeSlot(
                    rect: CGRect(x: sb.x, y: sb.y, width: sb.w, height: sb.h),
                    cell: cell
                )
                if isPrimary {
                    PixelStageView.drawingHomes[s.agent] = slot
                }
                PixelStageView.drawingSessionHomes[s.key] = slot
                var roomL = max(0, Int(floor(homeX / cell)))
                var roomR = max(0, Int(floor((size.width - homeX) / cell)) - 1)
                if onStage.count > 1 {
                    if i > 0 {
                        let dL = Int(floor((homeX - slotHomeX(i - 1)) / cell))
                        roomL = min(roomL, max(0, dL / 2))
                    }
                    if i + 1 < onStage.count {
                        let dR = Int(floor((slotHomeX(i + 1) - homeX) / cell))
                        roomR = min(roomR, max(0, dR / 2))
                    }
                }
                if let b = MascotDirector.shared.drawCompact(
                    P.moved(x: slide, y: 0), session: s, index: i, base: act, mood: mood,
                    now: now, homeX: homeX, baseY: baseY, cell: cell,
                    roomL: roomL, roomR: roomR, opacity: opacity, isPrimary: isPrimary
                ) {
                    box = b
                } else {
                    let (_, gh) = Sprites.size(s.agent)
                    let p: CGFloat = CGFloat(gh) * 2 > barH - 6 ? (barH - 6) / CGFloat(gh) : 2
                    box = MascotRenderer.scene(P.moved(x: slide, y: 0), s.agent, act, slotX: slotX, slotW: max(36, slotW - 10),
                                               baseY: baseY, px: p, t: t, seed: i, mood: mood, opacity: opacity)
                }
            } else {
                let (gw, gh) = Sprites.size(s.agent)
                let p: CGFloat = CGFloat(gh) * 2 > barH - 6 ? (barH - 6) / CGFloat(gh) : 2
                if PixelStageView.drawingHomes[s.agent] == nil {
                    PixelStageView.drawingHomes[s.agent] = PixelStageView.MascotHomeSlot(
                        rect: CGRect(x: slotX + p + slide, y: baseY - CGFloat(gh) * p, width: CGFloat(gw) * p, height: CGFloat(gh) * p),
                        cell: p
                    )
                }
                box = MascotRenderer.scene(P.moved(x: slide, y: 0), s.agent, act, slotX: slotX, slotW: max(36, slotW - 10),
                                           baseY: baseY, px: p, t: t, seed: i, mood: mood, opacity: opacity)
            }
            if rects[s.agent] == nil {
                rects[s.agent] = CGRect(x: box.x + slide, y: box.y, width: box.w, height: box.h)
            }
            for pop in store.pops where pop.sessionKey == s.key {
                MascotRenderer.pop(P, pop.kind, x: box.x + box.w + slide + 2, baseY: baseY - 4, px: 1.6,
                                   age: now.timeIntervalSince(pop.start))
            }
        }
        MascotDirector.shared.endFrame(visibleKeys: onStage.count)
        return rects
    }

    /// 吉祥物在药丸里站着时的脚线（舞台坐标，左上原点）。
    static func restBaseY(barH: CGFloat) -> CGFloat { barH - max(3, (barH - 26) / 2) }

    /// 角落气泡里第二只。
    static func bubble(_ P: Painter, size sz: CGSize, now: Date, session s: PalSession, mood: PalMood) {
        if MascotStage.bubble(P, size: sz, now: now, session: s, mood: mood) { return }
        P.rect(0, 0, sz.width, sz.height, .black)
        let t = now.timeIntervalSinceReferenceDate
        let (gw, gh) = Sprites.size(s.agent)
        let p: CGFloat = min(2, (sz.height - 9) / CGFloat(max(gw, gh)))
        let w = CGFloat(gw) * p
        MascotRenderer.mascot(P, s.agent, x: (sz.width - w) / 2,
                              baseY: sz.height / 2 + CGFloat(gh) * p / 2 - (s.waiting ? CGFloat(abs(sin(t * 9))) * 2 : 0),
                              px: p, t: t, seed: 1, walking: false, mood: mood)
        if s.waiting { P.circle(sz.width - 5, 5, 4, MascotRenderer.red) }
    }

    /// 事件展开态（完成 / 归档 / 推送 / 等待 / 出错 / 欢迎）大动画。
    static func burst(_ P: Painter, burst: Burst, size: CGSize, now: Date, mood: PalMood) {
        if let special = burst.moment,
           ProjectMoments.draw(P,moment:special,age:now.timeIntervalSince(burst.start),
                               reduceMotion:NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) { return }
        if MascotStage.burst(P, burst: burst, size: size, now: now) { return }
        MascotRenderer.burstScene(P, burst, size: size, t: now.timeIntervalSinceReferenceDate, mood: mood)
    }

    /// 迷你小吉祥物。
    static func mini(_ P: Painter, size: CGSize, now: Date, agent: AgentKind, mood: PalMood, seed: Int) {
        if MascotStage.mini(P, size: size, agent: agent) { return }
        let (gw, gh) = Sprites.size(agent)
        let p = min(2.2, min((size.width - 2) / CGFloat(gw), (size.height - 2) / CGFloat(gh)))
        MascotRenderer.mascot(P, agent, x: (size.width - CGFloat(gw) * p) / 2,
                              baseY: size.height - 1, px: p, t: now.timeIntervalSinceReferenceDate,
                              seed: seed, walking: false, mood: mood)
    }
}

/// 顶栏吉祥物脚线的缓动：面板展开时落到分段开关的上沿，收起时回到药丸里。
/// 在舞台自己的 60fps 时钟里按帧推进，不触发 SwiftUI 重排。
final class PerchEase {
    private var y: CGFloat?
    private var last: Date?

    func step(to target: CGFloat, now: Date) -> CGFloat {
        guard let cur = y, let l = last else { y = target; last = now; return target }
        let dt = min(0.05, max(0, now.timeIntervalSince(l)))
        last = now
        var next = cur + (target - cur) * CGFloat(1 - exp(-dt * 16))   // 约 0.2 秒落定
        if abs(target - next) < 0.25 { next = target }
        y = next
        return (next * 2).rounded() / 2                                 // 对齐半点，像素不发虚
    }
}
