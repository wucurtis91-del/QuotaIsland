import Foundation

// 钩子安装器（Sources/IslandPals/App/HookInstaller.swift）的检查，由 run.sh 编译运行。
//   hook-check unit <临时文件夹>                       纯 JSON 变换 + 读写文件（只在临时文件夹里）
//   hook-check writer <输入> <Python 的输出>            写出的文本和 Python json.dumps(indent=2) 一致
//   hook-check apply <假家目录> <钩子程序> install|uninstall   对三家都执行一次（给 run.sh 和 Python 对比）
//   hook-check status <假家目录> <钩子程序> [期望状态]  打印状态；给了期望状态时三家都得是它

var fails = 0
func check(_ cond: Bool, _ msg: String) {
    if cond { print("ok:", msg) } else { fails += 1; print("FAIL:", msg) }
}

func J(_ s: String) -> HookJSON {
    guard let j = HookJSONParser.parse(s) else { fatalError("测试数据不是合法 JSON：\(s)") }
    return j
}

func stateName(_ s: HookInstallState) -> String {
    switch s {
    case .toolMissing: return "toolMissing"
    case .notInstalled: return "notInstalled"
    case .current: return "current"
    case .outdated: return "outdated"
    case .invalidConfig(let p): return "invalidConfig(\(p))"
    }
}

let fm = FileManager.default
let args = Array(CommandLine.arguments.dropFirst())

// MARK: - 子命令

if args.first == "writer", args.count == 3 {
    let input = try! Data(contentsOf: URL(fileURLWithPath: args[1]))
    let expected = try! String(contentsOfFile: args[2], encoding: .utf8)
    guard let j = HookJSONParser.parse(input) else { print("FAIL: 读不了 \(args[1])"); exit(1) }
    let got = HookJSONWriter.pythonStyle(j)
    if got == expected { print("ok: 写出的文本和 Python json.dumps(indent=2, ensure_ascii=False) 一样"); exit(0) }
    print("FAIL: 写出的文本和 Python 不一样\n--- Swift\n\(got)\n--- Python\n\(expected)")
    exit(1)
}

if args.first == "apply", args.count == 4 {
    let inst = HookInstaller(home: URL(fileURLWithPath: args[1]), hookBinary: args[2])
    for agent in HookAgent.allCases {
        let r = args[3] == "uninstall" ? inst.uninstall(agent) : inst.install(agent)
        print("  Swift \(args[3]) \(agent.rawValue): \(r.outcome)" + (r.foreignMoved ? "（别人的钩子换了位置）" : ""))
        if !r.outcome.succeeded { exit(1) }
    }
    exit(0)
}

if args.first == "status", args.count >= 3 {
    let inst = HookInstaller(home: URL(fileURLWithPath: args[1]), hookBinary: args[2])
    var ok = true
    for agent in HookAgent.allCases {
        let st = inst.status(agent)
        print("  Swift status \(agent.rawValue): \(stateName(st.state)) 指向这个 App=\(st.pointsAtThisApp)")
        if args.count >= 4 && stateName(st.state) != args[3] { ok = false }
    }
    if !ok { print("FAIL: 期望三家都是 \(args[3])") }
    exit(ok ? 0 : 1)
}

guard args.first == "unit", args.count == 2 else {
    print("用法：hook-check unit <临时文件夹> | writer <输入> <期望> | apply <家目录> <钩子程序> install|uninstall | status <家目录> <钩子程序> [期望]")
    exit(2)
}
let tmpRoot = URL(fileURLWithPath: args[1])

// MARK: - 1) 引号（和 Python shlex.quote 一样）

let appBin = "/Applications/IslandPals.app/Contents/MacOS/islandpals-hook"
check(HookShell.quote("abc") == "abc", "普通词不加引号")
check(HookShell.quote("") == "''", "空字符串 → ''")
check(HookShell.quote(appBin) == appBin, "App 路径不加引号")
check(HookShell.quote("a@b%c+d=e:f,g.h/i-j_k") == "a@b%c+d=e:f,g.h/i-j_k", "shlex 认为安全的字符都不加引号")
check(HookShell.quote("/Users/a b/x") == "'/Users/a b/x'", "有空格加单引号")
check(HookShell.quote("it's") == "'it'\"'\"'s'", "单引号写成 '\"'\"'")
check(HookShell.quote("中文") == "'中文'", "非 ASCII 加单引号")
check(HookShell.quote("a$b") == "'a$b'", "$ 加单引号")
for s in [appBin, "/Users/a b/x", "it's", "中文", "/tmp/q\"x y"] {
    check(HookShell.firstWord(HookShell.quote(s) + " claude --interactive") == s, "第一个词能还原：\(s)")
}
check(HookShell.firstWord("  \"/a b/c\" x") == "/a b/c", "双引号")
check(HookShell.firstWord("/a\\ b x") == "/a b", "反斜杠转义空格")

// MARK: - 2) JSON 读写

let dup = J("{\"a\":1,\"b\":2,\"a\":3}")
check(HookJSONWriter.pythonStyle(dup) == "{\n  \"a\": 3,\n  \"b\": 2\n}", "重复的键：最后一个值、第一次的位置（同 Python）")
check(HookJSONWriter.pythonStyle(J("{}")) == "{}" && HookJSONWriter.pythonStyle(J("[]")) == "[]", "空对象、空数组")
check(HookJSONWriter.pythonStyle(J(" {\"x\" : [ 1 , \"中\" ] } \n")) == "{\n  \"x\": [\n    1,\n    \"中\"\n  ]\n}", "缩进 2、中文原样")
for bad in ["", "{", "[1,]", "{\"a\":1,}", "nul", "01", "1.", "-", "\"\\x\"", "\"a\u{01}\"", "{} x", "NaN", "Infinity",
            "\"\\ud800\"", "\"\\udc00\"", "{'a':1}", "// c\n{}", "{\"a\" 1}", "[1 2]", "\u{FEFF}{}"] {
    check(HookJSONParser.parse(bad) == nil, "拒绝不合法的 JSON：\(bad.debugDescription)")
}
check(HookJSONParser.parse(Data([0x7B, 0x22, 0xFF, 0x22, 0x3A, 0x31, 0x7D])) == nil, "拒绝不合法的 UTF-8")
check(HookJSONParser.parse(String(repeating: "[", count: 600) + String(repeating: "]", count: 600)) == nil, "嵌套太深不读")
check(J("\"\\ud83d\\ude00\"") == .string("😀"), "代理对合成一个字符")
check(J("[1.50, 1e3]") == .array([.number("1.50"), .number("1e3")]), "数字按原文保存")
check(J("{\"t\":5.0}").canonical == J("{\"t\":5}").canonical, "比较时 5.0 和 5 算一样")

// MARK: - 3) 规格

let bin = "/Applications/Island Pals.app/Contents/MacOS/islandpals-hook"
let qbin = "'/Applications/Island Pals.app/Contents/MacOS/islandpals-hook'"
let claude = try! HookTransform.install(.claude, into: nil, bin: bin)
let claudeHooks = claude["hooks"]!
if case .object(let m) = claudeHooks {
    check(m.map(\.key) == HookSpec.claudeEvents, "Claude：13 个事件、按规格顺序")
}
let pre = claudeHooks["PreToolUse"]!.arrayValue!
check(pre.count == 2, "Claude PreToolUse 两组")
check(pre[0] == J("{\"matcher\":\"AskUserQuestion\",\"hooks\":[{\"type\":\"command\",\"command\":\"\(qbin) claude --interactive\",\"timeout\":300}]}"),
      "PreToolUse 第一组：AskUserQuestion → --interactive，300 秒")
check(pre[1] == J("{\"matcher\":\"\",\"hooks\":[{\"type\":\"command\",\"command\":\"\(qbin) claude\",\"timeout\":5}]}"),
      "PreToolUse 第二组：matcher \"\" → 5 秒")
for ev in ["PermissionRequest", "Elicitation"] {
    check(claudeHooks[ev]! == J("[{\"matcher\":\"\",\"hooks\":[{\"type\":\"command\",\"command\":\"\(qbin) claude --interactive\",\"timeout\":300}]}]"),
          "Claude \(ev)：--interactive，300 秒")
}
for ev in ["UserPromptSubmit", "Notification", "Stop", "StopFailure", "SubagentStart", "SubagentStop", "PreCompact", "SessionEnd", "TaskCompleted", "Interrupt"] {
    check(claudeHooks[ev] == J("[{\"matcher\":\"\",\"hooks\":[{\"type\":\"command\",\"command\":\"\(qbin) claude\",\"timeout\":5}]}]"),
          "Claude \(ev)：5 秒")
}
let codex = try! HookTransform.install(.codex, into: nil, bin: appBin)
if case .object(let m)? = codex["hooks"] {
    check(m.map(\.key) == HookSpec.codexEvents, "Codex：6 个事件")
    check(m.filter { $0.key != "PreToolUse" }.allSatisfy { $0.value.arrayValue?.allSatisfy { $0["matcher"] == nil } ?? false }, "Codex 除 PreToolUse 外的组没有 matcher")
}
check(codex["hooks"]?["PermissionRequest"] == J("[{\"hooks\":[{\"type\":\"command\",\"command\":\"\(appBin) codex --interactive\",\"timeout\":300}]}]"),
      "Codex PermissionRequest：--interactive，300 秒")
check(codex["hooks"]?["PreToolUse"] == J("[{\"hooks\":[{\"type\":\"command\",\"command\":\"\(appBin) codex\",\"timeout\":5}]},{\"matcher\":\"request_user_input\",\"hooks\":[{\"type\":\"command\",\"command\":\"\(appBin) codex --interactive\",\"timeout\":300}]},{\"matcher\":\"request_user_input_async\",\"hooks\":[{\"type\":\"command\",\"command\":\"\(appBin) codex --interactive\",\"timeout\":300}]}]"),
      "Codex PreToolUse：保留普通和 Plan 的位置 + request_user_input_async → --interactive，300 秒")
check(codex["hooks"]?["Stop"] == J("[{\"hooks\":[{\"type\":\"command\",\"command\":\"\(appBin) codex\",\"timeout\":5}]}]"), "Codex Stop：5 秒")
let agy = try! HookTransform.install(.antigravity, into: nil, bin: appBin)
check(agy == J("""
{"island-pals": {
  "PreInvocation": [{"type":"command","command":"\(appBin) antigravity PreInvocation","timeout":5}],
  "Stop": [{"type":"command","command":"\(appBin) antigravity Stop","timeout":5}],
  "PreToolUse": [{"matcher":".*","hooks":[{"type":"command","command":"\(appBin) antigravity PreToolUse --interactive","timeout":300}]}]
}}
"""), "Antigravity：island-pals 一整组（含 .* → --interactive，300 秒）")

// MARK: - 4) 别人的条目原样保留、可重复、可卸干净

let others = J("""
{"model":"opus","hooks":{
  "Stop":[{"matcher":"","hooks":[{"type":"command","command":"afplay x.aiff"}]}],
  "PostToolUse":[{"matcher":"Edit","hooks":[{"type":"command","command":"fmt.sh"}]},"weird",{"matcher":"x"}],
  "CustomThing":{"not":"array"}
},"z":1}
""")
let inst1 = try! HookTransform.install(.claude, into: others, bin: appBin)
if case .object(let top) = inst1 { check(top.map(\.key) == ["model", "hooks", "z"], "顶层键顺序不变") }
check(inst1["hooks"]?["PostToolUse"] == others["hooks"]?["PostToolUse"], "别人的事件（含看不懂的组）原样")
check(inst1["hooks"]?["CustomThing"] == others["hooks"]?["CustomThing"], "不是数组的别人的事件原样")
check(inst1["hooks"]?["Stop"]?.arrayValue?.first == others["hooks"]?["Stop"]?.arrayValue?.first, "同一事件里别人的组在前、原样")
check(inst1["hooks"]?["Stop"]?.arrayValue?.count == 2, "我们的组加在后面")
let inst2 = try! HookTransform.install(.claude, into: inst1, bin: appBin)
check(inst2 == inst1, "装两次和装一次一样")
let un1 = try! HookTransform.uninstall(.claude, from: inst1)
check(un1.changed && un1.json == others, "卸掉后和原来一模一样")
let un2 = try! HookTransform.uninstall(.claude, from: others)
check(!un2.changed && un2.json == others, "没装过时卸载什么都不改")

// 我们旧的条目和别人的钩子混在同一组里
let mixed = J("""
{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"afplay x.aiff"},{"type":"command","command":"/old/islandpals-hook claude","timeout":5}]}]}}
""")
let mixedInst = try! HookTransform.install(.claude, into: mixed, bin: appBin)
check(mixedInst["hooks"]?["Stop"]?.arrayValue?.first == J("{\"matcher\":\"\",\"hooks\":[{\"type\":\"command\",\"command\":\"afplay x.aiff\"}]}"),
      "混在一组时只去掉我们的那条")
check(HookTransform.state(.claude, root: mixedInst, bin: appBin) == .current, "混组清理后是最新")
let mixedUn = try! HookTransform.uninstall(.claude, from: mixedInst)
check(mixedUn.json == J("{\"hooks\":{\"Stop\":[{\"matcher\":\"\",\"hooks\":[{\"type\":\"command\",\"command\":\"afplay x.aiff\"}]}]}}"),
      "卸载后只剩别人的钩子")
// 位置：原来有我们的组时，新组放回第一组原来的位置，别人的组位置不变（Codex 按位置记信任）
let oldBin = "/old/Old.app/Contents/MacOS/islandpals-hook"
func ourGroup(_ b: String, _ agent: String = "claude", matcher: Bool = true) -> String {
    (matcher ? "{\"matcher\":\"\"," : "{") + "\"hooks\":[{\"type\":\"command\",\"command\":\"\(b) \(agent)\",\"timeout\":5}]}"
}
let otherGroup = "{\"matcher\":\"\",\"hooks\":[{\"type\":\"command\",\"command\":\"afplay x.aiff\"}]}"
let codexOther = "{\"hooks\":[{\"type\":\"command\",\"command\":\"sync.sh\"}]}"
let posFirst = try! HookTransform.install(.claude, into: J("{\"hooks\":{\"Stop\":[\(ourGroup(oldBin)),\(otherGroup)]}}"), bin: appBin)
check(posFirst["hooks"]?["Stop"] == J("[\(ourGroup(appBin)),\(otherGroup)]"), "位置：Stop = [我们的, 别人的]，换程序后 → [我们的（新）, 别人的]")
let posMid = try! HookTransform.install(.claude, into: J("{\"hooks\":{\"Stop\":[\(otherGroup),\(ourGroup(oldBin)),{\"matcher\":\"x\",\"hooks\":[]}]}}"), bin: appBin)
check(posMid["hooks"]?["Stop"] == J("[\(otherGroup),\(ourGroup(appBin)),{\"matcher\":\"x\",\"hooks\":[]}]"), "位置：夹在中间的我们的组原位换新，前后别人的组不动")
let posTwice = try! HookTransform.install(.claude, into: J("{\"hooks\":{\"Stop\":[\(ourGroup(oldBin)),\(otherGroup),\(ourGroup("/x/islandpals-hook"))]}}"), bin: appBin)
check(posTwice["hooks"]?["Stop"] == J("[\(ourGroup(appBin)),\(otherGroup)]"), "位置：我们有两组时放回第一组的位置，另一组去掉")
let posPre = try! HookTransform.install(.claude, into: J("{\"hooks\":{\"PreToolUse\":[\(otherGroup),\(ourGroup(oldBin))]}}"), bin: appBin)
check(posPre["hooks"]?["PreToolUse"]?.arrayValue?.first == J(otherGroup)
      && Array(posPre["hooks"]?["PreToolUse"]?.arrayValue?.dropFirst() ?? []) == HookSpec.groups(for: .claude, event: "PreToolUse", bin: appBin),
      "位置：PreToolUse 两组规格插在我们原来那组的位置")
let posCodex = try! HookTransform.install(.codex, into: J("{\"hooks\":{\"Stop\":[\(ourGroup(oldBin, "codex", matcher: false)),\(codexOther)]}}"), bin: appBin)
check(posCodex["hooks"]?["Stop"] == J("[\(ourGroup(appBin, "codex", matcher: false)),\(codexOther)]"), "位置：Codex Stop = [我们的, 别人的] → [我们的（新）, 别人的]")
let posMixed = try! HookTransform.install(.claude, into: J("{\"hooks\":{\"Stop\":[{\"matcher\":\"\",\"hooks\":[{\"type\":\"command\",\"command\":\"afplay x.aiff\"},{\"type\":\"command\",\"command\":\"\(oldBin) claude\",\"timeout\":5}]},\(codexOther)]}}"), bin: appBin)
check(posMixed["hooks"]?["Stop"] == J("[\(otherGroup),\(codexOther),\(ourGroup(appBin))]"), "位置：只有混组时去掉我们那条、组留原位，新组加在最后")

// 移除时别人的钩子有没有换位置（Codex 按「事件:组号:组内序号」记信任）
func movedAfterUninstall(_ text: String) -> (Bool, HookJSON) {
    let before = J(text)
    let after = try! HookTransform.uninstall(.codex, from: before).json
    return (HookTransform.foreignHooksMoved(before: before, after: after), after)
}
let (mv1, after1) = movedAfterUninstall("{\"hooks\":{\"Stop\":[\(ourGroup(appBin, "codex", matcher: false)),\(codexOther)]}}")
check(mv1 && after1["hooks"]?["Stop"] == J("[\(codexOther)]"), "移除：我们的组在别人的前面 → 别人的组挪到第 0 组，算换了位置")
let (mv2, _) = movedAfterUninstall("{\"hooks\":{\"Stop\":[\(codexOther),\(ourGroup(appBin, "codex", matcher: false))]}}")
check(!mv2, "移除：我们的组在最后 → 别人的不动")
let (mv3, _) = movedAfterUninstall("{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"\(appBin) codex\"},{\"type\":\"command\",\"command\":\"sync.sh\"}]}]}}")
check(mv3, "移除：同一组里我们的钩子在别人前面 → 组内序号变了，算换了位置")
let (mv4, _) = movedAfterUninstall("{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"sync.sh\"},{\"type\":\"command\",\"command\":\"\(appBin) codex\"}]}],\"PreToolUse\":[\(ourGroup(appBin, "codex", matcher: false))]}}")
check(!mv4, "移除：同一组里我们的在后面、另一个事件只有我们的 → 别人的不动")
let (mv5, _) = movedAfterUninstall("{\"hooks\":{\"Stop\":[\(ourGroup(appBin, "codex", matcher: false)),\"weird\"]}}")
check(mv5, "移除：看不懂的组也算位置")

let emptyHooks = try! HookTransform.uninstall(.claude, from: try! HookTransform.install(.claude, into: J("{\"a\":1}"), bin: appBin))
check(emptyHooks.json == J("{\"a\":1}"), "只有我们的 hooks 时，卸载连 hooks 键一起去掉")
let keepEmpty = try! HookTransform.uninstall(.claude, from: J("{\"hooks\":{},\"a\":[]}"))
check(!keepEmpty.changed && keepEmpty.json == J("{\"hooks\":{},\"a\":[]}"), "别人本来的空 hooks 不动")

// 格式不对的拒绝
func problem(_ f: () throws -> Any) -> HookConfigProblem? {
    do { _ = try f(); return nil } catch let p as HookConfigProblem { return p } catch { return nil }
}
check(problem { try HookTransform.install(.claude, into: J("[1]"), bin: appBin) } == .notAnObject, "最外层不是对象 → 拒绝")
check(problem { try HookTransform.install(.claude, into: J("{\"hooks\":[]}"), bin: appBin) } == .hooksNotObject, "hooks 不是对象 → 拒绝")
check(problem { try HookTransform.install(.codex, into: J("{\"hooks\":{\"Stop\":{}}}"), bin: appBin) } == .eventNotArray("Stop"),
      "要写的事件不是数组 → 拒绝")
check(problem { try HookTransform.uninstall(.claude, from: J("{\"hooks\":\"x\"}")) } == .hooksNotObject, "卸载也拒绝 hooks 不是对象")
check(HookTransform.state(.claude, root: J("{\"hooks\":5}"), bin: appBin) == .invalidConfig(.hooksNotObject), "状态：配置有误")

// Antigravity：只动 island-pals 一组，原位替换
let agyOthers = J("""
{"a":{"Stop":[]},"island-pals":{"Stop":[{"type":"command","command":"/old/islandpals-hook antigravity Stop","timeout":5}]},"z":{"x":1}}
""")
let agyInst = try! HookTransform.install(.antigravity, into: agyOthers, bin: appBin)
if case .object(let top) = agyInst { check(top.map(\.key) == ["a", "island-pals", "z"], "Antigravity 原位替换，别的组原样") }
check(agyInst["a"] == agyOthers["a"] && agyInst["z"] == agyOthers["z"], "Antigravity 别的组内容不变")
check(agyInst["island-pals"] == HookSpec.antigravityGroup(bin: appBin), "Antigravity 我们那组整个换成新的")
let agyUn = try! HookTransform.uninstall(.antigravity, from: agyInst)
check(agyUn.changed && agyUn.json == J("{\"a\":{\"Stop\":[]},\"z\":{\"x\":1}}"), "Antigravity 卸载只删 island-pals")
check(!(try! HookTransform.uninstall(.antigravity, from: agyUn.json)).changed, "Antigravity 没装时卸载不改")

// MARK: - 5) 状态

check(HookTransform.state(.claude, root: nil, bin: appBin) == .notInstalled, "文件不存在 → 未接入")
check(HookTransform.state(.claude, root: others, bin: appBin) == .notInstalled, "只有别人的 → 未接入")
check(HookTransform.state(.claude, root: inst1, bin: appBin) == .current, "刚装好 → 最新")
check(HookTransform.state(.claude, root: inst1, bin: "/Other.app/Contents/MacOS/islandpals-hook") == .outdated, "App 挪了位置 → 需要更新")
check(HookTransform.hookBinaries(.claude, in: inst1) == [appBin], "能读出条目指向的程序")
check(HookTransform.hookBinaries(.claude, in: claude) == [bin], "带空格的路径也能读出")
var noTask = inst1
if case .object(var top) = noTask, case .object(var hooks)? = top.value(for: "hooks") {
    hooks.remove("TaskCompleted"); top.set("hooks", .object(hooks)); noTask = .object(top)
}
check(HookTransform.state(.claude, root: noTask, bin: appBin) == .outdated, "少一个事件 → 需要更新")
let slow = J(HookJSONWriter.pythonStyle(inst1).replacingOccurrences(of: "\"timeout\": 300", with: "\"timeout\": 120"))
check(HookTransform.state(.claude, root: slow, bin: appBin) == .outdated, "超时不一样 → 需要更新")
let float5 = J(HookJSONWriter.pythonStyle(inst1).replacingOccurrences(of: "\"timeout\": 5", with: "\"timeout\": 5.0"))
check(HookTransform.state(.claude, root: float5, bin: appBin) == .current, "5.0 当 5 → 仍是最新")
check(HookTransform.state(.antigravity, root: agyOthers, bin: appBin) == .outdated, "Antigravity 旧版（没有 PreToolUse）→ 需要更新")
check(HookTransform.state(.antigravity, root: agyInst, bin: appBin) == .current, "Antigravity 刚装好 → 最新")
let agySorted = J("{\"island-pals\":{\"PreToolUse\":[{\"hooks\":[{\"command\":\"\(appBin) antigravity PreToolUse --interactive\",\"timeout\":300,\"type\":\"command\"}],\"matcher\":\".*\"}],\"PreInvocation\":[{\"command\":\"\(appBin) antigravity PreInvocation\",\"timeout\":5,\"type\":\"command\"}],\"Stop\":[{\"command\":\"\(appBin) antigravity Stop\",\"timeout\":5,\"type\":\"command\"}]}}")
check(HookTransform.state(.antigravity, root: agySorted, bin: appBin) == .current, "键顺序不同不算过时")

// MARK: - 6) 读写文件（只在临时文件夹里）

func makeHome(_ name: String) -> URL {
    let h = tmpRoot.appendingPathComponent(name)
    try? fm.removeItem(at: h)
    try! fm.createDirectory(at: h, withIntermediateDirectories: true)
    return h
}
func makeBin(_ dir: URL) -> String {
    let b = dir.appendingPathComponent("Fake.app/Contents/MacOS/islandpals-hook")
    try! fm.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! "#!/bin/sh\nexit 0\n".write(to: b, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: b.path)
    return b.path
}
func files(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "<没有>" }

let home = makeHome("home")
let fakeBin = makeBin(home)
let fixed = Date(timeIntervalSince1970: 1_800_000_000)
let io = HookInstaller(home: home, hookBinary: fakeBin)
io.now = { fixed }
let stampF = DateFormatter()
stampF.locale = Locale(identifier: "en_US_POSIX")
stampF.dateFormat = "yyyyMMddHHmmss"
let stamp = stampF.string(from: fixed)

// 没装这个软件
check(io.status(.claude).state == .toolMissing, "没有 ~/.claude → 没装这个软件")
check(io.install(.claude).outcome == .toolMissing && !fm.fileExists(atPath: home.appendingPathComponent(".claude").path),
      "没装这个软件时不建文件夹、不写文件")

// 文件还不存在
let claudeDir = home.appendingPathComponent(".claude")
try! fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
let settings = claudeDir.appendingPathComponent("settings.json")
let r1 = io.install(.claude)
check(r1.outcome == .installed && r1.backupPath == nil, "文件不存在 → 新建，不留备份")
check(text(settings) == HookJSONWriter.pythonStyle(try! HookTransform.install(.claude, into: nil, bin: fakeBin)) + "\n", "新文件内容正确、末尾换行")
check(io.status(.claude).state == .current && io.status(.claude).pointsAtThisApp, "状态：已接入、指向这个 App")

// 已有文件：先备份、保留权限
let original = "{\n    \"model\": \"opus\",\n    \"hooks\": {\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"afplay x\"}]}]}\n}\n"
try! original.write(to: settings, atomically: true, encoding: .utf8)
try! fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settings.path)
let r2 = io.install(.claude)
let bak = claudeDir.appendingPathComponent("settings.json.bak-islandpals-\(stamp)")
check(r2.outcome == .installed && r2.backupPath == bak.path, "装之前备份成 settings.json.bak-islandpals-年月日时分秒")
check(text(bak) == original, "备份是原文件的原样")
let perm = (try? fm.attributesOfItem(atPath: settings.path))?[.posixPermissions] as? NSNumber
check(perm?.intValue == 0o600, "保留原文件权限 600")
check(!files(claudeDir).contains { $0.hasSuffix(".islandpals-tmp") }, "没有留下临时文件")

// 再装一次：不写、不备份
let before = text(settings)
let r3 = io.install(.claude)
check(r3.outcome == .alreadyCurrent && text(settings) == before, "已经是最新 → 不写")
check(files(claudeDir).filter { $0.contains(".bak-islandpals-") }.count == 1, "已经是最新 → 不留新备份")

// 同一秒再写：备份名加 -2
_ = io.uninstall(.claude)
check(fm.fileExists(atPath: bak.path + "-2"), "同一秒内第二个备份加 -2，不覆盖第一个")
check(text(settings) == HookJSONWriter.pythonStyle(J(original)) + "\n", "卸载后只剩原来的内容")
check(io.uninstall(.claude).outcome == .nothingToRemove, "再卸一次：没有可移除的")

// 移除 Codex：我们的组在别人前面时，结果里标出别人的钩子换了位置
let codexDirIO = home.appendingPathComponent(".codex")
try! fm.createDirectory(at: codexDirIO, withIntermediateDirectories: true)
let codexFile = codexDirIO.appendingPathComponent("hooks.json")
try! "{\"hooks\":{\"Stop\":[\(ourGroup(fakeBin, "codex", matcher: false)),\(codexOther)]}}".write(to: codexFile, atomically: true, encoding: .utf8)
let rmFirst = io.uninstall(.codex)
check(rmFirst.outcome == .removed && rmFirst.foreignMoved, "移除 Codex（我们的在前）：结果标出别人的钩子换了位置")
check(HookJSONParser.parse(Data(text(codexFile).utf8))?["hooks"]?["Stop"] == J("[\(codexOther)]"), "移除 Codex：只剩别人的组")
try! "{\"hooks\":{\"Stop\":[\(codexOther),\(ourGroup(fakeBin, "codex", matcher: false))]}}".write(to: codexFile, atomically: true, encoding: .utf8)
let rmLast = io.uninstall(.codex)
check(rmLast.outcome == .removed && !rmLast.foreignMoved, "移除 Codex（我们的在后）：不提醒")
try! "{\"hooks\":{\"Stop\":[\(ourGroup(fakeBin)),\(otherGroup)]}}".write(to: settings, atomically: true, encoding: .utf8)
let rmClaude = io.uninstall(.claude)
check(rmClaude.outcome == .removed && !rmClaude.foreignMoved, "移除 Claude：不按位置记信任，不标")
try! fm.removeItem(at: codexDirIO)

// 不是合法 JSON：一个字都不改
let broken = "{ \"model\": \"opus\", // 注释\n}"
try! broken.write(to: settings, atomically: true, encoding: .utf8)
let backupsBefore = files(claudeDir)
check(io.install(.claude).outcome == .invalidConfig(.notJSON) && text(settings) == broken, "不是合法 JSON → 不改")
check(io.uninstall(.claude).outcome == .invalidConfig(.notJSON) && text(settings) == broken, "不是合法 JSON → 卸载也不改")
check(files(claudeDir) == backupsBefore, "不是合法 JSON → 不留备份")
check(io.status(.claude).state == .invalidConfig(.notJSON), "状态：配置文件有误")
try! "{\"hooks\": []}".write(to: settings, atomically: true, encoding: .utf8)
check(io.install(.claude).outcome == .invalidConfig(.hooksNotObject) && text(settings) == "{\"hooks\": []}", "hooks 不是对象 → 不改")

// 符号链接：写到真实文件，链接保留
let realDir = home.appendingPathComponent("dotfiles")
try! fm.createDirectory(at: realDir, withIntermediateDirectories: true)
let real = realDir.appendingPathComponent("settings.json")
try! "{\"model\":\"opus\"}".write(to: real, atomically: true, encoding: .utf8)
try! fm.removeItem(at: settings)
try! fm.createSymbolicLink(at: settings, withDestinationURL: real)
check(io.install(.claude).outcome == .installed, "符号链接：装好")
let linkDest = try? fm.destinationOfSymbolicLink(atPath: settings.path)
check(linkDest == real.path, "符号链接还在")
check(HookTransform.state(.claude, root: J(text(real)), bin: fakeBin) == .current, "写进了链接指向的真实文件")
check(files(realDir).contains("settings.json.bak-islandpals-\(stamp)"), "备份放在真实文件旁边")

// 断开的符号链接（指向的文件还不存在）：在指向的位置新建，链接本身不变
let dangling = realDir.appendingPathComponent("new-settings.json")
try! fm.removeItem(at: settings)
try! fm.createSymbolicLink(atPath: settings.path, withDestinationPath: "../dotfiles/new-settings.json")
check(io.status(.claude).state == .notInstalled, "断开的链接：状态是未接入")
let rDangling = io.install(.claude)
check(rDangling.outcome == .installed && rDangling.backupPath == nil, "断开的链接：装好，不留备份")
check((try? fm.destinationOfSymbolicLink(atPath: settings.path)) == "../dotfiles/new-settings.json", "断开的链接：链接还在、指向没变")
check(HookTransform.state(.claude, root: J(text(dangling)), bin: fakeBin) == .current, "断开的链接：在它指向的位置新建了文件")
check(io.status(.claude).state == .current, "断开的链接：之后状态是已接入")
// 链接的链接（相对路径一层层跟）
let chainDir = home.appendingPathComponent("chain")
try! fm.createDirectory(at: chainDir, withIntermediateDirectories: true)
try! fm.removeItem(at: settings)
try! fm.createSymbolicLink(atPath: settings.path, withDestinationPath: "../chain/hop1.json")
try! fm.createSymbolicLink(atPath: chainDir.appendingPathComponent("hop1.json").path, withDestinationPath: "hop2.json")
check(io.install(.claude).outcome == .installed, "链接的链接：装好")
check((try? fm.destinationOfSymbolicLink(atPath: chainDir.appendingPathComponent("hop1.json").path)) == "hop2.json"
      && HookTransform.state(.claude, root: J(text(chainDir.appendingPathComponent("hop2.json"))), bin: fakeBin) == .current,
      "链接的链接：两层链接都在，写进了最后那个文件")
// 指向的文件夹不存在：一个字都不写，也不建文件夹
try! fm.removeItem(at: settings)
try! fm.createSymbolicLink(atPath: settings.path, withDestinationPath: "../nowhere/settings.json")
let claudeFilesBefore = files(claudeDir)
check(io.status(.claude).state == .invalidConfig(.brokenLink), "指向的文件夹不存在：状态是配置有误")
check(io.install(.claude).outcome == .invalidConfig(.brokenLink), "指向的文件夹不存在：不接入")
check(!fm.fileExists(atPath: home.appendingPathComponent("nowhere").path) && files(claudeDir) == claudeFilesBefore
      && (try? fm.destinationOfSymbolicLink(atPath: settings.path)) == "../nowhere/settings.json",
      "指向的文件夹不存在：不建文件夹、不写文件、链接不变")
// 绕圈的链接
try! fm.removeItem(at: settings)
try! fm.createSymbolicLink(atPath: settings.path, withDestinationPath: "settings.json")
check(io.install(.claude).outcome == .invalidConfig(.brokenLink) && io.uninstall(.claude).outcome == .invalidConfig(.brokenLink),
      "绕圈的链接：不接入、也不卸")
check((try? fm.destinationOfSymbolicLink(atPath: settings.path)) == "settings.json", "绕圈的链接：链接不变")
try! fm.removeItem(at: settings)

// App 位置不对：不写
let missingBin = HookInstaller(home: home, hookBinary: home.appendingPathComponent("Nope.app/Contents/MacOS/islandpals-hook").path)
check(missingBin.locationProblem == .hookMissing, "找不到钩子程序 → 位置有问题")
let codexDir = home.appendingPathComponent(".codex")
try! fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
check(missingBin.install(.codex).outcome == .appNotInPlace(.hookMissing) && files(codexDir).isEmpty, "钩子程序不在 → 不接入")
check(missingBin.updateExistingIfOutdated().isEmpty, "钩子程序不在 → 启动时也不动")
check(io.locationProblem == nil, "临时文件夹里的程序位置正常")
let translocated = makeBin(tmpRoot.appendingPathComponent("AppTranslocation/ABC/d"))
let translocatedInst = HookInstaller(home: home, hookBinary: translocated)
check(translocatedInst.locationProblem == .temporaryLocation, "系统临时位置（App Translocation）→ 位置有问题")
check(translocatedInst.install(.codex).outcome == .appNotInPlace(.temporaryLocation) && files(codexDir).isEmpty,
      "从临时位置打开时不接入")

// 启动时更新：只更新已接入且过时的
let launchHome = makeHome("launch")
for d in [".claude", ".codex", ".gemini/config"] {
    try! fm.createDirectory(at: launchHome.appendingPathComponent(d), withIntermediateDirectories: true)
}
let newBin = makeBin(launchHome.appendingPathComponent("new"))
let liveOtherBin = makeBin(launchHome.appendingPathComponent("other"))
let goneBin = launchHome.appendingPathComponent("gone/Old.app/Contents/MacOS/islandpals-hook").path
let launcher = HookInstaller(home: launchHome, hookBinary: newBin)
// Claude：指向已经不存在的旧位置 → 更新
try! (HookJSONWriter.pythonStyle(try! HookTransform.install(.claude, into: nil, bin: goneBin)) + "\n")
    .write(to: launcher.configURL(.claude), atomically: true, encoding: .utf8)
// Antigravity：指向另一份还在的 App → 不抢
try! (HookJSONWriter.pythonStyle(try! HookTransform.install(.antigravity, into: nil, bin: liveOtherBin)) + "\n")
    .write(to: launcher.configURL(.antigravity), atomically: true, encoding: .utf8)
// Codex：只有别人的 → 从没接入过，不碰
let codexOthers = "{\"hooks\": {\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"sync.sh\"}]}]}}"
try! codexOthers.write(to: launcher.configURL(.codex), atomically: true, encoding: .utf8)
check(launcher.status(.claude).state == .outdated && !launcher.status(.claude).pointsAtThisApp, "旧位置 → 需要更新、不指向这个 App")
let launchResults = launcher.updateExistingIfOutdated()
check(launchResults.map(\.agent) == [.claude] && launchResults.first?.outcome == .updated, "启动时只更新了 Claude")
check(launcher.status(.claude).state == .current && launcher.status(.claude).pointsAtThisApp, "Claude 现在指向这个 App")
check(launcher.status(.antigravity).hookBinaries == [liveOtherBin], "指向另一份还在的 App 的不动")
check(text(launcher.configURL(.codex)) == codexOthers, "从没接入过的不自动接入")
// 下面这些「需要更新」启动时都不动，留给设置页点「更新」
func writeConfig(_ agent: HookAgent, _ root: HookJSON) -> String {
    let t = HookJSONWriter.pythonStyle(root) + "\n"
    try! t.write(to: launcher.configURL(agent), atomically: true, encoding: .utf8)
    return t
}
func edited(_ root: HookJSON, _ from: String, _ to: String) -> HookJSON {
    J(HookJSONWriter.pythonStyle(root).replacingOccurrences(of: from, with: to))
}
// 规格变了（指向这个 App 但少了一组）
var agyOld = try! HookTransform.install(.antigravity, into: nil, bin: newBin)
if case .object(var top) = agyOld, case .object(var g)? = top.value(for: "island-pals") {
    g.remove("PreToolUse"); top.set("island-pals", .object(g)); agyOld = .object(top)
}
let agyOldText = writeConfig(.antigravity, agyOld)
// 旧位置的程序不在了，但你删过一个事件
var claudeGoneEdited = try! HookTransform.install(.claude, into: nil, bin: goneBin)
if case .object(var top) = claudeGoneEdited, case .object(var hooks)? = top.value(for: "hooks") {
    hooks.remove("Notification"); top.set("hooks", .object(hooks)); claudeGoneEdited = .object(top)
}
let claudeGoneEditedText = writeConfig(.claude, claudeGoneEdited)
// Codex：旧位置的程序不在了，但你改过超时
let codexGoneSlow = writeConfig(.codex, edited(try! HookTransform.install(.codex, into: nil, bin: goneBin), "\"timeout\": 300", "\"timeout\": 120"))
check([HookAgent.claude, .codex, .antigravity].allSatisfy { launcher.status($0).state == .outdated }, "三家都是「需要更新」")
check(launcher.updateExistingIfOutdated().isEmpty, "规格变了、删过事件、改过超时：启动时都不动")
check(text(launcher.configURL(.antigravity)) == agyOldText && text(launcher.configURL(.claude)) == claudeGoneEditedText
      && text(launcher.configURL(.codex)) == codexGoneSlow, "启动时一个字都没改")
// 指向这个 App、改过 matcher：不动
let claudeMatcher = writeConfig(.claude, edited(try! HookTransform.install(.claude, into: nil, bin: newBin), "\"matcher\": \"AskUserQuestion\"", "\"matcher\": \"Ask\""))
check(launcher.updateExistingIfOutdated().isEmpty && text(launcher.configURL(.claude)) == claudeMatcher, "指向这个 App、改过 matcher：启动时不动")
// Codex：一条指向不在的旧位置、一条指向还在的另一份 App：不动
var codexHalf = try! HookTransform.install(.codex, into: nil, bin: goneBin)
codexHalf = edited(codexHalf, "\(goneBin) codex --interactive", "\(liveOtherBin) codex --interactive")
let codexHalfText = writeConfig(.codex, codexHalf)
check(launcher.updateExistingIfOutdated().isEmpty && text(launcher.configURL(.codex)) == codexHalfText, "Codex 还有一条指向在的程序：启动时不动")
// Codex：条目没改过、原来的程序全都不在了 → 启动时改成指向这个 App；保留别人的组和位置
let codexGone = try! HookTransform.install(.codex, into: J("{\"hooks\":{\"Stop\":[\(codexOther)]}}"), bin: goneBin)
_ = writeConfig(.codex, codexGone)
check(codexGone["hooks"]?["Stop"]?.arrayValue?.first == J(codexOther), "（准备：Codex Stop = [别人的, 我们的旧的]）")
_ = writeConfig(.claude, try! HookTransform.install(.claude, into: nil, bin: newBin))
_ = writeConfig(.antigravity, try! HookTransform.install(.antigravity, into: nil, bin: newBin))
let launch3 = launcher.updateExistingIfOutdated()
check(launch3.map(\.agent) == [.codex] && launch3.first?.outcome == .updated, "Codex 原来的程序全不在了：启动时更新")
let codexNow = HookJSONParser.parse(Data(text(launcher.configURL(.codex)).utf8))
check(launcher.status(.codex).state == .current && codexNow?["hooks"]?["Stop"]?.arrayValue?.first == J(codexOther),
      "Codex 更新后是最新，别人的组还在第一位")
check(launcher.updateExistingIfOutdated().isEmpty, "都是最新时启动什么都不做")
// 启动时的结果留给设置页取一次
let launchHook = HookInstaller(home: launchHome, hookBinary: newBin)
_ = writeConfig(.codex, try! HookTransform.install(.codex, into: nil, bin: goneBin))
launchHook.updateOnLaunch()
var taken: [HookActionResult]? = nil
launchHook.takeLaunchResults { taken = $0 }
let launchDeadline = Date().addingTimeInterval(5)
while taken == nil && Date() < launchDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
check(taken?.map(\.agent) == [.codex] && taken?.first?.outcome == .updated, "启动时改过的结果能取到（给设置页提醒重新信任）")
var takenAgain: [HookActionResult]? = nil
launchHook.takeLaunchResults { takenAgain = $0 }
while takenAgain == nil && Date() < launchDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
check(takenAgain?.isEmpty == true, "取一次就清空")

// 异步入口：回到主线程
let asyncHome = makeHome("async")
try! fm.createDirectory(at: asyncHome.appendingPathComponent(".codex"), withIntermediateDirectories: true)
let asyncInst = HookInstaller(home: asyncHome, hookBinary: makeBin(asyncHome))
var asyncDone = false
asyncInst.run([.codex, .claude], remove: false) { results, statuses, problem in
    check(Thread.isMainThread, "结果回到主线程")
    check(results.map(\.outcome) == [.installed, .toolMissing], "一键接入：装上有的、跳过没装的")
    check(statuses.first { $0.agent == .codex }?.state == .current && problem == nil, "接入后状态是最新")
    asyncDone = true
}
let deadline = Date().addingTimeInterval(5)
while !asyncDone && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
check(asyncDone, "异步完成")

print(fails == 0 ? "UNIT PASS" : "UNIT FAILED: \(fails)")
exit(fails == 0 ? 0 : 1)
