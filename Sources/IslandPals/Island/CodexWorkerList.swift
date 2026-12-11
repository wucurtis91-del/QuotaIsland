import SwiftUI

struct CodexWorkerList: View {
    let group: CodexWorkerGroup?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let group {
                Text(L("并行子任务", "Subtasks")).font(.headline)
                Text(group.reported ? L("由父任务上报", "Reported by parent") : L("本机 Codex 记录", "Local Codex records"))
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(group.workers) { worker in
                            HStack {
                                Text(worker.name).lineLimit(1)
                                Spacer()
                                Text(label(worker.state)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(height: min(CGFloat(group.workers.count) * 26, 240))
                Text(group.updated.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L("子任务状态未同步", "Subtask status unavailable")).font(.headline)
                Text(L("本机已收到主会话事件。云端助手需要由父任务上报。", "This Mac received the parent session. Cloud worker status requires a report from its parent."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12).frame(width: 250)
    }

    private func label(_ status: WorkerState) -> String {
        switch status {
        case .running: return L("运行中", "Running")
        case .done: return L("已完成", "Done")
        case .stopped: return L("已停止", "Stopped")
        case .failed: return L("失败", "Failed")
        case .unknown: return L("待确认", "Unconfirmed")
        }
    }
}
