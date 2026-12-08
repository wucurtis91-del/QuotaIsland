import Foundation
import SwiftUI

/// 设置页「AI › 接入」那一组：读各家配置的接入状态，按按钮接入 / 更新 / 移除，结果文字显示几秒后消失。
/// 读写都在 HookInstaller 的后台队列上做，这里只在主线程更新界面状态。
final class HookSetupModel: ObservableObject {
    static let shared = HookSetupModel()

    @Published private(set) var statuses: [HookAgent: HookAgentStatus] = [:]
    @Published private(set) var locationProblem: HookLocationProblem?
    @Published private(set) var busy = false
    @Published private(set) var results: [HookAgent: HookActionResult] = [:]

    private let installer = HookInstaller.shared
    private var resultGeneration = 0

    func refresh() {
        installer.loadStatuses { [weak self] statuses, problem in
            self?.apply(statuses, problem)
        }
        // 启动时自动改过的（App 挪了位置）也显示一下：改了 Codex 要提醒重新信任。
        installer.takeLaunchResults { [weak self] results in
            guard let self, !results.isEmpty, self.results.isEmpty else { return }
            self.show(results)
        }
    }

    /// 行上的按钮：未接入 → 接入，需要更新 → 更新，已接入 → 移除。
    func performRowAction(_ agent: HookAgent) {
        guard !busy, let st = statuses[agent] else { return }
        switch st.state {
        case .notInstalled, .outdated: run([agent], remove: false)
        case .current: run([agent], remove: true)
        case .toolMissing, .invalidConfig: return
        }
    }

    func installAll() {
        guard !busy else { return }
        run(HookAgent.allCases, remove: false)
    }

    private func run(_ agents: [HookAgent], remove: Bool) {
        busy = true
        installer.run(agents, remove: remove) { [weak self] results, statuses, problem in
            guard let self else { return }
            self.busy = false
            self.apply(statuses, problem)
            self.show(results)
        }
    }

    /// 结果文字显示几秒后消失；要提醒去 Codex 重新信任的多留一会儿。
    private func show(_ list: [HookActionResult]) {
        resultGeneration += 1
        let generation = resultGeneration
        withAnimation(.easeOut(duration: 0.15)) {
            results = Dictionary(list.map { ($0.agent, $0) }, uniquingKeysWith: { _, last in last })
        }
        let hold: TimeInterval = list.contains(where: Self.needsCodexTrust) ? 15 : 5
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [weak self] in
            guard let self, self.resultGeneration == generation else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.results = [:] }
        }
    }

    private func apply(_ list: [HookAgentStatus], _ problem: HookLocationProblem?) {
        statuses = Dictionary(list.map { ($0.agent, $0) }, uniquingKeysWith: { _, last in last })
        locationProblem = problem
    }

    // MARK: - 界面文字

    static func title(_ agent: HookAgent) -> String {
        switch agent {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    static func stateText(_ state: HookInstallState) -> String {
        switch state {
        case .current: return L("已接入", "Connected")
        case .outdated: return L("需要更新", "Needs update")
        case .notInstalled: return L("未接入", "Not connected")
        case .toolMissing: return L("没装这个软件", "Not installed")
        case .invalidConfig: return L("配置文件有误", "Config file error")
        }
    }

    static func actionTitle(_ state: HookInstallState) -> String? {
        switch state {
        case .notInstalled: return L("接入", "Connect")
        case .outdated: return L("更新", "Update")
        case .current: return L("移除", "Remove")
        case .toolMissing, .invalidConfig: return nil
        }
    }

    static func problemText(_ p: HookConfigProblem) -> String {
        switch p {
        case .unreadable: return L("配置文件读不出来，没动它", "Can't read the config file. Left unchanged.")
        case .notJSON: return L("配置文件不是有效的 JSON，没动它", "Config file isn't valid JSON. Left unchanged.")
        case .notAnObject: return L("配置文件最外层不是对象，没动它", "Config file isn't a JSON object. Left unchanged.")
        case .hooksNotObject: return L("配置文件里 hooks 的格式不对，没动它", "The hooks entry has an unexpected format. Left unchanged.")
        case .eventNotArray(let ev):
            return L("配置文件里 hooks.\(ev) 的格式不对，没动它", "hooks.\(ev) has an unexpected format. Left unchanged.")
        case .brokenLink:
            return L("配置文件是个符号链接，但它指向的文件夹不存在（或者链接绕圈了），没动它",
                     "The config file is a symlink whose target folder doesn't exist (or the link loops). Left unchanged.")
        }
    }

    static func locationText(_ p: HookLocationProblem) -> String {
        switch p {
        case .temporaryLocation:
            return L("App 现在是从安装盘或临时位置打开的。先把它拖进「应用程序」文件夹再打开，才能接入。",
                     "The app is running from the disk image or a temporary location. Move it to Applications and open it again to connect.")
        case .hookMissing:
            return L("App 里找不到钩子程序 islandpals-hook，重新安装 App 后再接入。",
                     "The hook tool islandpals-hook is missing from the app. Reinstall the app, then connect.")
        }
    }

    /// 写过 Codex 的条目（接入或更新），或者移除时别人的 Codex 钩子被挪了位置：
    /// Codex 按内容和位置记信任，一变就要重新信任才会调用。
    static func needsCodexTrust(_ r: HookActionResult) -> Bool {
        guard r.agent == .codex else { return false }
        return r.outcome == .installed || r.outcome == .updated || (r.outcome == .removed && r.foreignMoved)
    }

    static func resultText(_ r: HookActionResult) -> String {
        let text = baseResultText(r)
        guard needsCodexTrust(r) else { return text }
        return text + L("。", text.hasSuffix(".") ? " " : ". ")
            + L("在 Codex 里输入 /hooks 重新信任一次（桌面版在 设置 › Hooks）",
                "Re-trust in Codex: type /hooks (desktop app: Settings › Hooks).")
    }

    private static func baseResultText(_ r: HookActionResult) -> String {
        switch r.outcome {
        case .installed:
            return r.backupPath == nil ? L("已接入", "Connected") : L("已接入，原文件已备份", "Connected. Original file backed up.")
        case .updated: return L("已更新，原文件已备份", "Updated. Original file backed up.")
        case .alreadyCurrent: return L("已经是最新的，没改文件", "Already up to date. File unchanged.")
        case .removed: return L("已移除，原文件已备份", "Removed. Original file backed up.")
        case .nothingToRemove: return L("没有可移除的", "Nothing to remove.")
        case .toolMissing: return L("没装这个软件，跳过", "Not installed. Skipped.")
        case .invalidConfig(let p): return problemText(p)
        case .appNotInPlace(.temporaryLocation): return L("先把 App 拖进「应用程序」文件夹", "Move the app to Applications first.")
        case .appNotInPlace(.hookMissing): return L("App 里找不到钩子程序", "Hook tool missing from the app.")
        case .writeFailed(let msg): return L("写入失败：\(msg)", "Couldn't write: \(msg)")
        }
    }

    /// 配置文件路径，家目录写成 ~。
    static func displayPath(_ path: String) -> String {
        let home = HookInstaller.shared.home.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
