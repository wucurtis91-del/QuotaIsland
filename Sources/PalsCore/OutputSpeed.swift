import Foundation

/// 输出速度（tok/s）：每一次模型请求的「输出 token ÷ 出字时长」。
///
/// 口径照 Antigravity 里 agy-powertools 插件的 resolveRequestSpeed（lib/dashboard.mjs）：
/// - 知道流式时长（第一个字到最后一个字）、它不短于 0.5 秒、输出不少于 20 个 token、又不是「憋了半天最后一下吐出来」时，
///   用流式时长，不算等第一个字的时间；
/// - 否则用整段时长（发出请求到收完），这种会把等首字的时间也摊进去，数会偏低。
///
/// 三家的时间都从本机记录里读，只读计时和 token 数，不读也不留对话内容：
/// - Claude Code：会话记录 JSONL。`api-request` 是发请求的时间；每段输出一行 assistant，行时间是这段写完的时间，
///   思考段带 thinkingDurationMs、工具参数段带 toolInputStreamMs（这段自己出字花的时间），用第一段倒推出第一个字的时间。
/// - Codex：rollout JSONL。工具结果或你的消息之后轮到模型；item_completed 里思考、回复段的 started_at_ms 是第一个字；
///   token_usage_record（旧版只有 token_count）是这次回复收完。
/// - Antigravity：对话库 gen_metadata 的每一行是一次生成，字段 1.11 首字时间、1.12 流式时长、1.4.3 输出 token。
public enum OutputSpeed {
    public struct Sample: Equatable, Codable, Sendable {
        /// 这次请求收完的时间（Unix 秒）；不知道时为 0。
        public var at: Double
        public var outputTokens: Int
        public var tps: Double
        /// true：用的是流式时长（不含等首字）。
        public var streamed: Bool
        /// 算速度用的时长（毫秒）。
        public var durationMs: Double

        public init(at: Double, outputTokens: Int, tps: Double, streamed: Bool, durationMs: Double) {
            self.at = at
            self.outputTokens = outputTokens
            self.tps = tps
            self.streamed = streamed
            self.durationMs = durationMs
        }
    }

    public struct Summary: Equatable, Sendable {
        /// 最近一次（输出太少的请求跳过，免得一两个字的工具调用把数带歪）。
        public var latest: Sample
        /// 这个会话最近若干次的总输出 ÷ 总时长。
        public var average: Double?
        /// 最快一次（只算输出 ≥ 100 token、时长 ≥ 3 秒的，短请求的速度不稳）。
        public var peak: Double?
        public var requests: Int
        /// 数据从哪来：nil = 那家自己的记录；"cross-ai" = cross-ai 边跑边记的。
        public var via: String?

        public init(latest: Sample, average: Double?, peak: Double?, requests: Int, via: String? = nil) {
            self.latest = latest
            self.average = average
            self.peak = peak
            self.requests = requests
            self.via = via
        }
    }

    /// 插件的「最后一下吐出来」判定：输出很多，可流式时长不到 1.5 秒、还不到整段的 6%。
    static func isBufferedTailFlush(outputTokens: Int, streamingMs: Double?, durationMs: Double?) -> Bool {
        guard let streamingMs, let durationMs, durationMs > 0 else { return false }
        return streamingMs < 1500 && streamingMs / durationMs < 0.06 && outputTokens >= 500
    }

    public static func resolve(outputTokens: Int, ttftMs: Double?, streamingMs: Double?, durationMs: Double?,
                               at: Double) -> Sample? {
        guard outputTokens > 0 else { return nil }
        let ttft = ttftMs.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let streaming = streamingMs.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let whole = durationMs.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            ?? ((ttft != nil && streaming != nil) ? ttft! + streaming! : nil)
        let buffered = isBufferedTailFlush(outputTokens: outputTokens, streamingMs: streaming, durationMs: whole)
        let streamed = (streaming ?? 0) >= 500 && outputTokens >= 20 && !buffered
        // 不到 50 毫秒不是真的在出字（读错的时间、测试里的假数据）。
        guard let ms = streamed ? streaming : whole, ms >= 50 else { return nil }
        let tps = Double(outputTokens) * 1000 / ms
        guard tps.isFinite, tps > 0 else { return nil }
        return Sample(at: at, outputTokens: outputTokens, tps: tps, streamed: streamed, durationMs: ms)
    }

    /// 最近 window 次的汇总；一次都没有返回 nil。
    public static func summarize(_ samples: [Sample], window: Int = 30, via: String? = nil) -> Summary? {
        let recent = Array(samples.suffix(window))
        guard let last = recent.last else { return nil }
        let latest = recent.last(where: { $0.outputTokens >= 20 }) ?? last
        let tokens = recent.reduce(0) { $0 + $1.outputTokens }
        let ms = recent.reduce(0.0) { $0 + $1.durationMs }
        let average = ms > 0 ? Double(tokens) * 1000 / ms : nil
        let peak = recent.filter { $0.outputTokens >= 100 && $0.durationMs >= 3000 }.map(\.tps).max()
        return Summary(latest: latest, average: average, peak: peak, requests: recent.count, via: via)
    }

    /// 速度的显示：一百以下留一位小数（35.4），以上取整（112）。
    public static func format(_ tps: Double) -> String {
        tps >= 100 ? String(Int(tps.rounded())) : String(format: "%.1f", tps)
    }

    // MARK: - 共用的小工具

    static func json(_ line: Substring) -> [String: Any]? {
        guard let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// ISO 时间 → Unix 秒。ISO8601DateFormatter 不是线程安全的，加锁用。
    private static let isoLock = NSLock()
    static func seconds(_ any: Any?) -> Double? {
        guard let s = any as? String, !s.isEmpty else { return nil }
        isoLock.lock(); defer { isoLock.unlock() }
        return (isoFrac.date(from: s) ?? isoPlain.date(from: s))?.timeIntervalSince1970
    }

    static func int(_ any: Any?) -> Int? {
        if let n = any as? Int { return n }
        if let n = any as? NSNumber { return n.intValue }
        if let d = any as? Double, d.isFinite { return Int(d) }
        return nil
    }

    static func double(_ any: Any?) -> Double? {
        if let d = any as? Double { return d.isFinite ? d : nil }
        if let n = any as? NSNumber { return n.doubleValue }
        if let n = any as? Int { return Double(n) }
        return nil
    }
}

// MARK: - Claude Code 会话记录

/// 一行一行喂 Claude Code 的会话记录（JSONL），随时取出已经收完的请求。可以接着上次读到的地方往下喂。
public struct ClaudeTranscriptSpeed {
    private struct Request {
        var id: String
        var sentAt: Double?
        /// 第一个字的时间（由第一段的写完时间减去它自己出字花的时间倒推）；第一段不带时长时为 nil。
        var firstTokenAt: Double?
        var lastAt: Double
        var outputTokens: Int
    }

    private var sentAt: Double?
    private var requests: [Request] = []
    public private(set) var lines = 0

    public init() {}

    public mutating func feed(_ line: Substring) {
        lines += 1
        // 先按字面挑出要的三种行，别的（大块的请求正文、附件、工具结果之外的杂项）不解析。
        let isAssistant = line.contains("\"type\":\"assistant\"")
        let isRequest = !isAssistant && (line.contains("\"type\":\"api-request\",") || line.contains("\"type\":\"api-request\"}"))
        let isUser = !isAssistant && !isRequest && line.contains("\"type\":\"user\"")
        guard isAssistant || isRequest || isUser, let obj = OutputSpeed.json(line) else { return }
        let type = obj["type"] as? String
        if (obj["isSidechain"] as? Bool) == true { return }
        guard let ts = OutputSpeed.seconds(obj["timestamp"]) else { return }
        switch type {
        case "api-request":
            sentAt = ts
        case "user":
            // 没有 api-request 行的旧版本：你的消息或工具结果写下后就轮到模型。
            sentAt = max(sentAt ?? 0, ts)
        case "assistant":
            guard let message = obj["message"] as? [String: Any],
                  let id = message["id"] as? String, !id.isEmpty else { return }
            let usage = message["usage"] as? [String: Any]
            let out = OutputSpeed.int(usage?["output_tokens"]) ?? 0
            if let i = requests.lastIndex(where: { $0.id == id }) {
                requests[i].lastAt = max(requests[i].lastAt, ts)
                requests[i].outputTokens = max(requests[i].outputTokens, out)
                return
            }
            let ownMs = OutputSpeed.double(obj["thinkingDurationMs"]) ?? OutputSpeed.double(obj["toolInputStreamMs"])
            var first: Double? = nil
            if let ownMs, ownMs >= 0 {
                first = ts - ownMs / 1000
                if let sent = sentAt, first! < sent { first = sent }
            }
            let sent = (sentAt.map { $0 <= ts } == true) ? sentAt : nil
            requests.append(Request(id: id, sentAt: sent, firstTokenAt: first, lastAt: ts, outputTokens: out))
            sentAt = nil
            if requests.count > 200 { requests.removeFirst(requests.count - 200) }
        default:
            break
        }
    }

    public var samples: [OutputSpeed.Sample] {
        requests.compactMap { r in
            let whole = r.sentAt.map { (r.lastAt - $0) * 1000 }
            let streaming = r.firstTokenAt.map { (r.lastAt - $0) * 1000 }
            let ttft = (r.firstTokenAt != nil && r.sentAt != nil) ? (r.firstTokenAt! - r.sentAt!) * 1000 : nil
            return OutputSpeed.resolve(outputTokens: r.outputTokens, ttftMs: ttft, streamingMs: streaming,
                                       durationMs: whole, at: r.lastAt)
        }
    }
}

// MARK: - Codex rollout 记录

/// 一行一行喂 Codex 的 rollout 记录（JSONL）。
public struct CodexRolloutSpeed {
    /// 轮到模型的时间：你的消息、工具结果写下的时候。
    private var turnAt: Double?
    /// 这次回复里最早一段（思考或回复）开始出字的时间。
    private var firstTokenAt: Double?
    /// 有 token_usage_record 的新版记录：token_count 就不再算（同一次回复两种都写）。
    private var hasUsageRecords = false
    private var lastTotal: Int?
    public private(set) var samples: [OutputSpeed.Sample] = []

    public init() {}

    private static let toolOutputs: Set<String> = [
        "function_call_output", "custom_tool_call_output", "local_shell_call_output", "tool_search_output",
        "mcp_tool_call_output", "web_search_call_output",
    ]

    public mutating func feed(_ line: Substring) {
        let interesting = line.contains("\"token_usage_record\"") || line.contains("\"token_count\"")
            || line.contains("\"item_completed\"") || line.contains("_output\"") || line.contains("\"task_started\"")
            || line.contains("\"user_message\"") || line.contains("\"role\":\"user\"")
        guard interesting, let obj = OutputSpeed.json(line) else { return }
        guard let ts = OutputSpeed.seconds(obj["timestamp"]) else { return }
        let type = obj["type"] as? String
        let payload = obj["payload"] as? [String: Any] ?? [:]
        let ptype = payload["type"] as? String
        switch (type, ptype) {
        case ("token_usage_record", _):
            hasUsageRecords = true
            let usage = payload["usage"] as? [String: Any]
            finish(out: OutputSpeed.int(usage?["output_tokens"]) ?? 0, at: ts)
        case ("event_msg", "token_count"):
            guard !hasUsageRecords, let info = payload["info"] as? [String: Any],
                  let last = info["last_token_usage"] as? [String: Any] else { return }
            // 同一次回复的 token_count 有时会再写一遍（只为了更新额度），总数没变就跳过。
            let total = OutputSpeed.int((info["total_token_usage"] as? [String: Any])?["total_tokens"])
            if let total, total == lastTotal { return }
            lastTotal = total
            finish(out: OutputSpeed.int(last["output_tokens"]) ?? 0, at: ts)
        case ("event_msg", "item_completed"):
            let item = payload["item"] as? [String: Any]
            let kind = item?["type"] as? String
            if kind == "Reasoning" || kind == "AgentMessage" {
                if let ms = OutputSpeed.double(payload["started_at_ms"]) {
                    let start = ms / 1000
                    if turnAt.map({ start >= $0 - 0.05 }) ?? true { firstTokenAt = min(firstTokenAt ?? start, start) }
                }
            } else if kind == "UserMessage" {
                begin(at: OutputSpeed.double(payload["completed_at_ms"]).map { $0 / 1000 } ?? ts)
            }
        case ("event_msg", "task_started"), ("event_msg", "user_message"):
            begin(at: ts)
        case ("response_item", let p?) where Self.toolOutputs.contains(p):
            begin(at: ts)
        case ("response_item", "message") where (payload["role"] as? String) == "user":
            begin(at: ts)
        default:
            break
        }
    }

    private mutating func begin(at t: Double) {
        turnAt = max(turnAt ?? t, t)
        firstTokenAt = nil
    }

    private mutating func finish(out: Int, at end: Double) {
        let whole = turnAt.flatMap { end > $0 ? (end - $0) * 1000 : nil }
        let first = firstTokenAt.flatMap { $0 <= end ? $0 : nil }
        let streaming = first.map { (end - $0) * 1000 }
        let ttft = (first != nil && turnAt != nil) ? max(0, (first! - turnAt!) * 1000) : nil
        if let s = OutputSpeed.resolve(outputTokens: out, ttftMs: ttft, streamingMs: streaming, durationMs: whole, at: end) {
            samples.append(s)
            if samples.count > 200 { samples.removeFirst(samples.count - 200) }
        }
        // 没有工具结果就接着发的下一次请求，从这次收完算起。
        turnAt = end
        firstTokenAt = nil
    }
}

// MARK: - Antigravity 对话库

public enum AntigravitySpeed {
    /// 解一行 gen_metadata：(输出 token, 首字毫秒, 流式毫秒)。认不出返回 nil。
    /// 字段号照 agy-powertools 的 decodeGeneration（它注明按 Antigravity 2.31.0 自带的描述符核对过）：
    /// CortexStepGeneratorMetadata.chat_model = 1；ChatModelMetadata.usage = 4（3 输出）、11 首字、12 流式（google.protobuf.Duration）。
    public static func generation(_ blob: UnsafeRawBufferPointer) -> (output: Int, ttftMs: Double?, streamingMs: Double?)? {
        guard let chat = Proto.firstLen(blob, field: 1) else { return nil }
        var output = 0
        var ttft: Double?
        var streaming: Double?
        let ok = Proto.scan(chat, varints: { _, _ in }, onLen: { field, sub in
            switch field {
            case 4:
                _ = Proto.scan(sub, varints: { f, v in if f == 3 { output = Int(clamping: v) } }, onLen: { _, _ in })
            case 11: ttft = Proto.duration(sub)
            case 12: streaming = Proto.duration(sub)
            default: break
            }
        })
        guard ok else { return nil }
        return (output, ttft, streaming)
    }

    public static func sample(_ blob: UnsafeRawBufferPointer, at: Double = 0) -> OutputSpeed.Sample? {
        guard let g = generation(blob), g.output > 0 else { return nil }
        return OutputSpeed.resolve(outputTokens: g.output, ttftMs: g.ttftMs, streamingMs: g.streamingMs,
                                   durationMs: nil, at: at)
    }
}

/// 只够用的 protobuf 读法：一层一层看，认不出的线型直接放弃。
enum Proto {
    static func varint(_ b: UnsafeRawBufferPointer, _ i: inout Int) -> UInt64? {
        var r: UInt64 = 0
        var shift: UInt64 = 0
        while i < b.count && shift < 64 {
            let c = b[i]
            i += 1
            r |= UInt64(c & 0x7f) << shift
            if c & 0x80 == 0 { return r }
            shift += 7
        }
        return nil
    }

    static func scan(_ b: UnsafeRawBufferPointer, varints: (Int, UInt64) -> Void,
                     onLen: (Int, UnsafeRawBufferPointer) -> Void) -> Bool {
        var i = 0
        while i < b.count {
            guard let key = varint(b, &i) else { return false }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let v = varint(b, &i) else { return false }
                varints(field, v)
            case 1:
                guard i + 8 <= b.count else { return false }
                i += 8
            case 2:
                guard let n = varint(b, &i), n <= UInt64(b.count - i) else { return false }
                onLen(field, UnsafeRawBufferPointer(rebasing: b[i..<(i + Int(n))]))
                i += Int(n)
            case 5:
                guard i + 4 <= b.count else { return false }
                i += 4
            default:
                return false
            }
        }
        return i == b.count
    }

    static func firstLen(_ b: UnsafeRawBufferPointer, field wanted: Int) -> UnsafeRawBufferPointer? {
        var found: UnsafeRawBufferPointer?
        _ = scan(b, varints: { _, _ in }, onLen: { f, sub in if f == wanted && found == nil { found = sub } })
        return found
    }

    /// google.protobuf.Duration（1 秒、2 纳秒）→ 毫秒。
    static func duration(_ b: UnsafeRawBufferPointer) -> Double? {
        var s: UInt64 = 0
        var n: UInt64 = 0
        guard scan(b, varints: { f, v in if f == 1 { s = v } else if f == 2 { n = v } }, onLen: { _, _ in }) else { return nil }
        return Double(s) * 1000 + Double(n) / 1e6
    }
}
