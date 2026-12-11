import AppKit
import ApplicationServices
import Combine

struct WorkConsentNotice: Equatable {
    let connector: String
    let tool: String?
}

enum WorkConsentMatch {
    // Limit the strings retained by the island to connector and tool names.
    private static let name = #"([\p{L}\p{N}][\p{L}\p{N} ._+/-]{0,63}?)"#
    private static let headings = [
        try! NSRegularExpression(pattern: #"^允许\s*ChatGPT\s*使用\s*"# + name + #"\s*吗[？?]$"#),
        try! NSRegularExpression(pattern: #"^允許\s*ChatGPT\s*使用\s*"# + name + #"\s*嗎[？?]$"#),
        try! NSRegularExpression(pattern: #"^Allow ChatGPT to use "# + name + #"\?$"#, options: [.caseInsensitive])
    ]
    private static let tools = [
        try! NSRegularExpression(pattern: #"^ChatGPT\s*将调用\s*"# + name + #"\s*的\s*"# + name + #"\s*工具[。.]?$"#),
        try! NSRegularExpression(pattern: #"^ChatGPT\s*將(?:呼叫|調用)\s*"# + name + #"\s*的\s*"# + name + #"\s*工具[。.]?$"#),
        try! NSRegularExpression(pattern: #"^ChatGPT will (?:call|use) "# + name + #"['’]s "# + name + #" tool\.?$"#, options: [.caseInsensitive])
    ]

    enum Button { case allow, deny, other }

    static func button(_ raw: String) -> Button {
        let value = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(whereSeparator: \.isWhitespace)
        let label = parts.filter { !["esc", "escape", "return", "enter", "↵", "⏎", "⎋", "(esc)", "(↵)"].contains(String($0)) }.joined(separator: " ")
        switch label {
        case "允许一次", "允許一次", "allow once", "allow", "允许", "允許": return .allow
        case "拒绝", "拒絕", "deny", "decline": return .deny
        default: return .other
        }
    }

    private static func groups(_ input: String, using patterns: [NSRegularExpression]) -> [String]? {
        guard input.utf16.count <= 220 else { return nil }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines) as NSString
        for pattern in patterns {
            guard let match = pattern.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)) else { continue }
            return (1..<match.numberOfRanges).map { text.substring(with: match.range(at: $0)) }
        }
        return nil
    }

    static func notice(labels: [String], buttons: [String]) -> WorkConsentNotice? {
        let roles = buttons.map(button)
        guard roles.contains(.allow), roles.contains(.deny),
              let connector = labels.compactMap({ groups($0, using: headings)?.first }).first else { return nil }
        for label in labels {
            if let parts = groups(label, using: tools),
               parts[0].caseInsensitiveCompare(connector) == .orderedSame {
                return WorkConsentNotice(connector: connector, tool: parts[1])
            }
        }
        // Some client versions expose only the heading and action buttons to AX.
        return WorkConsentNotice(connector: connector, tool: nil)
    }
}

enum WorkConsentAccess: Equatable {
    case disabled, permissionNeeded, waitingForClient, observing, unavailable
}

final class WorkConsentStatus: ObservableObject {
    static let shared = WorkConsentStatus()
    static let enabledKey = "workConnectorConsentAlerts"
    @Published fileprivate(set) var access: WorkConsentAccess = .waitingForClient
}

/// Read-only observer of ChatGPT's own controls. The host owns all consent decisions.
final class WorkConsentWatcher {
    var onChange: ((WorkConsentNotice?) -> Void)?
    private let queue = DispatchQueue(label: "islandpals.work-consent", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var pid: pid_t?
    private var pending: WorkConsentNotice?
    private var lastAccess: WorkConsentAccess?
    private var stack: [AXUIElement] = []
    private var lastCycle = Date.distantPast
    private var sawContent = false
    private var hadReadError = false

    func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.poll() }
        self.timer = timer
        timer.resume()
    }

    deinit { timer?.cancel() }

    private func access(_ value: WorkConsentAccess) {
        guard value != lastAccess else { return }
        lastAccess = value
        DispatchQueue.main.async { WorkConsentStatus.shared.access = value }
    }

    private func publish(_ value: WorkConsentNotice?) {
        guard pending != value else { return }
        pending = value
        DispatchQueue.main.async { [weak self] in self?.onChange?(value) }
    }

    private func reset(_ status: WorkConsentAccess) {
        pid = nil
        stack.removeAll()
        lastCycle = .distantPast
        publish(nil)
        access(status)
    }

    private func poll() {
        guard UserDefaults.standard.object(forKey: WorkConsentStatus.enabledKey) as? Bool ?? true else {
            reset(.disabled); return
        }
        guard AXIsProcessTrusted() else { reset(.permissionNeeded); return }
        guard let current = CodexWorkWatcher.desktopPID() else { reset(.waitingForClient); return }
        if current != pid {
            reset(.waitingForClient)
            pid = current
        }
        let now = Date()
        if stack.isEmpty {
            guard now.timeIntervalSince(lastCycle) >= (pending == nil ? 2 : 1) else { return }
            lastCycle = now
            let app = AXUIElementCreateApplication(current)
            AXUIElementSetMessagingTimeout(app, 0.12)
            guard let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] else {
                access(.unavailable)
                return
            }
            sawContent = false
            hadReadError = false
            stack = windows.filter { value($0, kAXMinimizedAttribute) as? Bool != true }
            if stack.isEmpty { publish(nil); access(.waitingForClient); return }
        }
        // Scan slices on a background queue. Resume from the same node in a large
        // thread. No text fields, conversation values, screenshots or key events.
        let deadline = ProcessInfo.processInfo.systemUptime + 0.30
        var visited = 0
        while let element = stack.popLast() {
            guard let role = value(element, kAXRoleAttribute) as? String else {
                hadReadError = true
                break
            }
            if role == "AXWebArea" || role == kAXSheetRole { sawContent = true }
            if role == kAXButtonRole {
                if WorkConsentMatch.button(label(element, role: role)) == .allow,
                   let notice = card(around: element) {
                    publish(notice)
                    access(.observing)
                    stack.removeAll()
                    return
                }
            } else if !Self.leafRoles.contains(role) {
                if let kids = value(element, kAXChildrenAttribute) as? [AXUIElement] {
                    // Most recent content and floating panels are commonly at the end.
                    stack.append(contentsOf: kids)
                }
            }
            visited += 1
            if visited >= 280 || ProcessInfo.processInfo.systemUptime >= deadline { break }
        }
        if stack.isEmpty {
            if !hadReadError { publish(nil) }
            access(sawContent ? .observing : .unavailable)
        }
    }

    private static let leafRoles: Set<String> = [kAXStaticTextRole, kAXTextFieldRole,
                                                 kAXTextAreaRole, kAXImageRole, kAXLinkRoleName, kAXMenuBarRole]
    private static let kAXHeadingRoleName = "AXHeading"
    private static let kAXLinkRoleName = "AXLink"

    private func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }

    private func label(_ element: AXUIElement, role: String) -> String {
        var names = [kAXTitleAttribute, kAXDescriptionAttribute]
        if role == kAXStaticTextRole || role == Self.kAXHeadingRoleName { names.append(kAXValueAttribute) }
        for name in names {
            if let text = value(element, name) as? String, !text.isEmpty, text.utf16.count <= 220 { return text }
        }
        return ""
    }

    private func actionable(_ button: AXUIElement) -> Bool {
        if let enabled = value(button, kAXEnabledAttribute) as? Bool { return enabled }
        var actions: CFArray?
        return AXUIElementCopyActionNames(button, &actions) == .success
            && (actions as? [String])?.contains(kAXPressAction) == true
    }

    private func card(around allow: AXUIElement) -> WorkConsentNotice? {
        // Pair controls only within a compact local card. Never combine a quoted
        // heading in chat history with unrelated buttons elsewhere in the window.
        var element = allow
        for _ in 0..<6 {
            guard let parent = value(element, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            element = parent as! AXUIElement
            guard let role = value(element, kAXRoleAttribute) as? String,
                  ![kAXScrollAreaRole, kAXApplicationRole, "AXList"].contains(role) else { return nil }
            // A detached Work panel can expose the entire small dialog directly
            // under its AXWebArea or AXWindow. Require the matching tool subtitle
            // as well when accepting a root, and never walk beyond that boundary.
            let root = role == "AXWebArea" || role == kAXWindowRole
            let budget = root ? 32 : 48
            var nodes = [element]
            var labels: [String] = []
            var buttons: [String] = []
            var seen = 0
            while seen < budget, let node = nodes.popLast() {
                seen += 1
                guard let role = value(node, kAXRoleAttribute) as? String else { continue }
                if role == kAXButtonRole {
                    if actionable(node) { buttons.append(label(node, role: role)) }
                } else if role == kAXStaticTextRole || role == Self.kAXHeadingRoleName || role == kAXSheetRole {
                    labels.append(label(node, role: role))
                }
                if !Self.leafRoles.contains(role), role != kAXButtonRole,
                   let children = value(node, kAXChildrenAttribute) as? [AXUIElement] {
                    nodes.append(contentsOf: children)
                }
            }
            guard nodes.isEmpty else { return nil }
            if let notice = WorkConsentMatch.notice(labels: labels, buttons: buttons), !root || notice.tool != nil {
                return notice
            }
            if root { return nil }
        }
        return nil
    }
}
