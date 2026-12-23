import Foundation

// 1) 真实数据：三个来源 + 合并 + 情绪
let now = Date()
let claude = ClaudeUsageCacheSource()
let cross = CrossAIQuotaSource()
let codexLog = CodexSessionLogSource()
let a = claude.read(now: now)
let c = cross.read(now: now)
let t0Logs = Date()
let cl = codexLog.read(now: now)
let logsMs = Int(Date().timeIntervalSince(t0Logs) * 1000)
print("Claude 缓存:", a.count, "条", claude.lastProblem ?? "ok")
print("cross-ai:", c.count, "条", cross.lastProblem ?? "ok")
print("Codex 对话记录:", cl.count, "条", codexLog.lastProblem ?? "ok", "（\(logsMs) ms）")
let merged = QuotaMerger.merge(a + c + cl, now: now)
let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
for r in merged {
    let q = r.asAgentQuota
    print(q.isAwaitingRefresh ? "  \(q.agent.displayName) \(q.window) 等待刷新" : String(format: "  %@ %@ 剩 %.1f%%", q.agent.displayName, q.window, q.remainingPercent),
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
// Window-specific burn rates must survive reloads but never cross a reset or data gap.
do {
    var history = QuotaForecastHistory()
    func sample(_ minute: Int, _ percent: Double, _ resetMinute: Int = 180, scope: String = "5h") -> AgentQuota {
        let when = t0.addingTimeInterval(Double(minute) * 60)
        let r = R(.codex, scope, percent, reset: t0.addingTimeInterval(Double(resetMinute) * 60), at: when)
        return history.project([r], now: when)[0]
    }
    _ = sample(0, 60)
    check(sample(15, 45).outlook == .collecting, "两次读数不足以预测")
    for _ in 0..<5 { _ = sample(15, 45) }
    check(sample(15, 45).outlook == .collecting, "反复轮询同一读数不会累积样本")
    let projected = sample(30, 30)
    check(projected.outlook == .projection(emptyAt: t0.addingTimeInterval(3600), pointsPerHour: 60, observedMinutes: 30),
          "按消耗速度预测额度先于重置用完")
    check(sample(30, 80, scope: "weekly").outlook == .collecting, "不同窗口不共享预测样本")
    let encoded = try JSONEncoder().encode(history)
    history = try JSONDecoder().decode(QuotaForecastHistory.self, from: encoded)
    check(sample(30, 30).outlook == projected.outlook, "重新打开后可续用近期历史")
    check(sample(35, 99, 360).outlook == .collecting, "重置开始新历史")
    _ = sample(50, 99, 360)
    check(sample(65, 99, 360).outlook == .flat, "用量持平不虚构用尽时间")
    check(sample(70, 100, 360).outlook == .collecting, "额度回补后重新收集")
    check(sample(115, 95, 360).outlook == .collecting, "睡眠后的长间隔重新收集")
    let stale = R(.codex, "5h", 85, reset: t0.addingTimeInterval(360 * 60), at: t0)
    check(history.project([stale], now: t0.addingTimeInterval(120 * 60))[0].outlook == .stale, "旧读数不用于预测")
    check(sample(120, 0, 360).outlook == .empty, "实测额度已用尽")
}
let e = MoodEngine()
let reset1 = t0.addingTimeInterval(3600)
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 50, reset: reset1, at: t0)], now: t0), now: t0)[.claude] == .normal, "50% → normal")
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 19, reset: reset1, at: t0)], now: t0), now: t0)[.claude] == .tired, "19% → tired")
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 21, reset: reset1, at: t0)], now: t0), now: t0)[.claude] == .tired, "21% 仍 tired（回滞）")
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 24, reset: reset1, at: t0)], now: t0), now: t0)[.claude] == .normal, "24% → normal")
check(e.update(QuotaMerger.merge([R(.claude, "weekly", 4, reset: reset1, at: t0)], now: t0), now: t0)[.claude] == .exhausted, "4% → exhausted")
// 重置点只表示上一轮到期，保留旧读数供核对，等新一轮实测。
let t1 = reset1.addingTimeInterval(5)
let m1 = QuotaMerger.merge([R(.claude, "weekly", 4, reset: reset1, at: t0)], now: t1)
check(m1.first?.remainingPercent == 4 && m1.first?.resetsAt == reset1, "保留到期读数和原重置点")
check(e.update(m1, now: t1)[.claude] == nil && e.primary[.claude] == nil, "重置后等待读数，暂停该窗口心情和小环")
for provider in AgentKind.allCases {
    let group = provider == .antigravity ? "Gemini" : nil
    let before = R(provider, "weekly", 1, reset: reset1, at: reset1.addingTimeInterval(-5), src: "Codex app-server", group: group)
    let after = R(provider, "weekly", 87, reset: reset1.addingTimeInterval(604800), at: t1, src: "cross-ai", group: group)
    let pending = QuotaMerger.merge([before], now: reset1)
    let engine = MoodEngine()
    var forecast = QuotaForecastHistory()
    let row = forecast.project(pending, now: reset1)[0]
    check(row.isAwaitingRefresh && row.outlook == .stale && row.remainingPercent == 1, "\(provider) 到期行保留上次读数且无预测")
    let hub = MonitorHub()
    hub.quotas = [row]
    hub.primaryQuota = [provider: row]
    check(hub.ringQuota(for: provider) == nil, "\(provider) 等待行不参与小环")
    engine.update(pending, now: reset1)
    engine.update(pending, now: t1)
    check(engine.lastResets.isEmpty && engine.primary[provider] == nil, "\(provider) 反复轮询过期数据不庆祝")
    for pair in [[before,after],[after,before]] {
        let result = QuotaMerger.merge(pair, now: t1)
        check(result.first == after, "\(provider) 跨周期实测优先于过期来源")
        engine.update(result, now: t1)
    }
    check(engine.lastResets.count == 1 && engine.primary[provider]?.remainingPercent == 87, "\(provider) 实测后恢复，只庆祝一次")
}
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
// A2) 过了重置时间保留一行等待刷新
do {
    let m = QuotaMerger.merge([R(.antigravity, "weekly", 30, reset: t0.addingTimeInterval(-10), at: t0.addingTimeInterval(-600), group: "Gemini Models")], now: t0)
    check(m.count == 1 && !m[0].unused && m[0].remainingPercent == 30 && QuotaMerger.visible(m).count == 1, "A2: 过期的 30% 保留历史实测值")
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
// B) Claude 5 小时窗口重置后消失（null）：不庆祝；几小时后再出现不误报
do {
    let eng = MoodEngine()
    let x = t0.addingTimeInterval(600)
    let wk = R(.claude, "weekly", 60, reset: t0.addingTimeInterval(5 * 86400), at: t0)
    eng.update([R(.claude, "5h", 30, reset: x, at: t0), wk], now: t0)
    let t1 = x.addingTimeInterval(60)
    var wk1 = wk; wk1.fetchedAt = t1
    check(eng.update([wk1], now: t1)[.claude] == .normal, "B: 5h 窗口消失不报重置")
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
    for (weekly, expectAfter, expectLater) in [(21.0, PalMood.normal, PalMood.normal), (22.9, .normal, .normal), (19.0, .tired, .tired)] {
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

// ===== 不靠 cross-ai 的新来源 =====
let checkBase = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
// 「钥匙串被拒绝」的记录写在单独的一份 UserDefaults 里，跑完删掉，不碰 App 自己的设置。
let testDefaultsName = "monitor-check-\(getpid())"
let testDefaults = UserDefaults(suiteName: testDefaultsName)!
defer { testDefaults.removePersistentDomain(forName: testDefaultsName) }
func fixture(_ name: String) -> Data { (try? Data(contentsOf: checkBase.appendingPathComponent("fixtures/" + name))) ?? Data() }
func jsonObject(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:] }

// K) Claude 官方接口：和缓存同一个解析；钥匙串只取 accessToken / expiresAt；后台请求、限流退避
do {
    let live = jsonObject(fixture("claude-usage-live.json"))
    check(!live.isEmpty, "K: 读到接口样本")
    let r = ClaudeUsageParser.parse(live, fetchedAt: t0, source: ClaudeOAuthUsageSource.sourceLabel)
    check(r.count == 2 && Set(r.map(\.windowKey)) == ["weekly", "weekly:fable"], "K: 接口样本解析出 每周 和 每周·Fable（\(r.map(\.windowKey))）")
    check(r.contains { $0.windowKey == "weekly" && abs($0.remainingPercent - 58.8) < 0.01 }, "K: 每周剩 58.8%（100 − percent_precise）")
    check(r.contains { $0.windowKey == "weekly:fable" && abs($0.remainingPercent - 11.5) < 0.01 && $0.resetsAt != nil }, "K: Fable 剩 11.5%，有重置时间")
    check(r.allSatisfy { $0.source == ClaudeOAuthUsageSource.sourceLabel && $0.fetchedAt == t0 }, "K: 来源和时间写对")
    // 同一份数据放进缓存格式，解析结果一样（共用一份代码）
    let cacheRoot: [String: Any] = ["cachedUsageUtilization": ["fetchedAtMs": t0.timeIntervalSince1970 * 1000, "utilization": live]]
    let rc = ClaudeUsageCacheSource.parse(cacheRoot) ?? []
    check(rc.map(\.windowKey) == r.map(\.windowKey) && rc.map(\.remainingPercent) == r.map(\.remainingPercent), "K: 缓存和接口解析一致")

    // 钥匙串内容
    let credText = String(decoding: fixture("claude-credentials.json"), as: UTF8.self)
    func creds(expiresInMinutes m: Double) -> Data {
        Data(credText.replacingOccurrences(of: "EXPIRES", with: String(Int64((Date().timeIntervalSince1970 + m * 60) * 1000))).utf8)
    }
    if case .token(let tk) = ClaudeOAuthUsageSource.parseCredentials(creds(expiresInMinutes: 60), now: Date()) {
        check(tk == "test-access-token", "K: 取到 accessToken")
    } else { check(false, "K: 取到 accessToken") }
    if case .expired = ClaudeOAuthUsageSource.parseCredentials(creds(expiresInMinutes: -5), now: Date()) { check(true, "K: 过期的令牌不用") } else { check(false, "K: 过期的令牌不用") }
    if case .expired = ClaudeOAuthUsageSource.parseCredentials(creds(expiresInMinutes: 0.5), now: Date()) { check(true, "K: 不到 1 分钟就过期也不用") } else { check(false, "K: 不到 1 分钟就过期也不用") }
    if case .missing = ClaudeOAuthUsageSource.parseCredentials(Data("{}".utf8), now: Date()) { check(true, "K: 认不出的内容当没有") } else { check(false, "K: 认不出的内容当没有") }
    // security 的退出码：0 读到；44 没有这一项；别的（128 取消、51 被拒绝）都当被拒绝；钥匙串锁着时根本不起 security
    var securityRuns = 0
    func kc(locked: Bool = false, _ status: Int32, timedOut: Bool = false) -> ClaudeOAuthUsageSource.Credentials {
        ClaudeOAuthUsageSource.credentials(now: Date(), keychainLocked: { locked }) {
            securityRuns += 1
            return ProcessRunner.Result(status: status, output: status == 0 ? creds(expiresInMinutes: 60) : Data(), timedOut: timedOut)
        }
    }
    if case .token = kc(0) { check(true, "K: 退出码 0 → 读到令牌") } else { check(false, "K: 退出码 0 → 读到令牌") }
    if case .missing(let why) = kc(44) { check(why.contains("没有"), "K: 退出码 44 → 没有这一项") } else { check(false, "K: 退出码 44 → 没有这一项") }
    if case .refused(128) = kc(128) { check(true, "K: 退出码 128（点了取消）→ 被拒绝") } else { check(false, "K: 退出码 128 → 被拒绝") }
    if case .refused(51) = kc(51) { check(true, "K: 退出码 51（被拒绝）→ 被拒绝") } else { check(false, "K: 退出码 51 → 被拒绝") }
    if case .prompted = kc(-1, timedOut: true) { check(true, "K: 超时 → 要点允许") } else { check(false, "K: 超时 → 要点允许") }
    let runsBefore = securityRuns
    if case .locked = kc(locked: true, 0) { check(securityRuns == runsBefore, "K: 钥匙串锁着 → 不起 security") } else { check(false, "K: 钥匙串锁着 → 不起 security") }
    _ = ClaudeOAuthUsageSource.defaultKeychainLocked()   // 只看状态，不弹框；能调用就行

    // 请求本身
    let req = ClaudeOAuthUsageSource.makeRequest(token: "test-access-token")
    check(req.url?.absoluteString == "https://api.anthropic.com/api/oauth/usage" && req.httpMethod == "GET", "K: 只 GET api.anthropic.com/api/oauth/usage")
    check(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-access-token"
          && req.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20"
          && req.value(forHTTPHeaderField: "User-Agent") == "QuotaIsland", "K: 请求头")

    // 调度：换掉钥匙串和网络
    let q = DispatchQueue(label: "test.claude-live")
    let src = ClaudeOAuthUsageSource()
    src.stateQueue = q
    src.defaults = testDefaults
    var credCalls = 0, fetchCalls = 0
    var nextStatus: Int? = 200
    var nextRetryAfter: TimeInterval?
    var nextCreds: ClaudeOAuthUsageSource.Credentials = .token("test-access-token")
    let body = fixture("claude-usage-live.json")
    src.readCredentials = { _ in credCalls += 1; return nextCreds }
    src.fetch = { request, done in
        fetchCalls += 1
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            done(.init(status: nextStatus, body: nextStatus == 200 ? body : nil, retryAfter: nextRetryAfter))
        }
    }
    let fin = DispatchSemaphore(value: 0)
    src.onFinished = { fin.signal() }
    var out: [QuotaReading] = []
    let base = Date()
    q.sync { out = src.read(now: base) }
    check(out.isEmpty && credCalls == 0 && fetchCalls == 0, "K: 网络状态未知时不读钥匙串、不发请求")
    let tStart = Date()
    q.sync { src.networkUp = true; out = src.read(now: base) }
    check(Date().timeIntervalSince(tStart) < 0.2, "K: read 不等请求（不阻塞调度队列）")
    check(fin.wait(timeout: .now() + 5) == .success, "K: 请求完回调 onFinished")
    q.sync { out = src.read(now: base.addingTimeInterval(5)) }
    check(out.count == 2 && src.lastProblem == nil && fetchCalls == 1, "K: 结果存下来了（\(out.count) 条）")
    q.sync { _ = src.read(now: base.addingTimeInterval(60)) }
    check(fetchCalls == 1, "K: 2 分钟内不重复问")
    q.sync { src.newestKnown = base.addingTimeInterval(150); _ = src.read(now: base.addingTimeInterval(180)) }
    check(fetchCalls == 1, "K: Claude Code 缓存刚更新过就不问")
    q.sync { src.newestKnown = nil; src.requestSoon(); _ = src.read(now: base.addingTimeInterval(70)) }
    check(fin.wait(timeout: .now() + 5) == .success && fetchCalls == 2, "K: 手动刷新不等 2 分钟")
    // 429：至少等 10 分钟（Retry-After 更长就听它的）。退避从开始问的时刻算。
    nextStatus = 429; nextRetryAfter = 1200
    let t429 = base.addingTimeInterval(200)
    q.sync { _ = src.read(now: t429) }
    check(fin.wait(timeout: .now() + 5) == .success && fetchCalls == 3, "K: 发出第 3 次（会收到 429）")
    nextStatus = 200; nextRetryAfter = nil
    q.sync { out = src.read(now: t429.addingTimeInterval(11 * 60)) }
    check(fetchCalls == 3 && out.count == 2 && (src.lastProblem ?? "").contains("429"), "K: 429 后按 Retry-After 等 20 分钟，旧读数还在")
    let tOK = t429.addingTimeInterval(21 * 60)
    q.sync { _ = src.read(now: tOK) }
    check(fin.wait(timeout: .now() + 5) == .success && fetchCalls == 4 && src.lastProblem == nil, "K: 等够了再问")
    // 连不上：等 10 分钟
    nextStatus = nil
    let tDown = tOK.addingTimeInterval(5 * 60)
    q.sync { _ = src.read(now: tDown) }
    check(fin.wait(timeout: .now() + 5) == .success && fetchCalls == 5, "K: 发出第 5 次（连不上）")
    q.sync { _ = src.read(now: tDown.addingTimeInterval(5 * 60)) }
    check(fetchCalls == 5 && (src.lastProblem ?? "").contains("连不上"), "K: 连不上后 10 分钟内不再问")
    // 令牌过期：请 claude 续；没续成就不发请求
    nextStatus = 200; nextCreds = .expired
    var srcRenews = 0
    src.renewLogin = { srcRenews += 1; return "测试：不续" }
    let tExp = tDown.addingTimeInterval(11 * 60)
    q.sync { _ = src.read(now: tExp) }
    check(fin.wait(timeout: .now() + 5) == .success && fetchCalls == 5 && srcRenews == 1
          && (src.lastProblem ?? "").contains("过期") && (src.lastProblem ?? "").contains("测试：不续"), "K: 令牌过期、claude 没续成 → 不问，说明原因")
    // 钥匙串弹框（超时）：这次运行不再读
    nextCreds = .prompted
    let callsBefore = credCalls
    q.sync { _ = src.read(now: tExp.addingTimeInterval(5 * 60)) }
    check(fin.wait(timeout: .now() + 5) == .success, "K: 钥匙串超时也回调")
    q.sync { _ = src.read(now: tExp.addingTimeInterval(5 * 3600)) }
    check(credCalls == callsBefore + 1 && (src.lastProblem ?? "").contains("不再读"), "K: 钥匙串要点允许时停掉，不反复弹")
    check(testDefaults.bool(forKey: ClaudeOAuthUsageSource.keychainRefusedKey), "K: 记进 UserDefaults")
    // 重启 App（新的实例、同一份设置）：不再读钥匙串
    let relaunched = ClaudeOAuthUsageSource()
    relaunched.stateQueue = q
    relaunched.defaults = testDefaults
    var relaunchCalls = 0
    relaunched.readCredentials = { _ in relaunchCalls += 1; return .token("test-access-token") }
    relaunched.fetch = src.fetch
    let fin2 = DispatchSemaphore(value: 0)
    relaunched.onFinished = { fin2.signal() }
    q.sync { relaunched.networkUp = true; _ = relaunched.read(now: Date()) }
    check(fin2.wait(timeout: .now() + 1) == .timedOut && relaunchCalls == 0 && (relaunched.lastProblem ?? "").contains("不再读"),
          "K: 重启后也不读钥匙串")
    // 手动刷新才清掉，再试一次
    q.sync { relaunched.requestSoon(); _ = relaunched.read(now: Date()) }
    check(fin2.wait(timeout: .now() + 5) == .success && relaunchCalls == 1 && !testDefaults.bool(forKey: ClaudeOAuthUsageSource.keychainRefusedKey),
          "K: 手动刷新清掉记录、再读一次")
    // 被拒绝（退出码 51 之类）：和要点允许一样停掉并记下来
    relaunched.readCredentials = { _ in relaunchCalls += 1; return .refused(51) }
    q.sync { relaunched.requestSoon(); _ = relaunched.read(now: Date().addingTimeInterval(30)) }
    check(fin2.wait(timeout: .now() + 5) == .success && (relaunched.lastProblem ?? "").contains("被拒绝（51）")
          && testDefaults.bool(forKey: ClaudeOAuthUsageSource.keychainRefusedKey), "K: 钥匙串被拒绝 → 停掉并记下来")
    let refusedCalls = relaunchCalls
    q.sync { _ = relaunched.read(now: Date().addingTimeInterval(3 * 3600)) }
    check(fin2.wait(timeout: .now() + 1) == .timedOut && relaunchCalls == refusedCalls, "K: 被拒绝后不再读")
    q.sync { relaunched.requestSoon() }
    // 钥匙串锁着：这一轮不读，不停用，下一轮再看
    let lockedSrc = ClaudeOAuthUsageSource()
    lockedSrc.stateQueue = q
    lockedSrc.defaults = testDefaults
    var lockedCalls = 0
    var lockedNow = true
    lockedSrc.readCredentials = { _ in lockedCalls += 1; return lockedNow ? .locked : .token("test-access-token") }
    lockedSrc.fetch = src.fetch
    let fin3 = DispatchSemaphore(value: 0)
    lockedSrc.onFinished = { fin3.signal() }
    let tl = Date()
    q.sync { lockedSrc.networkUp = true; _ = lockedSrc.read(now: tl) }
    check(fin3.wait(timeout: .now() + 5) == .success && (lockedSrc.lastProblem ?? "").contains("锁着")
          && !testDefaults.bool(forKey: ClaudeOAuthUsageSource.keychainRefusedKey), "K: 钥匙串锁着 → 这一轮不读，不记成被拒绝")
    lockedNow = false
    q.sync { _ = lockedSrc.read(now: tl.addingTimeInterval(130)) }
    check(fin3.wait(timeout: .now() + 5) == .success && lockedCalls == 2 && lockedSrc.lastProblem == nil, "K: 解锁后下一轮照常读")
    // 登录被拒（401/403）、服务器出错（5xx）连着发生：10 分钟起每次翻倍，最长 6 小时；成功或手动刷新就恢复
    let bo = ClaudeOAuthUsageSource()
    bo.stateQueue = q
    bo.defaults = testDefaults
    bo.readCredentials = { _ in .token("test-access-token") }
    var boStatus: Int? = 401
    var boCalls = 0
    bo.fetch = { _, done in boCalls += 1; DispatchQueue.global().async { done(.init(status: boStatus, body: boStatus == 200 ? body : nil, retryAfter: nil)) } }
    let finB = DispatchSemaphore(value: 0)
    bo.onFinished = { finB.signal() }
    bo.networkUp = true
    var tb = Date()
    var expected: [TimeInterval] = []
    var got: [TimeInterval] = []
    for i in 0..<7 {
        boStatus = i == 2 ? 503 : 401
        q.sync { _ = bo.read(now: tb) }
        _ = finB.wait(timeout: .now() + 5)
        got.append(q.sync { bo.notBefore.map { $0.timeIntervalSince(tb).rounded() } ?? -1 })
        expected.append(min(6 * 3600, 600 * pow(2, Double(i))))
        tb = q.sync { bo.notBefore ?? tb }.addingTimeInterval(1)
    }
    check(got == expected, "K: 401/503 连着发生 → 等 \(got.map { Int($0 / 60) }) 分钟（10 分钟起翻倍，最长 6 小时）")
    check(boCalls == 7, "K: 每次等够了才再问")
    // 等的时候不问
    q.sync { _ = bo.read(now: tb.addingTimeInterval(-3600)) }
    check(finB.wait(timeout: .now() + 0.5) == .timedOut && boCalls == 7, "K: 翻倍等待期间不问")
    // 手动刷新：清掉翻倍等待，马上再问一次
    boStatus = 200
    q.sync { bo.requestSoon(); _ = bo.read(now: tb.addingTimeInterval(-3600)) }
    check(finB.wait(timeout: .now() + 5) == .success && boCalls == 8 && bo.persistentFailures == 0 && bo.lastProblem == nil,
          "K: 手动刷新清掉翻倍等待，马上再问")
    // 成功之后再出错：又从 10 分钟开始
    boStatus = 401
    let tb2 = tb.addingTimeInterval(600)
    q.sync { _ = bo.read(now: tb2) }
    _ = finB.wait(timeout: .now() + 5)
    check(q.sync { bo.notBefore } == tb2.addingTimeInterval(600), "K: 成功一次后翻倍从头算（10 分钟）")
    // 连不上不算「等也没用」：一直是 10 分钟
    boStatus = nil
    let tb3 = tb2.addingTimeInterval(700)
    q.sync { _ = bo.read(now: tb3) }
    _ = finB.wait(timeout: .now() + 5)
    check(q.sync { bo.notBefore } == tb3.addingTimeInterval(600) && bo.persistentFailures == 1, "K: 连不上不翻倍")

    // 令牌过期 → 请 claude 续登录：续上了就马上问；没续上按 10 分钟起翻倍再试；手动刷新马上再试
    let rn = ClaudeOAuthUsageSource()
    rn.stateQueue = q
    rn.defaults = testDefaults
    rn.networkUp = true
    var rnKeychain: ClaudeOAuthUsageSource.Credentials = .expired
    var rnRenewWorks = true
    var rnRenewResult: String? = nil
    var rnRenews = 0, rnFetches = 0, rnReads = 0
    rn.readCredentials = { _ in rnReads += 1; return rnKeychain }
    rn.renewLogin = {
        rnRenews += 1
        if rnRenewWorks { rnKeychain = .token("renewed-token") }
        return rnRenewResult
    }
    rn.fetch = { request, done in
        rnFetches += 1
        let auth = request.value(forHTTPHeaderField: "Authorization")
        DispatchQueue.global().async { done(.init(status: auth == "Bearer renewed-token" ? 200 : 401, body: body, retryAfter: nil)) }
    }
    let finR = DispatchSemaphore(value: 0)
    rn.onFinished = { finR.signal() }
    var tr = Date()
    q.sync { _ = rn.read(now: tr) }
    check(finR.wait(timeout: .now() + 5) == .success && rnRenews == 1 && rnFetches == 1 && rnReads == 2, "K: 令牌过期 → 请 claude 续、再读钥匙串、马上问（续 \(rnRenews) 次，问 \(rnFetches) 次）")
    q.sync { out = rn.read(now: tr.addingTimeInterval(1)) }
    check(out.count == 2 && rn.lastProblem == nil && rn.renewFailures == 0, "K: 续上后拿到新数据，没有遗留提示")
    // 8 小时后又过期：上次续成功了，不用等，直接再续
    rnKeychain = .expired
    tr = tr.addingTimeInterval(8 * 3600)
    q.sync { _ = rn.read(now: tr) }
    check(finR.wait(timeout: .now() + 5) == .success && rnRenews == 2 && rnFetches == 2, "K: 下次过期照样马上续")
    // 续不上（比如 refresh token 也失效了，要用户重新登录）
    rnKeychain = .expired; rnRenewWorks = false; rnRenewResult = "测试：要重新登录"
    tr = tr.addingTimeInterval(8 * 3600)
    q.sync { _ = rn.read(now: tr) }
    check(finR.wait(timeout: .now() + 5) == .success && rnRenews == 3 && rnFetches == 2 && rn.renewFailures == 1
          && (rn.lastProblem ?? "").contains("测试：要重新登录") && (rn.lastProblem ?? "").contains("10 分钟"), "K: 续不上 → 不问，提示里写原因和下次什么时候试")
    q.sync { _ = rn.read(now: tr.addingTimeInterval(130)) }
    check(finR.wait(timeout: .now() + 5) == .success && rnRenews == 3 && rnFetches == 2, "K: 续不上后 10 分钟内只看钥匙串，不再跑 claude")
    q.sync { _ = rn.read(now: tr.addingTimeInterval(600)) }
    check(finR.wait(timeout: .now() + 5) == .success && rnRenews == 4 && rn.renewFailures == 2, "K: 10 分钟后再续一次")
    q.sync { _ = rn.read(now: tr.addingTimeInterval(600 + 15 * 60)) }
    check(finR.wait(timeout: .now() + 5) == .success && rnRenews == 4, "K: 又没续上 → 下次等 20 分钟（15 分钟时不跑）")
    q.sync { _ = rn.read(now: tr.addingTimeInterval(600 + 20 * 60)) }
    check(finR.wait(timeout: .now() + 5) == .success && rnRenews == 5 && rn.renewFailures == 3, "K: 20 分钟后再续")
    // claude 跑完了但钥匙串还是过期的：也算没续成
    rnRenewResult = nil
    q.sync { rn.requestSoon(); _ = rn.read(now: tr.addingTimeInterval(600 + 21 * 60)) }
    check(finR.wait(timeout: .now() + 5) == .success && rnRenews == 6 && rn.renewFailures == 1
          && (rn.lastProblem ?? "").contains("还是过期"), "K: 手动刷新不等间隔马上续；跑完还过期也算没续成")
    // 等待期间用户自己跑了 claude（钥匙串里已经是新的）：不用续，照常问
    rnKeychain = .token("renewed-token")
    q.sync { _ = rn.read(now: tr.addingTimeInterval(600 + 24 * 60)) }
    check(finR.wait(timeout: .now() + 5) == .success && rnRenews == 6 && rnFetches == 3, "K: 钥匙串里已经是新的 → 不跑 claude，直接问")
    // 手动刷新：续上了马上拿到数据（这正是「点刷新也不更新」那个问题）
    rnKeychain = .expired; rnRenewWorks = true
    q.sync { _ = rn.read(now: tr.addingTimeInterval(600 + 24 * 60 + 30)) }   // 2 分钟内：不问
    check(finR.wait(timeout: .now() + 0.5) == .timedOut, "K: 2 分钟内自动刷新不问")
    q.sync { rn.requestSoon(); out = rn.read(now: tr.addingTimeInterval(600 + 24 * 60 + 60)) }
    check(finR.wait(timeout: .now() + 5) == .success && rnRenews == 7 && rnFetches == 4, "K: 令牌过期时点刷新 → 续登录并马上问")
    q.sync { out = rn.read(now: tr.addingTimeInterval(600 + 24 * 60 + 61)) }
    check(out.count == 2 && rn.lastProblem == nil, "K: 点刷新后拿到新数据")
    // 真的命令行参数：只跑 /cost，关钩子、不存对话、不连 MCP、最便宜的模型
    let a = ClaudeCLILogin.args
    check(a.starts(with: ["-p", "/cost"]) && a.contains("--no-session-persistence") && a.contains("--strict-mcp-config")
          && a.contains(#"{"disableAllHooks":true}"#) && a.contains("haiku"), "K: claude 续登录的参数")

    // 关掉：不读不问，读数清空
    let off = ClaudeOAuthUsageSource()
    off.enabled = false; off.networkUp = true
    var offCalls = 0
    off.readCredentials = { _ in offCalls += 1; return .expired }
    check(off.read(now: Date()).isEmpty && offCalls == 0, "K: monitor.claudeLive 关掉后什么都不做")
}

// L) Codex 对话记录：snake_case 快照、无关行、半行、多个 limit_id、只读末尾
do {
    let lines = [
        #"half a line from the previous chunk "token_count" }"#,
        #"{"timestamp":"2026-12-07T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{},"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":30.0,"window_minutes":300,"resets_at":1797578826},"secondary":{"used_percent":60.0,"window_minutes":10080,"resets_at":1797900000},"plan_type":"plus"}}}"#,
        #"{"timestamp":"2026-12-07T10:00:30.000Z","type":"event_msg","payload":{"type":"token_count","info":{},"rate_limits":{"limit_id":"codex_spark","limit_name":"Spark","primary":{"used_percent":10.0,"window_minutes":300,"resets_at":1797578826},"secondary":null}}}"#,
        #"{"timestamp":"2026-12-07T10:01:00.000Z","type":"response_item","payload":{"type":"function_call_output","output":"{\"type\":\"token_count\",\"rate_limits\":{\"primary\":{\"used_percent\":99}}}"}}"#,
        #"{"timestamp":"2026-12-07T10:01:05.000Z","type":"event_msg","payload":{"type":"token_count","info":{},"rate_limits":null}}"#,
    ]
    let data = Data(lines.joined(separator: "\n").utf8)
    let snaps = CodexSessionLogSource.snapshots(fromJSONLines: data, startsMidLine: true)
    let all = snaps.flatMap(\.readings)
    check(snaps.count == 2, "L: 两个 limit_id 各一个快照（\(snaps.map(\.limitKey))）")
    check(all.contains { $0.windowKey == "5h" && $0.remainingPercent == 70 && $0.resetsAt == Date(timeIntervalSince1970: 1797578826) }, "L: primary 300 分钟 → 5h 剩 70%")
    check(all.contains { $0.windowKey == "weekly" && $0.remainingPercent == 40 }, "L: secondary 10080 分钟 → 每周 剩 40%")
    check(all.contains { $0.windowKey == "5h:spark" && $0.remainingPercent == 90 }, "L: 别的 limit_id 单独成窗口，不和主额度撞")
    check(!all.contains { $0.remainingPercent == 1 }, "L: 命令输出里的假 token_count 不算")
    check(all.first { $0.windowKey == "5h" }?.fetchedAt == QuotaDates.parse("2026-12-07T10:00:00.000Z"), "L: 数据时间用那一行的 timestamp")
    // 老格式：resets_in_seconds
    let old = CodexRateLimits.readings(["primary": ["used_percent": 50, "window_minutes": 43200, "resets_in_seconds": 3600]],
                                      fetchedAt: t0, source: "t")
    check(old.count == 1 && old[0].windowKey == "30d" && old[0].resetsAt == t0.addingTimeInterval(3600), "L: 老格式 resets_in_seconds")

    // 文件：按修改时间挑最新的 .jsonl，不看 .zst，只读末尾
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-check-codex-\(getpid())")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let day = tmp.appendingPathComponent("sessions/2026/12/07")
    let oldDay = tmp.appendingPathComponent("sessions/2026/09/15")
    try? FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: oldDay, withIntermediateDirectories: true)
    func snapLine(_ ts: String, used: Double) -> String {
        #"{"timestamp":"\#(ts)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(used),"window_minutes":43200,"resets_at":1797578826},"secondary":null}}}"#
    }
    func write(_ url: URL, _ text: String, mtime: Date) {
        try? Data(text.utf8).write(to: url)
        try? FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
    }
    let filler = String(repeating: #"{"type":"response_item","payload":{"type":"message","content":"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}}"# + "\n", count: 2000)  // ≈ 160 KB
    // 续上的老会话写回 9 月的目录，修改时间最新：应该用它
    write(oldDay.appendingPathComponent("rollout-2026-09-15T05-26-45-a.jsonl"),
          snapLine("2026-12-07T09:00:00.000Z", used: 11) + "\n" + snapLine("2026-12-07T11:00:00.000Z", used: 22) + "\n" + filler,
          mtime: Date(timeIntervalSinceNow: -60))
    write(day.appendingPathComponent("rollout-2026-12-07T08-00-00-b.jsonl"), snapLine("2026-12-07T08:30:00.000Z", used: 5) + "\n",
          mtime: Date(timeIntervalSinceNow: -3600))
    try? Data("not really zstd".utf8).write(to: day.appendingPathComponent("rollout-2026-12-07T12-00-00-c.jsonl.zst"))
    let src = CodexSessionLogSource(home: URL(fileURLWithPath: "/nonexistent"), environment: ["CODEX_HOME": tmp.path])
    let r = src.read(now: Date())
    check(r.count == 1 && r[0].remainingPercent == 78 && r[0].fetchedAt == QuotaDates.parse("2026-12-07T11:00:00.000Z"),
          "L: 取修改时间最新的文件里最新的快照（剩 \(r.first?.remainingPercent ?? -1)%），快照在 64 KB 之外时多读一档")
    check(src.lastProblem == nil, "L: 没有问题提示")
    // 快照比 512 KB 还靠前：不去读整个文件，退回看下一个文件
    let bigFiller = String(repeating: filler, count: 4)   // ≈ 640 KB
    write(oldDay.appendingPathComponent("rollout-2026-09-15T05-26-45-a.jsonl"),
          snapLine("2026-12-07T11:30:00.000Z", used: 33) + "\n" + bigFiller, mtime: Date(timeIntervalSinceNow: -30))
    let r2 = src.read(now: Date())
    check(r2.count == 1 && r2[0].remainingPercent == 95, "L: 读的字节数有上限（只拿到下一个文件里的 95%）")
    // 假 home 里的样本：命令输出里写的 99% 不算
    let fh = CodexSessionLogSource(home: checkBase.appendingPathComponent("fakehome"), environment: [:])
    let r3 = fh.read(now: Date())
    check(r3.count == 1 && r3[0].windowKey == "30d" && r3[0].remainingPercent == 79, "L: 假 home 的对话记录 → 30 天剩 79%")
    check(fh.newestMain == QuotaDates.parse("2026-12-01T10:00:05.000Z"), "L: 记下主额度快照的时间")

    // 最新的文件里只有某个模型单独的额度（scoped），而且比下一个文件还新：不能就此停下，主额度在下一个文件里
    let tmp2 = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-check-codex2-\(getpid())")
    defer { try? FileManager.default.removeItem(at: tmp2) }
    let d2 = tmp2.appendingPathComponent("sessions/2026/12/07")
    try? FileManager.default.createDirectory(at: d2, withIntermediateDirectories: true)
    func scopedLine(_ ts: String, id: String, used: Double) -> String {
        #"{"timestamp":"\#(ts)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"\#(id)","limit_name":"\#(id)","primary":{"used_percent":\#(used),"window_minutes":300,"resets_at":1797578826},"secondary":null}}}"#
    }
    func mainLine(_ ts: String, used5h: Double, usedWeek: Double) -> String {
        #"{"timestamp":"\#(ts)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(used5h),"window_minutes":300,"resets_at":1797578826},"secondary":{"used_percent":\#(usedWeek),"window_minutes":10080,"resets_at":1797900000}}}}"#
    }
    let dates = ISO8601DateFormatter()
    write(d2.appendingPathComponent("rollout-2026-12-07T12-00-00-new.jsonl"), scopedLine("2026-12-07T12:00:00Z", id: "codex_spark", used: 10) + "\n",
          mtime: dates.date(from: "2026-12-07T12:00:01Z")!)
    write(d2.appendingPathComponent("rollout-2026-12-07T09-00-00-old.jsonl"), mainLine("2026-12-07T09:30:00Z", used5h: 20, usedWeek: 50) + "\n",
          mtime: dates.date(from: "2026-12-07T10:00:00Z")!)
    let scoped = CodexSessionLogSource(home: URL(fileURLWithPath: "/nonexistent"), environment: ["CODEX_HOME": tmp2.path])
    let rs = scoped.read(now: Date())
    check(Set(rs.map(\.windowKey)) == ["5h", "weekly", "5h:codex_spark"],
          "L: 只找到 scoped 快照时接着找，主额度的 5 小时 / 每周窗口还在（\(rs.map(\.windowKey))）")
    check(scoped.newestMain == dates.date(from: "2026-12-07T09:30:00Z"), "L: newestMain 用主额度的时间，不用更新的 scoped 快照")
    // 主额度已经找到、而且比剩下的文件都新：不再往下读
    write(d2.appendingPathComponent("rollout-2026-12-07T12-00-00-new.jsonl"),
          scopedLine("2026-12-07T12:00:00Z", id: "codex_spark", used: 10) + "\n" + mainLine("2026-12-07T12:00:05Z", used5h: 25, usedWeek: 55) + "\n",
          mtime: dates.date(from: "2026-12-07T12:00:06Z")!)
    write(d2.appendingPathComponent("rollout-2026-12-07T09-00-00-old.jsonl"), scopedLine("2026-12-07T09:30:00Z", id: "codex_other", used: 1) + "\n",
          mtime: dates.date(from: "2026-12-07T10:00:00Z")!)
    let rs2 = scoped.read(now: Date())
    check(rs2.contains { $0.windowKey == "5h" && $0.remainingPercent == 75 } && !rs2.contains { $0.windowKey.hasSuffix("codex_other") },
          "L: 主额度够新时提前停（更旧的文件不读）")
    check(scoped.newestMain == dates.date(from: "2026-12-07T12:00:05Z"), "L: newestMain 跟着更新")
    // 只有 scoped、哪个文件里都没有主额度：newestMain 为 nil（好让 app-server 去问）
    write(d2.appendingPathComponent("rollout-2026-12-07T09-00-00-old.jsonl"), scopedLine("2026-12-07T09:30:00Z", id: "codex_other", used: 1) + "\n",
          mtime: dates.date(from: "2026-12-07T10:00:00Z")!)
    write(d2.appendingPathComponent("rollout-2026-12-07T12-00-00-new.jsonl"), scopedLine("2026-12-07T12:00:00Z", id: "codex_spark", used: 10) + "\n",
          mtime: dates.date(from: "2026-12-07T12:00:01Z")!)
    let rs3 = scoped.read(now: Date())
    check(!rs3.isEmpty && scoped.newestMain == nil, "L: 只有 scoped 额度时 newestMain 为 nil")
}

// M) Codex app-server：camelCase 回应、按 limit_id 分组；假 codex 正常 / 卡住 / 提前退出 / 报错
do {
    let result: [String: Any] = [
        "rateLimits": ["limitId": "codex", "primary": ["usedPercent": 21, "windowDurationMins": 43200, "resetsAt": 1797578825], "secondary": NSNull()],
        "rateLimitsByLimitId": ["codex": ["limitId": "codex", "primary": ["usedPercent": 21, "windowDurationMins": 43200, "resetsAt": 1797578825], "secondary": NSNull()]],
    ]
    let r = CodexAppServerSource.parse(result, fetchedAt: t0)
    check(r.count == 1 && r[0].windowKey == "30d" && r[0].remainingPercent == 79 && r[0].source == CodexAppServerSource.sourceLabel, "M: 免费版 30 天窗口")
    let r1 = CodexAppServerSource.parse(["rateLimits": result["rateLimits"]!], fetchedAt: t0)
    check(r1.count == 1 && r1[0].windowKey == "30d", "M: 没有 rateLimitsByLimitId 时用 rateLimits")

    let home = checkBase.appendingPathComponent("fakehome")
    let codexPath = home.appendingPathComponent(".local/bin/codex").path
    unsetenv("FAKE_CODEX_MODE")
    let t = Date()
    if case .result(let res) = CodexAppServerSource.query(codexPath, timeout: 10) {
        let rr = CodexAppServerSource.parse(res, fetchedAt: Date())
        check(Set(rr.map(\.windowKey)) == ["5h", "weekly", "5h:spark"], "M: 假 app-server 正常回应（\(rr.map(\.windowKey))）")
        check(rr.contains { $0.windowKey == "weekly" && $0.remainingPercent == 39 }, "M: 每周剩 39%")
    } else { check(false, "M: 假 app-server 正常回应") }
    check(Date().timeIntervalSince(t) < 3, "M: 拿到回应就结束进程（\(String(format: "%.2f", Date().timeIntervalSince(t)))s）")

    setenv("FAKE_CODEX_MODE", "hang", 1)
    let th = Date()
    if case .failed(let why, let persistent) = CodexAppServerSource.query(codexPath, timeout: 1.5) {
        check(why.contains("没回应") && !persistent, "M: 卡住时超时（\(why)）")
    } else { check(false, "M: 卡住时超时") }
    check(Date().timeIntervalSince(th) < 7, "M: 超时后杀掉进程（\(String(format: "%.1f", Date().timeIntervalSince(th)))s）")

    setenv("FAKE_CODEX_MODE", "exit", 1)
    for _ in 0..<5 {   // 多跑几次：写管道时对方可能已经退了，不能被 SIGPIPE 带走
        if case .failed(let why, _) = CodexAppServerSource.query(codexPath, timeout: 3) {
            if !why.contains("起不来") { check(false, "M: 提前退出说「起不来」（\(why)）") }
        } else { check(false, "M: 提前退出算失败") }
    }
    check(true, "M: 对方提前退出也不崩")

    // npm 装的 codex 找不到 node：/usr/bin/env 退出码 127
    setenv("FAKE_CODEX_MODE", "nonode", 1)
    for _ in 0..<3 {
        if case .failed(let why, let persistent) = CodexAppServerSource.query(codexPath, timeout: 3) {
            check(why == "codex 起不来（可能找不到 node）" && !persistent, "M: 退出码 127 → 「\(why)」，不说版本太旧")
        } else { check(false, "M: 找不到 node 算失败") }
    }

    setenv("FAKE_CODEX_MODE", "error", 1)
    if case .failed(let why, let persistent) = CodexAppServerSource.query(codexPath, timeout: 5) {
        check(why.contains("not logged in") && persistent, "M: 报错原样带出，没登录算等也没用的错（\(why)）")
    } else { check(false, "M: 报错算失败") }
    setenv("FAKE_CODEX_MODE", "auth", 1)
    if case .failed(let why, let persistent) = CodexAppServerSource.query(codexPath, timeout: 5) {
        check(why.contains("authentication required") && persistent, "M: 要 ChatGPT 登录（API key）算等也没用的错")
    } else { check(false, "M: 要 ChatGPT 登录算失败") }
    setenv("FAKE_CODEX_MODE", "transient", 1)
    if case .failed(let why, let persistent) = CodexAppServerSource.query(codexPath, timeout: 5) {
        check(why.contains("no snapshots") && !persistent, "M: 和登录无关的错不算")
    } else { check(false, "M: 和登录无关的错算失败") }
    unsetenv("FAKE_CODEX_MODE")

    // PATH：codex 所在的文件夹、它指向的文件所在的文件夹、Homebrew、系统文件夹；没有 "."、空项、相对路径
    let fixedPath = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    let pathOut = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-check-path-\(getpid())")
    defer { try? FileManager.default.removeItem(at: pathOut) }
    setenv("FAKE_CODEX_PATH_OUT", pathOut.path, 1)
    _ = CodexAppServerSource.query(codexPath, timeout: 5)
    unsetenv("FAKE_CODEX_PATH_OUT")
    let gotPath = (try? String(contentsOf: pathOut, encoding: .utf8)) ?? ""
    let parts = gotPath.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    check(gotPath == CodexAppServerSource.searchPath(forCodexAt: codexPath)
          && parts.first == home.appendingPathComponent(".local/bin").path && Array(parts.suffix(fixedPath.count)) == fixedPath
          && parts.allSatisfy { $0.hasPrefix("/") && $0 != "." },
          "M: 起 codex 时的 PATH（\(gotPath)）")
    let npm = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-check-npm-\(getpid())")
    defer { try? FileManager.default.removeItem(at: npm) }
    let pkgBin = npm.appendingPathComponent("lib/node_modules/@openai/codex/bin")
    try? FileManager.default.createDirectory(at: pkgBin, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: npm.appendingPathComponent("bin"), withIntermediateDirectories: true)
    try? Data("#!/usr/bin/env node\n".utf8).write(to: pkgBin.appendingPathComponent("codex.js"))
    try? FileManager.default.createSymbolicLink(atPath: npm.appendingPathComponent("bin/codex").path,
                                                withDestinationPath: "../lib/node_modules/@openai/codex/bin/codex.js")
    let npmParts = CodexAppServerSource.searchPath(forCodexAt: npm.appendingPathComponent("bin/codex").path).components(separatedBy: ":")
    check(npmParts.count == 8 && npmParts[0] == npm.appendingPathComponent("bin").path
          && npmParts[1].hasSuffix("/lib/node_modules/@openai/codex/bin") && Array(npmParts[2...]) == fixedPath,
          "M: npm 装的 codex：PATH 带上 codex 所在和它指向的文件夹（\(npmParts.prefix(2))）")
    check(CodexAppServerSource.searchPath(forCodexAt: "/opt/homebrew/bin/codex").components(separatedBy: ":").filter { $0 == "/opt/homebrew/bin" }.count == 1,
          "M: PATH 不重复")

    // 调度：对话记录够新就不起进程；否则在后台起，跑完回调
    let q = DispatchQueue(label: "test.codex-server")
    let src = CodexAppServerSource(home: home, environment: [:])
    src.stateQueue = q
    let fin = DispatchSemaphore(value: 0)
    src.onFinished = { fin.signal() }
    check(src.codexPath == codexPath, "M: 找到假 codex")
    var out: [QuotaReading] = []
    q.sync { src.networkUp = true; src.newestKnown = Date().addingTimeInterval(-60); out = src.read(now: Date()) }
    check(fin.wait(timeout: .now() + 2) == .timedOut, "M: 对话记录 1 分钟前刚更新：不起进程")
    q.sync { src.newestKnown = Date().addingTimeInterval(-600); out = src.read(now: Date()) }
    check(fin.wait(timeout: .now() + 10) == .success, "M: 数据旧了：后台起 app-server，跑完回调")
    q.sync { out = src.read(now: Date()) }
    check(out.count == 3 && src.lastProblem == nil, "M: 结果存下来了（\(out.count) 条）")
    q.sync { _ = src.read(now: Date().addingTimeInterval(60)) }
    check(fin.wait(timeout: .now() + 2) == .timedOut, "M: 5 分钟内不重复起")

    // 没登录 / API key：15 分钟起每次翻倍，最长 6 小时；成功或手动刷新就恢复；别的错一直 15 分钟
    let boSrc = CodexAppServerSource(home: home, environment: [:])
    boSrc.stateQueue = q
    let finB = DispatchSemaphore(value: 0)
    boSrc.onFinished = { finB.signal() }
    boSrc.networkUp = true
    setenv("FAKE_CODEX_MODE", "auth", 1)
    var tb = Date()
    var gotWaits: [TimeInterval] = []
    for _ in 0..<6 {
        q.sync { _ = boSrc.read(now: tb) }
        _ = finB.wait(timeout: .now() + 10)
        gotWaits.append(q.sync { boSrc.notBefore.map { $0.timeIntervalSince(tb).rounded() } ?? -1 })
        tb = q.sync { boSrc.notBefore ?? tb }.addingTimeInterval(1)
    }
    check(gotWaits == [900, 1800, 3600, 7200, 14400, 21600], "M: 没登录连着发生 → 等 \(gotWaits.map { Int($0 / 60) }) 分钟")
    check((boSrc.lastProblem ?? "").contains("6 小时后再试"), "M: 提示里写着多久后再试（\(boSrc.lastProblem ?? "")）")
    q.sync { _ = boSrc.read(now: tb.addingTimeInterval(-3600)) }
    check(finB.wait(timeout: .now() + 1) == .timedOut, "M: 翻倍等待期间不起进程")
    unsetenv("FAKE_CODEX_MODE")
    q.sync { boSrc.requestSoon(); _ = boSrc.read(now: tb.addingTimeInterval(-3600)) }
    check(finB.wait(timeout: .now() + 10) == .success && boSrc.persistentFailures == 0 && boSrc.lastProblem == nil,
          "M: 手动刷新清掉翻倍等待，马上问到")
    setenv("FAKE_CODEX_MODE", "transient", 1)
    let tt = tb.addingTimeInterval(600)
    q.sync { _ = boSrc.read(now: tt) }
    _ = finB.wait(timeout: .now() + 10)
    check(q.sync { boSrc.notBefore } == tt.addingTimeInterval(900) && boSrc.persistentFailures == 0, "M: 和登录无关的错不翻倍（15 分钟）")
    unsetenv("FAKE_CODEX_MODE")

    // 老版本 codex：account/rateLimits/read 不收参数 → 马上不带参数再问一次，记住以后都不带
    let reqLog = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-check-req-\(getpid())")
    defer { try? FileManager.default.removeItem(at: reqLog) }
    func requests() -> [String] {
        ((try? String(contentsOf: reqLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    setenv("FAKE_CODEX_MODE", "legacy", 1)
    setenv("FAKE_CODEX_REQ_LOG", reqLog.path, 1)
    if case .paramsRejected(let why) = CodexAppServerSource.query(codexPath, timeout: 5) {
        check(why.contains("expected unit"), "M: 老版本拒绝参数时认得出来（\(why)）")
    } else { check(false, "M: 老版本拒绝参数时认得出来") }
    check(CodexAppServerSource.isRejectedParams("Invalid request: invalid type: map, expected unit")
          && !CodexAppServerSource.isRejectedParams("not logged in"), "M: 按报错文字判断（同是 -32600 的「没登录」不算）")
    try? FileManager.default.removeItem(at: reqLog)
    let lg = CodexAppServerSource(home: home, environment: [:])
    lg.stateQueue = q
    let finL = DispatchSemaphore(value: 0)
    lg.onFinished = { finL.signal() }
    lg.networkUp = true
    let tl0 = Date()
    q.sync { _ = lg.read(now: tl0) }
    check(finL.wait(timeout: .now() + 10) == .success, "M: 老版本：第一次问完回调")
    var lgOut: [QuotaReading] = []
    q.sync { lgOut = lg.read(now: tl0.addingTimeInterval(1)) }
    let first = requests()
    check(lgOut.count == 3 && lg.lastProblem == nil && lg.legacyRateLimitParams,
          "M: 老版本：不带参数重试后照样拿到读数（\(lgOut.count) 条），记住是老版本")
    check(first.count == 2 && first[0].contains("\"params\":{\"excludeResetCreditDetails\":true}") && !first[1].contains("params"),
          "M: 老版本：先带参数被拒，马上不带参数再问一次（\(first.count) 次请求）")
    try? FileManager.default.removeItem(at: reqLog)
    q.sync { _ = lg.read(now: tl0.addingTimeInterval(10 * 60)) }
    check(finL.wait(timeout: .now() + 10) == .success, "M: 老版本：第二次问完回调")
    q.sync { lgOut = lg.read(now: tl0.addingTimeInterval(10 * 60 + 1)) }
    let second = requests()
    check(second.count == 1 && !second[0].contains("params") && lgOut.count == 3 && lg.lastProblem == nil,
          "M: 老版本：第二次直接不带参数，只问一次（\(second)）")
    // 新版本不受影响：只问一次，带着参数
    unsetenv("FAKE_CODEX_MODE")
    try? FileManager.default.removeItem(at: reqLog)
    let (newOutcome, newLegacy) = CodexAppServerSource.queryRateLimits(codexPath, timeout: 5, legacy: false)
    if case .result = newOutcome {
        check(!newLegacy && requests().count == 1 && requests()[0].contains("excludeResetCreditDetails"), "M: 新版本：带参数问一次就成")
    } else { check(false, "M: 新版本：带参数问一次就成") }
    unsetenv("FAKE_CODEX_REQ_LOG")
    let noCodex = CodexAppServerSource(home: URL(fileURLWithPath: "/nonexistent"), environment: [:])
    if noCodex.codexPath != nil {
        check(noCodex.read(now: Date()).isEmpty && (noCodex.lastProblem ?? "").contains("没用过"), "M: 没有 ~/.codex 就不起进程")
    }

    // 合并：同一窗口，新的赢；60 秒内官方接口优先于对话记录和 cross-ai
    let m = QuotaMerger.merge([R(.codex, "30d", 79, reset: reset1, at: t0.addingTimeInterval(-3600), src: "cross-ai（codexbar）"),
                               R(.codex, "30d", 70, reset: reset1, at: t0.addingTimeInterval(-20), src: CodexSessionLogSource.sourceLabel),
                               R(.codex, "30d", 69, reset: reset1, at: t0.addingTimeInterval(-40), src: CodexAppServerSource.sourceLabel)], now: t0)
    check(m.count == 1 && m[0].source == CodexAppServerSource.sourceLabel, "M: 60 秒内 app-server 优先")
    let m2 = QuotaMerger.merge([R(.claude, "weekly", 50, reset: reset1, at: t0.addingTimeInterval(-1800), src: "Claude Code 缓存"),
                                R(.claude, "weekly", 45, reset: reset1, at: t0.addingTimeInterval(-60), src: ClaudeOAuthUsageSource.sourceLabel)], now: t0)
    check(m2.count == 1 && m2[0].remainingPercent == 45, "M: Claude 接口比半小时前的缓存新，用接口的")
}

// O) 重置卡：读张数和到期时间；使用前核对；没答复时算「没确认」；开着自动时用完马上用一次
do {
    let home = checkBase.appendingPathComponent("fakehome")
    let codexPath = home.appendingPathComponent(".local/bin/codex").path
    let reqLog = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-check-card-\(getpid())")
    func requests() -> [String] {
        ((try? String(contentsOf: reqLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    setenv("FAKE_CODEX_REQ_LOG", reqLog.path, 1)
    defer {
        for k in ["FAKE_CODEX_REQ_LOG", "FAKE_CODEX_CARDS", "FAKE_CODEX_WEEKLY", "FAKE_CODEX_CONSUME"] { unsetenv(k) }
        try? FileManager.default.removeItem(at: reqLog)
    }
    /// 跑一次使用，返回结果和发出去的使用请求。
    func redeem(cards: String, weekly: String = "100", consume: String = "reset", auto: Bool, timeout: TimeInterval = 5) -> (ResetCardOutcome, [String]) {
        try? FileManager.default.removeItem(at: reqLog)
        setenv("FAKE_CODEX_CARDS", cards, 1); setenv("FAKE_CODEX_WEEKLY", weekly, 1); setenv("FAKE_CODEX_CONSUME", consume, 1)
        let o = CodexAppServerSource.redeem(codexPath, timeout: timeout, key: "key-1", onlyIfExhausted: auto)
        return (o, requests().filter { $0.contains("consume") })
    }
    check(CodexAppServerSource.resetCard(["rateLimits": [:]]) == nil, "O: 老版本没有这一项 → 查不到，不当成 0 张")
    check(CodexAppServerSource.resetCard(["rateLimitResetCredits": ["availableCount": 0, "credits": []]]) == ResetCard(count: 0, expiresAt: nil), "O: 0 张")

    setenv("FAKE_CODEX_CARDS", "2", 1)
    if case .result(let r) = CodexAppServerSource.queryWithCards(codexPath, timeout: 5, legacy: false, hadCards: false).0 {
        let c = CodexAppServerSource.resetCard(r)
        let days = (c?.expiresAt?.timeIntervalSinceNow ?? 0) / 100_000
        check(c?.count == 2 && (4.9...5.1).contains(days), "O: 有卡时补问明细，取最早到期的可用卡（用过的不算）")
    } else { check(false, "O: 有卡时补问明细") }
    check(requests().count == 2, "O: 第一次发现有卡：问两次（\(requests().count)）")

    var (o, sent) = redeem(cards: "1", auto: true)
    check(o == .reset && sent.count == 1 && sent[0].contains("\"idempotencyKey\":\"key-1\""), "O: 用完了自动用 → 成功，只发一次使用请求")
    (o, sent) = redeem(cards: "1", weekly: "58", auto: true)
    check(o == .notExhausted && sent.isEmpty, "O: 自动使用前核对到还没用完 → 不发使用请求")
    (o, sent) = redeem(cards: "1", weekly: "58", auto: false)
    check(o == .reset && sent.count == 1, "O: 自己点的，没用完也照用")
    (o, sent) = redeem(cards: "0", auto: false)
    check(o == .noCard && sent.isEmpty, "O: 没有卡 → 不发使用请求")
    (o, _) = redeem(cards: "1", consume: "alreadyRedeemed", auto: true)
    check(o == .reset, "O: 同一编号已经用成过 → 算成功")
    (o, _) = redeem(cards: "1", consume: "nothingToReset", auto: true)
    check(o == .nothingToReset, "O: 没有能重置的窗口")
    (o, _) = redeem(cards: "1", consume: "error", auto: true)
    check(o == .unconfirmed, "O: 使用请求报错 → 没确认，不说「卡没动」")
    (o, _) = redeem(cards: "1", consume: "hang", auto: true, timeout: 1)
    check(o == .unconfirmed, "O: 使用请求没答复 → 没确认")
    check(CodexAppServerSource.redeem("/nonexistent/codex", timeout: 1, key: "k", onlyIfExhausted: true) == .failed, "O: codex 起不来 → 没用成，卡没动")

    // 什么算「用完」
    let soon = t0.addingTimeInterval(86_400)
    check(ResetCardRule.isExhausted(.claude, [R(.claude, "weekly", 0, reset: soon, at: t0)], now: t0), "O: 每周到 0 → 用完")
    check(!ResetCardRule.isExhausted(.claude, [R(.claude, "5h", 0, reset: soon, at: t0), R(.claude, "weekly:fable", 0, reset: soon, at: t0),
                                               R(.claude, "weekly", 12, reset: soon, at: t0)], now: t0), "O: 5 小时和 Fable 用完不算")
    check(!ResetCardRule.isExhausted(.claude, [R(.claude, "weekly", 0, reset: t0.addingTimeInterval(1800), at: t0)], now: t0), "O: 半小时后就自然重置 → 不用卡")
    check(!ResetCardRule.isExhausted(.claude, [R(.claude, "weekly", 0, reset: soon, at: t0.addingTimeInterval(-3600))], now: t0), "O: 一小时前的旧读数不算数")
    check(!ResetCardRule.isExhausted(.codex, [R(.claude, "weekly", 0, reset: soon, at: t0)], now: t0), "O: 别家用完不算")
}

// N) 可选：真的问一次（MONITOR_CHECK_LIVE=1）。只打印条数、时间和问题，不打印令牌和账号。
if ProcessInfo.processInfo.environment["MONITOR_CHECK_LIVE"] == "1" {
    let t = Date()
    let creds = ClaudeOAuthUsageSource.keychainCredentials(now: Date())
    let keychainMs = Int(Date().timeIntervalSince(t) * 1000)
    switch creds {
    case .token: print("live: 钥匙串读到 Claude Code 登录（\(keychainMs) ms，没弹框）")
    case .expired: print("live: Claude Code 登录已过期（\(keychainMs) ms）")
    case .missing(let why): print("live: 钥匙串：\(why)")
    case .prompted: print("live: 钥匙串超时（可能弹了框）")
    case .refused(let code): print("live: 钥匙串拒绝了读取（\(code)）")
    case .locked: print("live: 钥匙串锁着，没读")
    }
    let q = DispatchQueue(label: "live.claude")
    let src = ClaudeOAuthUsageSource()
    src.stateQueue = q
    let fin = DispatchSemaphore(value: 0)
    src.onFinished = { fin.signal() }
    q.sync { src.networkUp = true; _ = src.read(now: Date()) }
    _ = fin.wait(timeout: .now() + 30)
    q.sync {
        let r = src.read(now: Date())
        print("live: Claude 官方接口 \(r.count) 条", src.lastProblem ?? "ok",
              r.map { String(format: "%@ 剩 %.1f%%", $0.windowKey, $0.remainingPercent) }.joined(separator: "，"))
    }
    let cs = CodexAppServerSource()
    if let path = cs.codexPath {
        let t2 = Date()
        switch CodexAppServerSource.queryRateLimits(path, timeout: 15, legacy: false).0 {
        case .result(let res):
            let r = CodexAppServerSource.parse(res, fetchedAt: Date())
            print("live: Codex 重置卡 \(CodexAppServerSource.resetCard(res).map { "\($0.count) 张" } ?? "查不到")")
            print(String(format: "live: codex app-server %.2fs，", Date().timeIntervalSince(t2)) + "\(r.count) 条",
                  r.map { String(format: "%@ 剩 %.1f%%", $0.windowKey, $0.remainingPercent) }.joined(separator: "，"))
        case .failed(let why, _), .paramsRejected(let why):
            print("live: codex app-server 失败：\(why)")
        }
    } else {
        print("live: 没装 codex")
    }
    let logs = CodexSessionLogSource().read(now: Date())
    if let newest = logs.map(\.fetchedAt).max() {
        print("live: Codex 对话记录最新快照是 \(Int(Date().timeIntervalSince(newest) / 60)) 分钟前的")
    }
}
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)
