import XCTest
@testable import PalsCore
@testable import IslandPals

final class ProjectSignalsTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func setUpWithError() throws { try FileManager.default.createDirectory(at: root,withIntermediateDirectories:true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at:root) }
    private func file(_ name:String, _ text:String = "") throws -> URL {
        let u = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at:u.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(text.utf8).write(to:u)
        return u
    }
    func testWritesRequireKnownToolsAndSpecificPaths() {
        XCTAssertEqual(ProjectSignals.writePaths("Edit",["file_path":"a.swift"]),["a.swift"])
        XCTAssertEqual(ProjectSignals.writePaths("write_to_file",["TargetFile":"b.swift"]),["b.swift"])
        XCTAssertEqual(ProjectSignals.writePaths("replace_file_content",["target_file":"c.swift"]),["c.swift"])
        XCTAssertEqual(ProjectSignals.writePaths("apply_patch",["input":"*** Begin Patch\n*** Update File: a file\n+*** Add File: fake\n*** Add File: dir/b\n*** End Patch"]),["a file","dir/b"])
        for tool in ["read_file","Bash","mcp__third__Edit","list_dir"] {
            XCTAssertTrue(ProjectSignals.writePaths(tool,["path":"f","command":"echo ... > f"]).isEmpty)
        }
    }
    func testAbsoluteCanonicalPathsAndBranchesDoNotMergeWorktrees() throws {
        _ = try file("repo/.git/HEAD","ref: refs/heads/topic/ui\n")
        let a = try file("repo/sub/a.swift")
        try FileManager.default.createSymbolicLink(at:root.appendingPathComponent("repo/alias"),withDestinationURL:a)
        let result = ProjectSignals.project(a.deletingLastPathComponent().path)
        XCTAssertEqual(result?.folder,root.appendingPathComponent("repo").resolvingSymlinksInPath().path)
        XCTAssertEqual(result?.branch,"topic/ui")
        _ = try file("other/.git","gitdir: ../repo/.git/worktrees/other\n")
        _ = try file("repo/.git/worktrees/other/HEAD","ref: refs/heads/alt\n")
        let alt = ProjectSignals.project(root.appendingPathComponent("other").path)
        XCTAssertEqual(alt?.branch,"alt")
        XCTAssertNotEqual(alt?.folder,result?.folder)
        XCTAssertEqual(ProjectSignals.localFile("../alias", cwd:a.deletingLastPathComponent().path),a.resolvingSymlinksInPath().path)
        XCTAssertNil(ProjectSignals.localFile("foo",cwd:nil))
        XCTAssertNil(ProjectSignals.localFile("https://example.invalid/f",cwd:root.path))
        XCTAssertNil(ProjectSignals.project("/"))
    }
    func testOnlyRealDeliverablesNotTemporariesOrHiddenOrSymlinks() throws {
        let doc = try file("outputs/guide overview.pdf")
        let cache = try file(".cache/build.png")
        let secret = try file("outputs/.env")
        let output = try file("outputs/result.txt")
        let link = root.appendingPathComponent("outputs/download")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:secret)
        let text = "[Document](\(doc.path.replacingOccurrences(of:" ",with:"%20"))) [asset](\(cache.path)) [file](\(secret.path)) [symlink](\(link.path)) [missing](/not/there) [web](https://example.com/x)"
        XCTAssertEqual(ProjectSignals.deliverables(text:text,paths:[output.path,doc.path],cwd:root.path),
                       [doc,output].map { $0.resolvingSymlinksInPath().path })
        XCTAssertTrue(ProjectSignals.deliverables(text:"",paths:[cache.path,secret.path],cwd:root.path).isEmpty)
    }
    func testContextNeedsFreshWindowAndLatestUsageNeverCumulative() {
        let prefix = #"{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":24},"total_token_usage":{"total_tokens":999999},"model_context_window":100}}}"#
        XCTAssertEqual(ProjectSignals.context(lines:prefix)?.used,24)
        XCTAssertNil(ProjectSignals.context(lines:prefix + "\n" + #"{"type":"compacted","payload":{}}"#))
        XCTAssertNil(ProjectSignals.context(lines:prefix.replacingOccurrences(of:":100",with:":0")))
        XCTAssertNil(ProjectSignals.context(lines:prefix.replacingOccurrences(of:"last_token_usage",with:"misc")))
        XCTAssertEqual(ProjectSignals.context(fields:["contextWindow":["usedTokens":55,"maxTokens":72]])?.limit,72)
        XCTAssertNil(ProjectSignals.context(fields:["input_tokens":99,"max_tokens":100]))
    }
    func testProjectEventExtractionAcrossTools() {
        let plan = TurnSignals.planOp(tool:"update_steps",input:["steps":[["status":"DONE","title":"One"],["status":"IN_PROGRESS","title":"Two"]]])
        XCTAssertEqual(plan?["items"] as? [String],["done","active"])
        XCTAssertEqual(plan?["current"] as? String,"Two")
    }

    func testAntigravityOnlyUsesFinalPublicTurnText() {
        let answer = #"{"type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE","content":"[Final](/project/outputs/report.pdf)"}"#
        let request = #"{ "type": "USER_INPUT", "content":"[ignore](/never)" }"#
        let tool = #"{"type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE","tool_calls":[{"name":"update_steps","args":"{\"steps\":[{\"status\":\"DONE\"}]}"}],"content":"[draft](/ignore)"}"#
        let final = TurnSignals.antigravityTurn(transcript:[request,tool,answer].joined(separator:"\n"))
        XCTAssertEqual(final.finalResponse,"[Final](/project/outputs/report.pdf)")
        XCTAssertEqual(final.steps,["done"])
        XCTAssertNil(TurnSignals.antigravityTurn(transcript:[answer,request].joined(separator:"\n")).finalResponse)
        XCTAssertNil(TurnSignals.antigravityTurn(transcript:[answer,tool].joined(separator:"\n")).finalResponse)
        XCTAssertNil(TurnSignals.antigravityTurn(transcript:answer.replacingOccurrences(of:"DONE",with:"FAILED")).finalResponse)
    }

    func testClaudeRequiresExplicitWindowAndRecentAssistantUsage() {
        let line = #"{"type":"assistant","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":20,"cache_creation_input_tokens":3,"output_tokens":2}}}"#
        XCTAssertEqual(ProjectSignals.claudeContext(lines:line,limit:100)?.used,35)
        XCTAssertNil(ProjectSignals.claudeContext(lines:line,limit:0))
        XCTAssertNil(ProjectSignals.claudeContext(lines:line+"\n"+#"{"type":"system","subtype":"compact_boundary"}"#,limit:100))
        XCTAssertNil(ProjectSignals.claudeContext(lines:line.replacingOccurrences(of:"assistant",with:"user"),limit:100))
    }
}
