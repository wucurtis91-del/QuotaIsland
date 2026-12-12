import XCTest
@testable import IslandPals

final class ReleaseTests: XCTestCase {
    private func asset(_ name: String, hash: String = String(repeating:"c",count:64)) -> QuotaRelease.Asset {
        let url = URL(string:"https://github.com/wucurtis91-del/QuotaIsland/releases/download/v0.3.4/" + name)!
        return .init(name:name,browser_download_url:url,size:512,digest:"sha256:" + hash)
    }

    func testOnlyNumberedStableBuildsAreOffered() {
        let files = [asset("QuotaIsland-build92.zip"), asset("QuotaIsland-build091.zip"), asset("new.dmg")]
        for (draft,beta) in [(true,false),(false,true),(false,false)] {
            let release = QuotaRelease(tag_name:"v0.3.4",body:nil,draft:draft,prerelease:beta,assets:files)
            XCTAssertEqual(release.updateAsset?.build, (draft || beta) ? nil : 92)
        }
    }

    func testRejectsIncompleteOrNonHexDigestBeforeDownload() {
        for hash in ["", "123", String(repeating:"x",count:64)] {
            XCTAssertThrowsError(try ReleaseInstall.validatedURL(asset("QuotaIsland-build92.zip",hash:hash)))
        }
        XCTAssertNoThrow(try ReleaseInstall.validatedURL(asset("QuotaIsland-build92.zip")))
    }

    func testDeveloperBuildDoesNotQualifyAsRelease() throws {
        let environment = ProcessInfo.processInfo.environment
        if let local = environment["QI_DEVELOPMENT_APP"] {
            XCTAssertThrowsError(try ReleaseInstall.verifyPublisher(URL(fileURLWithPath:local)))
        }
        if let official = environment["QI_OFFICIAL_APP"] {
            XCTAssertNoThrow(try ReleaseInstall.verifyPublisher(URL(fileURLWithPath:official)))
        }
        XCTAssertThrowsError(try ReleaseInstall.verifyPublisher(URL(fileURLWithPath:"/System/Applications/Calculator.app")))
    }
}
