import SwiftUI
import AppKit

struct DailyReportView: View {
    @ObservedObject var report: DailyReport
    @ObservedObject private var settings = Settings.shared
    @State private var offset = 0

    private func date(_ now: Date) -> Date {
        Calendar.current.date(byAdding:.day,value:offset,to:now) ?? now
    }

    private func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = seconds % 3600 / 60, s = seconds % 60
        if h > 0 { return L("\(h) 小时 \(m) 分","\(h)h \(m)m") }
        return m > 0 ? L("\(m) 分 \(s) 秒","\(m)m \(s)s") : L("\(s) 秒","\(s)s")
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let day = date(context.date)
            VStack(alignment:.leading,spacing:16) {
                HStack {
                    Text(offset == 0 ? L("今天","Today") : day.formatted(date:.abbreviated,time:.omitted))
                        .font(.system(size:23,weight:.semibold))
                    if offset == 0 {
                        Text(day.formatted(date:.abbreviated,time:.omitted)).foregroundStyle(Night.ink2)
                    }
                    Spacer()
                    Button { offset -= 1 } label: { Image(systemName:"chevron.left") }
                        .disabled(offset <= -29).help(L("前一天","Previous day"))
                    Button(L("今天","Today")) { offset = 0 }.disabled(offset == 0)
                    Button { offset += 1 } label: { Image(systemName:"chevron.right") }
                        .disabled(offset >= 0).help(L("后一天","Next day"))
                }
                ScrollView {
                    VStack(spacing:10) {
                        ForEach(AgentKind.allCases, id:\.self) { agent in
                            if settings.isEnabled(agent) { row(agent, day:day) }
                        }
                    }
                }
                Text(report.saveFailed ? L("暂时无法写入本机，退出后记录可能丢失。","Could not save this report locally.")
                     : L("按结束日期统计主任务，含失败用时。并行任务分别计时。仅保留近 30 天。","By finish date, including failed tasks. Parallel times add up. Last 30 days."))
                    .font(.system(size:11)).foregroundStyle(Night.ink2).fixedSize(horizontal:false,vertical:true)
            }
            .padding(20)
            .background(LinearGradient(colors:[Night.bgTop,Night.bgBottom],startPoint:.top,endPoint:.bottom))
        }
        .foregroundStyle(Night.ink)
        .preferredColorScheme(.dark)
        .frame(width:490,height:530)
    }

    private func row(_ agent:AgentKind, day:Date) -> some View {
        let s = report.summary(day:day,agent:agent)
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                PixelSprite(agent:agent,px:1.25).frame(width:34,height:30)
                Text(agent.displayName).font(.headline)
                Spacer()
                Text(duration(s.seconds)).font(.body.monospacedDigit()).foregroundStyle(Night.ink2)
            }
            HStack(spacing:18) {
                Text(L("完成 \(s.done) 项","\(s.done) completed")).foregroundStyle(s.done > 0 ? agent.accent : Night.ink2)
                Text(L("失败 \(s.failed) 项","\(s.failed) failed")).foregroundStyle(s.failed > 0 ? Night.red : Night.ink2)
            }.font(.system(size:13,weight:.medium).monospacedDigit())
            if settings.showSnippets && settings.keepFinishedCards && !settings.privateDisplay && !s.files.isEmpty {
                Divider()
                ForEach(s.files,id:\.self) { file in
                    Label(file,systemImage:"doc").lineLimit(2).truncationMode(.middle)
                        .font(.system(size:12)).foregroundStyle(Night.ink2)
                }
            }
        }
        .padding(.horizontal,15).padding(.vertical,11)
        .nightPanel(radius:15)
    }
}

@MainActor
final class DailyReportWindow {
    static let shared = DailyReportWindow()
    private var window: NSWindow?

    func open() {
        let view = DailyReportView(report:.shared)
        let panel = window ?? NSWindow(contentViewController:NSHostingController(rootView:view))
        if window == nil {
            panel.styleMask = [.titled,.closable,.miniaturizable]
            panel.isReleasedWhenClosed = false
            panel.appearance = NSAppearance(named:.darkAqua)
            panel.center()
            window = panel
        } else if !panel.isVisible {
            panel.contentViewController = NSHostingController(rootView:view)
        }
        panel.title = L("任务日报","Daily task report")
        NSApp.activate(ignoringOtherApps:true)
        panel.makeKeyAndOrderFront(nil)
    }
}
