import CoreGraphics
import Foundation
// 窗口跟随规则 + 弹簧归位的小检查
var fails = 0
func check(_ ok: Bool, _ msg: String) { print((ok ? "ok   " : "FAIL ") + msg); if !ok { fails += 1 } }
let space = StageSpace(screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 993), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 960),
                       primaryHeight: 993, scale: 2, maxFPS: 120, displayID: 1, safeTop: 33, cutout: .zero, hasCutout: false)
let id: CGWindowID = 7
let ledge = Ledge(kind: .windowTop(id: id, pid: 1), y: 600, x0: 100, x1: 600)
let world = World(size: CGSize(width: 1512, height: 993), menuBarHeight: 33, cutout: .zero, dock: DockInfo(edge: .bottom, thickness: 0, autohide: true, shelf: nil, shelfSource: "test"),
                  windowLedges: [ledge], dockLedge: nil, floor: Ledge(kind: .floor, y: 993, x0: 0, x1: 1512),
                  windowFrames: [id: CGRect(x: 100, y: 600, width: 500, height: 300)])
// 显示桌面实测轨迹（CG 坐标，窗口左上角）：滑走、停在左下角露一条、再滑回来
let away: [(Double, CGFloat, CGFloat)] = [(0.475, 88, 606), (0.496, 21, 645), (0.517, -114, 723), (0.538, -198, 771), (0.6, -391, 882), (0.7, -485, 936), (0.9, -497, 944)]
let back: [(Double, CGFloat, CGFloat)] = [(2.981, -486, 937), (3.0, -419, 898), (3.025, -284, 820), (3.05, -162, 750), (3.1, -7, 661), (3.2, 86, 608), (3.38, 100, 600)]

// ① 点墙纸（窗口外按一下）→ 窗口滑走：第一帧就丢下
do {
    var ride = WindowRide(); var cur = CGRect(x: 100, y: 600, width: 500, height: 300)
    _ = ride.step(ledge: ledge, world: world, now: 0.0, mouseDown: false, space: space, pointer: CGPoint(x: 1000, y: 975), probe: { _ in cur })
    _ = ride.step(ledge: ledge, world: world, now: 0.30, mouseDown: true, space: space, pointer: CGPoint(x: 1000, y: 975), probe: { _ in cur })
    _ = ride.step(ledge: ledge, world: world, now: 0.38, mouseDown: false, space: space, pointer: CGPoint(x: 1000, y: 975), probe: { _ in cur })
    cur = CGRect(x: away[0].1, y: away[0].2, width: 500, height: 300)
    let d = ride.step(ledge: ledge, world: world, now: away[0].0, mouseDown: false, space: space, pointer: CGPoint(x: 1000, y: 975), probe: { _ in cur })
    check(d == nil && ride.consumeLeftBehind(), "显示桌面：窗口刚动第一帧就丢下（不跟）")
}
// ② 站在露出来那条边上，点墙纸让窗口回来：每帧都跟（不 0.2 秒后一下跳过去）
func backCase(pressAt p: CGPoint, label: String) {
    var ride = WindowRide()
    let sliver = Ledge(kind: .windowTop(id: id, pid: 1), y: 944, x0: -497, x1: 12)
    var w2 = world; w2.windowFrames = [id: CGRect(x: -497, y: 944, width: 500, height: 300)]
    var cur = CGRect(x: -497, y: 944, width: 500, height: 300)
    _ = ride.step(ledge: sliver, world: w2, now: 2.5, mouseDown: false, space: space, pointer: p, probe: { _ in cur })
    _ = ride.step(ledge: sliver, world: w2, now: 2.80, mouseDown: true, space: space, pointer: p, probe: { _ in cur })
    _ = ride.step(ledge: sliver, world: w2, now: 2.88, mouseDown: false, space: space, pointer: p, probe: { _ in cur })
    var followed = 0, total: CGFloat = 0
    for (t, x, y) in back {
        cur = CGRect(x: x, y: y, width: 500, height: 300)
        if let d = ride.step(ledge: sliver, world: w2, now: t, mouseDown: false, space: space, pointer: p, probe: { _ in cur }) { followed += 1; total += d.dy }
    }
    check(followed == back.count && abs(total - (600 - 944)) < 0.5 && !ride.consumeLeftBehind(),
          "\(label)：窗口滑回来每帧都跟（跟了 \(followed)/\(back.count) 帧，共上移 \(Int(-total))）")
}
backCase(pressAt: CGPoint(x: 1000, y: 975), label: "点墙纸让窗口回来")
backCase(pressAt: CGPoint(x: 5, y: 980), label: "点露出来的那条边")
// ③ 用户按着窗口拖：照样跟（哪怕拖出屏幕一部分）
do {
    var ride = WindowRide(); var cur = CGRect(x: 100, y: 600, width: 500, height: 300)
    _ = ride.step(ledge: ledge, world: world, now: 0, mouseDown: true, space: space, pointer: CGPoint(x: 300, y: 610), probe: { _ in cur })
    cur.origin.x -= 300
    let d = ride.step(ledge: ledge, world: world, now: 0.016, mouseDown: true, space: space, pointer: CGPoint(x: 0, y: 610), probe: { _ in cur })
    check(d?.dx == -300, "用户拖窗口：跟")
}
// ④ 键盘平铺（没按鼠标、窗口在屏内挪）：跟
do {
    var ride = WindowRide(); var cur = CGRect(x: 100, y: 600, width: 500, height: 300)
    _ = ride.step(ledge: ledge, world: world, now: 0, mouseDown: false, space: space, pointer: CGPoint(x: 900, y: 100), probe: { _ in cur })
    cur.origin = CGPoint(x: 700, y: 100)
    let d = ride.step(ledge: ledge, world: world, now: 5, mouseDown: false, space: space, pointer: CGPoint(x: 900, y: 100), probe: { _ in cur })
    check(d != nil && !ride.consumeLeftBehind(), "键盘平铺：跟")
}
// ⑤ 弹簧归位：起点停着，终点不跳；中途换目标位置和速度都连着
do {
    let f = PalFrame(pos: CGPoint(x: 620, y: 51), cell: 3, sx: 1, sy: 1,
                     look: PalLook(agent: .claude, content: .frozenStand, flipX: false, outlined: true),
                     rotation: 0.3, pivotTop: true, opacity: 1, snapCell: false)
    let m = HomingMotion.settle(from: f, target: CGPoint(x: 511, y: 136), targetCell: 2)
    let a = m.frame(elapsed: 1.0 / 120)!.pos
    check(hypot(a.x - 620, a.y - 51) < 2.0, "放下的第一帧从静止起步，旧的减速曲线约 13pt（\(String(format: "%.2f", hypot(a.x - 620, a.y - 51))) pt）")
    let last = m.frame(elapsed: m.duration - 1.0 / 240)!.pos
    check(hypot(last.x - 511, last.y - 136) < 0.6, "最后一帧离位子 < 0.6pt（时长 \(Int(m.duration * 1000))ms）")
    var maxStep: CGFloat = 0; var prev = f.pos
    for k in 1...Int(m.duration * 120) { let p = m.frame(elapsed: Double(k) / 120)?.pos ?? m.target; maxStep = max(maxStep, hypot(p.x - prev.x, p.y - prev.y)); prev = p }
    check(maxStep < 16, "120Hz 每帧最大位移 \(String(format: "%.1f", maxStep))pt（没有一下跳过去）")
    let t = 0.12
    let before = m.frame(elapsed: t)!.pos
    let m2 = m.retargeted(elapsed: t, target: CGPoint(x: 430, y: 28), targetCell: 2)
    let after = m2.frame(elapsed: 0)!.pos
    check(hypot(after.x - before.x, after.y - before.y) < 0.01, "换目标那一帧位置连着")
    let v1 = m.springState(at: CGFloat(t)).vel, v2 = m2.springState(at: 0).vel
    check(hypot(v1.dx - v2.dx, v1.dy - v2.dy) < 0.01, "换目标那一帧速度连着")
    let fl = HomingMotion.settle(from: f, target: CGPoint(x: 511, y: 0), targetCell: 2, speed: 2400)
    let v0 = fl.springState(at: 0).vel
    check(abs(hypot(v0.dx, v0.dy) - 2400) < 1, "甩回去的起步就是甩的速度（\(Int(hypot(v0.dx, v0.dy))) pt/s）")
    var overshoot = false
    for k in 0...Int(fl.duration * 240) { let p = fl.springState(at: CGFloat(k) / 240).pos; if p.y < -0.5 { overshoot = true } }
    check(!overshoot, "甩回去不冲过头（时长 \(Int(fl.duration * 1000))ms）")
}
// A nearby outing must keep moving and return after the selected dwell on each display edge.
for agent in [AgentKind.claude, .codex, .antigravity] {
    for seconds in [0.0, 5.0, 65.0, 300.0] {
        var options = EscapeScript.Options()
        options.staySeconds = seconds
        for x in [CGFloat(40), 756, 1472] {
            let path = EscapeScript.perimeter(agent: agent, start: CGPoint(x: x, y: 32), world: world, options: options)
            let arrive = path.time(ofMark: "perimeter-arrival")!
            let leave = path.time(ofMark: "return-home")!
            let inBounds = path.keys.allSatisfy { abs($0.pos.x - x) <= 120 }
            let hasTricks = ["stage.flourish", "stage.encore"].allSatisfy { name in
                path.keys.contains { $0.motion == .clip(path: name) }
            }
            check(inBounds && hasTricks && (seconds == 0 || abs(leave - arrive - seconds) < 0.01),
                  "周边巡逻 \(agent) x=\(x) 停留 \(seconds)s，两个小动作都在岛附近")
        }
    }
    // 更长的档位（10 分钟到 2 小时）和不限时：只写一圈来回、循环播放，期满凑整到整圈，回家前回到出发点。
    for seconds in [600.0, 3600.0, 7200.0, Double.infinity] {
        var options = EscapeScript.Options()
        options.staySeconds = seconds
        for x in [CGFloat(40), 756, 1472] {
            let path = EscapeScript.perimeter(agent: agent, start: CGPoint(x: x, y: 32), world: world, options: options)
            let arrive = path.time(ofMark: "perimeter-arrival")!
            let leave = path.time(ofMark: "return-home")!
            guard let loop = path.loop else { check(false, "长停留 \(agent) \(seconds)s 没有循环"); continue }
            let lap = loop.end - loop.start
            let inBounds = path.keys.allSatisfy { abs($0.pos.x - x) <= 120 }
            let few = path.keys.count < 40
            let timing = seconds.isInfinite
                ? leave.isInfinite && path.duration.isInfinite
                : leave - arrive >= seconds && leave - arrive < seconds + lap + 2
            let seam = seconds.isInfinite || hypot(path.sample(at: loop.until - 0.001).pos.x - path.sample(at: path.duration).pos.x,
                                                   path.sample(at: loop.until - 0.001).pos.y - path.sample(at: path.duration).pos.y) < 1.5
            check(inBounds && few && timing && seam,
                  "长停留 \(agent) x=\(x) \(seconds.isInfinite ? "不限时" : "\(Int(seconds))s")：循环一圈、在岛附近、到点回家不跳")
        }
    }
}
print(fails == 0 ? "ALL OK" : "\(fails) FAILED")
if fails > 0 { exit(1) }
