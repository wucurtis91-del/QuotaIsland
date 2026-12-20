// 拿本机真实记录跑一遍输出速度的解析，打印每次请求的速度和汇总。只打印数字，不打印内容。
// 用法：sh Tools/speed-check/run.sh <Claude 会话.jsonl | Codex rollout.jsonl | Antigravity 对话库.db> …
import Foundation
import SQLite3

func show(_ name: String, _ samples: [OutputSpeed.Sample]) {
    print("== \(name)：\(samples.count) 次")
    for s in samples.suffix(12) {
        print(String(format: "  %6d token  %7.1f tok/s  %@  %.0f ms", s.outputTokens, s.tps, s.streamed ? "流式" : "整段", s.durationMs))
    }
    if let sum = OutputSpeed.summarize(samples) {
        print("  最近 \(OutputSpeed.format(sum.latest.tps)) · 平均 \(sum.average.map(OutputSpeed.format) ?? "-") · 最快 \(sum.peak.map(OutputSpeed.format) ?? "-") tok/s")
    }
}

for path in CommandLine.arguments.dropFirst() {
    if path.hasSuffix(".db") {
        // 和 App 一样先复制一份再读（正在用的库只读打不开）
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("speed-check-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let copy = tmp.appendingPathComponent("c.db").path
        try? FileManager.default.copyItem(atPath: path, toPath: copy)
        try? FileManager.default.copyItem(atPath: path + "-wal", toPath: copy + "-wal")
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else { print("打不开 \(path)"); continue }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT data FROM gen_metadata ORDER BY idx", -1, &stmt, nil)
        var out: [OutputSpeed.Sample] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let n = Int(sqlite3_column_bytes(stmt, 0))
            if n > 0, let p = sqlite3_column_blob(stmt, 0), let s = AntigravitySpeed.sample(UnsafeRawBufferPointer(start: p, count: n)) { out.append(s) }
        }
        sqlite3_finalize(stmt); sqlite3_close(db)
        show((path as NSString).lastPathComponent, out)
        continue
    }
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { print("读不了 \(path)"); continue }
    var claude = ClaudeTranscriptSpeed()
    var codex = CodexRolloutSpeed()
    let isCodex = (path as NSString).lastPathComponent.hasPrefix("rollout-")
    for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
        if isCodex { codex.feed(line) } else { claude.feed(line) }
    }
    show((path as NSString).lastPathComponent, isCodex ? codex.samples : claude.samples)
}
