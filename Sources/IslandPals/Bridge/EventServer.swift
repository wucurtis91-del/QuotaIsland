import Foundation
import Security
import PalsCore

/// 私有 Unix socket：只有本用户能连（文件 0600 + getpeereid 核对 uid + token）。
/// 支持单向通知事件，也支持双向交互请求（expectReply == true，用于跨桌面 Grill / 审批快捷回复）。
final class EventServer {
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "islandpals.events")
    private let token: String
    private let replyLock = NSLock()
    private var pendingFDs: [String: Int32] = [:]

    var onEvent: (([String: Any]) -> Void)?

    init() { token = EventServer.loadOrCreateToken() }

    static func loadOrCreateToken() -> String {
        let fm = FileManager.default
        let dir = PalsPaths.supportDir.path
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        chmod(dir, 0o700)
        let existing = PalsWire.readToken()
        if existing.count >= 32 {
            chmod(PalsPaths.tokenPath, 0o600)
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 24)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        }
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        fm.createFile(atPath: PalsPaths.tokenPath, contents: Data(t.utf8), attributes: [.posixPermissions: 0o600])
        chmod(PalsPaths.tokenPath, 0o600)
        return t
    }

    @discardableResult
    func start() -> Bool {
        let path = PalsPaths.socketPath
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var addr = PalsWire.makeAddress(path) else { return false }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { close(fd); NSLog("IslandPals: bind failed \(errno)"); return false }
        chmod(path, 0o600)
        guard listen(fd, 32) == 0 else { close(fd); return false }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listenFD = fd

        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.acceptAll() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
        return true
    }

    func stop() {
        replyLock.lock()
        for (_, fd) in pendingFDs { close(fd) }
        pendingFDs.removeAll()
        replyLock.unlock()

        source?.cancel()
        source = nil
        unlink(PalsPaths.socketPath)
    }

    /// 把用户在小窗里的选择/审批结果写回给等待中的 hook 进程，并关闭连接。
    func sendReply(requestId: String, payload: [String: Any]) {
        replyLock.lock()
        let fd = pendingFDs.removeValue(forKey: requestId)
        replyLock.unlock()
        guard let fd else { return }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        guard var data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        data.append(0x0A)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    /// 放行原软件处理（返回 passthrough，绝不卡死 hook）。
    func passthrough(requestId: String) {
        sendReply(requestId: requestId, payload: ["action": "passthrough"])
    }

    private func acceptAll() {
        while true {
            let c = accept(listenFD, nil, nil)
            if c < 0 { break }
            handle(c)
        }
    }

    private func handle(_ c: Int32) {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else { close(c); return }
        _ = fcntl(c, F_SETFL, fcntl(c, F_GETFL) & ~O_NONBLOCK)
        var tv = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        while data.count < PalsWire.maxLine {
            let n = read(c, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
            if buf[..<n].contains(0x0A) { break }
        }
        if let nl = data.firstIndex(of: 0x0A) { data = data[..<nl] }
        guard var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (obj["token"] as? String) == token else {
            close(c)
            return
        }

        let expectReply = (obj["expectReply"] as? Bool) == true
        if expectReply {
            let reqId = (obj["requestId"] as? String) ?? UUID().uuidString
            obj["requestId"] = reqId
            replyLock.lock()
            pendingFDs[reqId] = c
            replyLock.unlock()
            // 兜底：270 秒后仍未处理则自动放行，避免泄露 fd
            queue.asyncAfter(deadline: .now() + 270) { [weak self] in
                self?.passthrough(requestId: reqId)
            }
        } else {
            close(c)
        }

        DispatchQueue.main.async { [weak self] in self?.onEvent?(obj) }
    }
}
