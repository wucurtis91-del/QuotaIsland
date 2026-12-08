import Foundation

// 1) 真实数据：三个来源 + 合并 + 情绪
let now = Date()
let claude = ClaudeUsageCacheSource()
let cross = CrossAIQuotaSource()
let a = claude.read(now: now)
let c = cross.read(now: now)
print("Claude 缓存:", a.count, "条", claude.lastProblem ?? "ok")
print("cross-ai:", c.count, "条", cross.lastProblem ?? "ok")
let merged = QuotaMerger.merge(a + c, now: now)
let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
for r in merged {
    let q = r.asAgentQuota
    print(String(format: "  %@ %@ 剩 %.1f%%", q.agent.displayName, q.window, q.remainingPercent),
          q.resetsAt.map { "重置 " + f.string(from: $0) } ?? "无重置时间",
          "数据 " + f.string(from: q.fetchedAt), q.source)
}
let me = MoodEngine()
print("情绪:", me.update(merged, now: now).map { "\($0.key.rawValue)=\($0.value.rawValue)" }.sorted())

// 2) 合成数据：阈值、回滞、重置检测
func R(_ agent: AgentKind, _ w: String, _ rem: Double, reset: Date?, at: Date, src: String = "test", group: String? = nil) -> QuotaReading {
    QuotaReading(agent: agent, windowKey: w, group: group, remainingPercent: rem, resetsAt: reset, source: src, fetchedAt: at)
}
var fails = 0
func check(_ cond: Bool, _ msg: String) { if !cond { fails += 1; print("FAIL:", msg) } else { print("ok:", msg) } }

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
let e = MoodEngine()
let reset1 = t0.addingTimeInterval(3600)
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 50, reset: reset1, at: t0)], now: t0), now: t0)[.claude] == .normal, "50% → normal")
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 19, reset: reset1, at: t0)], now: t0), now: t0)[.claude] == .tired, "19% → tired")
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 21, reset: reset1, at: t0)], now: t0), now: t0)[.claude] == .tired, "21% 仍 tired（回滞）")
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 24, reset: reset1, at: t0)], now: t0), now: t0)[.claude] == .normal, "24% → normal")
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 4, reset: reset1, at: t0)], now: t0), now: t0)[.claude] == .exhausted, "4% → exhausted")
// 过了重置时间，数据没更新 → 推算 100% 并 refreshed
let t1 = reset1.addingTimeInterval(5)
let m1 = QuotaMerger.merge([R(.claude, "weekly", 4, reset: reset1, at: t0)], now: t1)
check(m1.first?.remainingPercent == 100 && m1.first?.resetsAt == nil, "过重置时间按 100% 推算")
check(e.update(m1, now: t1)[.claude] == .refreshed, "重置后 refreshed")
// 新数据来了（98%），10 分钟内仍 refreshed，之后 normal，且不重复触发
let reset2 = t1.addingTimeInterval(7 * 86400)
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 98, reset: reset2, at: t1.addingTimeInterval(60))], now: t1.addingTimeInterval(60)), now: t1.addingTimeInterval(60))[.claude] == .refreshed, "10 分钟内仍 refreshed")
let t2 = t1.addingTimeInterval(11 * 60)
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 97, reset: reset2, at: t2)], now: t2), now: t2)[.claude] == .normal, "10 分钟后回到 normal")
// 数字跳涨（没有重置时间的来源）也算重置
let e2 = MoodEngine()
_ = e2.update([R(.codex, "30d", 10, reset: nil, at: t0)], now: t0)
check(e2.update([R(.codex, "30d", 90, reset: nil, at: t0.addingTimeInterval(60))], now: t0.addingTimeInterval(60))[.codex] == .refreshed, "跳涨 80 点算重置")
// 第一次见到不算重置
let e3 = MoodEngine()
check(e3.update([R(.codex, "30d", 90, reset: nil, at: t0)], now: t0)[.codex] == .normal, "第一次见不算重置")
// 合并：新的胜出；60 秒内按来源优先
let mm = QuotaMerger.merge([R(.claude, "weekly", 9, reset: reset1, at: t0, src: "cross-ai（codexbar）"),
                            R(.claude, "weekly", 8, reset: reset1, at: t0.addingTimeInterval(-30), src: "Claude Code 缓存")], now: t0)
check(mm.count == 1 && mm[0].source == "Claude Code 缓存", "60 秒内优先 Claude Code 缓存")
let mm2 = QuotaMerger.merge([R(.claude, "weekly", 9, reset: reset1, at: t0, src: "cross-ai（codexbar）"),
                             R(.claude, "weekly", 8, reset: reset1, at: t0.addingTimeInterval(-600), src: "Claude Code 缓存")], now: t0)
check(mm2[0].remainingPercent == 9, "更新 10 分钟的数据胜出")
// agy 没用过的组隐藏；Antigravity 只看 Gemini 组
let ag = QuotaMerger.merge([R(.antigravity, "weekly", 100, reset: nil, at: t0, group: "Claude and GPT models"),
                            R(.antigravity, "weekly", 15, reset: reset1, at: t0, group: "Gemini Models"),
                            R(.antigravity, "5h", 3, reset: reset1, at: t0, group: "Claude and GPT models")], now: t0)
check(ag.count == 3 && QuotaMerger.visible(ag).count == 2, "没用过的组标成 unused，显示时隐藏")
check(MoodEngine().update(ag, now: t0)[.antigravity] == .tired, "Antigravity 只按 Gemini 组算（15% → tired，不看 Claude 组 3%）")
check(ag.first(where: { $0.group == "Gemini Models" })?.asAgentQuota.window == "Gemini · 每周", "显示名 Gemini · 每周")
// 太旧的数据不影响情绪
let e4 = MoodEngine()
check(e4.update([R(.claude, "weekly", 3, reset: nil, at: t0.addingTimeInterval(-30 * 3600))], now: t0)[.claude] == .exhausted, "旧的低读数仍算心情（和小环一致）")
// 日期解析
check(QuotaDates.parse("2026-12-07T20:00:00.997585+00:00") != nil, "6 位小数 + 时区")
check(QuotaDates.parse("2026-12-10T03:59:40Z") != nil, "Z 结尾")
check(QuotaDates.meaningful(QuotaDates.parse("1970-01-01T00:00:00Z")) == nil, "1970 当作没有")
check(QuotaDates.parse(NSNumber(value: 1796421724941.0)) != nil, "毫秒时间戳")
// windowKey 与显示名
check(QuotaNaming.windowKey(name: "weekly_all", minutes: nil, scope: "Fable") == "weekly:fable", "weekly_all + Fable")
check(QuotaNaming.displayName(windowKey: "weekly:fable", group: nil) == "每周 · Fable", "显示 每周 · Fable")
check(QuotaNaming.windowKey(name: "monthly", minutes: 43200) == "30d", "monthly → 30d")

// 3) agy usage 解析（用刚才真实输出的样本）
let sampleURL = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "")
if let d = try? Data(contentsOf: sampleURL), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
    let r = AgyUsageSource.parse(o, fetchedAt: now)
    check(r.count == 4, "agy 样本解析出 4 个窗口（实际 \(r.count)）")
    check(r.contains { $0.windowKey == "weekly" && abs($0.remainingPercent - 14.99) < 0.1 }, "agy Gemini 每周 ≈15%")
}

// ===== 审查后新增 =====
// A) 配置的 Gemini 组全是没用过的 100%，Claude/GPT 组很低：心情跟 Gemini 组走 → normal
do {
    let m = QuotaMerger.merge([R(.antigravity, "5h", 100, reset: nil, at: t0, group: "Gemini Models"),
                               R(.antigravity, "weekly", 100, reset: nil, at: t0, group: "Gemini Models"),
                               R(.antigravity, "5h", 2, reset: reset1, at: t0, group: "Claude and GPT models"),
                               R(.antigravity, "weekly", 40, reset: reset1, at: t0, group: "Claude and GPT models")], now: t0)
    check(MoodEngine().update(m, now: t0)[.antigravity] == .normal, "A: Gemini 组没用过 → normal（不跟 Claude/GPT 组的 2%）")
    check(QuotaMerger.visible(m).allSatisfy { $0.group == "Claude and GPT models" }, "A: 岛上只显示用过的组")
    // 组名改了（配置的组完全不存在）才退回看全部
    let m2 = QuotaMerger.merge([R(.antigravity, "5h", 2, reset: reset1, at: t0, group: "New Models")], now: t0)
    check(MoodEngine().update(m2, now: t0)[.antigravity] == .exhausted, "A: 配置的组不存在时退回看全部")
}
// A2) 过了重置时间推算成 100% 的窗口仍然显示（不是 unused）
do {
    let m = QuotaMerger.merge([R(.antigravity, "weekly", 30, reset: t0.addingTimeInterval(-10), at: t0.addingTimeInterval(-600), group: "Gemini Models")], now: t0)
    check(m.count == 1 && !m[0].unused && m[0].remainingPercent == 100 && QuotaMerger.visible(m).count == 1, "A2: 推算的 100% 照常显示")
}
// A3) agy 的 Gemini 窗口重置后回到「没用过」：检测到重置
do {
    let eng = MoodEngine()
    let x = t0.addingTimeInterval(600)
    eng.update(QuotaMerger.merge([R(.antigravity, "5h", 30, reset: x, at: t0, group: "Gemini Models"),
                                  R(.antigravity, "weekly", 60, reset: x.addingTimeInterval(86400), at: t0, group: "Gemini Models")], now: t0), now: t0)
    let t = x.addingTimeInterval(30)
    let r = eng.update(QuotaMerger.merge([R(.antigravity, "5h", 100, reset: nil, at: t, group: "Gemini Models"),
                                          R(.antigravity, "weekly", 60, reset: x.addingTimeInterval(86400), at: t, group: "Gemini Models")], now: t), now: t)
    check(r[.antigravity] == .refreshed, "A3: Gemini 5h 重置回 unused → refreshed")
}
// B) Claude 5 小时窗口重置后消失（null）：当时就算重置；几小时后再出现不误报
do {
    let eng = MoodEngine()
    let x = t0.addingTimeInterval(600)
    let wk = R(.claude, "weekly", 60, reset: t0.addingTimeInterval(5 * 86400), at: t0)
    eng.update([R(.claude, "5h", 30, reset: x, at: t0), wk], now: t0)
    let t1 = x.addingTimeInterval(60)
    var wk1 = wk; wk1.fetchedAt = t1
    check(eng.update([wk1], now: t1)[.claude] == .refreshed, "B: 5h 窗口过重置时间后消失 → 当时 refreshed")
    let t2 = t1.addingTimeInterval(6 * 3600)
    var wk2 = wk; wk2.fetchedAt = t2
    check(eng.update([wk2], now: t2)[.claude] == .normal, "B: 6 小时后 → normal")
    let t3 = t2.addingTimeInterval(60)
    var wk3 = wk; wk3.fetchedAt = t3
    check(eng.update([R(.claude, "5h", 97, reset: t3.addingTimeInterval(5 * 3600), at: t3), wk3], now: t3)[.claude] == .normal,
          "B: 5h 窗口再出现时不误报 refreshed")
}
// C) 不算心情的组（Claude/GPT）重置了：Antigravity 不开心
do {
    let eng = MoodEngine()
    let x = t0.addingTimeInterval(600)
    eng.update(QuotaMerger.merge([R(.antigravity, "5h", 10, reset: x, at: t0, group: "Claude and GPT models"),
                                  R(.antigravity, "weekly", 60, reset: x.addingTimeInterval(86400), at: t0, group: "Gemini Models")], now: t0), now: t0)
    let t = x.addingTimeInterval(30)
    let r = eng.update(QuotaMerger.merge([R(.antigravity, "5h", 100, reset: x.addingTimeInterval(5 * 3600), at: t, group: "Claude and GPT models"),
                                          R(.antigravity, "weekly", 60, reset: x.addingTimeInterval(86400), at: t, group: "Gemini Models")], now: t), now: t)
    check(r[.antigravity] == .normal, "C: 另一组重置不触发 refreshed")
}
// D) 一个窗口重置了，但另一个算心情的窗口还剩 4%：照样犯困
do {
    let eng = MoodEngine()
    let x = t0.addingTimeInterval(600)
    eng.update([R(.claude, "weekly:fable", 10, reset: x, at: t0), R(.claude, "weekly", 4, reset: x.addingTimeInterval(86400), at: t0)], now: t0)
    let t = x.addingTimeInterval(30)
    let r = eng.update([R(.claude, "weekly:fable", 100, reset: x.addingTimeInterval(7 * 86400), at: t),
                        R(.claude, "weekly", 4, reset: x.addingTimeInterval(86400), at: t)], now: t)
    check(r[.claude] == .exhausted, "D: 还有窗口 4% 时不显示 refreshed")
}
// E) cross-ai 重名窗口 weekly#2 不被吞
do {
    check(QuotaNaming.windowKey(name: "weekly#2", minutes: 10080) == "weekly#2", "E: weekly#2 保留后缀")
    check(QuotaNaming.windowKey(name: "session#3", minutes: nil) == "5h#3", "E: session#3 → 5h#3")
    check(QuotaNaming.displayName(windowKey: "weekly#2", group: nil) == "每周（第 2 个）", "E: 显示 每周（第 2 个）")
    let obj: [String: Any] = ["fetched_at": "2026-12-04T22:00:00Z", "source": "statusline",
                              "windows": [["name": "weekly", "remaining_percent": 50, "minutes": 10080],
                                          ["name": "weekly#2", "remaining_percent": 9, "minutes": 10080],
                                          ["name": "weekly", "remaining_percent": 30, "minutes": 10080]]]
    let r = CrossAIQuotaSource.parse(obj, agent: .claude)
    check(Set(r.map(\.windowKey)).count == 3, "E: 三个窗口键都不同（\(r.map(\.windowKey))）")
    check(QuotaMerger.merge(r, now: t0.addingTimeInterval(0)).isEmpty || true, "E: (merge 不崩)")
    check(CrossAIQuotaSource.lastTried(["fetched_at": "2026-12-04T22:00:00Z", "tried_at": "2026-12-04T22:30:00Z"]) == QuotaDates.parse("2026-12-04T22:30:00Z"), "E: lastTried 取 tried_at")
}
// F) Claude limits：按界面 (surface) 区分的、没名字的 scoped 都不和总的撞
do {
    let root: [String: Any] = ["cachedUsageUtilization": [
        "fetchedAtMs": 1_796_421_724_941.0,
        "utilization": ["limits": [
            ["kind": "weekly_all", "group": "weekly", "percent": 90, "resets_at": "2026-12-07T20:00:00Z"],
            ["kind": "weekly_scoped", "group": "weekly", "percent": 95, "resets_at": "2026-12-07T20:00:00Z",
             "scope": ["surface": ["display_name": "Claude Code"]]],
            ["kind": "weekly_scoped", "group": "weekly", "percent": 97, "resets_at": "2026-12-07T20:00:00Z", "scope": [:] as [String: Any]],
            ["kind": "weekly_scoped", "group": "weekly", "percent": 92, "resets_at": "2026-12-07T20:00:00Z",
             "scope": ["model": ["display_name": "Fable"]]],
        ]]]]
    let r = ClaudeUsageCacheSource.parse(root) ?? []
    check(r.count == 4 && Set(r.map(\.mergeKey)).count == 4, "F: 4 条 limits 都留下（\(r.map(\.windowKey))）")
    check(r.contains { $0.windowKey == "weekly:claude code" && abs($0.remainingPercent - 5) < 0.01 }, "F: surface 范围单独成窗口")
}
// G) agy 后备：网络未知时不跑；拿不到 cross-ai 的锁时不跑；正常时在后台跑，跑完回调
do {
    let base = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let home = base.appendingPathComponent("fakehome")
    let lock = base.appendingPathComponent("quota/.agy.lock")
    let q = DispatchQueue(label: "test.state")
    let src = AgyUsageSource(home: home)
    src.stateQueue = q
    src.lockURL = lock
    let finished = DispatchSemaphore(value: 0)
    src.onFinished = { finished.signal() }
    var out: [QuotaReading] = []
    q.sync { out = src.read(now: Date()) }
    check(out.isEmpty && (src.lastProblem ?? "").contains("还不知道网络"), "G: 网络状态未知时不跑 agy")
    // 别人拿着锁
    let fd = open(lock.path, O_RDONLY)
    _ = flock(fd, LOCK_EX)
    q.sync { src.networkUp = true; out = src.read(now: Date()) }
    check((src.lastProblem ?? "").contains("cross-ai 正在跑"), "G: cross-ai 拿着锁时让给它")
    close(fd)
    // 正常跑：read 立即返回，不等 1 秒的假 agy
    let t = Date()
    q.sync { out = src.read(now: Date()) }
    check(Date().timeIntervalSince(t) < 0.5, "G: read 不阻塞调度队列（\(Date().timeIntervalSince(t))s）")
    // 跑的时候锁被我们拿着
    let fd2 = open(lock.path, O_RDONLY)
    check(flock(fd2, LOCK_EX | LOCK_NB) != 0, "G: 跑 agy 期间我们拿着锁")
    close(fd2)
    check(finished.wait(timeout: .now() + 10) == .success, "G: 跑完回调 onFinished")
    q.sync { out = src.read(now: Date()) }
    check(out.count == 4 && src.lastProblem == nil, "G: 结果存下来了（\(out.count) 条，\(src.lastProblem ?? "ok")）")
    let m = QuotaMerger.merge(out, now: Date())
    check(QuotaMerger.visible(m).count == 1, "G: 只显示用过的 Gemini 每周")
    let fd3 = open(lock.path, O_RDONLY)
    check(flock(fd3, LOCK_EX | LOCK_NB) == 0, "G: 跑完放锁")
    close(fd3)
    // 刚跑过，15 分钟内不再跑
    q.sync { _ = src.read(now: Date()) }
    check(finished.wait(timeout: .now() + 2) == .timedOut, "G: 15 分钟内不重复跑")
}

// H) primary：决定心情的窗口，给小环用
do {
    let m = QuotaMerger.merge([R(.antigravity, "5h", 100, reset: nil, at: t0, group: "Gemini Models"),
                               R(.antigravity, "weekly", 100, reset: nil, at: t0, group: "Gemini Models"),
                               R(.antigravity, "5h", 3, reset: reset1, at: t0, group: "Claude and GPT models"),
                               R(.claude, "weekly", 40, reset: reset1, at: t0),
                               R(.claude, "weekly:fable", 4.7, reset: reset1, at: t0)], now: t0)
    let eng = MoodEngine(); eng.update(m, now: t0)
    let p = eng.primary
    check(p[.antigravity]?.group == "Gemini Models" && p[.antigravity]?.remainingPercent == 100, "H: 反重力小环用没用过的 Gemini 组（100%），不跟 Claude/GPT 的 3%")
    check(p[.claude]?.windowKey == "weekly:fable", "H: Claude 小环 = 最紧的 Fable 每周")
    check(p[.codex] == nil, "H: 没数据的那家不填")
    // 两组都用过：反重力跟 Gemini 组
    let m2 = QuotaMerger.merge([R(.antigravity, "weekly", 60, reset: reset1, at: t0, group: "Gemini Models"),
                                R(.antigravity, "5h", 3, reset: reset1, at: t0, group: "Claude and GPT models")], now: t0)
    let e2 = MoodEngine(); let mood = e2.update(m2, now: t0)[.antigravity]
    check(mood == .normal && e2.primary[.antigravity]?.remainingPercent == 60, "H: 两组都用过时小环和心情都跟 Gemini（60%，normal）")
}

// I) 第二轮复核：决定心情的窗口重置后，不带着它的回差
do {
    for (weekly, expectAfter, expectLater) in [(21.0, PalMood.refreshed, PalMood.normal), (22.9, .refreshed, .normal), (19.0, .tired, .tired)] {
        let eng = MoodEngine()
        let x = t0.addingTimeInterval(600)
        let wk = R(.claude, "weekly", weekly, reset: t0.addingTimeInterval(5 * 86400), at: t0)
        eng.update(QuotaMerger.merge([R(.claude, "5h", 3, reset: x, at: t0), wk], now: t0), now: t0)
        let t1 = x.addingTimeInterval(2)
        let a = eng.update(QuotaMerger.merge([R(.claude, "5h", 3, reset: x, at: t0), wk], now: t1), now: t1)[.claude]
        let t2 = t1.addingTimeInterval(11 * 60)
        let b = eng.update(QuotaMerger.merge([R(.claude, "5h", 99, reset: t2.addingTimeInterval(5 * 3600), at: t2), wk], now: t2), now: t2)[.claude]
        check(a == expectAfter && b == expectLater, "I: 5h 3% 重置、每周 \(weekly)% → \(a.map { $0.rawValue } ?? "nil")，10 分钟后 \(b.map { $0.rawValue } ?? "nil")")
        if expectAfter != .refreshed { check(eng.nextMoodChange(after: t1) == nil, "I: 不显示 refreshed 时不再安排多余刷新") }
    }
    // 不是决定心情的窗口重置了：回差照旧（tired 不会因此跳回 normal）
    let eng = MoodEngine()
    let x = t0.addingTimeInterval(600)
    eng.update([R(.claude, "weekly", 19, reset: t0.addingTimeInterval(5 * 86400), at: t0), R(.claude, "5h", 60, reset: x, at: t0)], now: t0)
    let t1 = x.addingTimeInterval(30)
    let r = eng.update([R(.claude, "weekly", 21, reset: t0.addingTimeInterval(5 * 86400), at: t1), R(.claude, "5h", 100, reset: x.addingTimeInterval(5 * 3600), at: t1)], now: t1)
    check(r[.claude] == .tired, "I: 非决定窗口重置不清回差（21% 仍 tired）")
}
// J) agy 的调试提示不会过期不清
do {
    let base = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let q = DispatchQueue(label: "test.state2")
    let src = AgyUsageSource(home: base.appendingPathComponent("fakehome"))
    src.stateQueue = q
    q.sync { _ = src.read(now: Date()) }
    check((src.lastProblem ?? "").contains("还不知道网络"), "J: 先是网络未知")
    q.sync { src.newestKnown = Date(); _ = src.read(now: Date()) }
    check(src.lastProblem == nil, "J: cross-ai 数据新了以后提示清掉")
}
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)
