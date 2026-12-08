import Foundation

/// 钩子小工具、主 App 和桌面小组件共用的路径、数据模型与通信通道。
/// 通道：~/Library/Application Support/IslandPals/events.sock（权限 0600），
/// 每条消息是一行 JSON，里面带 token（同目录 token 文件，0600）。
public enum PalsPaths {
    public static var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/IslandPals", isDirectory: true)
    }
    public static var socketPath: String { supportDir.appendingPathComponent("events.sock").path }
    public static var tokenPath: String { supportDir.appendingPathComponent("token").path }
    public static var widgetSnapshotURL: URL { supportDir.appendingPathComponent("widget-snapshot.json") }
}

/// 主 App 写入、macOS 桌面小组件读取的只读额度与 Token 快照（对齐 CodexBar + QuotaView 维度）。
public struct WidgetQuotaSnapshot: Codable, Equatable {
    public struct WindowEntry: Codable, Equatable, Identifiable {
        public var id: String { title }
        public var title: String
        public var remainingPercent: Double
        public var resetsAt: Date?

        public init(title: String, remainingPercent: Double, resetsAt: Date? = nil) {
            self.title = title
            self.remainingPercent = remainingPercent
            self.resetsAt = resetsAt
        }
    }

    public struct DayBar: Codable, Equatable, Identifiable {
        public var id: String { day }
        public var day: String
        public var label: String
        public var tokens: Int64
        public var costUSD: Double

        public init(day: String, label: String, tokens: Int64, costUSD: Double) {
            self.day = day
            self.label = label
            self.tokens = tokens
            self.costUSD = costUSD
        }
    }

    public struct AgentEntry: Codable, Equatable, Identifiable {
        public var id: String { agent }
        public var agent: String            // "claude" | "codex" | "antigravity"
        public var displayName: String
        public var remainingPercent: Double? // 主窗口剩余 %
        public var window: String
        public var resetsAt: Date?
        public var mood: String
        public var windows: [WindowEntry]
        public var todayTokens: Int64?
        public var todayCostUSD: Double?
        public var thirtyDayTokens: Int64?
        public var thirtyDayCostUSD: Double?
        public var lifetimeTokens: Int64?
        // 新增可选字段（旧快照不含这些键也能正常解码）
        public var sevenDayTokens: Int64?
        public var activeSessions: Int?      // 此刻正在跑的会话数
        public var activity: String?         // 最活跃会话此刻的动作（Activity.rawValue）
        public var sessionTitle: String?     // 最活跃会话的标题

        public init(agent: String, displayName: String, remainingPercent: Double?,
                    window: String, resetsAt: Date?, mood: String,
                    windows: [WindowEntry] = [],
                    todayTokens: Int64? = nil, todayCostUSD: Double? = nil,
                    thirtyDayTokens: Int64? = nil, thirtyDayCostUSD: Double? = nil,
                    lifetimeTokens: Int64? = nil,
                    sevenDayTokens: Int64? = nil, activeSessions: Int? = nil,
                    activity: String? = nil, sessionTitle: String? = nil) {
            self.agent = agent
            self.displayName = displayName
            self.remainingPercent = remainingPercent
            self.window = window
            self.resetsAt = resetsAt
            self.mood = mood
            self.windows = windows
            self.todayTokens = todayTokens
            self.todayCostUSD = todayCostUSD
            self.thirtyDayTokens = thirtyDayTokens
            self.thirtyDayCostUSD = thirtyDayCostUSD
            self.lifetimeTokens = lifetimeTokens
            self.sevenDayTokens = sevenDayTokens
            self.activeSessions = activeSessions
            self.activity = activity
            self.sessionTitle = sessionTitle
        }
    }

    public var updatedAt: Date
    public var items: [AgentEntry]
    public var recentDaily: [DayBar]
    public var language: String?
    /// 新增（可选）：最近最多 91 天的按天序列（旧→新），给热力图 / 30 天柱图用。
    public var dailySeries: [DayBar]?
    /// 新增（可选）：主 App 最近一次心跳（数据没变也每 5 分钟写一次）。
    public var heartbeatAt: Date?
    /// 新增（可选）：主 App 正常退出的时间（applicationWillTerminate 写）。
    public var appExitedAt: Date?

    public init(updatedAt: Date, items: [AgentEntry], recentDaily: [DayBar] = [], language: String? = nil,
                dailySeries: [DayBar]? = nil, heartbeatAt: Date? = nil, appExitedAt: Date? = nil) {
        self.updatedAt = updatedAt
        self.items = items
        self.recentDaily = recentDaily
        self.language = language
        self.dailySeries = dailySeries
        self.heartbeatAt = heartbeatAt
        self.appExitedAt = appExitedAt
    }

    public static func load(from url: URL = PalsPaths.widgetSnapshotURL) -> WidgetQuotaSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(WidgetQuotaSnapshot.self, from: data)
    }

    public func save(to url: URL = PalsPaths.widgetSnapshotURL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(self) else { return }
        let tmp = dir.appendingPathComponent(".widget-snapshot.tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            _ = try? fm.replaceItemAt(url, withItemAt: tmp)
            if !fm.fileExists(atPath: url.path) {
                try? data.write(to: url, options: .atomic)
            }
            chmod(url.path, 0o644)
        } catch {
            try? data.write(to: url, options: .atomic)
        }
    }
}

public enum PalsWire {
    /// 一条消息最长 64 KB，超过就丢掉。
    public static let maxLine = 64 * 1024

    public static func readToken() -> String {
        (try? String(contentsOfFile: PalsPaths.tokenPath, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// 发一行 JSON 给 App。App 没开时 connect 立刻失败，返回 false，不会卡住。
    @discardableResult
    public static func send(_ object: [String: Any], timeoutMs: Int = 300) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        data.append(0x0A)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var tv = timeval(tv_sec: 0, tv_usec: Int32(timeoutMs * 1000))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        guard var addr = makeAddress(PalsPaths.socketPath) else { return false }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard ok == 0 else { return false }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        return written == data.count
    }

    /// 双向请求-响应：发一行 JSON 给 App 并等待它回一行 JSON（用于跨桌面 Grill / 权限确认快捷回复）。
    /// App 没开、用户点了「跳回原会话」或超时，都安全返回 nil，绝不阻塞或让 agent 报错。
    public static func sendAndWait(_ object: [String: Any], timeoutSec: Int = 280) -> [String: Any]? {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        data.append(0x0A)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var sendTv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTv, socklen_t(MemoryLayout<timeval>.size))
        var recvTv = timeval(tv_sec: max(1, timeoutSec), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &recvTv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        guard var addr = makeAddress(PalsPaths.socketPath) else { return nil }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard ok == 0 else { return nil }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written == data.count else { return nil }

        var resp = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while resp.count < maxLine {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            resp.append(buf, count: n)
            if buf[..<n].contains(0x0A) { break }
        }
        if let nl = resp.firstIndex(of: 0x0A) { resp = resp[..<nl] }
        guard !resp.isEmpty,
              let obj = (try? JSONSerialization.jsonObject(with: resp)) as? [String: Any] else { return nil }
        return obj
    }

    public static func makeAddress(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }
}
