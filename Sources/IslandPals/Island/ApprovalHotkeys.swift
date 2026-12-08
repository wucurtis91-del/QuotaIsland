import AppKit
import Carbon.HIToolbox

/// 批准卡片的全局快捷键：卡片在岛上时 ⌥⌘↩ 允许本次、⌥⌘− 拒绝，鼠标在哪、哪个应用在前面都能按。
///
/// 为什么带 ⌥：注册上以后这两个组合键在所有应用里都归卡片。⌘↩ 在聊天软件、邮件里是「发送」，
/// 你给别人发消息时会顺手把卡片允许掉；⌘− 是浏览器、Claude、编辑器的缩小。常用应用基本不用 ⌥⌘↩ / ⌥⌘−
/// （已知的只有 Xcode 的「显示画布」⌥⌘↩，和系统「缩放」辅助功能打开快捷键后的 ⌥⌘−）。
///
/// 用 Carbon 的 RegisterEventHotKey：只认这两个组合键，不监听别的按键，也不用辅助功能 / 输入监控权限。
/// 只在卡片显示时注册；卡片收起后再接住 graceAfterClose 秒（只吞掉、什么也不做），
/// 卡片已经在终端里处理掉、你又按晚了时，这一下不会落到前台的应用里。
/// 高风险的卡片不注册 ⌥⌘↩：要允许得用鼠标点。
///
/// 按下时只发通知（带卡片 id），由卡片自己决定怎么提交：拒绝时带上备注框里写的话，卡片刚出来的一瞬间不算数。
@MainActor
final class ApprovalHotkeys {
    enum Action: UInt32 {
        case allow = 1
        case deny = 2
    }

    static let shared = ApprovalHotkeys()

    /// 通知：userInfo 里 "id" 是卡片的请求 id，"action" 是 Action.rawValue。
    static let fired = Notification.Name("QuotaIslandApprovalHotkey")
    /// 'QIap'，分清是不是自己注册的热键。
    nonisolated static let signature: OSType = 0x5149_6170

    /// 现在接快捷键的卡片。同一张卡可能挂上不止一次（视图重建），记次数，全挂下来才算走了。
    private var owner: (id: String, count: Int)?
    private var refs: [Action: EventHotKeyRef] = [:]
    /// 卡片收起后热键还留多久。按晚了的那一下被吞掉，不会落到前台应用。
    private static let graceAfterClose: TimeInterval = 1.5
    private var releaseWork: DispatchWorkItem?
    /// 组合键：⌥⌘ 加回车 / 减号键。改这里要一起改按钮上标的「⌥⌘↩」「⌥⌘−」。
    private static let modifiers = UInt32(cmdKey | optionKey)
    private var handlerInstalled = false
    /// 按下还没松开的键：按住不放时系统可能连发，只认第一下；换到排队的下一张卡也不会被连发的那几下允许掉。
    private var held: Set<Action> = []

    private init() {}

    /// 卡片出现时调用。返回 false 表示拒绝键没注册上（被别的应用占了），卡片就退回「鼠标移上来才能按」。
    @discardableResult
    func attach(id: String, allowEnabled: Bool) -> Bool {
        if let o = owner, o.id == id {
            owner = (id, o.count + 1)
        } else {
            owner = (id, 1)
        }
        releaseWork?.cancel()
        releaseWork = nil
        installHandlerIfNeeded()
        setRegistered(.allow, allowEnabled)
        setRegistered(.deny, true)
        return refs[.deny] != nil
    }

    /// 卡片收起时调用。注销推迟 graceAfterClose 秒：下一张排队的卡紧接着挂上来时热键不断开，
    /// 按住的键松开时也收得到；没有新卡的话，这段时间里按的 ⌥⌘↩ / ⌥⌘− 只被吞掉。
    func detach(id: String) {
        guard let o = owner, o.id == id else { return }
        if o.count > 1 {
            owner = (id, o.count - 1)
            return
        }
        owner = nil
        releaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.owner == nil else { return }
            self.releaseWork = nil
            self.setRegistered(.allow, false)
            self.setRegistered(.deny, false)
            self.held.removeAll()
        }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.graceAfterClose, execute: work)
    }

    fileprivate func handle(_ action: Action, pressed: Bool) {
        guard pressed else {
            held.remove(action)
            return
        }
        guard !held.contains(action) else { return }
        held.insert(action)
        guard let id = owner?.id, refs[action] != nil else { return }
        NotificationCenter.default.post(name: Self.fired, object: nil,
                                        userInfo: ["id": id, "action": action.rawValue])
    }

    private func setRegistered(_ action: Action, _ on: Bool) {
        if on {
            guard refs[action] == nil else { return }
            let keyCode: Int
            switch action {
            case .allow: keyCode = kVK_Return
            case .deny: keyCode = kVK_ANSI_Minus
            }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(keyCode), Self.modifiers,
                                             EventHotKeyID(signature: Self.signature, id: action.rawValue),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[action] = ref
                NSLog("QuotaIsland: approval hotkey %u registered", action.rawValue)
            } else {
                NSLog("QuotaIsland: could not register approval hotkey %u (status %d)", action.rawValue, status)
            }
        } else if let ref = refs.removeValue(forKey: action) {
            UnregisterEventHotKey(ref)
            held.remove(action)
            NSLog("QuotaIsland: approval hotkey %u unregistered", action.rawValue)
        }
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let status = InstallEventHandler(GetApplicationEventTarget(), approvalHotKeyHandler,
                                         types.count, &types, nil, nil)
        if status == noErr {
            handlerInstalled = true
        } else {
            NSLog("QuotaIsland: could not install approval hotkey handler (status %d)", status)
        }
    }
}

/// Carbon 的回调在主线程上来。只认自己的签名，别的热键原样往下传。
private func approvalHotKeyHandler(_ next: EventHandlerCallRef?, _ event: EventRef?,
                                   _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hk = EventHotKeyID()
    let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
    guard err == noErr, hk.signature == ApprovalHotkeys.signature,
          let action = ApprovalHotkeys.Action(rawValue: hk.id) else { return OSStatus(eventNotHandledErr) }
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    DispatchQueue.main.async {
        MainActor.assumeIsolated { ApprovalHotkeys.shared.handle(action, pressed: pressed) }
    }
    return noErr
}
