import AppKit
import CoreGraphics

// 角色站在别的 App 窗口上沿时，让它跟着窗口一起走（窗口被拖动、被键盘平铺挪走时都算）。
//
// 读法：只读脚下那一个窗口的位置（CGWindowListCreateDescriptionFromArray），不扫全部窗口，不需要任何权限。
// 实测一次约 85 µs；120Hz 每帧读也只占一个核的约 1%。
// 什么时候每帧读：按着鼠标（拖窗口一定按着），或者窗口刚刚动过（0.6 秒内）。其余时候每 0.2 秒读一次，
// 平时几乎没有开销；键盘平铺这类瞬移会在 0.2 秒内跟上。
// 去不掉的：窗口是窗口服务器先挪的，我们下一帧才读到，所以猛甩窗口时会落后约 1 帧。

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

    mutating func reset() {
        windowID = nil
        rect = nil
        lastMoveAt = -.infinity
    }

    /// 每帧调。`ledge` 是角色脚下的平台（没站着传 nil），`world` 是这块平台所在的世界。
    /// 返回窗口这次挪了多少（舞台坐标）；没挪、没读或没站在窗口上返回 nil。
    mutating func step(ledge: Ledge?, world: World, now: Double, mouseDown: Bool, space: StageSpace,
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
        let hot = mouseDown || now - lastMoveAt < Self.activeAfterMove
        guard hot || now - lastProbeAt >= Self.idleProbeInterval else { return nil }
        lastProbeAt = now
        guard let fresh = probe(id).map({ space.fromCG($0) }) else { return nil }
        defer { rect = fresh }
        guard let old = rect else { return nil }
        let d = CGVector(dx: fresh.minX - old.minX, dy: fresh.minY - old.minY)
        guard d.dx != 0 || d.dy != 0 else { return nil }
        lastMoveAt = now
        return d
    }

    /// 后台扫出来的世界可能比每帧读到的旧（扫描在拖动途中开始）：把里面这个窗口的平台挪到最新读到的位置，
    /// 免得角色被旧数据拽回去一下。
    func align(_ world: World) -> World {
        guard let id = windowID, let r = rect, let scanned = world.windowFrames[id] else { return world }
        return world.translatingWindow(id, by: CGVector(dx: r.minX - scanned.minX, dy: r.minY - scanned.minY))
    }
}
