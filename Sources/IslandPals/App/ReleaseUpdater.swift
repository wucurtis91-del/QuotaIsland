import AppKit
import CryptoKit

/// Only release assets explicitly named by build number participate in in-place updates.
struct QuotaRelease: Decodable {
    let tag_name: String
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    struct Asset: Decodable, Equatable {
        let name: String
        let browser_download_url: URL
        let size: Int
        let digest: String?

        var build: Int? {
            let prefix = "QuotaIsland-build"
            let suffix = ".zip"
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
            let number = name.dropFirst(prefix.count).dropLast(suffix.count)
            guard let value = Int(number), value > 0, String(value) == number else { return nil }
            return value
        }
    }

    var updateAsset: Asset? {
        guard !draft, !prerelease else { return nil }
        return assets.compactMap { asset -> (Int, Asset)? in
            guard let build = asset.build else { return nil }
            return (build, asset)
        }.max { $0.0 < $1.0 }?.1
    }
}

@MainActor
final class ReleaseUpdater {
    static let shared = ReleaseUpdater()
    private static let releases = URL(string: "https://github.com/wucurtis91-del/QuotaIsland/releases")!
    private static let latest = URL(string: "https://api.github.com/repos/wucurtis91-del/QuotaIsland/releases/latest")!
    private var checking = false
    private var available: QuotaRelease.Asset?
    private var downloaded: QuotaRelease.Asset?
    private weak var menuItem: NSMenuItem?
    private var timer: Timer?
    private var background: Task<Void,Never>?
    private let defaults: UserDefaults
    private let archives: ReleaseArchiveStore
    private let injectedRelease: (() async throws -> QuotaRelease?)?
    private static let downloadsKey = "updates.automaticDownloads"
    static let interval: TimeInterval = 6 * 3600

    init(defaults: UserDefaults = .standard, archives: ReleaseArchiveStore = .shared,
         release: (() async throws -> QuotaRelease?)? = nil) {
        self.defaults = defaults
        self.archives = archives
        self.injectedRelease = release
    }

    var automaticDownloads: Bool {
        get { defaults.object(forKey:Self.downloadsKey) as? Bool ?? true }
        set {
            guard newValue != automaticDownloads else { return }
            defaults.set(newValue, forKey:Self.downloadsKey)
            background?.cancel()
            downloaded = nil
            if newValue {
                refreshInBackground()
            } else {
                let archives = archives
                background = Task { await archives.clear() }
            }
            menuItem?.title = menuTitle
        }
    }

    /// Check metadata at launch and every six hours. No background path can
    /// present an alert, unzip a file or modify the running application.
    func startBackgroundUpdates() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval:Self.interval, repeats:true) { [weak self] _ in
            Task { @MainActor in self?.refreshInBackground() }
        }
        timer.tolerance = 60
        timer.fireDate = Date().addingTimeInterval(Self.interval)
        RunLoop.main.add(timer, forMode:.common)
        self.timer = timer
        refreshInBackground()
    }

    @discardableResult
    func refreshInBackground() -> Task<Void,Never> {
        background?.cancel()
        let work = Task(priority:.utility) { [weak self] in
            guard let self, !checking else { return }
            defer { menuItem?.title = menuTitle }
            do {
                if !automaticDownloads { await archives.clear() }
                let release = try await fetchRelease()
                try Task.checkCancellation()
                guard let asset = release?.updateAsset, asset == available, automaticDownloads else {
                    downloaded = nil
                    await archives.clear()
                    return
                }
                _ = try await archives.archive(for:asset, persist:true)
                try Task.checkCancellation()
                if automaticDownloads && available == asset { downloaded = asset }
            } catch {
                // A failed poll must not disturb the user. Manual checks report errors.
                if !Task.isCancelled { downloaded = nil }
            }
        }
        background = work
        return work
    }

    private var pendingFetch: Task<QuotaRelease?, Error>?

    private var installedBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    var menuTitle: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let current = "\(version) (\(installedBuild)) · "
        if checking { return current + L("正在检查或安装…", "Checking or installing…") }
        if let availableBuild = available?.build {
            if downloaded == available {
                return current + L("已下载 Build \(availableBuild) · 查看并安装…", "Build \(availableBuild) ready · Review…")
            }
            return current + L("可更新到 Build \(availableBuild)…", "Update to Build \(availableBuild)…")
        }
        return current + L("检查更新…", "Check for Updates…")
    }

    func refreshMenuItem(_ item: NSMenuItem) {
        menuItem = item
        item.title = menuTitle
        startBackgroundUpdates()
    }

    private func fetchRelease() async throws -> QuotaRelease? {
        if let pendingFetch {
            let release = try await pendingFetch.value
            updateAvailability(release)
            return release
        }
        let task = Task<QuotaRelease?, Error> {
            if let injectedRelease { return try await injectedRelease() }
            var request = URLRequest(url: Self.latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 404 { return nil }
            guard status == 200 else { throw UpdateError(L("无法读取发布记录", "Could not read releases") + " (HTTP \(status ?? 0))") }
            return try JSONDecoder().decode(QuotaRelease.self, from: data)
        }
        pendingFetch = task
        defer { pendingFetch = nil }
        let release = try await task.value
        updateAvailability(release)
        return release
    }

    private func updateAvailability(_ release: QuotaRelease?) {
        if let build = release?.updateAsset?.build, build > installedBuild {
            available = release?.updateAsset
        } else {
            available = nil
        }
        if downloaded != available { downloaded = nil }
    }

    func check() {
        guard !checking else { return }
        checking = true
        Task {
            defer { checking = false; menuItem?.title = menuTitle }
            do {
                guard let release = try await fetchRelease() else {
                    show(L("没有找到可访问的正式版本", "No accessible release found"), detail: "Build \(installedBuild)", page: true)
                    return
                }
                guard let asset = release.updateAsset, let build = asset.build else {
                    show(L("此发布未提供按构建号标记的更新包", "This release has no build-numbered update package"),
                         detail: "\(release.tag_name) · " + L("已安装", "Installed") + " Build \(installedBuild)", page: true)
                    return
                }
                guard build > installedBuild else {
                    show(L("当前已是最新或更高的构建", "Your build is up to date"), detail: "Build \(installedBuild)")
                    return
                }
                let alert = NSAlert()
                alert.messageText = L("更新 QuotaIsland", "Update QuotaIsland")
                let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                alert.informativeText = "Build \(installedBuild) → \(build) · \(release.tag_name)" + (notes.isEmpty ? "" : "\n\n" + String(notes.prefix(1200)))
                alert.addButton(withTitle: L("安装并重新打开", "Install and Relaunch"))
                alert.addButton(withTitle: L("稍后", "Later"))
                alert.addButton(withTitle: L("发布页面", "Release Page"))
                NSApp.activate(ignoringOtherApps: true)
                switch alert.runModal() {
                case .alertFirstButtonReturn:
                    // A prefetch may already be close to finishing. Re-read and
                    // authenticate its bytes against the manually fetched release.
                    await background?.value
                    let destination = Bundle.main.bundleURL
                    let currentBuild = installedBuild
                    try await Task.detached(priority: .userInitiated) {
                        try await ReleaseInstall.prepareAndSwap(asset: asset, destination: destination, build: build, replacing: currentBuild)
                    }.value
                    NSApp.terminate(nil)
                case .alertThirdButtonReturn: NSWorkspace.shared.open(Self.releases)
                default: break
                }
            } catch {
                show(L("更新未完成", "Update did not finish"), detail: error.localizedDescription, page: true)
            }
        }
    }

    private func show(_ title: String, detail: String, page: Bool = false) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: L("好", "OK"))
        if page { alert.addButton(withTitle: L("打开发布页面", "Open Releases")) }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(Self.releases) }
    }
}

private struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// One disposable, content-verified ZIP. Cached bytes are copied into a fresh
/// Data value before hashing, so extraction never reads a mutable cache file.
actor ReleaseArchiveStore {
    static let shared = ReleaseArchiveStore()
    private let file: URL
    private let loader: (URL, Int) async throws -> Data

    init(file: URL? = nil, loader: @escaping (URL, Int) async throws -> Data = ReleaseArchiveStore.download) {
        self.file = file ?? FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("com.keao.islandpals/Updates/latest.zip")
        self.loader = loader
    }

    func clear() {
        // Delete only the designated file, never a directory at that path.
        _ = unlink(file.path)
    }

    func archive(for asset: QuotaRelease.Asset, persist: Bool) async throws -> Data {
        let source = try ReleaseInstall.validatedURL(asset)
        try Task.checkCancellation()
        if let attrs = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
           attrs.isRegularFile == true, attrs.isSymbolicLink == false, attrs.fileSize == asset.size,
           let bytes = try? Data(contentsOf:file), matches(bytes,asset) {
            return bytes
        }
        clear()
        let bytes = try await loader(source,asset.size)
        try Task.checkCancellation()
        guard matches(bytes,asset) else {
            throw UpdateError(L("下载包的 SHA-256 与发布记录不一致。", "The download does not match the release SHA-256."))
        }
        if persist {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),
                withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try bytes.write(to:file,options:.atomic)
        }
        return bytes
    }

    private func matches(_ bytes:Data, _ asset:QuotaRelease.Asset) -> Bool {
        bytes.count == asset.size &&
            "sha256:" + SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined() == asset.digest
    }

    private static func download(_ url: URL, size:Int) async throws -> Data {
        let request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:60)
        let (path,response) = try await URLSession.shared.download(for:request)
        defer { try? FileManager.default.removeItem(at:path) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.scheme == "https",
              try path.resourceValues(forKeys:[.fileSizeKey]).fileSize == size else {
            throw URLError(.badServerResponse)
        }
        return try Data(contentsOf:path)
    }
}

enum ReleaseInstall {
    private static let bundleID = "com.keao.islandpals"
    // QuotaIsland's Apple signing team; identify the publisher independently of the archive.
    private static let requirement = "identifier \"com.keao.islandpals\" and anchor apple generic and certificate leaf[subject.OU] = \"733XTA99M6\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    static func validatedURL(_ asset: QuotaRelease.Asset) throws -> URL {
        let url = asset.browser_download_url
        guard url.scheme == "https", url.host == "github.com", url.user == nil, url.password == nil,
              url.path.hasPrefix("/wucurtis91-del/QuotaIsland/releases/download/"), url.lastPathComponent == asset.name,
              asset.size > 0, asset.size < 100_000_000,
              asset.build != nil, let digest = asset.digest, digest.hasPrefix("sha256:"),
              digest.utf8.count == 71, digest.dropFirst(7).allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            throw UpdateError(L("发布包缺少可验证的下载信息。", "The release is missing verifiable download metadata."))
        }
        return url
    }

    static func verifyPublisher(_ app: URL) throws {
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R", "=" + requirement, app.path])
    }

    static func prepareAndSwap(asset: QuotaRelease.Asset, destination: URL, build: Int, replacing currentBuild: Int) async throws {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent().standardizedFileURL
        let installRoots = [URL(fileURLWithPath: "/Applications", isDirectory: true), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)]
        guard destination.lastPathComponent == "IslandPals.app", installRoots.contains(parent),
              fm.isWritableFile(atPath: parent.path) else {
            throw UpdateError(L("请从可写的“应用程序”目录启动 QuotaIsland，或从发布页面手动更新。", "Launch QuotaIsland from a writable Applications folder or install from Releases."))
        }
        let bytes = try await ReleaseArchiveStore.shared.archive(for:asset,persist:false)

        // Stage on the destination's volume so the final swap is atomic. A failed check
        // leaves the running bundle untouched, and the previous copy survives until relaunch.
        let stage = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        var swapped = false
        defer { if !swapped { try? fm.removeItem(at: stage) } }
        let download = stage.appendingPathComponent("verified.zip")
        try bytes.write(to:download,options:.withoutOverwriting)
        let candidate = stage.appendingPathComponent("IslandPals.app", isDirectory: true)
        try run("/usr/bin/ditto", ["-x", "-k", download.path, stage.path])
        guard try candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              let info = Bundle(url: candidate)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == bundleID,
              info["CFBundleVersion"] as? String == String(build) else {
            throw UpdateError(L("更新包的应用或构建号不匹配。", "The app identity or build number does not match."))
        }
        try verifyPublisher(candidate)
        try run("/usr/sbin/spctl", ["--assess", "--type", "execute", candidate.path])

        // Re-read the on-disk plist rather than the cached running Bundle: the user
        // may have installed another build while the release was downloading.
        let installedPlist = destination.appendingPathComponent("Contents/Info.plist")
        let installed = try PropertyListSerialization.propertyList(from: Data(contentsOf: installedPlist), format: nil) as? [String: Any]
        guard try destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              installed?["CFBundleIdentifier"] as? String == bundleID,
              installed?["CFBundleVersion"] as? String == String(currentBuild), currentBuild < build else {
            throw UpdateError(L("已安装的应用发生了变化，请重新打开后再检查。", "The installed app changed. Reopen it before checking again."))
        }
        guard renameatx_np(AT_FDCWD, candidate.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        swapped = true
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Only positional arguments carry paths; no release metadata is shell source.
        relaunch.arguments = ["-c", """
            while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
            if /usr/bin/open "$2"; then /bin/rm -rf "$3"; else /usr/bin/open -R "$4"; fi
            """, "quota-relaunch", String(getpid()), destination.path, stage.path, candidate.path]
        do {
            try relaunch.run()
        } catch {
            if renameatx_np(AT_FDCWD, candidate.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 { swapped = false }
            throw error
        }
    }

    private static func run(_ executable: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError(L("安装包未通过解包、发布者签名或 macOS 验证。可在发布页面查看手动安装说明。", "Unpacking, publisher signing, or macOS verification failed. See Releases for manual installation."))
        }
    }
}
