import AppKit
import SwiftUI

private func teamText(_ text:String) -> String {
    // Keep remote text to one readable line, including in tooltips.
    String(text.unicodeScalars.prefix(240)).components(separatedBy:.controlCharacters.union(.newlines)).joined(separator:" ")
        .trimmingCharacters(in:.whitespacesAndNewlines)
}

private func teamLabel(_ status:String) -> String {
    switch status {
    case "planned": return L("已规划","Planned")
    case "running": return L("进行中","Running")
    case "blocked": return L("受阻","Blocked")
    case "waiting": return L("待回复","Awaiting reply")
    case "failed": return L("失败","Failed")
    case "partial": return L("未收齐","Partial")
    case "cancelled": return L("已取消","Cancelled")
    case "done": return L("已交付","Delivered")
    case "ready": return L("就绪","Ready")
    case "paused": return L("已暂停","Paused")
    case "pending": return L("待开始","Pending")
    default: return L("待核实","Check status")
    }
}

struct TeamSummaryRow: View {
    let team: CrossAITeam
    @ObservedObject var settings: Settings
    @ObservedObject var model: IslandModel
    @State private var copied = false

    private var expanded: Bool { model.expandedTeamID == team.id }
    private var tint: Color {
        if team.status == "failed" || team.badge == .ciFailed { return Pal.alert }
        if team.needsAttention || team.stale { return .orange }
        if team.status == "cancelled" { return Pal.ink2 }
        return Pal.allAccent
    }
    private var status: String {
        switch team.badge {
        case .lifecycle(let stage): return teamLabel(stage)
        case .waiting(let count):
            return count > 1 ? L("\(count) 待回复","\(count) awaiting reply") : teamLabel("waiting")
        case .review: return L("待复核","Review needed")
        case .stale: return L("待核实","Check status")
        case .ciFailed: return L("CI 失败","CI failed")
        case .ciPending: return L("CI 检查中","CI pending")
        case .ciUnknown: return L("CI 待核实","CI unknown")
        case .ciPassed: return L("CI 通过","CI passed")
        case .verified: return L("本地验证通过","Local checks passed")
        case .approved: return L("复核通过","Approved")
        case .collected: return L("已收齐","Collected")
        }
    }
    private var title: String {
        let text = teamText(team.title)
        return settings.showSnippets && !text.isEmpty ? text : L("协作任务","Team run")
    }

    var body: some View {
        HStack(spacing:8) {
            Button {
                model.expandedTeamID = expanded ? nil : team.id
            } label: {
                HStack(spacing:10) {
                    ZStack {
                        Circle().stroke(Pal.line,lineWidth:3)
                        Circle().trim(from:0,to:CGFloat(team.completed)/CGFloat(max(1,team.total)))
                            .stroke(tint,style:StrokeStyle(lineWidth:3,lineCap:.round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName:"person.2.fill").font(.system(size:13)).foregroundStyle(tint)
                    }.frame(width:32,height:32).padding(.horizontal,4)
                    VStack(alignment:.leading,spacing:4) {
                        HStack(spacing:6) {
                            Text(title).font(Pal.title(12)).truncationMode(.middle)
                            Spacer(minLength:2)
                            Text(status)
                                .font(Pal.label(11.5)).foregroundStyle(tint).fixedSize()
                        }
                        HStack(spacing:6) {
                            Text("cross-ai").font(Pal.title(10.5)).foregroundStyle(Pal.ink2)
                            Text("\(team.completed)/\(team.total)").monospacedDigit().fixedSize()
                            if team.unread > 0 {
                                Text(L("\(team.unread) 未读","\(team.unread) unread")).foregroundStyle(.orange).fixedSize()
                            }
                            Spacer(minLength:1)
                            Text(L("调用 \(team.calls)/\(team.maxCalls)","Calls \(team.calls)/\(team.maxCalls)"))
                                .monospacedDigit()
                        }.font(Pal.label(11)).foregroundStyle(Pal.ink2)
                    }
                    Image(systemName:expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size:10,weight:.medium)).foregroundStyle(Pal.ink2)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help(settings.showSnippets && !team.project.isEmpty ? "\(teamText(team.project)) · \(title)\n\(team.id)" : team.id)
            Button {
                guard !settings.privateDisplay else { return }
                let board = NSPasteboard.general
                board.clearContents()
                copied = board.setString(team.statusCommand,forType:.string)
            } label: {
                Image(systemName:copied ? "checkmark":"doc.on.doc")
                    .font(.system(size:12,weight:.medium)).frame(width:24,height:30)
                    .foregroundStyle(copied ? Pal.allAccent:Pal.ink2).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(L("复制协作状态查询命令","Copy team status command"))
                .help(copied ? L("已复制","Copied") : L("复制查询命令","Copy command") + "\n" + team.statusCommand)
                .task(id:copied) {
                    guard copied else { return }
                    try? await Task.sleep(for:.seconds(2))
                    if !Task.isCancelled { copied = false }
                }
        }
        .opacity(settings.privateDisplay ? 0 : 1)
        .lineLimit(1).foregroundStyle(Pal.ink)
        .padding(.horizontal,12).frame(height:60)
    }
}

struct TeamAssignmentRow: View {
    let run: String
    let stale: Bool
    let task: CrossAITeam.Assignment
    @ObservedObject var settings: Settings
    @State private var missing = false

    var body: some View {
        let title = settings.showSnippets ? teamText(task.title) : L("子任务","Subtask")
        let detail = settings.showSnippets ? teamText(task.detail ?? "") : ""
        let agent = task.agent
        let held = task.status == "waiting" && CrossAITeamControl.holdTexts.contains(detail)
        HStack(spacing:10) {
            Group {
                if let agent {
                    PixelSprite(agent:agent,px:1.5)
                } else {
                    Image(systemName:"terminal").foregroundStyle(Pal.ink2)
                }
            }.frame(width:40,height:40)
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:6) {
                    Text(agent?.displayName ?? L("本机","Local"))
                        .font(Pal.title(11)).foregroundStyle(Pal.accent(for:agent)).fixedSize()
                    Text(title).font(Pal.title(12)).truncationMode(.middle)
                }
                HStack(spacing:6) {
                    Text(held ? L("暂缓启动","Deferred") :
                         (stale && task.displayStatus == "running" ? L("待核实","Check status") : teamLabel(task.displayStatus))).fixedSize()
                        .foregroundStyle(task.priority == 0 ? Color.orange:Pal.ink2)
                    if !detail.isEmpty { Text(detail).foregroundStyle(Pal.ink2) }
                }.font(Pal.label(11))
            }.help(detail.isEmpty ? title : title + "\n" + detail)
            Spacer(minLength:1)
            if task.controlAvailable, settings.showSnippets, !settings.privateDisplay,
               CrossAITeamControl.installed != nil {
                let waiting = task.status == "waiting" || task.status == "running"
                let label = held ? L("解除暂缓","Release hold") :
                    (waiting ? L("查看并回复问题","Review question") : L("管理子任务","Manage subtask"))
                Button {
                    TeamControlWindow.shared.show(run:run,task:task,settings:settings)
                } label: {
                    Image(systemName:held ? "pause.circle" : waiting ? "arrowshape.turn.up.left" : "ellipsis.circle")
                        .font(.system(size:14,weight:.medium)).frame(width:26,height:30)
                        .foregroundStyle(waiting ? Color.orange:Pal.ink2).contentShape(Rectangle())
                }.buttonStyle(.plain).help(label).accessibilityLabel(label)
            }
            if settings.showSnippets, let path = task.artifact, CrossAITeamReader.artifactURL(path,run:run) != nil {
                Button {
                    guard settings.showSnippets, !settings.privateDisplay, CrossAITeamReader.canReveal(path,run:run) else {
                        missing = true
                        return
                    }
                    missing = false
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])
                } label: {
                    Image(systemName:missing ? "exclamationmark.triangle":"folder")
                        .font(.system(size:13,weight:.medium)).frame(width:26,height:30)
                        .foregroundStyle(missing ? Color.orange : Pal.ink2).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(L("在访达显示交付物","Reveal artifact in Finder"))
                    .help(missing ? L("文件不可用","File unavailable") :
                        L("在访达中显示","Reveal in Finder") + " · " + teamText((path as NSString).lastPathComponent))
                    .onChange(of:path) { _,_ in missing = false }
            }
        }.opacity(settings.privateDisplay ? 0 : 1)
            .lineLimit(1).foregroundStyle(Pal.ink)
            .padding(.leading,22).padding(.trailing,12).frame(height:60)
    }
}

/// The island can collapse as the cursor leaves it. Keep the confirmation and
/// the draft in a separate, key-capable window until the user dismisses it.
@MainActor
private final class TeamControlWindow: NSObject, NSWindowDelegate {
    static let shared = TeamControlWindow()
    private var window: NSWindow?

    func show(run:String, task:CrossAITeam.Assignment, settings:Settings) {
        guard task.controlAvailable, settings.showSnippets, !settings.privateDisplay,
              let agent = task.agent, settings.isEnabled(agent) else { return }
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps:true)
            return
        }
        let panel = NSWindow(contentRect:NSRect(x:0,y:0,width:440,height:356),
                             styleMask:[.titled,.closable],backing:.buffered,defer:false)
        panel.title = L("管理子任务","Manage subtask") + " · QuotaIsland"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.appearance = NSAppearance(named:.darkAqua)
        panel.collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView:TeamControlForm(run:run,task:task,settings:settings) {
            [weak panel] in panel?.close()
        })
        window = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }

    func windowWillClose(_ notification:Notification) {
        guard let closed = notification.object as? NSWindow, closed === window else { return }
        window = nil
        DispatchQueue.main.async { closed.contentView = nil }
    }
}

private struct TeamControlForm: View {
    let run: String
    let task: CrossAITeam.Assignment
    @ObservedObject var settings: Settings
    let close: () -> Void
    @State private var context: CrossAITeamControl.Context?
    @State private var draft = ""
    @State private var feedback: String?
    @State private var succeeded = false
    @State private var pending: Task<Void,Never>?
    private let client = CrossAITeamControl()

    private var permitted: Bool {
        settings.showSnippets && !settings.privateDisplay && task.agent.map(settings.isEnabled) == true
    }
    private var replacement: AgentKind? {
        guard let next = context?.replacement, settings.isEnabled(next) else { return nil }
        return next
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            if permitted, let agent = task.agent {
                HStack(spacing:12) {
                    PixelSprite(agent:agent,px:1.8).frame(width:42,height:42)
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:teamText(task.title)).font(Pal.title(15)).lineLimit(1).truncationMode(.middle)
                        Text("\(agent.displayName)  ·  \(task.id)  ·  \(run)")
                            .font(Pal.label()).foregroundStyle(Pal.ink2).lineLimit(1).truncationMode(.middle)
                    }
                }
                Divider()
                if let feedback {
                    Label(feedback,systemImage:succeeded ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(succeeded ? Pal.allAccent:Color.orange)
                } else if let context {
                    instructions(context)
                } else {
                    ProgressView(L("正在核对任务状态…","Checking task status…")).controlSize(.small)
                }
                Spacer(minLength:0)
                HStack(spacing:10) {
                    Button(L("关闭","Close"),action:close).keyboardShortcut(.cancelAction)
                    Spacer()
                    if pending != nil {
                        ProgressView().controlSize(.small)
                    } else if feedback == nil, let context {
                        controls(context)
                    }
                }
            }
        }
        .font(Pal.label(13)).foregroundStyle(Pal.ink)
        .padding(22).frame(width:440,height:356,alignment:.topLeading)
        .background(Color(red:0.065,green:0.083,blue:0.114))
        .task {
            guard permitted else { close(); return }
            do {
                context = try await client.prepare(run,task:task)
            } catch { report(error) }
        }
        .onChange(of:permitted) { _,allowed in if !allowed { pending?.cancel(); close() } }
        .onChange(of:settings.disabledAgents) { _,_ in pending?.cancel(); close() }
        .onDisappear { pending?.cancel() }
    }

    @ViewBuilder
    private func instructions(_ state:CrossAITeamControl.Context) -> some View {
        if state.deferred {
            Text(L("这项任务暂缓启动。解除后，它会按原有依赖重新排队。","This task is on hold. Releasing it restores its original dependencies."))
            Text(state.teamStatus == "running"
                ? L("团队正在运行，解除后可能立即调度。","The active team may dispatch it immediately.")
                : L("团队目前未运行。解除后仍需协调者继续执行。","The coordinator must resume the team separately."))
                .foregroundStyle(Pal.ink2)
        } else if let q = state.question {
            ScrollView {
                Text(verbatim:q.body).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:66)
            TextField(L("回复此子任务","Reply to this task"),text:$draft,axis:.vertical)
                .lineLimit(2...3).textFieldStyle(.roundedBorder).disabled(pending != nil)
            Text(draft.unicodeScalars.count > 4000
                 ? L("回复最多 4000 字符","Maximum 4,000 characters")
                 : state.teamStatus == "running"
                 ? L("回复会写入本机团队记录，任务可能随即继续。","Saved in local team history. Work may continue immediately.")
                 : L("回复写入本机团队记录，仍需协调者继续执行。","Saved in local team history. The coordinator must resume work."))
                .font(Pal.label()).foregroundStyle(Pal.ink2)
        } else {
            if state.canDefer {
                Text(L("暂缓启动会在团队中登记一条等待用户解除的问题。其他独立任务可以继续，正在运行的任务不受影响。",
                       "Deferring posts a hold question to the team. Independent and running tasks are unaffected."))
            }
            if let replacement {
                Text(L("改派给 \(replacement.displayName) 会清除原模型和推理强度设置，不会启动任务。",
                       "Reassigning to \(replacement.displayName) clears the model and effort overrides without starting work."))
                    .foregroundStyle(Pal.ink2)
            } else if !state.canDefer {
                Text(L("没有其他已启用的成员可接手。","No other enabled teammate can take over."))
            }
        }
    }

    @ViewBuilder
    private func controls(_ state:CrossAITeamControl.Context) -> some View {
        if state.deferred {
            Button(L("解除暂缓","Release hold")) { submit(.release) }
        } else if state.question != nil {
            Button(L("发送回复","Send reply")) { submit(.reply(draft)) }
                .buttonStyle(.borderedProminent).disabled(!CrossAITeamControl.validReply(draft))
        } else {
            if state.canDefer {
                Button(L("暂缓启动","Defer start")) { submit(.deferStart) }
            }
            if let next = replacement {
                Button(L("改派给 \(next.displayName)","Assign to \(next.displayName)")) { submit(.assign(next)) }
            }
        }
    }

    private func submit(_ action:CrossAITeamControl.Action) {
        guard permitted, pending == nil, let context, feedback == nil else { return }
        if case .assign(let agent) = action, agent != replacement { return }
        let english = settings.language.isEnglish
        pending = Task {
            defer { pending = nil }
            do {
                try await client.confirm(action,task:task,expected:context,english:english)
                succeeded = true
                draft = ""
                switch action {
                case .assign(let agent): feedback = L("已改派给 \(agent.displayName)。","Assigned to \(agent.displayName).")
                case .deferStart: feedback = L("已暂缓启动。点子任务旁的暂停图标可解除。","Start deferred. Open the pause icon beside the task to release it.")
                case .release: feedback = L("已解除暂缓。","Hold released.")
                case .reply: feedback = L("已将回复写入团队记录。","Reply saved to team history.")
                }
            } catch { report(error) }
        }
    }

    private func report(_ error:Error) {
        switch error {
        case CrossAITeamControl.Failure.readOnly:
            feedback = L("当前只能查看任务。请确认本机 cross-ai 支持团队操作。","View only. Check that your cross-ai installation supports team actions.")
        case CrossAITeamControl.Failure.unconfirmed:
            feedback = L("未收到操作回执。请核对最新团队状态再决定是否重试。","No confirmation received. Check the latest team state before retrying.")
        default:
            feedback = L("任务状态已变化或暂时无法操作。请从任务列表重新打开。","Task changed or unavailable. Reopen it from Tasks.")
        }
    }
}
