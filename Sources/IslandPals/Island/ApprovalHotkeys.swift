import AppKit
import Carbon.HIToolbox
import Combine

/// 岛上卡片的全局快捷键，鼠标在哪、哪个应用在前面都能按：
/// 批准卡片 ⌥⌘↩ 允许本次、⌥⌘− 拒绝；提问卡片 ⌥⌘1~4 选第几项、⌥⌘↩ 提交（没选就用第一项）、⌥⌘− 跳过。
///
/// 为什么带 ⌥：注册上以后这两个组合键在所有应用里都归卡片。⌘↩ 在聊天软件、邮件里是「发送」，
/// 你给别人发消息时会顺手把卡片允许掉；⌘− 是浏览器、Claude、编辑器的缩小。
/// ⌥⌘↩ 也有人用：VS Code 一家（Cursor、Windsurf、Antigravity……）的「全部替换」、Xcode 的「显示画布」。
/// 这些应用在最前面时不注册 ⌥⌘↩（按了照常是它们自己的功能），卡片上的 ⌥⌘↩ 变暗，要鼠标移到卡片上才能按。
/// ⌥⌘1~4 同理：VS Code 一家是切编辑器分栏、Xcode 是切检查器，它们在最前面时也不注册。
/// ⌥⌘− 只有系统「缩放」辅助功能打开快捷键后才用，拒绝按错了也不会出事，一直注册。
///
/// 用 Carbon 的 RegisterEventHotKey：只认这两个组合键，不监听别的按键，也不用辅助功能 / 输入监控权限。
/// 注意它不排他：别的应用注册了同一个组合键也照样注册得上，所以「注册上了」只说明我们这边在接。
///
/// 只在卡片显示时注册；卡片收起后再接住 graceAfterClose 秒（只吞掉、什么也不做），
/// 卡片已经在终端里处理掉、你又按晚了时，这一下不会落到前台的应用里。
/// 高风险的卡片不注册 ⌥⌘↩：要允许得用鼠标点。
///
/// 按下时只发通知（带卡片 id），由卡片自己决定怎么提交：拒绝时带上备注框里写的话，卡片刚出来的一小会儿不算数。
@MainActor
final class ApprovalHotkeys: ObservableObject {
    enum Action: UInt32 {
        case allow = 1      // ⌥⌘↩
        case deny = 2       // ⌥⌘−
        case option1 = 11   // ⌥⌘1 … ⌥⌘4：提问卡片上的第几项
        case option2 = 12
        case option3 = 13
        case option4 = 14

        static let options: [Action] = [.option1, .option2, .option3, .option4]
        /// 选项从 0 数；不是选项键时为 nil。
        var optionIndex: Int? { Self.options.firstIndex(of: self) }
    }

    static let shared = ApprovalHotkeys()

    /// 通知：userInfo 里 "id" 是卡片的请求 id，"action" 是 Action.rawValue。
    static let fired = Notification.Name("QuotaIslandApprovalHotkey")
    /// 'QIap'，分清是不是自己注册的热键。
    nonisolated static let signature: OSType = 0x5149_6170

    /// 现在真在接的键。卡片按它决定按钮上的快捷键标亮还是暗、要不要提示「鼠标移到卡片上」。
    @Published private(set) var live: Set<Action> = []

    /// 卡片收起后热键还留多久。按晚了的那一下被吞掉，不会落到前台应用。
    private static let graceAfterClose: TimeInterval = 1.5
    /// 组合键：⌥⌘ 加回车 / 减号键。改这里要一起改按钮上标的「⌥⌘↩」「⌥⌘−」。
    private static let modifiers = UInt32(cmdKey | optionKey)
    /// 自己也用 ⌥⌘↩、⌥⌘1~4 的应用（小写的 bundle id）：它们在最前面时不抢这些键。
    private static let allowConflictBundles: Set<String> = [
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92",   // Cursor
        "com.exafunction.windsurf",
        "com.google.antigravity", "com.antigravity.app",
        "com.apple.dt.xcode",
    ]

    /// 现在接快捷键的卡片。同一张卡可能挂上不止一次（视图重建），记次数，全挂下来才算走了。
    private var owner: (id: String, count: Int)?
    /// 最近一张卡要哪些键：⌥⌘↩（高风险的批准不要）、⌥⌘−（不支持跳过的提问不要）、几个选项键。卡片收起后的缓冲时间里沿用。
    private var allowWanted = false
    private var denyWanted = true
    private var optionsWanted = 0
    private var refs: [Action: (ref: EventHotKeyRef, keyCode: UInt32)] = [:]
    private var installed = false
    /// 按下还没松开的键：按住不放时系统可能连发，只认第一下；换到排队的下一张卡也不会被连发的那几下允许掉。
    private var held: Set<Action> = []
    private var releaseWork: DispatchWorkItem?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    private init() {}

    /// 卡片出现时调用。options：提问卡片当前这道题有几个选项（批准卡片是 0）。
    func attach(id: String, allowEnabled: Bool, denyEnabled: Bool = true, options: Int = 0) {
        if let o = owner, o.id == id {
            owner = (id, o.count + 1)
        } else {
            owner = (id, 1)
        }
        allowWanted = allowEnabled
        denyWanted = denyEnabled
        optionsWanted = min(max(options, 0), Action.options.count)
        releaseWork?.cancel()
        releaseWork = nil
        installIfNeeded()
        sync()
    }

    /// 提问卡片翻到下一题时调用：这道题的选项数可能不一样。
    func setOptions(_ count: Int, for id: String) {
        guard owner?.id == id else { return }
        let n = min(max(count, 0), Action.options.count)
        guard n != optionsWanted else { return }
        optionsWanted = n
        sync()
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
            self.sync()
        }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.graceAfterClose, execute: work)
    }

    fileprivate func handle(_ action: Action, pressed: Bool) {
        // 已经注销了还排在队里的事件不算，也不记「按着」：不然松开的事件收不到，下一次按会被当成连发吞掉。
        guard refs[action] != nil else { return }
        guard pressed else {
            held.remove(action)
            return
        }
        guard !held.contains(action) else { return }
        held.insert(action)
        guard let id = owner?.id else { return }   // 收起后的缓冲时间：只吞掉
        NotificationCenter.default.post(name: Self.fired, object: nil,
                                        userInfo: ["id": id, "action": action.rawValue])
    }

    /// 按现在的情况注册 / 注销：有卡片（或在收起后的缓冲时间里）才接；
    /// ⌥⌘↩、⌥⌘1~4 还要这张卡要、前台应用自己不用；⌥⌘− 注册在当前键盘布局里打出「-」的那个键上。
    /// 数字用的是键的位置（第一排 1~4 那几个键），法语键盘不按 Shift 也一样。
    private func sync() {
        let active = owner != nil || releaseWork != nil
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.lowercased() ?? ""
        let conflict = Self.allowConflictBundles.contains(front)
        let allowCode: UInt32? = (active && allowWanted && !conflict) ? UInt32(kVK_Return) : nil
        let denyCode: UInt32? = (active && denyWanted) ? Self.minusKeyCode() : nil
        setRegistered(.allow, keyCode: allowCode)
        setRegistered(.deny, keyCode: denyCode)
        let digitCodes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4]
        for (i, a) in Action.options.enumerated() {
            setRegistered(a, keyCode: (active && !conflict && i < optionsWanted) ? UInt32(digitCodes[i]) : nil)
        }
        let now = Set(refs.keys)
        if live != now { live = now }
    }

    private func setRegistered(_ action: Action, keyCode: UInt32?) {
        if let cur = refs[action], cur.keyCode == keyCode { return }
        if let cur = refs.removeValue(forKey: action) {
            UnregisterEventHotKey(cur.ref)
            held.remove(action)
        }
        guard let keyCode else { return }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, Self.modifiers,
                                         EventHotKeyID(signature: Self.signature, id: action.rawValue),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs[action] = (ref, keyCode)
        } else {
            NSLog("QuotaIsland: could not register approval hotkey %u (status %d)", action.rawValue, status)
        }
    }

    /// 当前键盘布局里，按住 ⌘ 时打出「-」的是哪个键。美式键盘是减号键（0x1B），德语、西班牙语键盘是另一个键，
    /// 法语 AZERTY 在 6 那个键上。按住 ⌘ 来算，和系统匹配快捷键的方式一样（「Dvorak - QWERTY ⌘」这类布局按住 ⌘ 会换成 QWERTY）。
    /// 找不到就返回 nil：拒绝键不注册，卡片退回「鼠标移到卡片上才能按」。小键盘的减号不算（笔记本上没有）。
    private static func minusKeyCode() -> UInt32? {
        func layoutData(_ src: TISInputSource) -> Data? {
            guard let p = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
            return Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
        }
        // 拼音这类输入法自己没有布局数据，退到它用的那个 ASCII 布局（比如 ABC）。
        let data = TISCopyCurrentKeyboardLayoutInputSource().flatMap { layoutData($0.takeRetainedValue()) }
            ?? TISCopyCurrentASCIICapableKeyboardLayoutInputSource().flatMap { layoutData($0.takeRetainedValue()) }
        guard let data else { return UInt32(kVK_ANSI_Minus) }
        let kbdType = UInt32(LMGetKbdType())
        let cmdState = UInt32((cmdKey >> 8) & 0xFF)
        let minus = UniChar(UInt8(ascii: "-"))
        return data.withUnsafeBytes { raw -> UInt32? in
            guard let base = raw.baseAddress else { return nil }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            func types(_ code: Int) -> Bool {
                var dead: UInt32 = 0
                var len = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let st = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), cmdState, kbdType,
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &len, &chars)
                return st == noErr && len == 1 && chars[0] == minus
            }
            if types(kVK_ANSI_Minus) { return UInt32(kVK_ANSI_Minus) }
            for code in 0..<128 where code != kVK_ANSI_KeypadMinus && types(code) { return UInt32(code) }
            return nil
        }
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let status = InstallEventHandler(GetApplicationEventTarget(), approvalHotKeyHandler,
                                         types.count, &types, nil, nil)
        if status != noErr {
            NSLog("QuotaIsland: could not install approval hotkey handler (status %d)", status)
        }
        // 换了前台应用（进出 VS Code、Xcode）、换了键盘布局：重新算要注册哪些键。
        let wc = NSWorkspace.shared.notificationCenter
        observers.append((wc, wc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncIfActive() }
        }))
        let dc = DistributedNotificationCenter.default()
        observers.append((dc, dc.addObserver(forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                                             object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncIfActive() }
        }))
    }

    private func syncIfActive() {
        guard owner != nil || releaseWork != nil else { return }
        sync()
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
