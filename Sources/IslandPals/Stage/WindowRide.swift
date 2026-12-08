import AppKit
import CoreGraphics

// 角色站在别的 App 窗口上沿时，让它跟着窗口一起走（窗口被拖动、被键盘平铺挪走时都算）。
//
// 读法：只读脚下那一个窗口的位置（CGWindowListCreateDescriptionFromArray），不扫全部窗口，不需要任何权限。
// 实测一次约 85 µs；120Hz 每帧读也只占一个核的约 1%。
// 什么时候每帧读：按着鼠标（拖窗口一定按着），或者窗口刚刚动过（0.6 秒内）。其余时候每 0.2 秒读一次，
// 平时几乎没有开销；键盘平铺这类瞬移会在 0.2 秒内跟上。
// 去不掉的：窗口是窗口服务器先挪的，我们下一帧才读到，所以猛甩窗口时会落后约 1 帧。
//
// 不跟的情况（角色从原地掉下去，不被带走）：窗口不是用户在拖、而是系统挪的 —— 刚在这个窗口外面按过鼠标
// （「点按墙纸以显示桌面」会把所有窗口推到屏幕边上），或者窗口被挪出屏幕。以前这时角色会跟着窗口出屏、看着像消失了。

enum WindowProbe {
    /// 某个窗口现在的矩形（CG 全局坐标：主屏左上原点，y 向下）。窗口已关、最小化或不在屏时返回 nil。
    static func cgFrame(of id: CGWindowID) -> CGRect? {
        var ptrs: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: UInt(id))]
        guard let arr = CFArrayCreate(kCFAllocatorDefault, &ptrs, 1, nil),
              let list = CGWindowListCreateDescriptionFromArray(arr) as? [[String: Any]],
              let d = list.first,
              (d[kCGWindowIsOnscreen as String] as? Bool) ?? true,
              let b = d[kCGWindowBounds as String] else { return nil }
        var r = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(b as! CFDictionary, &r) else { return nil }
        return r
    }
}

struct WindowRide {
    /// 正骑着的窗口。
    private(set) var windowID: CGWindowID?
    /// 这个窗口最近一次读到的矩形（舞台坐标）。
    private(set) var rect: CGRect?
    private var lastProbeAt = -Double.infinity
    private var lastMoveAt = -Double.infinity

    static let idleProbeInterval = 0.2
    static let activeAfterMove = 0.6
    /// 在窗口外面按下鼠标后这么久之内，窗口挪动都当作系统挪的（显示桌面的动画在松手后还会走一会儿）。
    static let outsidePressWindow = 1.0

    /// 最近一次在脚下这个窗口外面按着鼠标的时刻。
    private var lastOutsidePressAt = -Double.infinity
    /// 窗口挪了但这次没跟：调用方据此马上重扫一次世界，角色从原地掉下去，不用等下一次定时扫描。
    private(set) var leftBehind = false

    /// 读一次「刚才窗口挪了但没跟」并清掉。
    mutating func consumeLeftBehind() -> Bool {
        defer { leftBehind = false }
        return leftBehind
    }

    mutating func reset() {
        windowID = nil
        rect = nil
        lastMoveAt = -.infinity
    }

    /// 每帧调。`ledge` 是角色脚下的平台（没站着传 nil），`world` 是这块平台所在的世界。
    /// 返回窗口这次挪了多少（舞台坐标）；没挪、没读或没站在窗口上返回 nil。
    /// `pointer`：指针（舞台坐标），用来分辨是不是用户按着这个窗口在拖；不给就当是在拖（老行为）。
    mutating func step(ledge: Ledge?, world: World, now: Double, mouseDown: Bool, space: StageSpace,
                       pointer: CGPoint? = nil,
                       probe: (CGWindowID) -> CGRect? = WindowProbe.cgFrame) -> CGVector? {
        guard let ledge, case .windowTop(let id, _) = ledge.kind else {
            if windowID != nil { reset() }
            return nil
        }
        if id != windowID {
            // 刚站上这个窗口：以平台是按哪个位置算出来的为准，这一帧马上读一次，扫描之后窗口挪过的那段也补上
            windowID = id
            rect = world.windowFrames[id] ?? probe(id).map { space.fromCG($0) }
            lastProbeAt = -.infinity
        }
        if mouseDown, let p = pointer, let r = rect, !r.insetBy(dx: -6, dy: -6).contains(p) {
            lastOutsidePressAt = now
        }
        let hot = mouseDown || now - lastMoveAt < Self.activeAfterMove
        guard hot || now - lastProbeAt >= Self.idleProbeInterval else { return nil }
        lastProbeAt = now
        guard let fresh = probe(id).map({ space.fromCG($0) }) else { return nil }
        defer { rect = fresh }
        guard let old = rect else { return nil }
        let d = CGVector(dx: fresh.minX - old.minX, dy: fresh.minY - old.minY)
        guard d.dx != 0 || d.dy != 0 else { return nil }
        lastMoveAt = now
        // 是用户按着这个窗口在拖（指针在窗口上）就一定跟，哪怕拖出屏幕一部分
        let userDrag = mouseDown && (pointer.map { p in
            old.insetBy(dx: -6, dy: -6).contains(p) || fresh.insetBy(dx: -6, dy: -6).contains(p)
        } ?? true)
        if !userDrag {
            let bounds = CGRect(origin: .zero, size: space.size)
            let systemMove = mouseDown || now - lastOutsidePressAt < Self.outsidePressWindow
            let offscreen = fresh.minY < -1 || fresh.minY > bounds.maxY - 8
                || fresh.intersection(bounds).width < fresh.width * 0.5
            if systemMove || offscreen {
                leftBehind = true
                return nil
            }
        }
        return d
    }

    /// 后台扫出来的世界可能比每帧读到的旧（扫描在拖动途中开始）：把里面这个窗口的平台挪到最新读到的位置，
    /// 免得角色被旧数据拽回去一下。
    func align(_ world: World) -> World {
        guard let id = windowID, let r = rect, let scanned = world.windowFrames[id] else { return world }
        return world.translatingWindow(id, by: CGVector(dx: r.minX - scanned.minX, dy: r.minY - scanned.minY))
    }
}
