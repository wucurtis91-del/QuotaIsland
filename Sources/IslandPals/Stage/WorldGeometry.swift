import AppKit
import ApplicationServices
import CoreGraphics

// MARK: - 屏幕上别的窗口

/// CGWindowList 里的一条在屏窗口。边界是 CG 全局坐标（主屏左上原点，y 向下）。
public struct WindowInfo: Equatable {
    public var id: CGWindowID
    public var pid: pid_t
    public var owner: String
    public var layer: Int
    public var bounds: CGRect
    public var alpha: Double
    /// 没有屏幕录制权限时，别的 App 的窗口拿不到标题（nil）。几何用不着它。
    public var name: String?
    /// kCGWindowSharingState：0 = none，1 = readOnly，2 = readWrite。
    public var sharing: Int

    public init(id: CGWindowID, pid: pid_t, owner: String, layer: Int, bounds: CGRect,
                alpha: Double = 1, name: String? = nil, sharing: Int = 1) {
        self.id = id; self.pid = pid; self.owner = owner; self.layer = layer
        self.bounds = bounds; self.alpha = alpha; self.name = name; self.sharing = sharing
    }
}

public enum WindowScanner {
    /// 当前在屏的窗口，**从前到后**（CGWindowListCopyWindowInfo 的返回顺序就是前后顺序）。
    /// 不需要屏幕录制权限：边界、层级、所属进程都给；只有别的 App 的窗口标题不给。
    public static func onScreen(includeDesktop: Bool = false) -> [WindowInfo] {
        var opts: CGWindowListOption = [.optionOnScreenOnly]
        if !includeDesktop { opts.insert(.excludeDesktopElements) }
        return list(opts)
    }

    /// 某个进程名下的全部窗口（含不在屏的），用来查有没有泄漏。
    public static func all(ofPID pid: pid_t) -> [WindowInfo] {
        list([.optionAll]).filter { $0.pid == pid }
    }

    public static func list(_ opts: CGWindowListOption) -> [WindowInfo] {
        guard let raw = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return [] }
        var out: [WindowInfo] = []
        out.reserveCapacity(raw.count)
        for d in raw {
            guard let id = (d[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (d[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bd = d[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: bd as CFDictionary) else { continue }
            out.append(WindowInfo(
                id: id, pid: pid,
                owner: d[kCGWindowOwnerName as String] as? String ?? "",
                layer: (d[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                bounds: b,
                alpha: (d[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
                name: d[kCGWindowName as String] as? String,
                sharing: (d[kCGWindowSharingState as String] as? NSNumber)?.intValue ?? 1))
        }
        return out
    }
}

// MARK: - 可以站的边

/// 一段可以站上去的水平边（舞台坐标：目标屏左上原点，y 向下）。
public struct Ledge: Equatable {
    public enum Kind: Equatable {
        case windowTop(id: CGWindowID, pid: pid_t)
        case dockTop
        case floor
    }
    public var kind: Kind
    public var y: CGFloat
    public var x0: CGFloat
    public var x1: CGFloat

    public init(kind: Kind, y: CGFloat, x0: CGFloat, x1: CGFloat) {
        self.kind = kind; self.y = y; self.x0 = x0; self.x1 = x1
    }
    public var width: CGFloat { x1 - x0 }
    public var midX: CGFloat { (x0 + x1) / 2 }
    public func contains(x: CGFloat) -> Bool { x >= x0 && x <= x1 }
    public func clamp(x: CGFloat, margin: CGFloat = 0) -> CGFloat {
        let lo = x0 + margin, hi = x1 - margin
        return lo <= hi ? min(max(x, lo), hi) : midX
    }
}

public enum DockEdge: String, Equatable { case bottom, left, right, hidden }

/// 程序坞。`thickness` 来自屏幕 frame 与 visibleFrame 的差；`shelf` 是那块圆角托盘的真实矩形（舞台坐标），
/// 有辅助功能权限时从 Dock 的 AX 树读，没有权限时为 nil（此时把整条 visibleFrame 的边当成程序坞上沿）。
public struct DockInfo: Equatable {
    public var edge: DockEdge
    public var thickness: CGFloat
    public var autohide: Bool
    public var shelf: CGRect?
    public var shelfSource: String

    public init(edge: DockEdge, thickness: CGFloat, autohide: Bool, shelf: CGRect?, shelfSource: String) {
        self.edge = edge; self.thickness = thickness; self.autohide = autohide
        self.shelf = shelf; self.shelfSource = shelfSource
    }
}

public struct WorldParams: Equatable {
    /// 太小的窗口（提示条、弹出菜单、小浮层）不当平台。
    public var minWindowWidth: CGFloat = 220
    public var minWindowHeight: CGFloat = 120
    /// 窗口圆角：上边两头各让出这么多，不站在圆角的空气上。
    public var cornerInset: CGFloat = 14
    /// 被遮挡切碎后，短于这个宽度的碎片不要。
    public var minLedgeWidth: CGFloat = 72
    /// 平台上沿离菜单栏下沿至少要这么远才站（3pt 一格的角色身高 24pt；16 = 允许头顶探进菜单栏下沿 8pt）。
    /// 贴着菜单栏的窗口（最大化 / 平铺）上沿不站：站上去整个身体都在菜单栏里，会盖住菜单标题。
    public var headroom: CGFloat = 16
    /// 几乎透明的窗口不算（很多 App 会放一块全透明的浮层）。
    public var minAlpha: Double = 0.2
    /// 这些进程的窗口既不当平台也不当遮挡物。
    public var ignoredOwners: Set<String> = ["Dock", "Window Server", "WindowManager", "Control Center", "控制中心",
                                             "Notification Center", "通知中心", "Spotlight", "聚焦",
                                             "SystemUIServer", "MenuBarAgent", "Wallpaper", "IslandPals", "QuotaIsland", "岛上小伙伴"]
    public var ignoredPIDs: Set<pid_t> = []
    public init() {}
}

/// 某一刻、某块屏幕上的「世界」：能站的边、程序坞、菜单栏、开孔。全部是舞台坐标。
public struct World: Equatable {
    public var size: CGSize
    public var menuBarHeight: CGFloat
    public var cutout: CGRect
    public var dock: DockInfo
    /// 窗口上沿，按窗口从前到后排；同一个窗口被遮挡切成几段时有几条。
    public var windowLedges: [Ledge]
    /// 程序坞上沿（没有可见的底部程序坞时为 nil）。
    public var dockLedge: Ledge?
    /// 屏幕底边。
    public var floor: Ledge
    /// 扫描那一刻、给出了平台的那些窗口的整块矩形（舞台坐标）。角色站在窗口上时，拿它和每帧读到的位置比，算窗口挪了多少。
    public var windowFrames: [CGWindowID: CGRect]

    public init(size: CGSize, menuBarHeight: CGFloat, cutout: CGRect, dock: DockInfo,
                windowLedges: [Ledge], dockLedge: Ledge?, floor: Ledge, windowFrames: [CGWindowID: CGRect] = [:]) {
        self.size = size; self.menuBarHeight = menuBarHeight; self.cutout = cutout; self.dock = dock
        self.windowLedges = windowLedges; self.dockLedge = dockLedge; self.floor = floor
        self.windowFrames = windowFrames
    }

    /// 只有屏幕底边的世界：拖出来的角色刚离开岛、窗口还没扫完的那几毫秒用。
    public static func bare(space: StageSpace) -> World {
        let W = space.size.width, H = space.size.height
        return World(size: space.size, menuBarHeight: space.menuBarHeight, cutout: space.cutout,
                     dock: DockInfo(edge: .hidden, thickness: 0, autohide: false, shelf: nil, shelfSource: "none"),
                     windowLedges: [], dockLedge: nil,
                     floor: Ledge(kind: .floor, y: H, x0: -10_000, x1: W + 10_000))
    }

    /// 把某个窗口的平台（和记下的矩形）整体平移。窗口被拖动时，平台跟着它走。
    public func translatingWindow(_ id: CGWindowID, by d: CGVector) -> World {
        guard d.dx != 0 || d.dy != 0 else { return self }
        var w = self
        for i in w.windowLedges.indices {
            if case .windowTop(let lid, _) = w.windowLedges[i].kind, lid == id {
                w.windowLedges[i].y += d.dy
                w.windowLedges[i].x0 += d.dx
                w.windowLedges[i].x1 += d.dx
            }
        }
        if let r = w.windowFrames[id] { w.windowFrames[id] = r.offsetBy(dx: d.dx, dy: d.dy) }
        return w
    }

    /// 物理用的全部平台（单向：只在下落时接住）。
    public var allLedges: [Ledge] {
        var out = windowLedges
        if let d = dockLedge { out.append(d) }
        out.append(floor)
        return out
    }

    /// 「最前面那个普通窗口的上边缘」里最宽的一段。
    public var frontLedge: Ledge? {
        guard let first = windowLedges.first else { return nil }
        return windowLedges.filter { $0.kind == first.kind }.max { $0.width < $1.width }
    }

    /// 角色在收起态的岛里站的位置（脚底中点，舞台坐标），按 IslandLayout.compute / CompactHeaderBar 的排版推出来：
    /// 胶囊左边缘 = 开孔中线 - 预留宽度/2 - 78；吉祥物贴图左边 = 胶囊左边缘 + 4（留白）+ 8（slotX）+ 2（一格），宽 22；
    /// 脚底 = 胶囊顶 + 胶囊高 - max(3, (胶囊高 - 26) / 2)。
    /// 正式集成时不用这个推算值：由岛的 Canvas 把它当时画出来的 MascotBox 直接交过来。
    /// （实测这个推算值和真岛上那只差了约 (+7pt, −5pt)，见 shots/builtin-appear.png。）
    public func islandFeet(pillTop: CGFloat = 6, pillHeight: CGFloat = 35, systemReserve: CGFloat = 140) -> CGPoint {
        let hasCut = cutout.width > 0
        let reserve = hasCut ? max(cutout.width, systemReserve) : 24
        let pillMinX = cutout.midX - reserve / 2 - 78
        return CGPoint(x: pillMinX + 4 + 8 + 2 + 11, y: pillTop + pillHeight - max(3, (pillHeight - 26) / 2))
    }
}

public enum WorldBuilder {

    // MARK: 纯函数部分（可单测）

    /// 一维区间 [a0, a1] 减去若干个区间，返回剩下的若干段。
    public static func subtract(_ range: (CGFloat, CGFloat), _ cuts: [(CGFloat, CGFloat)]) -> [(CGFloat, CGFloat)] {
        var segs: [(CGFloat, CGFloat)] = [range]
        for c in cuts where c.1 > c.0 {
            var next: [(CGFloat, CGFloat)] = []
            for s in segs {
                if c.1 <= s.0 || c.0 >= s.1 { next.append(s); continue }
                if c.0 > s.0 { next.append((s.0, c.0)) }
                if c.1 < s.1 { next.append((c.1, s.1)) }
            }
            segs = next
        }
        return segs.filter { $0.1 > $0.0 }
    }

    /// 给定从前到后的窗口（**已换算成舞台坐标**），算出每个普通窗口上沿没被挡住的部分。
    ///
    /// 规则：
    /// - 只有 layer == 0 的普通窗口当平台；
    /// - 排在它前面的窗口里，layer 在 0...19 之间的（普通窗口、浮动面板、模态面板、工具面板）算遮挡物；
    ///   layer ≥ 20 的（程序坞那块铺满屏幕的窗口、菜单栏、状态栏、各种铺满屏幕的透明浮层，包括我们自己）不算，
    ///   菜单栏和程序坞另外按几何处理；
    /// - 遮挡判定看的是「上沿这条线」本身（往下 2pt 的一条带子）：这条线被前面的窗口盖住就不能站；
    ///   前面的窗口只是在这条线的上方（角色的身体会画在它前面）不算挡。
    public static func ledges(windows: [WindowInfo], stageSize: CGSize, menuBarHeight: CGFloat,
                              bottomLimit: CGFloat? = nil, params: WorldParams = WorldParams()) -> [Ledge] {
        var out: [Ledge] = []
        var occluders: [CGRect] = []
        let stage = CGRect(origin: .zero, size: stageSize)
        let minY = menuBarHeight + params.headroom
        let maxY = (bottomLimit ?? stageSize.height) - 8
        for w in windows {
            if params.ignoredPIDs.contains(w.pid) || params.ignoredOwners.contains(w.owner) { continue }
            guard w.alpha >= params.minAlpha, w.bounds.intersects(stage) else { continue }
            guard w.layer >= 0, w.layer < 20 else { continue }
            if w.layer == 0, w.bounds.width >= params.minWindowWidth, w.bounds.height >= params.minWindowHeight {
                let y = w.bounds.minY
                if y >= minY, y <= maxY {
                    let x0 = max(0, w.bounds.minX + params.cornerInset)
                    let x1 = min(stageSize.width, w.bounds.maxX - params.cornerInset)
                    if x1 - x0 >= params.minLedgeWidth {
                        let cuts: [(CGFloat, CGFloat)] = occluders.compactMap { o in
                            (o.minY < y + 2 && o.maxY > y) ? (o.minX - 2, o.maxX + 2) : nil
                        }
                        for s in subtract((x0, x1), cuts) where s.1 - s.0 >= params.minLedgeWidth {
                            out.append(Ledge(kind: .windowTop(id: w.id, pid: w.pid), y: y, x0: s.0, x1: s.1))
                        }
                    }
                }
            }
            occluders.append(w.bounds)
        }
        return out
    }

    /// 由屏幕 frame 与 visibleFrame 的差得到程序坞在哪一边、多厚（纯函数）。
    public static func dockFromFrames(screenFrame f: CGRect, visibleFrame v: CGRect) -> (edge: DockEdge, thickness: CGFloat) {
        let bottom = v.minY - f.minY
        let left = v.minX - f.minX
        let right = f.maxX - v.maxX
        if bottom > 1 { return (.bottom, bottom) }
        if left > 1 { return (.left, left) }
        if right > 1 { return (.right, right) }
        return (.hidden, 0)
    }

    // MARK: 读系统

    /// 程序坞：位置 / 厚度来自 frame 与 visibleFrame 的差；自动隐藏读 com.apple.dock 的偏好；
    /// 托盘的真实矩形只有在有辅助功能权限时才读得到。
    public static func dock(space: StageSpace) -> DockInfo {
        let (edge, thick) = dockFromFrames(screenFrame: space.screenFrame, visibleFrame: space.visibleFrame)
        let d = UserDefaults(suiteName: "com.apple.dock")
        let autohide = d?.bool(forKey: "autohide") ?? false
        var shelf: CGRect? = nil
        var source = "none"
        if edge != .hidden, AXIsProcessTrusted(), let r = dockShelfViaAX() {
            let local = space.fromCG(r)
            if local.intersects(CGRect(origin: .zero, size: space.size)) { shelf = local; source = "ax" }
        }
        return DockInfo(edge: edge, thickness: thick, autohide: autohide, shelf: shelf, shelfSource: source)
    }

    /// Dock 进程 AX 树里那个 AXList 的位置和大小（CG 全局坐标）。只读属性，不做任何动作。需要辅助功能权限。
    public static func dockShelfViaAX() -> CGRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.25)
        var kids: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kids) == .success,
              let list = kids as? [AXUIElement] else { return nil }
        for k in list {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(k, kAXRoleAttribute as CFString, &role)
            guard (role as? String) == (kAXListRole as String) else { continue }
            var pv: CFTypeRef?, sv: CFTypeRef?
            guard AXUIElementCopyAttributeValue(k, kAXPositionAttribute as CFString, &pv) == .success,
                  AXUIElementCopyAttributeValue(k, kAXSizeAttribute as CFString, &sv) == .success,
                  let pv, let sv else { continue }
            var p = CGPoint.zero, s = CGSize.zero
            // swiftlint:disable:next force_cast
            if AXValueGetValue(pv as! AXValue, .cgPoint, &p), AXValueGetValue(sv as! AXValue, .cgSize, &s), s.width > 0 {
                return CGRect(origin: p, size: s)
            }
        }
        return nil
    }

    /// 读一次系统，拼出目标屏幕上的世界。
    public static func capture(space: StageSpace, windows: [WindowInfo]? = nil,
                               params: WorldParams = WorldParams()) -> World {
        var p = params
        p.ignoredPIDs.insert(getpid())
        let raw = windows ?? WindowScanner.onScreen()
        let local = raw.map { w -> WindowInfo in
            var c = w
            c.bounds = space.fromCG(w.bounds)
            return c
        }
        let dock = self.dock(space: space)
        let H = space.size.height, W = space.size.width
        let dockTopY: CGFloat? = dock.edge == .bottom ? H - dock.thickness : nil
        let ledges = self.ledges(windows: local, stageSize: space.size, menuBarHeight: space.menuBarHeight,
                                 bottomLimit: dockTopY, params: p)
        var dockLedge: Ledge? = nil
        if let y = dockTopY {
            if let s = dock.shelf {
                dockLedge = Ledge(kind: .dockTop, y: s.minY, x0: max(0, s.minX + 6), x1: min(W, s.maxX - 6))
            } else {
                dockLedge = Ledge(kind: .dockTop, y: y, x0: 0, x1: W)
            }
        }
        var frames: [CGWindowID: CGRect] = [:]
        for l in ledges {
            if case .windowTop(let id, _) = l.kind, frames[id] == nil,
               let w = local.first(where: { $0.id == id }) {
                frames[id] = w.bounds
            }
        }
        return World(size: space.size, menuBarHeight: space.menuBarHeight, cutout: space.cutout, dock: dock,
                     windowLedges: ledges, dockLedge: dockLedge,
                     floor: Ledge(kind: .floor, y: H, x0: -10_000, x1: W + 10_000),
                     windowFrames: frames)
    }
}
