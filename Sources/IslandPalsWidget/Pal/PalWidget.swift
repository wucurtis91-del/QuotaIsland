import SwiftUI
import WidgetKit
import PalsCore

// 「小伙伴」小组件：只显示一家，吉祥物是主角。小号、中号。
// 上线时：
//   .containerBackground(for: .widget) { PalWidgetBackground(family:) }
//   .contentMarginsDisabled()、.containerBackgroundRemovable(true)
// 配置「显示哪家」：指定一家；「全部」在这里的意思是「自动」= 此刻在干活的那家，都没在干活就取剩余额度最低的那家。

enum PalWidgetSpec {
    static let kind = "com.keao.islandpals.pal-widget"
    static let families: [WidgetFamily] = [.systemSmall, .systemMedium]
}

struct PalWidgetBackground: View {
    let family: WidgetFamily
    var body: some View { PalsGlassBackground() }
}

/// 选中的那一家 + 排版要用的东西。
struct PalPick {
    let b: QBoard
    let a: QAgent?
    /// 是「自动」选出来的（不是用户指定的）。
    let auto: Bool

    static func make(_ s: WidgetQuotaSnapshot?, now: Date, config: PalsWidgetConfig, theme: PalsTheme) -> PalPick {
        if config.agent != .all {
            let b = QBoard(s, now: now, config: config, theme: theme)
            return PalPick(b: b, a: b.agents.first, auto: false)
        }
        let b = QBoard(s, now: now, config: config, theme: theme)
        // 自动：看快照里的全部（不只前三家）
        let fr = b.freshness
        let all = (s?.items ?? []).map { QAgent($0, freshness: fr, theme: theme, now: now, sameDay: b.sameDay) }
        return PalPick(b: b, a: choose(all), auto: true)
    }

    /// 此刻在干活的那家（会话多的优先，一样多取剩余少的）；都没在干活就取剩余额度最低的那家。
    static func choose(_ all: [QAgent]) -> QAgent? {
        let working = all.filter(\.working)
        if !working.isEmpty {
            return working.enumerated().min { x, y in
                let (a, b) = (x.element, y.element)
                if (a.sessions ?? 0) != (b.sessions ?? 0) { return (a.sessions ?? 0) > (b.sessions ?? 0) }
                let pa = a.minPercent ?? 101, pb = b.minPercent ?? 101
                if pa != pb { return pa < pb }
                return x.offset < y.offset
            }?.element
        }
        return all.enumerated().min { x, y in
            let pa = x.element.minPercent ?? 101, pb = y.element.minPercent ?? 101
            if pa != pb { return pa < pb }
            return x.offset < y.offset
        }?.element
    }

    /// 整块点击：一键进入偏好设置用量页。
    var tapURL: URL { PalsLinks.settingsUsage }
}

struct PalWidgetView: View {
    let snapshot: WidgetQuotaSnapshot?
    let family: WidgetFamily
    let now: Date
    var config: PalsWidgetConfig = .default
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let p = PalPick.make(snapshot, now: now, config: config, theme: theme)
        let pad: EdgeInsets = family == .systemSmall
            ? EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
            : EdgeInsets(top: 14, leading: 15, bottom: 14, trailing: 15)
        let isEmpty = p.b.freshness == .noData || p.b.missingAgent != nil || p.a == nil
        PalsFit(family: family) {
            Group {
                if p.b.freshness == .noData {
                    EmptyStage(l: p.b.l, family: family)
                } else if let missing = p.b.missingAgent {
                    EmptyStage(l: p.b.l, family: family, only: missing)
                } else if let a = p.a {
                    let v = PalView(a: a, b: p.b, auto: p.auto)
                    if family == .systemSmall { PalSmall(v: v) } else { PalMedium(v: v) }
                } else {
                    EmptyStage(l: p.b.l, family: family)
                }
            }
            .padding(pad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isEmpty ? .center : .topLeading)
        }
        .widgetURL(p.tapURL)
        .environment(\.locale, p.b.l.locale)
    }
}

// MARK: - 一家此刻的样子（两个尺寸共用）

struct PalView {
    let a: QAgent
    let b: QBoard
    let auto: Bool
    let moment: PalMoment
    let persona: PalPersona

    init(a: QAgent, b: QBoard, auto: Bool) {
        self.a = a; self.b = b; self.auto = auto
        moment = PalMoment(a)
        persona = PalPersona.of(a.id)
    }

    /// 大数字看哪个窗口：平时看主窗口；某个次级窗口告急、而且比主窗口还少时，看它（照实标出窗口名）。
    var focus: QWindow { a.focus }
    /// 除了大数字那个窗口以外的窗口（主窗口在前）。
    var rest: [QWindow] { a.rest }
    var voice: [String] { persona.voice(moment, a, b.l) }
    var detail: String? { persona.detail(moment, a, b.l) }
    var dim: Double { b.freshness.dim }
}

// MARK: - 吉祥物位图（不插值放大）

struct PalHeroFigure: View {
    let v: PalView
    let unit: CGFloat
    var roomy: Bool = false
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.pixelArtKeepsColor) private var keepOverride
    @Environment(\.palsTheme) private var theme

    var body: some View {
        let mono = mode != .fullColor
        let keep = (mode == .accented) && (keepOverride ?? PixelArtSupport.osKeepsColor)
        let flat = mono && !keep
        let grid = v.persona.scene(v.moment, look: theme.look(v.a.id), theme: theme, roomy: roomy, flat: flat)
        let w = max(1, CGFloat(grid.first?.count ?? 0) * unit)
        let h = max(1, CGFloat(grid.count) * unit)
        Group {
            if let cg = PixelArt.image(grid, mono: flat) {
                let img = Image(decorative: cg, scale: 1).interpolation(.none).resizable()
                if keep, #available(macOS 15.0, *) {
                    img.widgetAccentedRenderingMode(.fullColor).widgetAccentable()
                } else {
                    img.widgetAccentable()
                }
            }
        }
        .frame(width: w, height: h)
        .accessibilityHidden(true)
    }
}

/// 大百分数：放不下先缩一号，最后才去掉「剩余」；告急时带徽章。
struct PalReadout: View {
    let w: QWindow
    let l: QL
    let sizes: [CGFloat]
    var allowLeft: Bool = true
    var body: some View {
        QReadoutFit(w: w, l: l, sizes: sizes, allowLeft: allowLeft)
    }
}

/// 状态词一行：放不下就退到短的；都放不下就不写。
struct PalVoiceLine: View {
    let lines: [String]
    var font: Font = QW.label(10.5)
    let color: Color
    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, s in
                QT(s, font, color)
            }
            Color.clear.frame(width: 0, height: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 窗口名：全名 → 紧凑写法（「Gemini·5小时」）→ 全名在行尾省略。不退到「只剩前半截」，免得两个窗口都叫「Gemini」或「每周」。
struct PalWindowName: View {
    let raw: String
    let l: QL
    var font: Font = QW.label(10.5)
    let color: Color
    static func compact(_ s: String) -> String {
        s.replacingOccurrences(of: " · ", with: "·")
            .replacingOccurrences(of: " 小时", with: "小时")
            .replacingOccurrences(of: " 天", with: "天")
    }
    var body: some View {
        let full = l.window(raw)
        ViewThatFits(in: .horizontal) {
            QT(full, font, color)
            QT(PalWindowName.compact(full), font, color)
            QTClip(PalWindowName.compact(full), font, color)
        }
    }
}
