import Foundation

// 应用内的钩子安装器：把 QuotaIsland 的钩子写进 Claude Code / Codex / Antigravity 的配置文件。
// 和 scripts/install_hooks.py 写出来的文件逐字节一致，两边可以互换着用（Tools/hook-check 会对比）：
//   · 写之前把原文件备份成 <文件名>.bak-islandpals-年月日时分秒（同一秒内重名就加 -2、-3）；
//   · 只增删命令里带 islandpals-hook 的条目，别人的条目、键的顺序、数字写法都原样保留；
//   · 先写临时文件再改名（原子写入），保留原文件权限；配置文件是符号链接时一路跟到最后真正的文件再写，链接本身不动
//     （链接指向的文件还不存在就新建它；它所在的文件夹不存在、或者链接绕圈，就一个字都不写）；
//   · 事件里原来有我们的组时，新组放回原来的位置，别人的组位置不变（Codex 按位置记信任）；
//   · 文件不是合法 JSON、hooks 不是对象、或者要写的事件不是数组时，一个字都不改；
//   · 已经是最新的就不写，也不留备份。
// 这个文件只依赖 Foundation（检查脚本单独编译它），界面文字在 HookSetupModel.swift。

// MARK: - 保留键顺序的 JSON

struct HookJSONMember: Equatable {
    var key: String
    var value: HookJSON

    init(_ key: String, _ value: HookJSON) {
        self.key = key
        self.value = value
    }
}

/// 读进来再写回去时，别人的键顺序和数字原文都不变（数字按原文保存）。
indirect enum HookJSON: Equatable {
    case object([HookJSONMember])
    case array([HookJSON])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    subscript(key: String) -> HookJSON? {
        guard case .object(let members) = self else { return nil }
        return members.value(for: key)
    }

    var arrayValue: [HookJSON]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var isObject: Bool {
        if case .object = self { return true }
        return false
    }

    /// 比较用的规范写法：键排序、紧凑、整数值的小数（5.0）当成整数（5）。
    var canonical: String {
        switch self {
        case .object(let m):
            let parts = m.sorted { $0.key < $1.key }.map { HookJSONWriter.quote($0.key) + ":" + $0.value.canonical }
            return "{" + parts.joined(separator: ",") + "}"
        case .array(let a):
            return "[" + a.map(\.canonical).joined(separator: ",") + "]"
        case .string(let s):
            return HookJSONWriter.quote(s)
        case .number(let raw):
            if let d = Double(raw), d.isFinite, d == d.rounded(), abs(d) < 9_007_199_254_740_992 {
                return String(Int64(d))
            }
            return raw
        case .bool(let b):
            return b ? "true" : "false"
        case .null:
            return "null"
        }
    }
}

extension Array where Element == HookJSONMember {
    func value(for key: String) -> HookJSON? {
        first(where: { $0.key == key })?.value
    }

    /// 已有的键原位替换，没有的加在最后（和 Python dict 赋值一样）。
    mutating func set(_ key: String, _ value: HookJSON) {
        if let i = firstIndex(where: { $0.key == key }) {
            self[i].value = value
        } else {
            append(HookJSONMember(key, value))
        }
    }

    @discardableResult
    mutating func remove(_ key: String) -> Bool {
        guard let i = firstIndex(where: { $0.key == key }) else { return false }
        self.remove(at: i)
        return true
    }
}

/// 严格的 JSON 读取：和 Python json.loads 一样拒绝控制字符、尾逗号、注释；重复的键保留最后一个值、位置在第一次出现处。
enum HookJSONParser {
    static func parse(_ data: Data) -> HookJSON? {
        // 不是合法 UTF-8 时 Python 的 read_text 也会失败
        guard String(data: data, encoding: .utf8) != nil else { return nil }
        var reader = Reader(bytes: [UInt8](data))
        return try? reader.document()
    }

    static func parse(_ text: String) -> HookJSON? {
        parse(Data(text.utf8))
    }

    private struct Failure: Error {}

    private struct Reader {
        let bytes: [UInt8]
        var i = 0
        var depth = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func document() throws -> HookJSON {
            skipSpace()
            let v = try value()
            skipSpace()
            guard i == bytes.count else { throw Failure() }
            return v
        }

        mutating func skipSpace() {
            while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D { i += 1 }
        }

        func peek() throws -> UInt8 {
            guard i < bytes.count else { throw Failure() }
            return bytes[i]
        }

        mutating func expect(_ c: UInt8) throws {
            guard try peek() == c else { throw Failure() }
            i += 1
        }

        mutating func value() throws -> HookJSON {
            switch try peek() {
            case UInt8(ascii: "{"): return try object()
            case UInt8(ascii: "["): return try array()
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .number(try number())
            default: throw Failure()
            }
        }

        mutating func literal(_ word: String) throws {
            for c in word.utf8 { try expect(c) }
        }

        mutating func object() throws -> HookJSON {
            depth += 1
            guard depth <= 512 else { throw Failure() }
            defer { depth -= 1 }
            i += 1
            var members: [HookJSONMember] = []
            skipSpace()
            if try peek() == UInt8(ascii: "}") { i += 1; return .object(members) }
            while true {
                skipSpace()
                guard try peek() == UInt8(ascii: "\"") else { throw Failure() }
                let key = try string()
                skipSpace()
                try expect(UInt8(ascii: ":"))
                skipSpace()
                members.set(key, try value())
                skipSpace()
                let c = try peek()
                i += 1
                if c == UInt8(ascii: "}") { return .object(members) }
                guard c == UInt8(ascii: ",") else { throw Failure() }
            }
        }

        mutating func array() throws -> HookJSON {
            depth += 1
            guard depth <= 512 else { throw Failure() }
            defer { depth -= 1 }
            i += 1
            var items: [HookJSON] = []
            skipSpace()
            if try peek() == UInt8(ascii: "]") { i += 1; return .array(items) }
            while true {
                skipSpace()
                items.append(try value())
                skipSpace()
                let c = try peek()
                i += 1
                if c == UInt8(ascii: "]") { return .array(items) }
                guard c == UInt8(ascii: ",") else { throw Failure() }
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count else { throw Failure() }
            var v: UInt32 = 0
            for _ in 0..<4 {
                let c = bytes[i]
                let d: UInt32
                switch c {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): d = UInt32(c - UInt8(ascii: "0"))
                case UInt8(ascii: "a")...UInt8(ascii: "f"): d = UInt32(c - UInt8(ascii: "a") + 10)
                case UInt8(ascii: "A")...UInt8(ascii: "F"): d = UInt32(c - UInt8(ascii: "A") + 10)
                default: throw Failure()
                }
                v = v * 16 + d
                i += 1
            }
            return v
        }

        mutating func string() throws -> String {
            i += 1
            var out: [UInt8] = []
            while true {
                let c = try peek()
                if c == UInt8(ascii: "\"") { i += 1; break }
                if c < 0x20 { throw Failure() }
                if c != UInt8(ascii: "\\") { out.append(c); i += 1; continue }
                i += 1
                let e = try peek()
                i += 1
                switch e {
                case UInt8(ascii: "\""): out.append(0x22)
                case UInt8(ascii: "\\"): out.append(0x5C)
                case UInt8(ascii: "/"): out.append(0x2F)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    var code = try hex4()
                    if (0xD800...0xDBFF).contains(code) {
                        // 高位代理后面必须跟低位代理
                        guard i + 6 <= bytes.count, bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") else { throw Failure() }
                        i += 2
                        let low = try hex4()
                        guard (0xDC00...0xDFFF).contains(low) else { throw Failure() }
                        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                    } else if (0xDC00...0xDFFF).contains(code) {
                        throw Failure()
                    }
                    guard let scalar = Unicode.Scalar(code) else { throw Failure() }
                    out.append(contentsOf: Array(String(Character(scalar)).utf8))
                default:
                    throw Failure()
                }
            }
            return String(decoding: out, as: UTF8.self)
        }

        mutating func number() throws -> String {
            let start = i
            func isDigit(_ c: UInt8) -> Bool { c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") }
            if bytes[i] == UInt8(ascii: "-") { i += 1 }
            guard i < bytes.count, isDigit(bytes[i]) else { throw Failure() }
            if bytes[i] == UInt8(ascii: "0") {
                i += 1
            } else {
                while i < bytes.count, isDigit(bytes[i]) { i += 1 }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
                i += 1
                guard i < bytes.count, isDigit(bytes[i]) else { throw Failure() }
                while i < bytes.count, isDigit(bytes[i]) { i += 1 }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
                i += 1
                if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
                guard i < bytes.count, isDigit(bytes[i]) else { throw Failure() }
                while i < bytes.count, isDigit(bytes[i]) { i += 1 }
            }
            return String(decoding: bytes[start..<i], as: UTF8.self)
        }
    }
}

/// 写出和 Python `json.dumps(data, ensure_ascii=False, indent=2)` 完全一样的文本。
enum HookJSONWriter {
    static func pythonStyle(_ value: HookJSON) -> String {
        var out = ""
        write(value, level: 0, into: &out)
        return out
    }

    private static func write(_ value: HookJSON, level: Int, into out: inout String) {
        switch value {
        case .object(let members):
            if members.isEmpty { out += "{}"; return }
            out += "{\n"
            for (n, m) in members.enumerated() {
                out += String(repeating: "  ", count: level + 1)
                out += quote(m.key)
                out += ": "
                write(m.value, level: level + 1, into: &out)
                out += n < members.count - 1 ? ",\n" : "\n"
            }
            out += String(repeating: "  ", count: level) + "}"
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "[\n"
            for (n, item) in items.enumerated() {
                out += String(repeating: "  ", count: level + 1)
                write(item, level: level + 1, into: &out)
                out += n < items.count - 1 ? ",\n" : "\n"
            }
            out += String(repeating: "  ", count: level) + "]"
        case .string(let s):
            out += quote(s)
        case .number(let raw):
            out += raw
        case .bool(let b):
            out += b ? "true" : "false"
        case .null:
            out += "null"
        }
    }

    /// 只转义引号、反斜杠和控制字符（ensure_ascii=False），中文原样写。
    static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 {
                    out += String(format: "\\u%04x", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }
}

// MARK: - 命令行引号

enum HookShell {
    /// 和 Python `shlex.quote` 一样：只有需要时才加单引号。
    static func quote(_ s: String) -> String {
        if s.isEmpty { return "''" }
        let safe = s.unicodeScalars.allSatisfy { u in
            switch u {
            case "a"..."z", "A"..."Z", "0"..."9", "_", "@", "%", "+", "=", ":", ",", ".", "/", "-": return true
            default: return false
            }
        }
        if safe { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    /// 取命令行的第一个词（去掉引号和转义），用来看钩子指向哪个程序。
    static func firstWord(_ command: String) -> String {
        var out = ""
        var started = false
        var it = command.unicodeScalars.makeIterator()
        while let c = it.next() {
            switch c {
            case " ", "\t", "\n":
                if started { return out }
            case "'":
                started = true
                while let d = it.next(), d != "'" { out.unicodeScalars.append(d) }
            case "\"":
                started = true
                while let d = it.next(), d != "\"" {
                    if d == "\\", let e = it.next() {
                        // 双引号里反斜杠只对 " \ $ ` 和换行有特殊意义
                        if e == "\n" { continue }
                        if e != "\"" && e != "\\" && e != "$" && e != "`" { out.unicodeScalars.append(d) }
                        out.unicodeScalars.append(e)
                    } else {
                        out.unicodeScalars.append(d)
                    }
                }
            case "\\":
                started = true
                if let e = it.next(), e != "\n" { out.unicodeScalars.append(e) }
            default:
                started = true
                out.unicodeScalars.append(c)
            }
        }
        return out
    }
}

// MARK: - 要写的内容（和 scripts/install_hooks.py 保持一致）

enum HookAgent: String, CaseIterable, Hashable {
    case claude, codex, antigravity
}

enum HookSpec {
    /// 命令里带这个就是我们的条目。
    static let marker = "islandpals-hook"
    static let antigravityGroupName = "island-pals"

    static let claudeEvents = ["UserPromptSubmit", "PreToolUse", "PermissionRequest", "Notification", "Elicitation",
                               "Stop", "StopFailure", "SubagentStart", "SubagentStop", "PreCompact", "SessionEnd",
                               "TaskCompleted", "Interrupt"]
    static let codexEvents = ["UserPromptSubmit", "PreToolUse", "PermissionRequest", "PreCompact", "SubagentStop", "Stop"]

    static func events(for agent: HookAgent) -> [String] {
        switch agent {
        case .claude: return claudeEvents
        case .codex: return codexEvents
        case .antigravity: return []
        }
    }

    static func command(bin: String, _ args: [String], interactive: Bool = false) -> String {
        let words = ([bin] + args).map(HookShell.quote) + (interactive ? ["--interactive"] : [])
        return words.joined(separator: " ")
    }

    static func hook(_ command: String, timeout: Int) -> HookJSON {
        .object([
            HookJSONMember("type", .string("command")),
            HookJSONMember("command", .string(command)),
            HookJSONMember("timeout", .number(String(timeout))),
        ])
    }

    private static func group(matcher: String?, _ hooks: [HookJSON]) -> HookJSON {
        var m: [HookJSONMember] = []
        if let matcher { m.append(HookJSONMember("matcher", .string(matcher))) }
        m.append(HookJSONMember("hooks", .array(hooks)))
        return .object(m)
    }

    /// Claude Code / Codex 某个事件下我们的几组。
    static func groups(for agent: HookAgent, event: String, bin: String) -> [HookJSON] {
        switch agent {
        case .claude:
            if event == "PreToolUse" {
                // AskUserQuestion 要等你在岛上回答，给 300 秒；其余工具 5 秒快速返回
                return [
                    group(matcher: "AskUserQuestion", [hook(command(bin: bin, ["claude"], interactive: true), timeout: 300)]),
                    group(matcher: "", [hook(command(bin: bin, ["claude"]), timeout: 5)]),
                ]
            }
            if event == "PermissionRequest" || event == "Elicitation" {
                return [group(matcher: "", [hook(command(bin: bin, ["claude"], interactive: true), timeout: 300)])]
            }
            return [group(matcher: "", [hook(command(bin: bin, ["claude"]), timeout: 5)])]
        case .codex:
            if event == "PermissionRequest" {
                return [group(matcher: nil, [hook(command(bin: bin, ["codex"], interactive: true), timeout: 300)])]
            }
            if event == "PreToolUse" {
                // Plan 模式的提问（request_user_input）要等你在岛上回答，给 300 秒；其余工具 5 秒快速返回。
                // 新的一组放在后面：原来那组的位置不变，Codex 按位置记的信任还认。
                return [
                    group(matcher: nil, [hook(command(bin: bin, ["codex"]), timeout: 5)]),
                    group(matcher: "request_user_input", [hook(command(bin: bin, ["codex"], interactive: true), timeout: 300)]),
                    // Desktop 用独立名字。只追加，保留已信任的 Plan 和普通钩子的内容和位置。
                    group(matcher: "request_user_input_async", [hook(command(bin: bin, ["codex"], interactive: true), timeout: 300)]),
                ]
            }
            return [group(matcher: nil, [hook(command(bin: bin, ["codex"]), timeout: 5)])]
        case .antigravity:
            return []
        }
    }

    /// Antigravity 配置里我们那一整组。
    static func antigravityGroup(bin: String) -> HookJSON {
        .object([
            HookJSONMember("PreInvocation", .array([hook(command(bin: bin, ["antigravity", "PreInvocation"]), timeout: 5)])),
            HookJSONMember("Stop", .array([hook(command(bin: bin, ["antigravity", "Stop"]), timeout: 5)])),
            HookJSONMember("PreToolUse", .array([
                // 所有工具都可播动作。仅提问（ask_question）等你在岛上回答，命令（run_command）只在 Antigravity 按自己的设置本来就要问你时才等，
                // Turbo、急切自动执行下只是通知，立刻返回、什么都不打印（见 islandpals-hook 的 agyCommandWaits）。
                group(matcher: ".*",
                      [hook(command(bin: bin, ["antigravity", "PreToolUse"], interactive: true), timeout: 300)]),
            ])),
        ])
    }
}

// MARK: - 纯 JSON 变换（不碰文件）

enum HookConfigProblem: Equatable {
    case unreadable                 // 读不出来（权限等）
    case notJSON                    // 不是合法 JSON
    case notAnObject                // 最外层不是对象
    case hooksNotObject             // hooks 不是对象
    case eventNotArray(String)      // hooks.<事件> 不是数组
    case brokenLink                 // 是符号链接，但指向的文件所在的文件夹不存在，或者链接绕圈了
}

enum HookInstallState: Equatable {
    case toolMissing                // 这个软件的配置文件夹不存在
    case notInstalled
    case current
    case outdated                   // 有我们的条目，但和现在要写的不一样（App 挪了位置、规格改了、少了事件…）
    case invalidConfig(HookConfigProblem)
}

enum HookTransform {
    struct Output {
        var json: HookJSON
        var changed: Bool
    }

    static func isOurs(_ hook: HookJSON) -> Bool {
        hook["command"]?.stringValue?.contains(HookSpec.marker) ?? false
    }

    /// 装：先去掉我们旧的条目，再加上现在的。root 为 nil 表示文件还不存在。
    static func install(_ agent: HookAgent, into root: HookJSON?, bin: String) throws -> HookJSON {
        try apply(agent, root ?? .object([]), bin: bin, remove: false).json
    }

    /// 卸：只去掉我们的条目，changed=false 表示本来就没有。
    static func uninstall(_ agent: HookAgent, from root: HookJSON) throws -> Output {
        try apply(agent, root, bin: "", remove: true)
    }

    static func apply(_ agent: HookAgent, _ root: HookJSON, bin: String, remove: Bool) throws -> Output {
        guard case .object(var top) = root else { throw HookConfigProblem.notAnObject }
        if agent == .antigravity {
            if remove {
                let had = top.remove(HookSpec.antigravityGroupName)
                return Output(json: .object(top), changed: had)
            }
            top.set(HookSpec.antigravityGroupName, HookSpec.antigravityGroup(bin: bin))
            return Output(json: .object(top), changed: true)
        }

        let hadHooks = top.value(for: "hooks") != nil
        var hooks: [HookJSONMember]
        switch top.value(for: "hooks") {
        case nil: hooks = []
        case .object(let m)?: hooks = m
        default: throw HookConfigProblem.hooksNotObject
        }
        let events = HookSpec.events(for: agent)
        if !remove {
            for ev in events {
                if let v = hooks.value(for: ev), v.arrayValue == nil { throw HookConfigProblem.eventNotArray(ev) }
            }
        }

        var removedAny = false
        var keys = hooks.map(\.key)
        if !remove { keys += events.filter { hooks.value(for: $0) == nil } }
        for ev in keys {
            let existing = hooks.value(for: ev)
            var groups: [HookJSON] = []
            var removedHere = false
            var slots: [Int] = []
            if let existing {
                // 不是数组的别人的事件，原样不动
                guard case .array(let arr) = existing else { continue }
                (groups, removedHere, slots) = strip(arr)
            }
            if !remove && events.contains(ev) {
                // 新的组一个个放回我们原来那些组的位置，多出来的加在最后：别人的组位置都不变（Codex 按位置记信任）。
                // 原来一组、现在两组（Codex 的 PreToolUse）时，第二组加在最后，不把后面别人的组往后挤。
                groups = place(HookSpec.groups(for: agent, event: ev, bin: bin), into: groups, slots: slots)
            }
            removedAny = removedAny || removedHere
            if !groups.isEmpty {
                hooks.set(ev, .array(groups))
            } else if removedHere {
                hooks.remove(ev)       // 只因为去掉了我们的才变空，才删这个事件
            }
        }
        if !hooks.isEmpty {
            top.set("hooks", .object(hooks))
        } else if hadHooks && removedAny {
            top.remove("hooks")
        }
        return Output(json: .object(top), changed: !remove || removedAny)
    }

    /// 从一个事件的组列表里去掉我们的钩子；只剩我们的组整个去掉，别人的组和看不懂的东西原样保留。
    /// 和别人的钩子混在一组时只去掉我们那条，组留在原位。
    /// slots：每个整组去掉的（全是我们的）组在剩下的列表里该插回的位置（从小到大），新组按顺序插回这些位置。
    static func strip(_ groups: [HookJSON]) -> (groups: [HookJSON], removed: Bool, slots: [Int]) {
        var out: [HookJSON] = []
        var removed = false
        var slots: [Int] = []
        for g in groups {
            if case .object(var obj) = g, let hooks = obj.value(for: "hooks")?.arrayValue {
                let rest = hooks.filter { !isOurs($0) }
                if rest.count != hooks.count {
                    removed = true
                    if !rest.isEmpty {
                        obj.set("hooks", .array(rest))
                        out.append(.object(obj))
                    } else {
                        slots.append(out.count)
                    }
                    continue
                }
            }
            out.append(g)
        }
        return (out, removed, slots)
    }

    /// 把新组放回 slots 记下的位置（第 i 组插在 slots[i] + i，前面已经插进去 i 组），多出来的加在最后。
    /// 原来的布局原样还原，别人的组的序号不变。
    static func place(_ spec: [HookJSON], into groups: [HookJSON], slots: [Int]) -> [HookJSON] {
        var out = groups
        for (i, g) in spec.enumerated() {
            if i < slots.count { out.insert(g, at: min(out.count, slots[i] + i)) } else { out.append(g) }
        }
        return out
    }

    /// 配置里我们的条目（规范写法，用来和应该写的比较）。
    static func ourEntries(_ agent: HookAgent, in root: HookJSON) -> [String] {
        if agent == .antigravity {
            return root[HookSpec.antigravityGroupName].map { [$0.canonical] } ?? []
        }
        guard case .object(let hooks)? = root["hooks"] else { return [] }
        var out: [String] = []
        for m in hooks {
            for g in m.value.arrayValue ?? [] {
                let matcher = g["matcher"]?.canonical ?? "-"
                for h in g["hooks"]?.arrayValue ?? [] where isOurs(h) {
                    out.append(HookJSONWriter.quote(m.key) + " " + matcher + " " + h.canonical)
                }
            }
        }
        return out
    }

    /// 每个事件里别人的钩子在哪：[组号, 组内序号]；看不懂的组记 [组号, -1]。和 install_hooks.py 的 foreign_positions 一样。
    static func foreignPositions(_ root: HookJSON) -> [String: [[Int]]] {
        guard case .object(let hooks)? = root["hooks"] else { return [:] }
        var out: [String: [[Int]]] = [:]
        for m in hooks {
            guard let groups = m.value.arrayValue else { continue }
            var pos: [[Int]] = []
            for (gi, g) in groups.enumerated() {
                if let hs = g["hooks"]?.arrayValue {
                    for (hi, h) in hs.enumerated() where !isOurs(h) { pos.append([gi, hi]) }
                } else {
                    pos.append([gi, -1])
                }
            }
            out[m.key] = pos
        }
        return out
    }

    /// 改动前后别人的钩子有没有换位置（Codex 的信任按「事件:组号:组内序号」记，换了位置就不认了）。
    static func foreignHooksMoved(before: HookJSON, after: HookJSON) -> Bool {
        let a = foreignPositions(before), b = foreignPositions(after)
        return a.contains { ev, pos in !pos.isEmpty && b[ev] != pos }
    }

    /// 我们的条目里调用的程序路径（去重，按出现顺序）。
    static func hookBinaries(_ agent: HookAgent, in root: HookJSON) -> [String] {
        var commands: [String] = []
        func walk(_ v: HookJSON) {
            switch v {
            case .object(let m):
                if let c = m.value(for: "command")?.stringValue, c.contains(HookSpec.marker) { commands.append(c) }
                m.forEach { walk($0.value) }
            case .array(let a):
                a.forEach(walk)
            default:
                break
            }
        }
        if agent == .antigravity {
            if let g = root[HookSpec.antigravityGroupName] { walk(g) }
        } else if case .object(let hooks)? = root["hooks"] {
            for m in hooks {
                for g in m.value.arrayValue ?? [] {
                    for h in g["hooks"]?.arrayValue ?? [] where isOurs(h) { walk(h) }
                }
            }
        }
        var seen = Set<String>()
        return commands.map(HookShell.firstWord).filter { seen.insert($0).inserted }
    }

    /// root 为 nil 表示文件不存在。
    static func state(_ agent: HookAgent, root: HookJSON?, bin: String) -> HookInstallState {
        guard let root else { return .notInstalled }
        do {
            _ = try apply(agent, root, bin: bin, remove: false)
        } catch let p as HookConfigProblem {
            return .invalidConfig(p)
        } catch {
            return .invalidConfig(.notJSON)
        }
        let actual = ourEntries(agent, in: root)
        if actual.isEmpty { return .notInstalled }
        let expected = (try? install(agent, into: nil, bin: bin)).map { ourEntries(agent, in: $0) } ?? []
        return actual.sorted() == expected.sorted() ? .current : .outdated
    }
}

extension HookConfigProblem: Error {}

// MARK: - 读写文件

enum HookLocationProblem: Equatable {
    case hookMissing          // App 里找不到 islandpals-hook
    case temporaryLocation    // 从安装盘（DMG）或系统临时位置打开的，路径过后就失效
}

enum HookOutcome: Equatable {
    case installed
    case updated
    case alreadyCurrent
    case removed
    case nothingToRemove
    case toolMissing
    case invalidConfig(HookConfigProblem)
    case appNotInPlace(HookLocationProblem)
    case writeFailed(String)

    var succeeded: Bool {
        switch self {
        case .installed, .updated, .alreadyCurrent, .removed, .nothingToRemove: return true
        default: return false
        }
    }
}

struct HookAgentStatus: Equatable {
    let agent: HookAgent
    let state: HookInstallState
    let configPath: String
    /// 已有条目里调用的程序路径。
    let hookBinaries: [String]
    /// 已有条目全部指向正在运行的这个 App（没有条目时为 false）。
    let pointsAtThisApp: Bool
}

struct HookActionResult: Equatable {
    let agent: HookAgent
    let outcome: HookOutcome
    let backupPath: String?
    /// 移除时别人的钩子换了位置（组号或组内序号变了）。Codex 按位置记信任，这时要提醒重新信任。
    var foreignMoved = false
}

final class HookInstaller {
    static let shared = HookInstaller()

    let home: URL
    /// 写进配置的钩子程序：这个 App 自己的 Contents/MacOS/islandpals-hook。
    let hookBinary: String
    /// 所有读写都在这条串行队列上做，不占主线程，也不会两次写同一个文件。
    let queue = DispatchQueue(label: "com.keao.islandpals.hook-installer", qos: .userInitiated)
    /// 备份文件名里的时间（检查脚本里换成固定时间）。
    var now: () -> Date = Date.init

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, hookBinary: String = HookInstaller.bundledHookBinary) {
        self.home = home
        self.hookBinary = hookBinary
    }

    static var bundledHookBinary: String {
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" {
            return bundle.appendingPathComponent("Contents/MacOS/islandpals-hook").path
        }
        // 直接跑 .build 里的可执行文件时，钩子程序就在同一个文件夹
        let exe = Bundle.main.executableURL ?? bundle.appendingPathComponent("IslandPals")
        return exe.deletingLastPathComponent().appendingPathComponent("islandpals-hook").path
    }

    func configURL(_ agent: HookAgent) -> URL {
        switch agent {
        case .claude: return home.appendingPathComponent(".claude/settings.json")
        case .codex: return home.appendingPathComponent(".codex/hooks.json")
        case .antigravity: return home.appendingPathComponent(".gemini/config/hooks.json")
        }
    }

    /// 配置文件夹在不在，用来判断装没装这个软件。
    func toolPresent(_ agent: HookAgent) -> Bool {
        var isDir: ObjCBool = false
        let dir = configURL(agent).deletingLastPathComponent().path
        return FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue
    }

    /// App 放的位置能不能写进配置（从 DMG 或临时位置打开时，路径过后就失效）。
    var locationProblem: HookLocationProblem? {
        guard FileManager.default.isExecutableFile(atPath: hookBinary) else { return .hookMissing }
        if hookBinary.contains("/AppTranslocation/") { return .temporaryLocation }
        let values = try? URL(fileURLWithPath: hookBinary).resourceValues(forKeys: [.volumeIsReadOnlyKey])
        if values?.volumeIsReadOnly == true { return .temporaryLocation }
        return nil
    }

    private enum ReadResult {
        case missing
        case json(HookJSON)
        case invalid(HookConfigProblem)
    }

    private func read(_ agent: HookAgent) -> ReadResult {
        guard let target = Self.linkTarget(configURL(agent).path) else { return .invalid(.brokenLink) }
        guard FileManager.default.fileExists(atPath: target) else { return .missing }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: target)) else { return .invalid(.unreadable) }
        guard let json = HookJSONParser.parse(data) else { return .invalid(.notJSON) }
        return .json(json)
    }

    /// 真正要读写的文件：不是符号链接就是它自己；是链接就一路跟下去（相对路径按链接所在的文件夹算），最多 32 层。
    /// 返回 nil：链接绕圈 / 太长，或者跟到最后那个文件所在的文件夹不存在。和 install_hooks.py 的 link_target 一样。
    static func linkTarget(_ path: String) -> String? {
        let fm = FileManager.default
        var current = path
        for hop in 0...32 {
            var st = stat()
            let isLink = lstat(current, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
            if !isLink {
                if hop == 0 { return current }
                var isDir: ObjCBool = false
                let parent = (current as NSString).deletingLastPathComponent
                return fm.fileExists(atPath: parent, isDirectory: &isDir) && isDir.boolValue ? current : nil
            }
            guard hop < 32, let dest = try? fm.destinationOfSymbolicLink(atPath: current), !dest.isEmpty else { return nil }
            current = dest.hasPrefix("/") ? dest
                : ((current as NSString).deletingLastPathComponent as NSString).appendingPathComponent(dest)
        }
        return nil
    }

    // 下面几个是同步的：在 queue 上调用。

    func status(_ agent: HookAgent) -> HookAgentStatus {
        let path = configURL(agent).path
        guard toolPresent(agent) else {
            return HookAgentStatus(agent: agent, state: .toolMissing, configPath: path, hookBinaries: [], pointsAtThisApp: false)
        }
        switch read(agent) {
        case .missing:
            return HookAgentStatus(agent: agent, state: .notInstalled, configPath: path, hookBinaries: [], pointsAtThisApp: false)
        case .invalid(let p):
            return HookAgentStatus(agent: agent, state: .invalidConfig(p), configPath: path, hookBinaries: [], pointsAtThisApp: false)
        case .json(let root):
            let bins = HookTransform.hookBinaries(agent, in: root)
            return HookAgentStatus(agent: agent,
                                   state: HookTransform.state(agent, root: root, bin: hookBinary),
                                   configPath: path,
                                   hookBinaries: bins,
                                   pointsAtThisApp: !bins.isEmpty && bins.allSatisfy { $0 == hookBinary })
        }
    }

    func install(_ agent: HookAgent) -> HookActionResult {
        guard toolPresent(agent) else { return HookActionResult(agent: agent, outcome: .toolMissing, backupPath: nil) }
        if let p = locationProblem { return HookActionResult(agent: agent, outcome: .appNotInPlace(p), backupPath: nil) }
        let root: HookJSON?
        switch read(agent) {
        case .missing: root = nil
        case .invalid(let p): return HookActionResult(agent: agent, outcome: .invalidConfig(p), backupPath: nil)
        case .json(let j): root = j
        }
        let before = HookTransform.state(agent, root: root, bin: hookBinary)
        switch before {
        case .current:
            return HookActionResult(agent: agent, outcome: .alreadyCurrent, backupPath: nil)
        case .invalidConfig(let p):
            return HookActionResult(agent: agent, outcome: .invalidConfig(p), backupPath: nil)
        default:
            break
        }
        do {
            let next = try HookTransform.install(agent, into: root, bin: hookBinary)
            let backup = try write(next, to: configURL(agent))
            return HookActionResult(agent: agent, outcome: before == .outdated ? .updated : .installed, backupPath: backup)
        } catch let p as HookConfigProblem {
            return HookActionResult(agent: agent, outcome: .invalidConfig(p), backupPath: nil)
        } catch {
            return HookActionResult(agent: agent, outcome: .writeFailed(error.localizedDescription), backupPath: nil)
        }
    }

    func uninstall(_ agent: HookAgent) -> HookActionResult {
        let root: HookJSON
        switch read(agent) {
        case .missing: return HookActionResult(agent: agent, outcome: .nothingToRemove, backupPath: nil)
        case .invalid(let p): return HookActionResult(agent: agent, outcome: .invalidConfig(p), backupPath: nil)
        case .json(let j): root = j
        }
        do {
            let out = try HookTransform.uninstall(agent, from: root)
            guard out.changed else { return HookActionResult(agent: agent, outcome: .nothingToRemove, backupPath: nil) }
            let backup = try write(out.json, to: configURL(agent))
            let moved = agent == .codex && HookTransform.foreignHooksMoved(before: root, after: out.json)
            return HookActionResult(agent: agent, outcome: .removed, backupPath: backup, foreignMoved: moved)
        } catch let p as HookConfigProblem {
            return HookActionResult(agent: agent, outcome: .invalidConfig(p), backupPath: nil)
        } catch {
            return HookActionResult(agent: agent, outcome: .writeFailed(error.localizedDescription), backupPath: nil)
        }
    }

    /// 启动时用，只管一种情况：条目还是当初写的样子，只是指向的钩子程序已经不在了（App 挪了位置、旧的那份删了），
    /// 就改成指向现在这份。其他「需要更新」（你删过几个事件、改过超时或 matcher、新版本改了写法），
    /// 以及还有任何一条指向在的程序（另一份 App，或者就是这份），都不动，留在设置页点「更新」才改。
    /// 从没接入过的绝不自动接入。Codex 也一样：只有原来指向的程序全都不在了才改（改了要在 Codex 里重新信任）。
    func updateExistingIfOutdated() -> [HookActionResult] {
        guard locationProblem == nil else { return [] }
        var results: [HookActionResult] = []
        for agent in HookAgent.allCases {
            guard toolPresent(agent), case .json(let root) = read(agent),
                  HookTransform.state(agent, root: root, bin: hookBinary) == .outdated else { continue }
            let bins = HookTransform.hookBinaries(agent, in: root)
            // 全部指向同一份程序，而且它已经不在了
            guard bins.count == 1, let old = bins.first, old.hasPrefix("/"), old != hookBinary,
                  !FileManager.default.fileExists(atPath: old) else { continue }
            // 把路径换回旧的就和现在的规格一模一样：说明除了程序位置，条目就是我们写的样子
            guard HookTransform.state(agent, root: root, bin: old) == .current else { continue }
            results.append(install(agent))
        }
        return results
    }

    /// 先备份再原子写入；返回备份文件路径（原来没有文件时为 nil）。
    /// 符号链接写到最后真正的文件（链接本身不换成普通文件）；那个文件所在的文件夹不存在时不建、不写。
    private func write(_ root: HookJSON, to url: URL) throws -> String? {
        let fm = FileManager.default
        guard let targetPath = Self.linkTarget(url.path) else { throw HookConfigProblem.brokenLink }
        let target = URL(fileURLWithPath: targetPath)
        let dir = target.deletingLastPathComponent()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { throw HookConfigProblem.brokenLink }

        var backup: String?
        var mode: NSNumber?
        if fm.fileExists(atPath: target.path) {
            mode = (try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions] as? NSNumber
            let b = backupURL(for: target)
            try fm.copyItem(at: target, to: b)
            backup = b.path
        }

        let tmp = dir.appendingPathComponent(target.lastPathComponent + ".islandpals-tmp")
        try? fm.removeItem(at: tmp)
        let text = HookJSONWriter.pythonStyle(root) + "\n"
        do {
            try Data(text.utf8).write(to: tmp)
            if let mode { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: tmp.path) }
            if rename(tmp.path, target.path) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                              userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))])
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        return backup
    }

    private func backupURL(for target: URL) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyyMMddHHmmss"
        let base = target.lastPathComponent + ".bak-islandpals-" + f.string(from: now())
        let dir = target.deletingLastPathComponent()
        var url = dir.appendingPathComponent(base)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(base + "-\(n)")
            n += 1
        }
        return url
    }

    // MARK: 异步入口（结果回到主线程）

    func loadStatuses(_ done: @escaping ([HookAgentStatus], HookLocationProblem?) -> Void) {
        queue.async {
            let statuses = HookAgent.allCases.map(self.status)
            let problem = self.locationProblem
            DispatchQueue.main.async { done(statuses, problem) }
        }
    }

    func run(_ agents: [HookAgent], remove: Bool,
             _ done: @escaping ([HookActionResult], [HookAgentStatus], HookLocationProblem?) -> Void) {
        queue.async {
            let results = agents.map { remove ? self.uninstall($0) : self.install($0) }
            let statuses = HookAgent.allCases.map(self.status)
            let problem = self.locationProblem
            DispatchQueue.main.async { done(results, statuses, problem) }
        }
    }

    /// 启动时自动改过的结果，留给设置页第一次打开时显示（Codex 改过要提醒重新信任）。只在 queue 上读写。
    private var launchResults: [HookActionResult] = []

    /// App 启动时调用：在后台把「只是 App 挪了位置」的条目改成指向这份 App（见 updateExistingIfOutdated）。
    func updateOnLaunch() {
        queue.async {
            let results = self.updateExistingIfOutdated()
            self.launchResults = results
            for r in results {
                NSLog("IslandPals: 启动时更新 %@ 的钩子：%@", r.agent.rawValue, String(describing: r.outcome))
            }
        }
    }

    /// 取走启动时自动改过的结果（取一次就清空），结果回到主线程。
    func takeLaunchResults(_ done: @escaping ([HookActionResult]) -> Void) {
        queue.async {
            let results = self.launchResults
            self.launchResults = []
            DispatchQueue.main.async { done(results) }
        }
    }
}
