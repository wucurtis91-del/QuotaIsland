import Foundation

/// 一个会话里 AI 排的计划，按钩子送来的计划变化记账（变化的格式见 PalsCore 的 TurnSignals.planOp）。
struct PlanTrack: Equatable {
    enum Step: String { case pending, active, done }
    var steps: [Step] = []
    /// 只给 Claude Code 的 TaskCreate / TaskUpdate 用：每一步的任务号（和 steps 一一对应）。
    var taskIds: [String] = []

    var total: Int { steps.count }
    var doneCount: Int { steps.filter { $0 == .done }.count }
    var unfinished: Bool { steps.contains { $0 != .done } }

    init(steps: [Step] = []) { self.steps = steps }

    /// 从一串统一过的状态（done / active / pending / removed）建计划，removed 的步不算。
    init(statuses: [String]) {
        steps = statuses.compactMap(Self.step)
    }

    static func step(_ s: String) -> Step? {
        switch s {
        case "done": return .done
        case "active": return .active
        case "removed": return nil
        default: return .pending
        }
    }

    mutating func apply(_ op: [String: Any]) {
        if let items = op["items"] as? [String] {
            steps = items.compactMap(Self.step)
            taskIds = []
        }
        if (op["advance"] as? Bool) == true {
            if let i = steps.firstIndex(of: .active) {
                steps[i] = .done
                if let j = steps[(i + 1)...].firstIndex(of: .pending) ?? steps.firstIndex(of: .pending) { steps[j] = .active }
            } else if let j = steps.firstIndex(of: .pending) {
                steps[j] = .active
            }
        }
        if let done = op["done"] as? [Int] {
            for n in done where n >= 1 && n <= steps.count { steps[n - 1] = .done }
        }
        if let n = op["start"] as? Int, n >= 1, n <= steps.count { steps[n - 1] = .active }
        if (op["create"] as? Bool) == true {
            if taskIds.count != steps.count { taskIds = steps.indices.map { String($0 + 1) } }
            let next = (taskIds.compactMap { Int($0) }.max() ?? 0) + 1
            taskIds.append(String(next))
            steps.append(.pending)
        }
        if let id = op["taskId"] as? String, let st = op["taskStatus"] as? String {
            if taskIds.count != steps.count { taskIds = steps.indices.map { String($0 + 1) } }
            if let i = taskIds.firstIndex(of: id) {
                if let s = Self.step(st) { steps[i] = s } else { steps.remove(at: i); taskIds.remove(at: i) }
            } else if let s = Self.step(st) {
                taskIds.append(id); steps.append(s)
            }
        }
    }

    /// 桌面版的 wrap_up 会顺手把任务清单全部勾掉。
    mutating func completeAll() {
        steps = steps.map { _ in .done }
    }
}

/// 回合结束（Stop）时，岛上该怎么报。
enum TurnEndVerdict: Equatable {
    /// 真做完了：报「完成啦」。
    case celebrate
    /// 回合停了，但后台还有活（工作流、子代理、后台命令、定时唤醒），做完会自己接着干：不报完成，留在列表里。
    case background(tasks: Int, wakeups: Int)
    /// 计划没走完就停下，把球交回给你：报「停在第几步，等你」。
    case stoppedMidPlan(done: Int, total: Int)
    /// 这件事自你上次发消息以后已经报过完成了，系统把它叫醒说了两句又停：悄悄收起，不再报一次。
    case quiet
    /// 你自己停掉的：悄悄收起。
    case canceled
    /// 出错停下。
    case failed
}

struct TurnEndInput: Equatable {
    var backgroundTasks = 0
    var wakeups = 0
    /// Antigravity 的 terminationReason（USER_CANCELED、ERROR……）。
    var stopReason: String? = nil
    /// 这一回合调过桌面版的 wrap_up（它就是「这回合的活干完了」）。
    var wrappedUp = false
    /// 这件事的计划（只有自你上次发消息以来动过的计划才算，旧的半截计划不管）。
    var plan: PlanTrack? = nil
    /// 自你上次发消息以来，这个会话已经报过一次完成。
    var alreadyCelebrated = false

    func verdict() -> TurnEndVerdict {
        switch (stopReason ?? "").uppercased() {
        case "USER_CANCELED", "USER_CANCELLED": return .canceled
        case "ERROR", "MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS", "MAX_TOKEN_BUDGET_EXCEEDED": return .failed
        default: break
        }
        if wrappedUp { return alreadyCelebrated ? .quiet : .celebrate }
        if backgroundTasks > 0 || wakeups > 0 { return .background(tasks: backgroundTasks, wakeups: wakeups) }
        if alreadyCelebrated { return .quiet }
        if let plan, plan.total > 0, plan.unfinished { return .stoppedMidPlan(done: plan.doneCount, total: plan.total) }
        return .celebrate
    }
}
