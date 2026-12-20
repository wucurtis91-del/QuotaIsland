import XCTest
@testable import PalsCore

final class OutputSpeedTests: XCTestCase {
    // MARK: 口径（照 agy-powertools 的 resolveRequestSpeed）

    func testStreamedRequestsIgnoreTimeToFirstToken() throws {
        let s = try XCTUnwrap(OutputSpeed.resolve(outputTokens: 688, ttftMs: 3763.8, streamingMs: 3736.8, durationMs: nil, at: 0))
        XCTAssertTrue(s.streamed)
        XCTAssertEqual(s.tps, 184.1, accuracy: 0.1)
    }

    func testShortStreamsFallBackToTheWholeRequest() throws {
        // 流式不到 0.5 秒：插件按整段算（35-40 tok/s 这种数就是这么来的）。
        let s = try XCTUnwrap(OutputSpeed.resolve(outputTokens: 215, ttftMs: 5227.3, streamingMs: 275.5, durationMs: nil, at: 0))
        XCTAssertFalse(s.streamed)
        XCTAssertEqual(s.tps, 215 * 1000 / 5502.8, accuracy: 0.05)
    }

    func testBufferedTailFlushUsesTheWholeRequest() throws {
        // 输出 800 个 token，却在最后 0.4 秒一下吐出来：不是真的出字速度。
        let s = try XCTUnwrap(OutputSpeed.resolve(outputTokens: 800, ttftMs: 19_600, streamingMs: 600, durationMs: 20_000, at: 0))
        XCTAssertFalse(s.streamed)
        XCTAssertEqual(s.tps, 40, accuracy: 0.01)
    }

    func testNothingToMeasure() {
        XCTAssertNil(OutputSpeed.resolve(outputTokens: 0, ttftMs: 100, streamingMs: 900, durationMs: 1000, at: 0))
        XCTAssertNil(OutputSpeed.resolve(outputTokens: 50, ttftMs: nil, streamingMs: nil, durationMs: nil, at: 0))
    }

    func testSummarySkipsTinyRequestsForLatestAndKeepsAWeightedAverage() throws {
        let a = OutputSpeed.Sample(at: 1, outputTokens: 1000, tps: 100, streamed: true, durationMs: 10_000)
        let b = OutputSpeed.Sample(at: 2, outputTokens: 500, tps: 50, streamed: true, durationMs: 10_000)
        let tiny = OutputSpeed.Sample(at: 3, outputTokens: 4, tps: 2, streamed: false, durationMs: 2000)
        let sum = try XCTUnwrap(OutputSpeed.summarize([a, b, tiny]))
        XCTAssertEqual(sum.latest, b)
        XCTAssertEqual(sum.average!, 1504.0 * 1000 / 22_000, accuracy: 0.01)
        XCTAssertEqual(sum.peak, 100)
        XCTAssertEqual(sum.requests, 3)
        XCTAssertEqual(OutputSpeed.format(35.44), "35.4")
        XCTAssertEqual(OutputSpeed.format(112.6), "113")
    }

    // MARK: Claude Code

    private func claudeLines(_ rows: [String]) -> ClaudeTranscriptSpeed {
        var p = ClaudeTranscriptSpeed()
        for r in rows { p.feed(Substring(r)) }
        return p
    }

    func testClaudeUsesTheFirstBlocksOwnDurationToFindTheFirstToken() throws {
        let p = claudeLines([
            #"{"type":"user","message":{"role":"user","content":"hi"},"timestamp":"2026-12-20T14:03:36.000Z","sessionId":"s"}"#,
            #"{"type":"api-request","sessionId":"s","id":"r1","timestamp":"2026-12-20T14:03:37.486Z"}"#,
            #"{"isSidechain":false,"thinkingDurationMs":11046,"message":{"id":"msg_A","role":"assistant","content":[{"type":"thinking"}],"stop_reason":"tool_use","usage":{"output_tokens":1582}},"type":"assistant","timestamp":"2026-12-20T14:03:49.539Z"}"#,
            #"{"isSidechain":false,"toolInputStreamMs":2564,"message":{"id":"msg_A","role":"assistant","content":[{"type":"tool_use"}],"stop_reason":"tool_use","usage":{"output_tokens":1582}},"type":"assistant","timestamp":"2026-12-20T14:03:52.104Z"}"#,
        ])
        let s = try XCTUnwrap(p.samples.last)
        XCTAssertEqual(p.samples.count, 1)
        XCTAssertTrue(s.streamed)
        // 第一个字 = 49.539 - 11.046 = 38.493；收完 52.104 → 13.611 秒出了 1582 个
        XCTAssertEqual(s.durationMs, 13_611, accuracy: 1)
        XCTAssertEqual(s.tps, 1582 * 1000 / 13_611, accuracy: 0.1)
    }

    func testClaudeTextOnlyRepliesUseTheWholeRequest() throws {
        let p = claudeLines([
            #"{"type":"api-request","id":"r1","timestamp":"2026-12-20T10:00:00.000Z"}"#,
            #"{"isSidechain":false,"message":{"id":"msg_B","content":[{"type":"text"}],"usage":{"output_tokens":400}},"type":"assistant","timestamp":"2026-12-20T10:00:05.000Z"}"#,
            // 子代理（旧版写在同一份记录里）不算
            #"{"isSidechain":true,"message":{"id":"msg_C","content":[{"type":"text"}],"usage":{"output_tokens":900}},"type":"assistant","timestamp":"2026-12-20T10:00:06.000Z"}"#,
            // 大块的请求正文不该被当成请求开始
            #"{"type":"api-request-blob","timestamp":"2026-12-20T10:00:07.000Z"}"#,
        ])
        XCTAssertEqual(p.samples.count, 1)
        let s = try XCTUnwrap(p.samples.first)
        XCTAssertFalse(s.streamed)
        XCTAssertEqual(s.tps, 80, accuracy: 0.01)
    }

    func testClaudeParallelToolBlocksExtendTheSameRequest() throws {
        let p = claudeLines([
            #"{"type":"api-request","timestamp":"2026-12-20T10:00:00.000Z"}"#,
            #"{"toolInputStreamMs":1000,"message":{"id":"m1","usage":{"output_tokens":300}},"type":"assistant","timestamp":"2026-12-20T10:00:02.000Z"}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result"}]},"timestamp":"2026-12-20T10:00:02.100Z"}"#,
            #"{"toolInputStreamMs":900,"message":{"id":"m1","usage":{"output_tokens":300}},"type":"assistant","timestamp":"2026-12-20T10:00:03.000Z"}"#,
        ])
        XCTAssertEqual(p.samples.count, 1)
        // 第一个字 1.0 秒，收完 3.0 秒 → 2 秒 300 个
        XCTAssertEqual(try XCTUnwrap(p.samples.first).tps, 150, accuracy: 0.01)
    }

    // MARK: Codex

    func testCodexMeasuresFromTheFirstReasoningToken() throws {
        var p = CodexRolloutSpeed()
        let base = Date(timeIntervalSince1970: 1_797_771_875).timeIntervalSince1970
        func iso(_ t: Double) -> String {
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.string(from: Date(timeIntervalSince1970: t))
        }
        let rows = [
            #"{"timestamp":"\#(iso(base + 0.354))","type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"c"}}"#,
            #"{"timestamp":"\#(iso(base + 5.151))","type":"event_msg","payload":{"type":"item_completed","item":{"type":"Reasoning"},"started_at_ms":\#(Int((base + 2.024) * 1000)),"completed_at_ms":\#(Int((base + 5.151) * 1000))}}"#,
            #"{"timestamp":"\#(iso(base + 5.522))","type":"token_usage_record","payload":{"usage":{"output_tokens":151,"reasoning_output_tokens":116}}}"#,
            #"{"timestamp":"\#(iso(base + 5.524))","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"output_tokens":151},"total_token_usage":{"total_tokens":35145}}}}"#,
        ]
        for r in rows { p.feed(Substring(r)) }
        XCTAssertEqual(p.samples.count, 1, "token_count 和 token_usage_record 是同一次回复，只算一次")
        let s = try XCTUnwrap(p.samples.first)
        XCTAssertTrue(s.streamed)
        XCTAssertEqual(s.durationMs, 3498, accuracy: 2)
        XCTAssertEqual(s.tps, 151 * 1000 / 3498, accuracy: 0.1)
    }

    func testOlderCodexRolloutsUseTokenCount() throws {
        var p = CodexRolloutSpeed()
        let rows = [
            #"{"timestamp":"2026-11-01T10:00:00.000Z","type":"event_msg","payload":{"type":"user_message","message":"x"}}"#,
            #"{"timestamp":"2026-11-01T10:00:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"output_tokens":500},"total_token_usage":{"total_tokens":9000}}}}"#,
            #"{"timestamp":"2026-11-01T10:00:10.100Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"output_tokens":500},"total_token_usage":{"total_tokens":9000}}}}"#,
            #"{"timestamp":"2026-11-01T10:00:11.000Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{}}}"#,
        ]
        for r in rows { p.feed(Substring(r)) }
        XCTAssertEqual(p.samples.count, 1)
        XCTAssertEqual(try XCTUnwrap(p.samples.first).tps, 50, accuracy: 0.01)
    }

    // MARK: Antigravity

    private func varint(_ v: UInt64) -> [UInt8] {
        var v = v, out = [UInt8]()
        repeat { var b = UInt8(v & 0x7f); v >>= 7; if v > 0 { b |= 0x80 }; out.append(b) } while v > 0
        return out
    }
    private func field(_ n: Int, _ v: UInt64) -> [UInt8] { varint(UInt64(n << 3)) + varint(v) }
    private func field(_ n: Int, _ bytes: [UInt8]) -> [UInt8] { varint(UInt64(n << 3 | 2)) + varint(UInt64(bytes.count)) + bytes }

    func testAntigravityGenerationTiming() throws {
        let usage = field(2, 1200) + field(3, 688) + field(9, 530)
        let ttft = field(1, 3) + field(2, 763_846_458)
        let stream = field(1, 3) + field(2, 736_754_750)
        let chat = field(3, 1535) + field(4, usage) + field(11, ttft) + field(12, stream) + field(21, Array("Gemini".utf8))
        let gen = field(1, chat) + field(2, [1, 2]) + field(4, Array("exec-1".utf8))
        let s = try XCTUnwrap(gen.withUnsafeBytes { AntigravitySpeed.sample($0) })
        XCTAssertTrue(s.streamed)
        XCTAssertEqual(s.tps, 688 * 1000 / 3736.75475, accuracy: 0.01)
        XCTAssertNil([UInt8](repeating: 0xff, count: 6).withUnsafeBytes { AntigravitySpeed.sample($0) })
    }
}
