import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case auto, zh, en
    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return L("跟随系统", "System")
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }

    var isEnglish: Bool {
        switch self {
        case .en: return true
        case .zh: return false
        case .auto:
            let pref = Locale.preferredLanguages.first?.lowercased() ?? "zh"
            return !pref.hasPrefix("zh")
        }
    }

    var code: String { isEnglish ? "en" : "zh" }
}

/// 轻量中英双语工具：随 Settings.shared.language 实时切换，零缺失 key。
@inline(__always)
func L(_ zh: String, _ en: String) -> String {
    Settings.shared.language.isEnglish ? en : zh
}

/// 将 MonitorHub 产出的中文窗口名在英文模式下自动转为自然英文（不改动 Monitor 模块本身）。
func localizeWindow(_ raw: String) -> String {
    guard Settings.shared.language.isEnglish else { return raw }
    return raw
        .replacingOccurrences(of: "每周 · Fable", with: "Weekly · Fable")
        .replacingOccurrences(of: "每周", with: "Weekly")
        .replacingOccurrences(of: "每月", with: "Monthly")
        .replacingOccurrences(of: "5 小时", with: "5h")
        .replacingOccurrences(of: "5小时", with: "5h")
        .replacingOccurrences(of: "30 天", with: "30d")
        .replacingOccurrences(of: "额度", with: "Quota")
}
