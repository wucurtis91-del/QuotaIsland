import Foundation

// 读 Claude 桌面版 main.log 的检查（Sources/IslandPals/Bridge/ClaudeHostPrompts.swift）：
// 单行解析、跟着文件往下读、写到一半的行、日志轮换时旧文件剩下的行、启动时找「开着哪个会话」。
// 只读写临时文件夹里的假日志，不碰真的 ~/Library/Logs/Claude。

var failures = 0
func check(_ ok: Bool, _ name: String) {
    print((ok ? "ok: " : "FAIL: ") + name)
    if !ok { failures += 1 }
}

let dir = CommandLine.arguments[1]
let fm = FileManager.default
func path(_ n: String) -> String { (dir as NSString).appendingPathComponent(n) }
func append(_ p: String, _ s: String) {
    if !fm.fileExists(atPath: p) { fm.createFile(atPath: p, contents: nil) }
    let h = FileHandle(forWritingAtPath: p)!
    h.seekToEndOfFile(); h.write(Data(s.utf8)); try? h.close()
}
let rid = "8dc640dc-0ad4-4815-a85c-c5953260a2c3"
let lid = "local_c9576c08-fac2-4f0c-9537-3d28be99503f"
func emitted(_ r: String, _ tool: String, _ l: String, _ t: String = "13:00:00") -> String {
    "2026-12-08 \(t) [info] Emitted tool permission request \(r) for \(tool) in session \(l)\n"
}
func received(_ r: String, _ tool: String, _ t: String = "13:00:05") -> String {
    "2026-12-08 \(t) [info] Received permission response for \(r): once (tool: \(tool))\n"
}
func focused(_ l: String, _ t: String = "13:00:00") -> String {
    "2026-12-08 \(t) [info] [CCD] LocalSessions.setFocusedSession: sessionId=\(l)\n"
}

// MARK: - 单行

if case .emitted(let r, let tool, let l, let at)? = ClaudeHostPrompts.parse(emitted(rid, "AskUserQuestion", lid).trimmingCharacters(in: .newlines)) {
    check(r == rid && tool == "AskUserQuestion" && l == lid && at != nil, "Emitted：rid、工具、会话、时间都读出来")
} else { check(false, "Emitted：rid、工具、会话、时间都读出来") }
if case .answered(let r, let tool, let at)? = ClaudeHostPrompts.parse(received(rid, "Bash").trimmingCharacters(in: .newlines)) {
    check(r == rid && tool == "Bash" && at != nil, "Received：rid、工具、时间都读出来")
} else { check(false, "Received：rid、工具、时间都读出来") }
check(ClaudeHostPrompts.parse(focused(lid).trimmingCharacters(in: .newlines)) == .focused(lid), "setFocusedSession：会话 id")
check(ClaudeHostPrompts.parse(focused("null").trimmingCharacters(in: .newlines)) == .focused(nil), "setFocusedSession：null = 没开着会话")
check(ClaudeHostPrompts.parse("2026-12-08 13:00:00 [info] LocalSessions.respondToToolPermission: requestId=x, decision=once") == nil, "无关的行不算")
check(ClaudeHostPrompts.parse(focused("session_01HYMWwNqkyQY2ShLWZUvZne").trimmingCharacters(in: .newlines)) == .focused("session_01HYMWwNqkyQY2ShLWZUvZne"), "setFocusedSession：云端会话 id 也认")
check(ClaudeHostPrompts.parse("2026-12-08 13:00:00 [info] Starting app {") == .appStarted, "Starting app：Claude 刚启动")
check(ClaudeHostPrompts.parse("2026-12-08 13:00:00 [info] [x] note: Starting app { later") == nil, "行中间提到 Starting app：不算")
check(ClaudeHostPrompts.parse("2026-12-08 13:00:00 [info] [CCD] LocalSessions.setFocusedSession: sessionId=local_x; rm -rf") == nil, "setFocusedSession 后面跟着别的东西：不认")
check(ClaudeHostPrompts.sameTool("mcp__computer-use__request_access", "computer-use:request_access"), "MCP 工具：钩子名和日志名对得上")
check(ClaudeHostPrompts.sameTool("Bash", "bash") && !ClaudeHostPrompts.sameTool("Bash", "Edit") && !ClaudeHostPrompts.sameTool(nil, "Bash"),
      "内置工具：同名才算")

// MARK: - 跟着文件往下读

let log = path("main.log")
append(log, emitted("old", "Bash", lid, "12:00:00") + received("old", "Bash", "12:00:01") + focused(lid, "12:00:02"))
let w = ClaudeHostPrompts(path: log)
check(w.focus == .session(lid), "启动时往回找到最后一行 setFocusedSession")
check(w.poll().answered.isEmpty, "启动前的旧日志不回放")
append(log, emitted("r1", "Bash", lid) + received("r1", "Bash") + emitted("r2", "Edit", lid, "13:00:06") + "2026-12-08 13:00:09 [info] Received permission resp")
var got = w.poll().answered
check(got.count == 1 && got[0].localId == lid && got[0].tool == "Bash", "读到 r1 已答（r2 只出现、还没答）")
if let a = got.first {
    check(a.answeredAt.timeIntervalSince(a.emittedAt) == 5, "已答带着框出现和答掉的时间（日志行首）")
}
append(log, "onse for r2: always (tool: Edit)\n")
got = w.poll().answered
check(got.count == 1 && got[0].tool == "Edit", "写到一半的行等写完了下一轮再读")
check(w.poll().answered.isEmpty, "同一行不会读两次")
append(log, received("never-emitted", "Bash"))
check(w.poll().answered.isEmpty, "没见过出现的 rid 答掉了：不算")

// 开着哪个会话：读新行时跟着变
append(log, focused("null", "13:01:00") + focused("local_other", "13:01:00"))
check(w.currentFocus() == .session("local_other"), "换会话：先 null 再新会话，取最后一行")
append(log, focused("null", "13:02:00"))
check(w.currentFocus() == .none, "到了没有会话的页面：null")
// currentFocus 读进来的已答，poll 时还能拿到
append(log, emitted("r3", "Bash", lid, "13:03:00") + received("r3", "Bash", "13:03:02") + focused(lid, "13:03:03"))
check(w.currentFocus() == .session(lid), "currentFocus 读到新行")
got = w.poll().answered
check(got.count == 1 && got[0].tool == "Bash", "currentFocus 先读进来的已答，下一次 poll 照样交出来")

// MARK: - 日志轮换

append(log, emitted("r4", "Bash", lid, "13:04:00"))
check(w.poll().answered.isEmpty, "r4 出现了")
// 答掉写进旧文件以后、下一轮读之前，旧文件改名成 main1.log，新开一个 main.log
append(log, received("r4", "Bash", "13:04:03") + focused("null", "13:04:04"))
try! fm.moveItem(atPath: log, toPath: path("main1.log"))
append(log, emitted("r5", "Edit", lid, "13:04:05"))
got = w.poll().answered
check(got.count == 1 && got[0].tool == "Bash", "轮换：旧文件里还没读的已答先读完")
check(w.focus == .none, "轮换：旧文件里还没读的 setFocusedSession 也算")
append(log, received("r5", "Edit", "13:04:08"))
got = w.poll().answered
check(got.count == 1 && got[0].tool == "Edit", "轮换后接着读新文件")
// 轮换时旧文件最后一行没有换行
append(log, emitted("r6", "Bash", lid, "13:05:00"))
_ = w.poll().answered
try! fm.removeItem(atPath: path("main1.log"))
append(log, String(received("r6", "Bash", "13:05:02").dropLast()))
try! fm.moveItem(atPath: log, toPath: path("main1.log"))
append(log, "2026-12-08 13:05:03 [info] new file\n")
got = w.poll().answered
check(got.count == 1, "轮换：旧文件最后一行没换行也读")

// MARK: - 启动时找「开着哪个会话」

let fresh = path("fresh")
try! fm.createDirectory(atPath: fresh, withIntermediateDirectories: true)
let fLog = (fresh as NSString).appendingPathComponent("main.log")
append(fLog, "2026-12-08 13:00:00 [info] nothing\n")
append((fresh as NSString).appendingPathComponent("main1.log"), focused("local_rotated", "12:59:00"))
check(ClaudeHostPrompts(path: fLog).focus == .session("local_rotated"), "main.log 里没有：找轮换下来的 main1.log")
let none = path("none")
try! fm.createDirectory(atPath: none, withIntermediateDirectories: true)
let nLog = (none as NSString).appendingPathComponent("main.log")
append(nLog, "2026-12-08 13:00:00 [info] nothing\n")
check(ClaudeHostPrompts(path: nLog).focus == .unknown, "两个文件里都没有：不知道")
check(ClaudeHostPrompts(path: path("missing/main.log")).poll().answered.isEmpty, "日志不存在：什么都不做")

// MARK: - Claude 重启

let rs = path("restart")
try! fm.createDirectory(atPath: rs, withIntermediateDirectories: true)
let rLog = (rs as NSString).appendingPathComponent("main.log")
append(rLog, focused("local_before", "12:00:00") + "2026-12-08 12:30:00 [info] Starting app {\n" + "2026-12-08 12:30:01 [info] other\n")
let rw = ClaudeHostPrompts(path: rLog)
check(rw.focus == .none, "启动时：最后一行 setFocusedSession 在 Claude 重启之前，作废")
append(rLog, focused("local_after", "12:30:02"))
check(rw.currentFocus() == .session("local_after"), "重启后报了新会话：用新的")
append(rLog, "2026-12-08 12:40:00 [info] Starting app {\n")
check(rw.currentFocus() == .none, "运行中读到 Claude 重启：之前的会话作废")
append(rLog, focused("null", "12:41:00") + focused("session_01Cloud", "12:41:00"))
check(rw.currentFocus() == .session("session_01Cloud"), "切到云端会话：记成那个云端会话（不是本机的任何会话）")

// MARK: - 落后太多：跳过的那段里也找「开着哪个会话」

func filler(_ bytes: Int, _ t: String = "13:10:00") -> String {
    let line = "2026-12-08 \(t) [info] [x] " + String(repeating: "x", count: 200) + "\n"
    return String(repeating: line, count: bytes / line.utf8.count + 1)
}
let cu = path("catchup")
try! fm.createDirectory(atPath: cu, withIntermediateDirectories: true)
let cLog = (cu as NSString).appendingPathComponent("main.log")
append(cLog, focused("local_aaa", "13:00:00"))
let cw = ClaudeHostPrompts(path: cLog)
check(cw.focus == .session("local_aaa"), "跳过：起点")
append(cLog, focused("null", "13:01:00") + focused("local_bbb", "13:01:00") + filler(600 * 1024))
check(cw.currentFocus() == .session("local_bbb"), "跳过 600KB：换会话的那行在跳过的那段里，照样读到")
append(cLog, filler(600 * 1024))
check(cw.currentFocus() == .session("local_bbb"), "跳过的那段整个看过、里面没换过：保持原样")
append(cLog, focused("local_ccc", "13:02:00") + filler(2700 * 1024))
check(cw.currentFocus() == .unknown, "跳过的那段太长看不完、末尾也没有：不知道")
append(cLog, focused("local_ddd", "13:03:00"))
check(cw.currentFocus() == .session("local_ddd"), "之后再报：用新的")
// 跳过的地方正好切在一行中间：不会读出半截 id
let hl = path("halfline")
try! fm.createDirectory(atPath: hl, withIntermediateDirectories: true)
let hLog = (hl as NSString).appendingPathComponent("main.log")
append(hLog, "2026-12-08 13:00:00 [info] start\n")
let hw = ClaudeHostPrompts(path: hLog)
let tailLine = focused("local_abcdef", "13:01:00")
let windowSize = 256 * 1024
// 让窗口起点落在 tailLine 中间（"local_abc" 之后），窗口里其他全是填充
let pad = filler(windowSize)
let padTrim = String(pad.utf8.prefix(windowSize - 3))!   // 末尾半行不要紧：后面紧跟着 tailLine
append(hLog, filler(700 * 1024) + tailLine + padTrim + "\n")
check(hw.currentFocus() == .session("local_abcdef"), "窗口起点切在一行中间：用跳过那段里完整的一行，不读出半截")

// MARK: - 轮换时旧文件没读的太多：读它的末尾，换会话照样算

let rr = path("rotbig")
try! fm.createDirectory(atPath: rr, withIntermediateDirectories: true)
let rbLog = (rr as NSString).appendingPathComponent("main.log")
append(rbLog, focused("local_one", "13:00:00"))
let rbw = ClaudeHostPrompts(path: rbLog)
append(rbLog, filler(700 * 1024) + emitted("big1", "Bash", "local_one", "13:20:00") + received("big1", "Bash", "13:20:02") + focused("null", "13:20:03") + focused("local_two", "13:20:03"))
try! fm.moveItem(atPath: rbLog, toPath: (rr as NSString).appendingPathComponent("main1.log"))
append(rbLog, "2026-12-08 13:20:04 [info] new file\n")
let rbEv = rbw.poll()
check(rbw.focus == .session("local_two"), "轮换：旧文件没读的超过上限，读它的末尾（最新的会话）")
check(rbEv.answered.map(\.rid) == ["big1"], "轮换：旧文件末尾的已答照样交出来")

// MARK: - 启动时 main.log 只看了末尾：不去 main1.log 拿更旧的

let ps = path("partial")
try! fm.createDirectory(atPath: ps, withIntermediateDirectories: true)
let pLog = (ps as NSString).appendingPathComponent("main.log")
append((ps as NSString).appendingPathComponent("main1.log"), focused("local_OLD", "12:00:00"))
append(pLog, focused("local_CURRENT", "12:30:00") + filler(2200 * 1024))
check(ClaudeHostPrompts(path: pLog).focus == .unknown, "main.log 太长只看了末尾、没找到：不知道（不拿 main1.log 里更旧的）")

// MARK: - 时区：日志时间和我们差几个小时也对得上

let tz = path("tz")
try! fm.createDirectory(atPath: tz, withIntermediateDirectories: true)
let tLog = (tz as NSString).appendingPathComponent("main.log")
append(tLog, "2026-12-08 13:00:00 [info] start\n")
let tw = ClaudeHostPrompts(path: tLog)
let fmt = DateFormatter()
fmt.locale = Locale(identifier: "en_US_POSIX")
fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
let shifted = fmt.string(from: Date().addingTimeInterval(8 * 3600))   // Claude 那边快 8 小时
append(tLog, "\(shifted) [info] Emitted tool permission request tz1 for Bash in session local_tz\n"
           + "\(shifted) [info] Received permission response for tz1: once (tool: Bash)\n")
let tEv = tw.poll()
check(tw.skew == -8 * 3600, "按文件修改时间校准出时差")
check(tEv.emitted.count == 1 && abs(tEv.emitted[0].at.timeIntervalSinceNow) < 5, "校准后框出现的时刻就是现在")
check(tEv.answered.count == 1 && abs(tEv.answered[0].answeredAt.timeIntervalSinceNow) < 5, "校准后答的时刻就是现在")

// MARK: - 把框对到卡片上（ClaudeHostBinder）

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
func E(_ rid: String, _ dt: TimeInterval, _ lid: String = "local_s", _ tool: String = "Bash") -> ClaudeHostPrompts.Emitted {
    .init(rid: rid, localId: lid, tool: tool, at: t0.addingTimeInterval(dt), seen: t0.addingTimeInterval(dt))
}
func A(_ rid: String, _ lid: String = "local_s", _ tool: String = "Bash", emit: TimeInterval, ans: TimeInterval) -> ClaudeHostPrompts.Answered {
    .init(rid: rid, localId: lid, tool: tool, emittedAt: t0.addingTimeInterval(emit), answeredAt: t0.addingTimeInterval(ans))
}
func C(_ id: String, _ dt: TimeInterval, _ lid: String = "local_s", _ tool: String? = "Bash") -> ClaudeHostBinder.Card {
    .init(id: id, localId: lid, tool: tool, createdAt: t0.addingTimeInterval(dt))
}
func at(_ dt: TimeInterval) -> Date { t0.addingTimeInterval(dt) }

do {
    var b = ClaudeHostBinder()
    b.observe([C("A", 0.2)], now: at(0.3))
    b.add([E("ra", 0)], now: at(0.5))
    check(b.owner(of: "ra") == "A", "绑定：框和卡片同一会话同一工具、时间对得上")
    check(b.answered(A("ra", emit: 0, ans: 4), now: at(4.2)) == "A", "绑定：答掉时收那一张")
}
do {
    // 复核发现 1：A 的卡片你点了关闭/跳回去，之后在 Claude 里答了 A，紧接着来的 B 不能被收
    var b = ClaudeHostBinder()
    b.observe([C("A", 0.2)], now: at(0.3))
    b.add([E("ra", 0)], now: at(0.5))
    b.observe([], now: at(1.0))                     // A 关掉了
    b.observe([C("B", 3.6)], now: at(3.7))           // 答完 0.2 秒后来了 B
    check(b.answered(A("ra", emit: 0, ans: 3), now: at(3.8)) == nil, "卡片已经关掉：答掉它的框不收下一张")
    b.add([E("rb", 3)], now: at(3.9))
    check(b.owner(of: "rb") == "B", "下一张照样认领自己的框")
}
do {
    // A 的卡片还没认领到框就关掉了（框那行晚读到）：框认领墓碑，不认领后来的 B
    var b = ClaudeHostBinder()
    b.observe([C("A", 0.2)], now: at(0.3))
    b.observe([], now: at(0.6))
    b.observe([C("B", 3.6)], now: at(3.7))
    b.add([E("ra", 0)], now: at(3.8))
    check(b.owner(of: "ra") == "A", "框晚读到：认领已经关掉的那张（墓碑），不认领 B")
    check(b.answered(A("ra", emit: 0, ans: 3), now: at(3.9)) == nil, "墓碑：什么都不收")
}
do {
    // 复核发现 3：同一秒里出现两个同工具的框：按先后各认各的
    var b = ClaudeHostBinder()
    b.observe([C("A", 0.20), C("B", 0.26)], now: at(0.3))
    b.add([E("ra", 0), E("rb", 0)], now: at(0.5))
    check(b.owner(of: "ra") == "A" && b.owner(of: "rb") == "B", "同一秒两个框：先出现的认领先到的卡片")
    check(b.answered(A("ra", emit: 0, ans: 4), now: at(4.1)) == "A", "答掉先出现的：收先到的那张")
}
do {
    var b = ClaudeHostBinder()
    b.observe([C("A", 7)], now: at(7.1))
    b.add([E("ra", 0)], now: at(7.2))
    check(b.owner(of: "ra") == nil, "卡片比框晚到 6 秒以上：不认领")
    b.observe([C("X", 0.3, "local_other", "Bash")], now: at(7.3))
    check(b.owner(of: "ra") == nil, "别的会话的卡片：不认领")
}
do {
    // 工具名对不上：那个会话只有一张候选才认领
    var b = ClaudeHostBinder()
    b.observe([C("A", 0.2, "local_s", nil)], now: at(0.3))
    b.add([E("ra", 0, "local_s", "AskUserQuestion")], now: at(0.4))
    check(b.owner(of: "ra") == "A", "工具名对不上、只有一张候选：认领")
    var b2 = ClaudeHostBinder()
    b2.observe([C("A", 0.2, "local_s", "Edit"), C("B", 0.3, "local_s", "Write")], now: at(0.4))
    b2.add([E("ra", 0, "local_s", "Bash")], now: at(0.5))
    check(b2.owner(of: "ra") == nil, "工具名对不上、有两张候选：不认领")
}
do {
    // 卡片晚到（框先读到）：等它来了再认领
    var b = ClaudeHostBinder()
    b.add([E("ra", 0)], now: at(0.1))
    check(b.owner(of: "ra") == nil, "框先到：先挂着")
    b.observe([C("A", 2.5)], now: at(2.6))
    check(b.owner(of: "ra") == "A", "卡片 2.5 秒后才到：认领")
}
do {
    // 没认领上就答掉了：卡片要在答之前（那一秒之内）就有了
    var b = ClaudeHostBinder()
    b.add([E("ra", 0)], now: at(0.1))
    b.observe([C("A", 4.0, "local_s", "Edit"), C("B", 4.1, "local_s", "Write")], now: at(4.2))  // 两张、工具都对不上：不认领
    b.observe([C("B", 4.1, "local_s", "Write")], now: at(4.3))
    check(b.answered(A("ra", emit: 0, ans: 2), now: at(4.4)) == nil, "答掉时才找：答完两秒才来的卡片不算")
}

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
