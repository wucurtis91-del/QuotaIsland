import AppKit
import SwiftUI

struct WorkConsentSettings: View {
    @AppStorage(WorkConsentStatus.enabledKey) private var enabled = true
    @ObservedObject private var status = WorkConsentStatus.shared

    private var detail: String {
        guard enabled else { return L("已关闭", "Off") }
        switch status.access {
        case .disabled, .waitingForClient:
            return L("等待 ChatGPT 窗口", "Waiting for a ChatGPT window")
        case .permissionNeeded:
            return L("需要辅助功能权限以识别 ChatGPT 的授权卡片", "Accessibility access is needed to detect consent cards in ChatGPT.")
        case .observing:
            return L("可识别授权卡片，点击提醒回 ChatGPT 处理", "Consent cards can be detected. Click the reminder to return to ChatGPT.")
        case .unavailable:
            return L("暂时无法读取 ChatGPT 的授权界面", "ChatGPT's consent interface is currently unavailable.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NightGroupTitle(icon: NightGlyph.interact, title: L("ChatGPT 应用授权", "ChatGPT Connector Consent"))
            VStack(alignment: .leading, spacing: 0) {
                NightFormRow(title: L("在岛上提醒待授权请求", "Alert on Pending Consent"), sub: detail) {
                    Toggle("", isOn: $enabled)
                        .labelsHidden()
                        .toggleStyle(NightMintToggleStyle())
                }
                if enabled && status.access == .permissionNeeded {
                    NightActionButton(title: L("打开辅助功能设置", "Open Accessibility Settings")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
            .nightPanel()
        }
    }
}
