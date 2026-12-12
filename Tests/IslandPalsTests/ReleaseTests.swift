import XCTest
import CryptoKit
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

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var cached: URL { folder.appendingPathComponent("Updates/latest.zip") }
    private var package: Data { Data(repeating:0x53,count:512) }
    private var stable: QuotaRelease.Asset {
        asset("QuotaIsland-build99999999.zip",hash:SHA256.hash(data:package).map { String(format:"%02x",$0) }.joined())
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at:folder)
    }

    private actor FakeServer {
        var calls = 0
        let data: Data
        init(_ data:Data) { self.data = data }
        func download() -> Data { calls += 1; return data }
    }

    func testPrefetchCachesOnlyVerifiedBytesAndRechecksCacheBeforeInstall() async throws {
        let server = FakeServer(package)
        let store = ReleaseArchiveStore(file:cached) { _,_ in await server.download() }
        let bytes = try await store.archive(for:stable,persist:true)
        XCTAssertEqual(bytes,package)
        XCTAssertEqual(try Data(contentsOf:cached),package)
        let manual = try await store.archive(for:stable,persist:false)
        XCTAssertEqual(manual,package)
        let hits = await server.calls
        XCTAssertEqual(hits,1)
        try Data(repeating:0,count:512).write(to:cached)
        let recovered = try await store.archive(for:stable,persist:false)
        XCTAssertEqual(recovered,package)
        let total = await server.calls
        XCTAssertEqual(total,2)
        XCTAssertFalse(FileManager.default.fileExists(atPath:cached.path))
    }

    func testUntrustedMetadataNeverDownloadsAndBadBytesNeverPersist() async throws {
        let server = FakeServer(Data(repeating:0x31,count:512))
        let store = ReleaseArchiveStore(file:cached) { _,_ in await server.download() }
        let bogus = QuotaRelease.Asset(name:stable.name,browser_download_url:URL(string:"https://example.org/asset.zip")!,
                                       size:stable.size,digest:stable.digest)
        for invalid in [bogus,asset("QuotaIsland-build96.zip",hash:"")] {
            do {
                _ = try await store.archive(for:invalid,persist:true)
                XCTFail("Accepted invalid metadata")
            } catch {}
        }
        let initial = await server.calls
        XCTAssertEqual(initial,0)
        do {
            _ = try await store.archive(for:stable,persist:true)
            XCTFail("Cached a mismatched hash")
        } catch {}
        let total = await server.calls
        XCTAssertEqual(total,1)
        XCTAssertFalse(FileManager.default.fileExists(atPath:cached.path))
    }

    @MainActor
    func testBackgroundChecksOnlyStableBuildsAndOptOutRetainsMetadataCheck() async throws {
        let key = "release-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName:key)!
        defer { defaults.removePersistentDomain(forName:key) }
        let server = FakeServer(package)
        let store = ReleaseArchiveStore(file:cached) { _,_ in await server.download() }
        var prerelease = true
        var lookups = 0
        let updater = ReleaseUpdater(defaults:defaults,archives:store) {
            lookups += 1
            return QuotaRelease(tag_name:"v1",body:nil,draft:false,prerelease:prerelease,assets:[self.stable])
        }
        XCTAssertEqual(ReleaseUpdater.interval,21600)
        XCTAssertTrue(updater.automaticDownloads)
        await updater.refreshInBackground().value
        XCTAssertFalse(FileManager.default.fileExists(atPath:cached.path))
        prerelease = false
        await updater.refreshInBackground().value
        XCTAssertEqual(try Data(contentsOf:cached),package)
        let ready = updater.menuTitle
        updater.automaticDownloads = false
        await updater.refreshInBackground().value
        XCTAssertEqual(lookups,3)
        XCTAssertFalse(FileManager.default.fileExists(atPath:cached.path))
        XCTAssertNotEqual(updater.menuTitle,ready)
        XCTAssertTrue(updater.menuTitle.contains("99999999"))
        XCTAssertFalse(ReleaseUpdater(defaults:defaults,archives:store).automaticDownloads)
        let count = await server.calls
        XCTAssertEqual(count,1)
    }

    @MainActor
    func testOptOutWhileFetchingDoesNotWriteLateArchive() async throws {
        let key = "release-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName:key)!
        defer { defaults.removePersistentDomain(forName:key) }
        let started = expectation(description:"ZIP download started")
        let good = package
        let store = ReleaseArchiveStore(file:cached) { _,_ in
            started.fulfill()
            try? await Task.sleep(for:.seconds(2))
            return good
        }
        let updater = ReleaseUpdater(defaults:defaults,archives:store) {
            QuotaRelease(tag_name:"v1",body:nil,draft:false,prerelease:false,assets:[self.stable])
        }
        let operation = updater.refreshInBackground()
        await fulfillment(of:[started],timeout:3)
        updater.automaticDownloads = false
        await operation.value
        XCTAssertTrue(operation.isCancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath:cached.path))
    }
}
