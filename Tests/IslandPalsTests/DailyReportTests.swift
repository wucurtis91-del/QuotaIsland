import XCTest
@testable import IslandPals

final class DailyReportTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    func fixture() -> PalSession {
        PalSession(key:"codex:secret",agent:.codex,sessionId:"secret",title:"private title",
                   startedAt:now.addingTimeInterval(-70),enteredAt:now,lastEventAt:now,activity:.typing,activityAt:now)
    }

    func testReportCountsOnlyFinalRootTasksOnceAndSurvivesRestart() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let destination = folder.appendingPathComponent("log.json")
        let report = DailyReport(url:destination, now:now)
        var s = fixture()
        let document = folder.appendingPathComponent("slides.pdf")
        try Data().write(to:document)
        s.outputs = [document.path, document.path, "/tmp/missing"]
        for _ in 0..<2 { report.record(s,failed:false,ended:now,names:true) }
        s.turnID = "retry"
        report.record(s,failed:true,ended:now,names:true)
        s.turnID = "child"
        s.rootSessionId = "parent"
        report.record(s,failed:false,ended:now,names:true)
        s.rootSessionId = nil
        s.isDemo = true
        report.record(s,failed:false,ended:now,names:true)
        let other = DailyReport(url:destination,now:now)
        let row = other.summary(day:now,agent:.codex)
        XCTAssertEqual(row.done,1)
        XCTAssertEqual(row.failed,1)
        XCTAssertEqual(row.seconds,140)
        XCTAssertEqual(row.files,["slides.pdf"])
        let content = try String(contentsOf:destination,encoding:.utf8)
        for sensitive in ["private title","secret",folder.lastPathComponent] {
            XCTAssertFalse(content.contains(sensitive))
        }
    }

    func testHiddenNamesAndExpiredEntriesAreRemoved() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        let report = DailyReport(url:file,now:now)
        var s = fixture()
        s.outputs = ["/etc/hosts"]
        report.record(s,failed:false,ended:now,names:false)
        XCTAssertEqual(report.summary(day:now,agent:.codex).done,1)
        XCTAssertTrue(report.summary(day:now,agent:.codex).files.isEmpty)
        XCTAssertEqual(report.summary(day:now.addingTimeInterval(86400),agent:.codex).done,0)
        XCTAssertEqual(DailyReport(url:file,now:now.addingTimeInterval(86400*32)).summary(day:now,agent:.codex).done,0)
    }
}
