import AppKit
import CoreGraphics

/// 舞台坐标系：以「目标屏幕」左上角为原点，y 向下，单位 pt。
///
/// 选这个方向是因为岛面板的布局（IslandLayout.rect）、CGWindowList 的窗口边界、辅助功能读到的位置
/// 全都是「左上原点、y 向下」；只有 AppKit 的屏幕 / 窗口 frame 和 NSEvent.mouseLocation 是「左下原点、y 向上」。
///
/// 三套坐标：
/// - AppKit 全局：原点在主屏（NSScreen.screens[0]，不是 NSScreen.main）左下角，y 向上。
/// - CG 全局：原点在主屏左上角，y 向下。`yCG = primaryHeight - yAppKit`。
/// - 舞台：目标屏左上角为原点，y 向下。
///
/// 全部以 pt 计。不同缩放（1x / 2x / 3x）只影响「落在整数像素上」的取整（`snap`），不影响任何几何。
public struct StageSpace: Equatable {
    /// 目标屏幕的 frame（AppKit 全局）。
    public let screenFrame: CGRect
    /// 目标屏幕的 visibleFrame（AppKit 全局；去掉菜单栏和程序坞）。
    public let visibleFrame: CGRect
    /// 主屏（screens[0]）的高度，用来在 AppKit 全局和 CG 全局之间翻转 y。
    public let primaryHeight: CGFloat
    /// backingScaleFactor。
    public let scale: CGFloat
    /// 这块屏幕的最高刷新率（NSScreen.maximumFramesPerSecond）。
    public let maxFPS: Int
    public let displayID: CGDirectDisplayID
    /// 屏幕顶部安全区（有开孔的屏幕 > 0）。
    public let safeTop: CGFloat
    /// 开孔矩形（舞台坐标）；没有开孔时是屏幕顶部正中宽度为 0、高度为菜单栏高度的矩形（和 ScreenGeometry.detect 一致）。
    public let cutout: CGRect
    public let hasCutout: Bool

    public init(screenFrame: CGRect, visibleFrame: CGRect, primaryHeight: CGFloat, scale: CGFloat,
                maxFPS: Int, displayID: CGDirectDisplayID, safeTop: CGFloat, cutout: CGRect, hasCutout: Bool) {
        self.screenFrame = screenFrame
        self.visibleFrame = visibleFrame
        self.primaryHeight = primaryHeight
        self.scale = scale
        self.maxFPS = maxFPS
        self.displayID = displayID
        self.safeTop = safeTop
        self.cutout = cutout
        self.hasCutout = hasCutout
    }

    public init(screen s: NSScreen) {
        let f = s.frame
        let primaryH = NSScreen.screens.first?.frame.height ?? f.height
        var cut: CGRect
        var has = false
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            let x0 = l.maxX - f.minX, x1 = r.minX - f.minX
            cut = CGRect(x: x0, y: 0, width: max(0, x1 - x0), height: s.safeAreaInsets.top)
            has = cut.width > 0
        } else {
            let menuBar = f.maxY - s.visibleFrame.maxY
            cut = CGRect(x: f.width / 2, y: 0, width: 0, height: menuBar > 0 ? menuBar : 24)
        }
        let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        self.init(screenFrame: f, visibleFrame: s.visibleFrame, primaryHeight: primaryH,
                  scale: s.backingScaleFactor, maxFPS: s.maximumFramesPerSecond, displayID: id,
                  safeTop: s.safeAreaInsets.top, cutout: cut, hasCutout: has)
    }

    public var size: CGSize { screenFrame.size }

    /// 目标屏幕在 CG 全局坐标里的矩形（等于 CGDisplayBounds(displayID)）。
    public var cgFrame: CGRect {
        CGRect(x: screenFrame.minX, y: primaryHeight - screenFrame.maxY, width: screenFrame.width, height: screenFrame.height)
    }

    // MARK: AppKit 全局 ↔ 舞台

    public func fromAppKit(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - screenFrame.minX, y: screenFrame.maxY - p.y)
    }
    public func toAppKit(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x + screenFrame.minX, y: screenFrame.maxY - p.y)
    }
    /// 舞台矩形 → AppKit 全局矩形（给 NSWindow.setFrame 用）。
    public func toAppKit(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX + screenFrame.minX, y: screenFrame.maxY - r.maxY, width: r.width, height: r.height)
    }
    public func fromAppKit(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX - screenFrame.minX, y: screenFrame.maxY - r.maxY, width: r.width, height: r.height)
    }

    // MARK: CG 全局 ↔ 舞台

    public func fromCG(_ p: CGPoint) -> CGPoint {
        let o = cgFrame.origin
        return CGPoint(x: p.x - o.x, y: p.y - o.y)
    }
    public func toCG(_ p: CGPoint) -> CGPoint {
        let o = cgFrame.origin
        return CGPoint(x: p.x + o.x, y: p.y + o.y)
    }
    public func fromCG(_ r: CGRect) -> CGRect { r.offsetBy(dx: -cgFrame.minX, dy: -cgFrame.minY) }
    public func toCG(_ r: CGRect) -> CGRect { r.offsetBy(dx: cgFrame.minX, dy: cgFrame.minY) }

    // MARK: 舞台 → 铺满屏幕的未翻转视图 / 图层（左下原点）

    public func toLayer(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: size.height - p.y) }

    // MARK: 像素对齐

    /// 把一个 pt 值取整到这块屏幕的整数设备像素上。
    public func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
    public func snap(_ p: CGPoint) -> CGPoint { CGPoint(x: snap(p.x), y: snap(p.y)) }
    /// 一格像素的边长取整到整数设备像素（至少 1 像素）。2x 屏上 2pt→4px、2.5pt→5px、3pt→6px。
    public func snapCell(_ cell: CGFloat) -> CGFloat { max(1, (cell * scale).rounded()) / scale }

    // MARK: 菜单栏 / 程序坞

    /// 菜单栏高度（自动隐藏菜单栏时为 0）。
    public var menuBarHeight: CGFloat { max(0, screenFrame.maxY - visibleFrame.maxY) }

    // MARK: 选屏

    /// 和 IslandPals 的 ScreenGeometry.targetScreen 同一条规则：出走发生在岛所在的那块屏幕上。
    public static func targetScreen(followPointer: Bool) -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        if followPointer {
            let mouse = NSEvent.mouseLocation
            if let under = screens.first(where: { $0.frame.contains(mouse) }) { return under }
        }
        return screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? screens[0]
    }

    public static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
    }
}
