import Foundation
import Darwin

/// 钩子那一侧：沿父进程链查出当前进程所属的控制终端 (controlling terminal) 及其宿主进程 pid。
/// 环境变量 TTY 在 Terminal.app 里并不导出，且钩子标准输入是管道（isatty(0) == 0），
/// 因此通过 sysctl(KERN_PROC_PID) 读取 kp_eproc.e_tdev 获取。
enum HostProbe {
    struct ProcInfo {
        let pid: pid_t
        let ppid: pid_t
        let uid: uid_t
        let comm: String
        let tty: String?
    }

    static func info(_ pid: pid_t) -> ProcInfo? {
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return nil }
        let comm = withUnsafePointer(to: &kp.kp_proc.p_comm) {
            $0.withMemoryRebound(to: CChar.self, capacity: 17) { String(cString: $0) }
        }
        var tty: String?
        let dev = kp.kp_eproc.e_tdev
        if dev != -1, dev != 0, let name = devname(dev, S_IFCHR) {
            let s = String(cString: name)
            if !s.isEmpty, s != "??", s.hasPrefix("tty") {
                tty = "/dev/" + s
            }
        }
        return ProcInfo(pid: pid, ppid: kp.kp_eproc.e_ppid, uid: kp.kp_eproc.e_ucred.cr_uid, comm: comm, tty: tty)
    }

    /// 沿父进程链查找控制终端及对应存活宿主进程的 pid（从 getppid() 开始，跳过瞬态钩子进程本身）。
    /// 桌面软件里的会话没有控制终端，返回 nil。
    static func controllingTTY() -> (tty: String, pid: pid_t)? {
        let myUid = getuid()
        let parentPid = getppid()
        guard parentPid > 1 else { return nil }

        var pid = parentPid
        for _ in 0..<12 {
            guard let cur = info(pid) else { return nil }
            if let t = cur.tty {
                // 若直接父进程是钩子执行器拉起的瞬态 sh/dash，且其父进程（如 claude/codex）同属本用户且在同一 tty，优先记上层宿主进程。
                if cur.pid == parentPid,
                   (cur.comm == "sh" || cur.comm == "dash"),
                   cur.ppid > 1,
                   let up = info(cur.ppid),
                   up.tty == t,
                   up.uid == myUid {
                    return (t, up.pid)
                }
                return (t, cur.uid == myUid ? cur.pid : 0)
            }
            if cur.ppid <= 1 || cur.ppid == pid { return nil }
            pid = cur.ppid
        }
        return nil
    }
}
