import Foundation
import Security
import PalsCore

/// 私有 Unix socket：只有本用户能连（文件 0600 + getpeereid 核对 uid + token）。
/// 支持单向通知事件，也支持双向交互请求（expectReply == true，用于跨桌面 Grill / 审批快捷回复）。
final class EventServer {
    private var boundFile: (device: dev_t, inode: ino_t)?
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "islandpals.events")
    private let token: String
    private let replyLock = NSLock()
    /// 等着回话的钩子连接：fd 加一个读源，钩子进程没了（被它那家 AI 取消、超时退出）时读源会看到 EOF。
    private var pending: [String: (fd: Int32, watch: DispatchSourceRead)] = [:]

    var onEvent: (([String: Any]) -> Void)?
    /// 等着回话的钩子已经不在了（那家 AI 自己处理掉了这次请求，或者超时）：在主线程告诉 App 收起对应的卡片。
    /// 第二个参数：true = 钩子那头断了（被取消），false = 等太久超时。
    var onExpire: ((String, Bool) -> Void)?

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
        var info = stat()
        if lstat(path, &info) == 0 { boundFile = (info.st_dev, info.st_ino) }

        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.acceptAll(fd) }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
        return true
    }

    func stop() {
        replyLock.lock()
        let all = pending.values
        pending.removeAll()
        replyLock.unlock()
        for p in all { p.watch.cancel() }

        source?.cancel()
        source = nil
        if let mine = boundFile {
            var info = stat()
            let path = PalsPaths.socketPath
            if lstat(path, &info) == 0, info.st_dev == mine.device, info.st_ino == mine.inode {
                unlink(path)
            }
            boundFile = nil
        }
    }

    /// 把用户在小窗里的选择/审批结果写回给等待中的 hook 进程，并关闭连接。
    /// 返回 false 表示钩子已经不在了（被取消或超时），这次回答没有送到。
    @discardableResult
    func sendReply(requestId: String, payload: [String: Any]) -> Bool {
        replyLock.lock()
        let p = pending.removeValue(forKey: requestId)
        replyLock.unlock()
        guard let p else { return false }
        defer { p.watch.cancel() }  // 读源的取消回调负责关 fd
        var one: Int32 = 1
        setsockopt(p.fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        guard var data = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        data.append(0x0A)
        let n = data.withUnsafeBytes { write(p.fd, $0.baseAddress, $0.count) }
        return n == data.count
    }

    /// 放行原软件处理（返回 passthrough，绝不卡死 hook）。
    func passthrough(requestId: String) {
        sendReply(requestId: requestId, payload: ["action": "passthrough"])
    }

    /// 钩子那头断了或等太久：丢掉这条请求，告诉 App 收卡片。
    private func expire(_ requestId: String, replyFirst: Bool) {
        if replyFirst {
            // 超时兜底：钩子可能还活着，先放行再关
            guard sendReply(requestId: requestId, payload: ["action": "passthrough"]) else { return }
        } else {
            replyLock.lock()
            let p = pending.removeValue(forKey: requestId)
            replyLock.unlock()
            guard let p else { return }
            p.watch.cancel()
        }
        DispatchQueue.main.async { [weak self] in self?.onExpire?(requestId, !replyFirst) }
    }

    private func acceptAll(_ listenFD: Int32) {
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
            // 钩子发完那一行就只等回话，不会再写东西；读源一旦可读，要么是 EOF（钩子没了），要么是对方乱发，都当作这条请求结束。
            let watch = DispatchSource.makeReadSource(fileDescriptor: c, queue: queue)
            watch.setEventHandler { [weak self] in
                var probe: UInt8 = 0
                let n = recv(c, &probe, 1, MSG_PEEK | MSG_DONTWAIT)
                if n > 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) || n == 0 {
                    self?.expire(reqId, replyFirst: false)
                }
            }
            watch.setCancelHandler { close(c) }
            replyLock.lock()
            pending[reqId] = (c, watch)
            replyLock.unlock()
            watch.resume()
            // 兜底：270 秒后仍未处理则自动放行，避免泄露 fd
            queue.asyncAfter(deadline: .now() + 270) { [weak self] in
                self?.expire(reqId, replyFirst: true)
            }
        } else {
            close(c)
        }

        DispatchQueue.main.async { [weak self] in self?.onEvent?(obj) }
    }
}
