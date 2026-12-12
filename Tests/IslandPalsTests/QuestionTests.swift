import XCTest
@testable import IslandPals

final class QuestionTests: XCTestCase {
    private func question(_ tool: String, id: String = "test", sub: Bool = false) -> [String:Any] {
        var msg: [String: Any] = ["agent":tool == "ask_question" ? "antigravity":"codex",
                                  "session":"q", "event":"PreToolUse", "tool":tool,
                                  "question":"Which?", "questions":[["question":"Which?", "options":[["label":"One"],["label":"Two (Recommended)"]]]],
                                  "expectReply":true,"requestId":id]
        if sub { msg["subagentId"] = "child" }
        return msg
    }
    func testSameAppAndBackgroundQuestionsAreDirectlyAnswerable() {
        for tool in ["request_user_input_async", "request_user_input", "ask_question"] {
            let store = SessionStore()
            var replies: [String] = []
            store.onSendReply = { _,body in replies.append(body["action"] as! String); return true }
            store.handle(question(tool))
            XCTAssertEqual(store.pendingRequest?.kind, .question,tool)
            XCTAssertEqual(store.pendingRequest?.canReplyDirectly,true)
            XCTAssertEqual(store.pendingRequest?.canSkip,true)
            XCTAssertEqual(store.pendingRequest?.blocksHost,false,"Do not auto-release questions upon focusing the app")
            XCTAssertEqual(store.pendingRequest?.options.map(\.recommended),[false,true])
            XCTAssertEqual(store.sessions.first?.waiting,true)
            XCTAssertTrue(replies.isEmpty)
            store.dismissPendingRequest()
            XCTAssertEqual(replies,["passthrough"])
        }
    }
    func testSubagentQuestionIsNotLostAndDoesNotTakeOverMainSession() {
        let store = SessionStore()
        store.handle(question("request_user_input_async", sub: true))
        XCTAssertEqual(store.pendingRequest?.subagentId, "child")
        XCTAssertEqual(store.sessions.first?.waiting, false)
        store.dismissPendingRequest()
    }
    func testRecommendedSuffixIsRenderedOnceAndReturnValueIsUnchanged() {
        let opt = QuickReplyOption(id:"0",label:"A · One（推荐）",detail:nil,recommended:true)
        XCTAssertEqual(opt.displayLabel,"A · One")
        XCTAssertEqual(opt.label,"A · One（推荐）")
        XCTAssertEqual(QuickReplyOption(id:"1",label:"推荐阅读清单",detail:nil,recommended:false).displayLabel,"推荐阅读清单")
    }
    func testNoDoubleSendAfterSwappingQuestions() {
        let store = SessionStore()
        var replies:[String] = []
        store.onSendReply = { id,payload in
            if payload["action"] as? String == "answer" { replies.append(id) }
            return true
        }
        store.handle(question("request_user_input_async",id:"one"))
        store.handle(question("ask_question",id:"two"))
        RunLoop.main.run(until:Date().addingTimeInterval(0.45))
        store.submitQuickReply(answer:"two",id:"one")
        store.submitQuickReply(answer:"two",id:"one")
        XCTAssertEqual(store.pendingRequest?.id,"two")
        RunLoop.main.run(until:Date().addingTimeInterval(0.45))
        store.submitQuickReply(answer:"two",id:"one")
        XCTAssertEqual(replies,["one"])
        store.submitQuickReply(answer:"One",id:"two")
        XCTAssertEqual(replies,["one","two"])
        XCTAssertNil(store.pendingRequest)
    }
}
