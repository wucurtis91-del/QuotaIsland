import SwiftUI
import WidgetKit

// 「小伙伴」小组件的性格表：三只版式相同，但姿势、道具、状态词各不相同。
//
// - 身体（每个姿势的点阵、颜色、强调色）一律从 PalsTheme 取（Theme.swift / Mascots.swift），这里不写任何一家的身体颜色。
//   换表（比如 Codex 换成蓝色终端小机器人）时，这里的变形、屏幕表情、光晕都跟着新点阵、新强调色走。
// - 这里只加三样东西：① 对身体点阵的变形（对称举钳、拉长、压扁、飘高）；② 道具 / 符号（中性色，不属于哪一家）；
//   ③ 小伙伴口吻的状态词。
//
// 性格：
//   螃蟹（Claude）   手艺人，靠钳子干活：钳子举着锤子 / 铅笔 / 放大镜；累了钳子垂下来冒汗；用完了趴平、举小白旗。
//   机器人（Codex）  一板一眼，情绪打印在屏幕脸上：> _、…、电量低、x x、^ ^、待机；不冒汗，状态词像终端输出。
//   四角星（Antigravity） 没有重量：飘着、靠发光和变形——干活时被拉长、周身有光、旁边有小星点；累了压扁、光变暗、往下沉；
//                   用完了掉下来半截扎进地里。

// MARK: - 此刻的心情（由数据推出来，不编）

enum PalMood: Hashable {
    case work       // 数据新、有会话在跑
    case idle       // 数据新、不知道有没有会话（旧快照）或有会话数但为 nil
    case nap        // 数据新、0 个会话
    case tired      // 额度偏低（任何一个窗口 < 20% 或 mood = tired）
    case out        // 主窗口用完 / mood = exhausted
    case fresh      // 刚重置
    case off        // App 没在运行
    case old        // 数据旧了：不说它此刻在干什么
}

struct PalMoment: Hashable {
    let mood: PalMood
    /// 只有数据是新的、确实在干活时才有。
    let activity: String?
    let working: Bool

    init(_ a: QAgent) {
        working = a.working
        activity = a.working ? (a.activity ?? "") : nil
        switch a.freshness {
        case .offline: mood = .off; return
        case .stale: mood = .old; return
        default: break
        }
        if a.focus.out || a.mood == "exhausted" { mood = .out; return }
        if a.mood == "tired" || a.anyLow { mood = .tired; return }
        if a.working { mood = .work; return }
        if a.mood == "refreshed" { mood = .fresh; return }
        if a.sessions == 0 { mood = .nap; return }
        mood = .idle
    }
}

// MARK: - 性格

enum PalKind { case crab, robot, star, plain }

struct PalPersona {
    let kind: PalKind

    static func of(_ agent: String) -> PalPersona {
        switch agent {
        case "claude": return PalPersona(kind: .crab)
        case "codex": return PalPersona(kind: .robot)
        case "antigravity": return PalPersona(kind: .star)
        default: return PalPersona(kind: .plain)
        }
    }

    // MARK: 状态词（从长到短，交给 ViewThatFits）

    /// 一句它口吻的状态。旧快照（不知道此刻状态）返回空。
    func voice(_ m: PalMoment, _ a: QAgent, _ l: QL) -> [String] {
        if m.mood == .old { return [] }
        if m.mood == .idle && !a.knowsLive { return [] }
        // 主窗口还有，但某个次级窗口已经用完：照实说是哪一个。
        if m.mood == .tired || m.mood == .out, !a.primary.out, let w = a.others.first(where: { $0.out }) {
            let n = l.windowShort(w.rawTitle)
            switch kind {
            case .robot: return [l("「\(n)」电量耗尽", "\(n): empty"), l("一项耗尽", "One empty")]
            case .crab: return [l("「\(n)」用完了，钳子歇歇", "\(n) is out"), l("\(n) 用完了", "\(n) out")]
            default: return [l("「\(n)」用完了", "\(n) is out"), l("有一项用完了", "One out")]
            }
        }
        let t = table(m)
        return t.map { l($0.0, $0.1) }
    }

    /// 干活时的第二行（中号右栏用）：会话标题 / 会话数。
    func detail(_ m: PalMoment, _ a: QAgent, _ l: QL) -> String? {
        guard a.working else { return nil }
        if let t = a.sessionTitle, !t.isEmpty { return t }
        if let n = a.sessions, n > 1 { return l("\(n) 个会话", "\(n) sessions") }
        return nil
    }

    private func table(_ m: PalMoment) -> [(String, String)] {
        switch kind {
        case .crab:
            switch m.mood {
            case .work:
                switch m.activity ?? "" {
                case "typing": return [("钳子敲得飞快", "Claws clacking away"), ("在敲代码", "Coding")]
                case "writing": return [("一笔一笔在写", "Penning it out"), ("在写", "Writing")]
                case "reading": return [("捧着文件细读", "Reading closely"), ("在读", "Reading")]
                case "thinking": return [("掂量掂量", "Weighing it up"), ("在想", "Thinking")]
                case "searching": return [("翻箱倒柜地找", "Digging around"), ("在找", "Searching")]
                case "browsing": return [("在网上淘东西", "Combing the web"), ("看网页", "Browsing")]
                case "planning": return [("先画张图纸", "Drafting a plan"), ("在计划", "Planning")]
                case "tinkering": return [("敲敲打打", "Hammering away"), ("在打磨", "Tinkering")]
                case "subagent": return [("叫了几个帮手", "Called in helpers"), ("叫帮手", "Delegating")]
                case "waiting": return [("等你拍板", "Your call"), ("等你", "Waiting")]
                default: return [("埋头干活", "Hard at work"), ("干活中", "Working")]
                }
            case .idle: return [("钳子闲着，随时开工", "Claws ready"), ("随时开工", "Ready")]
            case .nap: return [("收起钳子打个盹", "Claws tucked, napping"), ("在打盹", "Napping")]
            case .tired: return [("钳子有点酸了", "Claws getting sore"), ("有点累", "Tired")]
            case .out: return [("钳子举不动了，等重置", "Out of quota, waiting"), ("举白旗了", "Out")]
            case .fresh: return [("钳子磨好了，满血", "Sharpened & recharged"), ("刚回满", "Recharged")]
            case .off: return [("收摊睡觉了", "Shop's closed"), ("睡了", "Asleep")]
            case .old: return []
            }
        case .robot:
            switch m.mood {
            case .work:
                switch m.activity ?? "" {
                case "typing": return [("> 编译代码中", "> compiling"), ("> 编译", "> build")]
                case "writing": return [("> 写入文件", "> writing file"), ("> 写入", "> write")]
                case "reading": return [("> 读取文件", "> reading file"), ("> 读取", "> read")]
                case "thinking": return [("> 计算中…", "> computing…"), ("> 计算", "> calc")]
                case "searching": return [("> 检索中", "> searching"), ("> 检索", "> grep")]
                case "browsing": return [("> 联网获取中", "> fetching web"), ("> 联网", "> fetch")]
                case "planning": return [("> 排程中", "> scheduling"), ("> 排程", "> plan")]
                case "tinkering": return [("> 执行命令", "> running cmd"), ("> 执行", "> exec")]
                case "subagent": return [("> 派生子进程", "> spawning workers"), ("> 派生", "> spawn")]
                case "waiting": return [("> 等待输入_", "> awaiting input_"), ("> 等待", "> wait")]
                default: return [("> 执行中", "> running"), ("> 运行", "> run")]
                }
            case .idle: return [("就绪，等待指令", "Ready for input"), ("就绪", "Ready")]
            case .nap: return [("待机中", "Standby")]
            case .tired: return [("电量偏低", "Battery low")]
            case .out: return [("电量耗尽 · 等重置", "Battery empty · waiting"), ("电量耗尽", "Empty")]
            case .fresh: return [("已充满 100%", "Fully charged"), ("已充满", "Charged")]
            case .off: return [("已关机", "Powered off")]
            case .old: return []
            }
        case .star:
            switch m.mood {
            case .work:
                switch m.activity ?? "" {
                case "typing": return [("光速敲代码", "Coding at lightspeed"), ("敲代码", "Coding")]
                case "writing": return [("发着光在写", "Glowing, writing"), ("在写", "Writing")]
                case "reading": return [("飘着读文件", "Reading afloat"), ("在读", "Reading")]
                case "thinking": return [("转个圈想一想", "Twirling a thought"), ("在想", "Thinking")]
                case "searching": return [("四处照一照", "Shining around"), ("在找", "Searching")]
                case "browsing": return [("满网飘", "Drifting the web"), ("看网页", "Browsing")]
                case "planning": return [("排一张星图", "Charting stars"), ("在计划", "Planning")]
                case "tinkering": return [("变个形开工", "Shapeshifting to work"), ("在变形", "Tinkering")]
                case "subagent": return [("分出几颗小星星", "Splitting into stars"), ("分身", "Delegating")]
                case "waiting": return [("悬在半空等你", "Hovering for you"), ("等你", "Waiting")]
                default: return [("亮着干活", "Glowing at work"), ("干活中", "Working")]
                }
            case .idle: return [("轻轻飘着", "Floating")]
            case .nap: return [("飘着睡着了", "Dozing afloat"), ("在打盹", "Napping")]
            case .tired: return [("光有点暗了", "Dimming"), ("变暗了", "Dim")]
            case .out: return [("掉到地上了，等重置", "Fell down, waiting"), ("落地了", "Landed")]
            case .fresh: return [("又亮起来了", "Shining again"), ("回满了", "Recharged")]
            case .off: return [("熄灯了", "Lights out")]
            case .old: return []
            }
        case .plain:
            switch m.mood {
            case .work: return [(QL(en: false).activity(m.activity), QL(en: true).activity(m.activity))]
            case .idle: return [("空闲", "Idle")]
            case .nap: return [("在打盹", "Napping")]
            case .tired: return [("额度不多了", "Running low")]
            case .out: return [("额度用完了，等重置", "Out of quota"), ("用完了", "Out")]
            case .fresh: return [("刚回满", "Recharged")]
            case .off: return [("在睡觉", "Asleep")]
            case .old: return []
            }
        }
    }

    // MARK: 画面

    /// 拼出这只小伙伴此刻的点阵（底边 = 地面）。
    /// - roomy：旁边有地方放地上的道具（中号舞台）。小号只放手里拿的、脸上的、头顶的。
    /// - flat：会被系统统一着色（macOS 14 强调 / 单色）：去掉道具，只留姿势、表情和头顶符号。
    func scene(_ m: PalMoment, look: PalLook, theme: PalsTheme, roomy: Bool, flat: Bool) -> PxGrid {
        var s: PalSceneSpec
        switch kind {
        case .crab: s = crab(m, look, roomy: roomy)
        case .robot: s = robot(m, look, theme: theme, roomy: roomy)
        case .star: s = star(m, look, roomy: roomy, flat: flat)
        case .plain: s = plain(m, look, roomy: roomy)
        }
        if flat { s.items.removeAll { $0.prop } }
        if !roomy { s.items.removeAll { $0.side } }
        return s.flatten()
    }

    // 螃蟹：钳子干活。
    private func crab(_ m: PalMoment, _ look: PalLook, roomy: Bool) -> PalSceneSpec {
        switch m.mood {
        case .work:
            let body = look.grid(.work)
            var s = PalSceneSpec(body: body)
            let tip = PxOps.raisedTip(body)
            let act = m.activity ?? ""
            let held: PxGrid? = {
                switch act {
                case "writing": return PalProps.pencil
                case "searching": return PalProps.lens
                case "typing", "tinkering", "": return PalProps.hammer
                case "reading": return PalProps.page
                case "planning": return PalProps.pencil
                default: return nil
                }
            }()
            if let held, let tip {
                // 柄的下端握在抬起的钳子尖上
                s.add(held, x: tip.x - PalProps.grip(held), y: tip.y - held.count, prop: true)
            }
            // 钳子上已经举着笔 / 一页纸时，地上的道具换成不带笔的纸，画面上只有一支笔。
            s.addSide(sideProp(act, holding: held != nil && tip != nil), roomy: roomy)
            s.addAbove(act, look: look)
            if act == "typing" || act == "tinkering" || act == "" {
                s.add(PalProps.spark, x: (tip?.x ?? 10) + 2, y: (tip?.y ?? 0) - 3, prop: true)
            }
            return s
        case .tired:
            var s = PalSceneSpec(body: look.grid(.tired))
            s.add(PalArt.sweat, x: look.sweatAt.x, y: look.sweatAt.y - PalArt.sweat.count)
            if m.working { s.addSide(sideProp(m.activity ?? ""), roomy: roomy) }
            return s
        case .out:
            let body = look.grid(.exhausted)
            var s = PalSceneSpec(body: body)
            // 趴平了，右钳举一面小白旗
            let tip = PxOps.rightmostTop(body)
            s.add(PalProps.flag, x: tip.x, y: tip.y - PalProps.flag.count, prop: true)
            return s
        case .fresh:
            // 两只钳子都举起来（把干活姿势右半边镜像到左边），头顶两颗金星
            let body = PxOps.mirrorRightToLeft(look.grid(.work))
            var s = PalSceneSpec(body: body)
            s.add(PalProps.twinkle, x: 1, y: -5)
            s.add(PalProps.twinkleSmall, x: 7, y: -4)
            return s
        case .nap, .off:
            var s = PalSceneSpec(body: look.grid(.nap))
            s.addZzz(look, roomy: roomy, small: m.mood == .off)
            return s
        case .idle, .old:
            return PalSceneSpec(body: look.grid(.stand))
        }
    }

    // 机器人：情绪打印在屏幕脸上。
    private func robot(_ m: PalMoment, _ look: PalLook, theme: PalsTheme, roomy: Bool) -> PalSceneSpec {
        let eye = PxOps.screenInk(look.grid(.stand))
        func face(_ g: PxGrid, _ glyph: [String]?) -> PxGrid {
            guard let glyph else { return g }
            return PxOps.printFace(g, glyph: glyph, eye: eye, red: PxInk(theme.red, mono: 0.95))
        }
        switch m.mood {
        case .work:
            let act = m.activity ?? ""
            let glyph: [String] = {
                switch act {
                case "thinking": return RobotFace.dots
                case "reading", "browsing", "searching": return RobotFace.lines
                case "waiting": return RobotFace.cursor
                case "subagent": return RobotFace.split
                default: return RobotFace.prompt
                }
            }()
            var s = PalSceneSpec(body: face(look.grid(.work), glyph))
            s.addSide(robotSide(act), roomy: roomy)
            if act == "subagent" { s.addMinis(look, roomy: roomy) }
            return s
        case .tired:
            var s = PalSceneSpec(body: face(look.grid(.tired), RobotFace.battery))
            if m.working { s.addSide(robotSide(m.activity ?? ""), roomy: roomy) }
            return s
        case .out:
            return PalSceneSpec(body: face(look.grid(.exhausted), RobotFace.cross))
        case .fresh:
            var s = PalSceneSpec(body: face(PxOps.mirrorRightToLeft(look.grid(.work)), RobotFace.happy))
            s.add(PalProps.twinkleSmall, x: -1, y: 1)
            s.add(PalProps.twinkle, x: (look.grid(.stand).first?.count ?? 11) - 3, y: -2)
            return s
        case .nap:
            var s = PalSceneSpec(body: face(look.grid(.nap), RobotFace.closed))
            s.addZzz(look, roomy: roomy, small: false)
            return s
        case .off:
            // 关机：屏幕全黑，只剩角落一颗待机灯
            return PalSceneSpec(body: face(look.grid(.nap), RobotFace.standby))
        case .idle, .old:
            return PalSceneSpec(body: look.grid(.stand))
        }
    }

    // 四角星：没有重量，靠发光和变形。
    private func star(_ m: PalMoment, _ look: PalLook, roomy: Bool, flat: Bool) -> PalSceneSpec {
        let glow = look.accent
        func halo(_ g: PxGrid, _ a: Double, ring2: Double = 0) -> [PxPlaced] {
            var out: [PxPlaced] = []
            let r1 = PxOps.halo(g, ink: PxInk(glow, alpha: a, mono: flat ? 0.16 : a * 0.8), radius: 1)
            out.append(PxPlaced(grid: r1, x: -1, y: -1, back: true))
            if ring2 > 0 {
                let r2 = PxOps.halo(g, ink: PxInk(glow, alpha: ring2, mono: flat ? 0.08 : ring2 * 0.8), radius: 2)
                out.append(PxPlaced(grid: r2, x: -2, y: -2, back: true))
            }
            return out
        }
        switch m.mood {
        case .work:
            // 被拉长（变形）、飘高两格、周身一圈光、旁边几颗小星点
            let body = PxOps.stretch(look.grid(.work), at: 7)
            var s = PalSceneSpec(body: body, hover: 2)
            s.items += halo(body, 0.30)
            let w = body.first?.count ?? 11
            s.add(PalProps.dot(glow), x: -1, y: 1, prop: true)
            s.add(PalProps.dot(glow), x: w, y: 9, prop: true)
            s.add(PalProps.cross(glow), x: w - 1, y: -1, prop: true)
            let act = m.activity ?? ""
            s.addSide(sideProp(act), roomy: roomy, lift: 4)
            if act == "subagent" { s.addMinis(look, roomy: roomy, lift: 3) }
            return s
        case .tired:
            // 压扁、光变暗、沉到贴地
            let body = PxOps.squash(look.grid(.tired), drop: [1, 9])
            var s = PalSceneSpec(body: body, hover: 0)
            s.add(PalArt.sweat, x: look.sweatAt.x, y: look.sweatAt.y - PalArt.sweat.count - 1)
            if m.working { s.addSide(sideProp(m.activity ?? ""), roomy: roomy, lift: 2) }
            return s
        case .out:
            return PalSceneSpec(body: look.grid(.exhausted), hover: 0)
        case .fresh:
            // 飘得最高，两圈光，金色闪光
            let body = look.grid(.stand)
            var s = PalSceneSpec(body: body, hover: 2)
            s.items += halo(body, 0.34, ring2: 0.12)
            s.add(PalProps.twinkle, x: (body.first?.count ?? 11) - 1, y: -2)
            s.add(PalProps.twinkleSmall, x: -3, y: 6)
            return s
        case .nap:
            var s = PalSceneSpec(body: look.grid(.nap), hover: 1)
            s.items += halo(look.grid(.nap), 0.12)
            s.addZzz(look, roomy: roomy, small: false)
            return s
        case .off:
            var s = PalSceneSpec(body: PxOps.squash(look.grid(.nap), drop: [1, 9]), hover: 0)
            s.addZzz(look, roomy: roomy, small: true)
            return s
        case .idle, .old:
            let body = look.grid(.stand)
            var s = PalSceneSpec(body: body, hover: look.hover[.stand] ?? 1)
            if m.mood == .idle { s.items += halo(body, 0.14) }
            return s
        }
    }

    // 不认识的 agent：主题给的姿势 + 通用道具。
    private func plain(_ m: PalMoment, _ look: PalLook, roomy: Bool) -> PalSceneSpec {
        switch m.mood {
        case .work:
            var s = PalSceneSpec(body: look.grid(.work))
            s.addSide(sideProp(m.activity ?? ""), roomy: roomy)
            s.addAbove(m.activity ?? "", look: look)
            return s
        case .tired:
            var s = PalSceneSpec(body: look.grid(.tired))
            s.add(PalArt.sweat, x: look.sweatAt.x, y: look.sweatAt.y - PalArt.sweat.count)
            return s
        case .out: return PalSceneSpec(body: look.grid(.exhausted))
        case .fresh:
            var s = PalSceneSpec(body: look.grid(.stand))
            s.add(PalProps.twinkle, x: 4, y: -6)
            return s
        case .nap, .off:
            var s = PalSceneSpec(body: look.grid(.nap))
            s.addZzz(look, roomy: roomy, small: m.mood == .off)
            return s
        case .idle, .old: return PalSceneSpec(body: look.grid(.stand))
        }
    }

    private func sideProp(_ act: String, holding: Bool = false) -> PxGrid? {
        switch act {
        case "typing": return PalArt.props[.laptop]
        case "reading": return PalArt.props[.book]
        case "writing": return holding ? PalArt.paperPlain : PalArt.props[.paper]
        case "browsing": return PalArt.props[.browser]
        case "planning": return PalArt.props[.clipboard]
        default: return nil
        }
    }

    private func robotSide(_ act: String) -> PxGrid? {
        switch act {
        case "writing": return PalProps.printout
        case "reading": return PalArt.props[.book]
        case "searching": return PalArt.props[.magnifier]
        case "browsing": return PalArt.props[.browser]
        case "planning": return PalArt.props[.clipboard]
        case "tinkering": return PalArt.props[.wrench]
        case "typing": return PalProps.keyboard
        default: return nil
        }
    }
}

// MARK: - 机器人屏幕表情（7×3，C = 屏幕上的亮色，c = 暗一档，R = 告急红；以屏幕区域居中）

enum RobotFace {
    static let prompt = ["C......", ".C.....", "C..CCC."]        // >_
    static let dots = [".......", "C..C..C", "......."]         // …
    static let lines = ["CCC.cc.", "cc.CCC.", "CCCC.c."]        // 一行行字
    static let cursor = [".......", ".......", "..CCC.."]       // _
    static let split = ["C.C.C.C", ".......", "C.C.C.C"]        // 子进程
    static let battery = ["CCCCCC.", "CR...CC", "CCCCCC."]      // 电量低
    static let cross = ["R.....R", ".R...R.", "R.....R"]        // > <（累瘫）
    static let happy = [".C...C.", "C.....C", ".CCCCC."]        // 眯眼笑
    static let closed = [".......", ".......", "cc...cc"]       // 闭眼
    static let standby = [".......", ".......", "......c"]      // 关机，只剩待机灯
}

// MARK: - 道具（中性色，借 PalArt.propInk 的墨水；只有星点用这一家的强调色）

enum PalProps {
    static func g(_ r: [String]) -> PxGrid { PxGridMake.make(r, PalArt.propInk) }

    /// 锤子：左下角是握把。
    static let hammer = g(["gggg", "gggg", ".N..", ".N.."])
    /// 铅笔：斜着举，左下角握住。
    static let pencil = g(["...E", "..Y.", ".Y..", "T..."])
    /// 小放大镜。
    static let lens = g([".gg.", "gbbg", "gbbg", ".gg.", "N..."])
    /// 一页纸。
    static let page = g(["PPP", "PIP", "PPP", "N.."])
    /// 小白旗。
    static let flag = g(["NPPP", "NPP.", "N...", "N..."])
    /// 锤子敲出的火星。
    static let spark = g(["U.U", ".U."])
    /// 闪光（大 / 小）。
    static let twinkle = g([".U.", "UUU", ".U."])
    static let twinkleSmall = g(["U"])
    /// 机器人吐出来的一条打印纸。
    static let printout = g(["PPPP", "PIIP", "PPPP", "PIIP", "PPPP", "PIIP", "PPPP"])
    /// 机器人面前的一块小键盘。
    static let keyboard = g(["dddddddd", "dqdqdqdd", "ddqdqdqd", "gggggggg"])

    /// 握把在第几列（举在钳子上时对齐用）。
    static func grip(_ p: PxGrid) -> Int {
        guard let last = p.last else { return 0 }
        return last.firstIndex { $0 != nil } ?? 0
    }

    /// 这一家强调色的小星点（四角星周围）。
    static func dot(_ rgb: UInt32) -> PxGrid { [[PxInk(rgb, alpha: 0.85, mono: 0.7)]] }
    static func cross(_ rgb: UInt32) -> PxGrid {
        let k = PxInk(rgb, alpha: 0.7, mono: 0.6)
        let c = PxInk(0xFFFFFF, alpha: 0.95, mono: 0.95)
        return [[nil, k, nil], [k, c, k], [nil, k, nil]]
    }
}

// MARK: - 拼图

struct PxPlaced {
    var grid: PxGrid
    var x: Int
    var y: Int
    /// 画在身体后面（光晕）。
    var back: Bool = false
    /// 道具（单色模式去掉）。
    var prop: Bool = false
    /// 地上的道具（小号去掉）。
    var side: Bool = false
}

struct PalSceneSpec {
    var body: PxGrid
    /// 离地几格（四角星会飘）。
    var hover: Int = 0
    var items: [PxPlaced] = []

    var w: Int { body.first?.count ?? 0 }
    var h: Int { body.count }

    mutating func add(_ g: PxGrid, x: Int, y: Int, prop: Bool = false) {
        items.append(PxPlaced(grid: g, x: x, y: y, prop: prop))
    }

    /// 地上的道具：放在身体右边一格，底边落在地面（可以抬高 lift 格，四角星的道具也是飘着的）。
    mutating func addSide(_ g: PxGrid?, roomy: Bool, lift: Int = 0) {
        guard let g, roomy else { return }
        items.append(PxPlaced(grid: g, x: w + 1, y: h + hover - g.count - lift, prop: true, side: true))
    }

    /// 头顶的符号：在想（三个点）/ 等你（对话气泡），贴在头顶右上方，不加宽。
    mutating func addAbove(_ act: String, look: PalLook) {
        switch act {
        case "thinking": items.append(PxPlaced(grid: PalArt.props[.dots]!, x: w - 4, y: -5, prop: true))
        case "waiting": items.append(PxPlaced(grid: PalArt.props[.bubble]!, x: w - 5, y: -6, prop: true))
        default: break
        }
    }

    mutating func addZzz(_ look: PalLook, roomy: Bool, small: Bool) {
        if roomy && !small {
            items.append(PxPlaced(grid: PalArt.zzz, x: look.zzzAt.x, y: look.zzzAt.y - PalArt.zzz.count))
        } else {
            let z = PalArt.zzzCompact
            items.append(PxPlaced(grid: z, x: w - 2, y: min(look.zzzAt.y, h) - z.count - 2))
        }
    }

    /// 派出去的小跟班（缩小一半的自己），站在旁边。
    mutating func addMinis(_ look: PalLook, roomy: Bool, lift: Int = 0) {
        guard roomy else { return }
        let mini = PixelArt.downsample(look.grid(.stand))
        let mw = mini.first?.count ?? 0
        items.append(PxPlaced(grid: mini, x: w + 1, y: h + hover - mini.count - lift, prop: true, side: true))
        items.append(PxPlaced(grid: mini, x: w + 2 + mw, y: h + hover - mini.count - 1 - lift, prop: true, side: true))
    }

    /// 拍平成一张点阵：底边是地面（身体底边下面 hover 格）。
    func flatten() -> PxGrid {
        let ground = h + hover
        var minX = 0, maxX = w, minY = 0
        for it in items {
            minX = min(minX, it.x)
            maxX = max(maxX, it.x + (it.grid.first?.count ?? 0))
            minY = min(minY, it.y)
        }
        let rows = ground - minY, cols = maxX - minX
        guard rows > 0, cols > 0 else { return body }
        var out = PxGrid(repeating: [PxInk?](repeating: nil, count: cols), count: rows)
        func draw(_ g: PxGrid, _ x: Int, _ y: Int) {
            for (r, row) in g.enumerated() {
                for (c, ink) in row.enumerated() {
                    guard let ink else { continue }
                    let yy = y + r - minY, xx = x + c - minX
                    if yy >= 0, yy < rows, xx >= 0, xx < cols { out[yy][xx] = ink }
                }
            }
        }
        for it in items where it.back { draw(it.grid, it.x, it.y) }
        for it in items where !it.back { draw(it.grid, it.x, it.y) }
        draw(body, 0, 0)          // 身体最后画，不被道具盖住
        return out
    }
}

// MARK: - 点阵变形（都只看点阵本身，不认颜色，换表也成立）

enum PxOps {
    /// 右半边镜像到左半边（一只钳子举着 → 两只都举着）。
    static func mirrorRightToLeft(_ g: PxGrid) -> PxGrid {
        g.map { row in
            var r = row
            let n = row.count
            for x in 0..<(n / 2) { r[x] = row[n - 1 - x] }
            return r
        }
    }

    /// 在第 k 行下面再复制一行（拉长）。
    static func stretch(_ g: PxGrid, at k: Int) -> PxGrid {
        guard k >= 0, k < g.count else { return g }
        var out = g
        out.insert(g[k], at: k + 1)
        return out
    }

    /// 去掉几行（压扁）。
    static func squash(_ g: PxGrid, drop: Set<Int>) -> PxGrid {
        g.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
    }

    /// 最右一列里最上面那一格（趴平时举旗的钳子尖）。
    static func rightmostTop(_ g: PxGrid) -> (x: Int, y: Int) {
        let w = g.first?.count ?? 0
        for x in stride(from: w - 1, through: 0, by: -1) {
            for y in 0..<g.count where g[y][x] != nil { return (x, y) }
        }
        return (w - 1, 0)
    }

    /// 抬起来的钳子尖：右半边里最靠上的一格（同一行取最右）。身体主体（中线那一列）以上的才算。
    static func raisedTip(_ g: PxGrid) -> (x: Int, y: Int)? {
        let w = g.first?.count ?? 0
        guard w > 2 else { return nil }
        let mid = w / 2
        let headTop = g.firstIndex { $0[mid] != nil } ?? 0
        for y in 0..<g.count {
            for x in stride(from: w - 1, to: mid + 1, by: -1) where g[y][x] != nil {
                return y <= headTop + 1 ? (x, y) : nil
            }
        }
        return nil
    }

    /// 屏幕区域：不透明度为 0（镂空）、而且很暗的格子围成的框。
    static func screenRect(_ g: PxGrid) -> (x: Int, y: Int, w: Int, h: Int, ink: PxInk)? {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        var visor: PxInk?
        for (y, row) in g.enumerated() {
            for (x, ink) in row.enumerated() {
                guard let ink, ink.mono < 0.01 else { continue }
                let lum = 0.299 * ink.r + 0.587 * ink.g + 0.114 * ink.b
                guard lum < 0.25 else { continue }
                visor = visor ?? ink
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard let visor, maxX >= minX else { return nil }
        return (minX, minY, maxX - minX + 1, maxY - minY + 1, visor)
    }

    /// 屏幕上的亮色（站姿眼睛的颜色）：屏幕框里最常见的、不镂空的墨水。
    static func screenInk(_ g: PxGrid) -> PxInk {
        guard let r = screenRect(g) else { return PxInk(0xFFFFFF, mono: 1) }
        var count: [PxInk: Int] = [:]
        for y in r.y..<(r.y + r.h) {
            for x in r.x..<(r.x + r.w) {
                if let ink = g[y][x], ink.mono > 0.5 { count[ink, default: 0] += 1 }
            }
        }
        return count.max { $0.value < $1.value }?.key ?? PxInk(0xFFFFFF, mono: 1)
    }

    /// 把屏幕擦黑，再把 7×3 的表情居中印上去。屏幕比表情小就不印（保留主题自己的脸）。
    static func printFace(_ g: PxGrid, glyph: [String], eye: PxInk, red: PxInk) -> PxGrid {
        guard let r = screenRect(g) else { return g }
        let gw = glyph.first?.count ?? 0, gh = glyph.count
        guard r.w >= gw, r.h >= gh else { return g }
        var out = g
        for y in r.y..<(r.y + r.h) {
            for x in r.x..<(r.x + r.w) where out[y][x] != nil { out[y][x] = r.ink }
        }
        let dim = PxInk(r: eye.r * 255 * 0.55, g: eye.g * 255 * 0.55, b: eye.b * 255 * 0.55, mono: 0.55)
        let ox = r.x + (r.w - gw) / 2, oy = r.y + (r.h - gh) / 2
        for (yy, row) in glyph.enumerated() {
            for (xx, ch) in row.enumerated() {
                let ink: PxInk?
                switch ch {
                case "C": ink = eye
                case "c": ink = dim
                case "R": ink = red
                default: ink = nil
                }
                if let ink { out[oy + yy][ox + xx] = ink }
            }
        }
        return out
    }

    /// 光晕：身体外面一圈（8 邻域膨胀 radius 次后减去身体），返回比身体每边大 radius 的点阵。
    static func halo(_ g: PxGrid, ink: PxInk, radius: Int) -> PxGrid {
        let h = g.count, w = g.first?.count ?? 0
        let H = h + 2 * radius, W = w + 2 * radius
        var filled = [[Bool]](repeating: [Bool](repeating: false, count: W), count: H)
        for y in 0..<h { for x in 0..<w where g[y][x] != nil { filled[y + radius][x + radius] = true } }
        let body = filled
        for _ in 0..<radius {
            let cur = filled
            for y in 0..<H {
                for x in 0..<W where !cur[y][x] {
                    var hit = false
                    for dy in -1...1 { for dx in -1...1 {
                        let yy = y + dy, xx = x + dx
                        if yy >= 0, yy < H, xx >= 0, xx < W, cur[yy][xx], abs(dx) + abs(dy) == 1 { hit = true }
                    } }
                    if hit { filled[y][x] = true }
                }
            }
        }
        // radius 2 时只要外圈（内圈由 radius 1 的那层画）
        var inner = body
        if radius > 1 {
            let r1 = halo(g, ink: ink, radius: radius - 1)
            for y in 0..<r1.count { for x in 0..<(r1.first?.count ?? 0) where r1[y][x] != nil { inner[y + 1][x + 1] = true } }
        }
        var out = PxGrid(repeating: [PxInk?](repeating: nil, count: W), count: H)
        for y in 0..<H { for x in 0..<W where filled[y][x] && !inner[y][x] { out[y][x] = ink } }
        return out
    }
}
