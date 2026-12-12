import AppKit
import SwiftUI
import PalsCore

/// All entries share the task list's 60 pt row height, including file and
/// notification disclosures. Nothing adds a permanent navigation surface.
enum TaskListItem: Identifiable, Equatable {
    case active(PalSession, Int)
    case finished(FinishedCard)
    case team(CrossAITeam)
    case assignment(String, CrossAITeam.Assignment, stale:Bool)
    case briefing([BriefItem])
    case result(BriefItem)
    case conflict(EditCollision)
    case file(String,String)

    var id: String {
        switch self {
        case .active(let s, _): return s.key
        case .finished(let c): return c.id
        case .team(let run): return "team-" + run.id
        case .assignment(let run, let task, _): return "task-" + run + "-" + task.id
        case .briefing: return "away-summary"
        case .result(let item): return "away-" + item.id
        case .conflict(let c): return "conflict-" + c.path
        case .file(let id, let path): return "file-" + id + "-" + path
        }
    }

    var isFinished: Bool {
        if case .finished = self { return true }
        return false
    }
}

extension IslandModel {
    private func notices(_ store:SessionStore) -> ([BriefItem],[EditCollision]) {
        guard !store.settings.privateDisplay else { return ([],[]) }
        let away = store.visibleBriefing
        let conflicts = store.collisions.filter { c in c.sessions.allSatisfy { store.settings.isEnabled($0.agent) } }
        return (away,conflicts)
    }

    func visibleTeams(_ store:SessionStore) -> [CrossAITeam] {
        guard !crossAITeams.isEmpty, !store.settings.privateDisplay else { return [] }
        return crossAITeams.compactMap { $0.visible(using:store.settings) }
    }

    func taskRowCount(_ store:SessionStore) -> Int {
        let (brief, conflicts) = notices(store)
        let finished = store.visibleFinished
        let files = finished.first { $0.id == expandedDeliveryID && !$0.failed }?.session.outputs.count ?? 0
        let summary = brief.isEmpty ? 0 : 1 + (briefingExpanded ? brief.count : 0)
        let teams = visibleTeams(store).reduce(0) { $0 + 1 + ($1.id == expandedTeamID ? $1.tasks.count : 0) }
        return store.visibleSessions.count + finished.count + files + summary + conflicts.count + teams
    }

    func taskList(_ store:SessionStore) -> [TaskListItem] {
        let (brief,conflicts) = notices(store)
        var items = [TaskListItem]()
        if !brief.isEmpty {
            items.append(.briefing(brief))
            if briefingExpanded { items.append(contentsOf:brief.map { .result($0) }) }
        }
        items.append(contentsOf:conflicts.map { .conflict($0) })
        let teams = visibleTeams(store)
        func appendTeam(_ team: CrossAITeam) {
            items.append(.team(team))
            if team.id == expandedTeamID {
                items += team.tasks.map { .assignment(team.id,$0,stale:team.stale) }
            }
        }
        for team in teams where !team.closed { appendTeam(team) }
        let sessions = store.visibleSessions
        let positions = Dictionary(uniqueKeysWithValues:sessions.enumerated().map { ($0.element.key,$0.offset) })
        let priorities = store.prioritySessions
        // Keep related sessions adjacent without introducing one folder row per task.
        let groups = ProjectGroup.make(sessions,priority:priorities)
        for group in groups {
            for root in group.roots {
                items.append(.active(root, positions[root.key] ?? 0))
                for child in (group.children[root.key] ?? []).sorted(by:{
                    ($0.waiting || priorities.contains($0.key)) && !($1.waiting || priorities.contains($1.key))
                }) {
                    items.append(.active(child,positions[child.key] ?? 0))
                }
            }
        }
        for team in teams where team.closed { appendTeam(team) }
        for card in store.visibleFinished {
            items.append(.finished(card))
            if card.id == expandedDeliveryID && !card.failed {
                items.append(contentsOf:card.session.outputs.map { .file(card.id,$0) })
            }
        }
        return items
    }
}

struct TaskDetailRow: View {
    let item: TaskListItem
    @ObservedObject var store: SessionStore
    @ObservedObject var model: IslandModel
    @State private var missing = false

    private func jump(_ s: PalSession) {
        model.peek = false
        model.pinned = false
        store.jump(to:s)
    }

    var body: some View {
        HStack(spacing:9) {
            switch item {
            case .briefing(let entries):
                Button {
                    model.briefingExpanded.toggle()
                } label: {
                    HStack(spacing:10) {
                        Image(systemName:"note.text").font(.system(size:16)).frame(width:32).foregroundStyle(Pal.allAccent)
                        VStack(alignment:.leading,spacing:3) {
                            Text(L("离开期间","While away")).font(Pal.title(12))
                            Text(counts(entries)).font(Pal.label()).foregroundStyle(Pal.ink2).lineLimit(1)
                        }
                        Spacer(minLength:3)
                        Image(systemName:model.briefingExpanded ? "chevron.up":"chevron.down").foregroundStyle(Pal.ink2)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                let completed = entries.compactMap(\.completedRecordID)
                let allDone = completed.count == entries.count
                Button(allDone ? L("清除","Clear") : L("已读","Read")) {
                    model.briefingExpanded = false
                    if allDone { store.clearFinished(Set(completed)) }
                    else { store.readBriefing() }
                }.buttonStyle(.plain).foregroundStyle(Pal.allAccent)
                .help(allDone ? L("清除离开期间的完成记录","Clear completions from this briefing")
                              : L("将整份简报标为已读","Mark the entire briefing as read"))
            case .result(let entry):
                let s = entry.session
                Button { jump(s) } label: {
                    HStack(spacing:10) {
                        PixelSprite(agent:s.agent,px:1.5).frame(width:32)
                        Text(s.title).font(Pal.title(12)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength:3)
                        Text(result(entry.result)).foregroundStyle(entry.result == .done ? Pal.allAccent : Color.orange)
                        Image(systemName:"arrow.up.right").foregroundStyle(Pal.ink3)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if let record = entry.completedRecordID {
                    PalRoundButton(size: 26) {
                        store.clearFinished([record])
                    } label: {
                        PixelIcon(rows: PixelGlyph.trash, px: 1.5, color: Pal.ink2)
                    }
                    .accessibilityLabel(L("移除这条已完成记录","Remove finished session"))
                    .help(L("移除这条已完成记录，保留原会话","Remove this record and keep the original session"))
                }
            case .conflict(let c):
                Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange).frame(width:30)
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:5) {
                        Text(L("同时修改","Concurrent edits")).foregroundStyle(.orange)
                        Text((c.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                    }.font(Pal.title(12)).help(c.path)
                    HStack(spacing:8) {
                        forEachWriter(c.sessions)
                    }
                }
                Spacer(minLength:0)
                Button { store.hideCollision(c.id) } label: {
                    Image(systemName:"xmark").foregroundStyle(Pal.ink2).frame(width:24,height:24)
                }.buttonStyle(.plain).help(L("忽略本次提醒","Dismiss this alert"))
            case .file(_,let path):
                Button {
                    guard !store.settings.privateDisplay, ProjectSignals.isDeliverable(path) else { missing = true; return }
                    missing = false
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])
                } label: {
                    HStack(spacing:10) {
                        Image(systemName:"doc.fill").foregroundStyle(Pal.allAccent).frame(width:32)
                        VStack(alignment:.leading,spacing:4) {
                            Text((path as NSString).lastPathComponent).font(Pal.title(12))
                            Text(missing ? L("文件已移动或不可用","File unavailable") : L("在访达中显示 · 可拖出","Reveal in Finder · Drag to share"))
                                .foregroundStyle(missing ? Color.orange : Pal.ink2)
                        }.lineLimit(1).truncationMode(.middle)
                        Spacer(minLength:4)
                        Image(systemName:"folder").foregroundStyle(Pal.ink2)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(Approvals.shortPath(path))
                .onDrag {
                    guard !store.settings.privateDisplay, ProjectSignals.isDeliverable(path) else { return NSItemProvider() }
                    return NSItemProvider(object:URL(fileURLWithPath:path) as NSURL)
                }
            case .active,.finished,.team,.assignment: EmptyView()
            }
        }.font(Pal.label()).foregroundStyle(Pal.ink).padding(.horizontal,12).frame(height:60)
    }

    private func result(_ type:BriefItem.Result) -> String {
        switch type {
        case .waiting: return L("等你","Waiting")
        case .failed: return L("失败","Failed")
        case .done: return L("完成","Done")
        }
    }

    private func counts(_ items:[BriefItem]) -> String {
        [BriefItem.Result.waiting,.failed,.done].compactMap { type in
            let n = items.filter { $0.result == type }.count
            return n > 0 ? "\(n) " + result(type) : nil
        }.joined(separator:" · ")
    }

    private func forEachWriter(_ writers:[PalSession]) -> some View {
        ForEach(writers) { s in
            Button { jump(s) } label: {
                HStack(spacing:4) {
                    PixelSprite(agent:s.agent,px:1)
                    Text(s.title).lineLimit(1).truncationMode(.middle).foregroundStyle(s.agent.accent)
                    Image(systemName:"arrow.up.right").font(.system(size:9))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(s.title)
        }
    }
}
