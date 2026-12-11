import SwiftUI

struct SessionEventHistory: View {
    @ObservedObject var store: SessionStore
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if store.recentEvents.isEmpty {
                    Text(L("尚未收到会话事件", "No session events yet"))
                        .foregroundStyle(Night.ink3)
                }
                ForEach(store.recentEvents) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(entry.date, format: .dateTime.hour().minute().second())
                            .monospacedDigit()
                            .foregroundStyle(Night.ink3)
                        Text(entry.agent.displayName + " · " + entry.suffix)
                            .foregroundStyle(Night.ink2)
                        Text(entry.message)
                    }
                }
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        } label: {
            Text(L("最近会话事件", "Recent session events"))
        }
        .padding(16)
        .nightPanel()
    }
}
