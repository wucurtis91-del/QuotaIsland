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
        if team.status == "failed" { return Pal.alert }
        if team.needsAttention || team.stale { return .orange }
        if team.status == "cancelled" { return Pal.ink2 }
        return Pal.allAccent
    }
    private var status: String {
        if team.stale { return L("待核实","Check status") }
        if team.reviewPending { return L("待复核","Review needed") }
        guard team.status == "done" else { return teamLabel(team.status) }
        switch team.verdict {
        case "verified": return L("验证通过","Verified")
        case "approve": return L("复核通过","Approved")
        default: return L("已收齐","Collected")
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
                    Text(stale && task.status == "running" ? L("待核实","Check status") : teamLabel(task.status)).fixedSize()
                        .foregroundStyle(task.priority == 0 ? Color.orange:Pal.ink2)
                    if !detail.isEmpty { Text(detail).foregroundStyle(Pal.ink2) }
                }.font(Pal.label(11))
            }.help(detail.isEmpty ? title : title + "\n" + detail)
            Spacer(minLength:1)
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
