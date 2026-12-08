import SwiftUI

// MARK: - 夜岛色彩与尺度令牌

enum Night {
    static let windowWidth: CGFloat = 880
    static let windowHeight: CGFloat = 620
    static let margin: CGFloat = 24
    static let contentTop: CGFloat = 58
    static let dockHeight: CGFloat = 44
    static let dockBottom: CGFloat = 16
    static let gap: CGFloat = 12

    static let bgTop = Color(red: 10.0 / 255.0, green: 13.0 / 255.0, blue: 19.0 / 255.0)      // #0A0D13
    static let bgBottom = Color(red: 14.0 / 255.0, green: 20.0 / 255.0, blue: 32.0 / 255.0)   // #0E1420
    static let seaGlow = Color(red: 22.0 / 255.0, green: 35.0 / 255.0, blue: 58.0 / 255.0)    // #16233A
    static let stageBottom = Color(red: 17.0 / 255.0, green: 26.0 / 255.0, blue: 41.0 / 255.0) // #111A29
    static let dockFill = Color(red: 21.0 / 255.0, green: 26.0 / 255.0, blue: 36.0 / 255.0)   // #151A24

    static let mint = Color(red: 124.0 / 255.0, green: 246.0 / 255.0, blue: 217.0 / 255.0)    // #7CF6D9
    static let red = Pal.alert                                                                 // #E24B4A

    static let ink = Color.white
    static let ink2 = Color.white.opacity(0.64)
    static let ink3 = Color.white.opacity(0.42)
    static let ink4 = Color.white.opacity(0.28)
    static let hair = Color.white.opacity(0.08)
    static let tickOff = Color.white.opacity(0.10)
}

// MARK: - 像素图标（2pt 网格）

enum NightGlyph {
    static let usage = [
        "......X",
        "......X",
        "....X.X",
        "....X.X",
        "..X.X.X",
        "..X.X.X",
        "X.X.X.X",
    ]
    static let look = [
        "XXXXXXX",
        "X.XXX.X",
        "X.....X",
        "X.....X",
        "X.....X",
        "X.....X",
        "XXXXXXX",
    ]
    static let interact = [
        "XXXX...",
        "X..X...",
        "X.XXXX.",
        "XXX..X.",
        "..X..X.",
        "..XXXX.",
        ".......",
    ]
    static let ai = [
        ".XXXXX.",
        "X.....X",
        "X.X.X.X",
        "X.....X",
        ".XXXXX.",
        "...X...",
        "..XXX..",
    ]
    static let power = [
        "...X...",
        ".X.X.X.",
        "X..X..X",
        "X.....X",
        "X.....X",
        ".X...X.",
        "..XXX..",
    ]
    static let refresh = [
        "..XXX.X",
        ".X...XX",
        "X...XXX",
        "X......",
        "X.....X",
        ".X...X.",
        "..XXX..",
    ]
    static let all = [
        "XX.XX",
        "XX.XX",
        ".....",
        "XX.XX",
        "XX.XX",
    ]
    static let chevron = [
        "X...X",
        ".X.X.",
        "..X..",
    ]
    static let chevronUpDown = [
        ".X.",
        "XXX",
        "...",
        "XXX",
        ".X.",
    ]
    static let spark = [
        "...X...",
        "...X...",
        "...X...",
        "XXX.XXX",
        "...X...",
        "...X...",
        "...X...",
    ]
    static let island = [
        "XXXXXXX",
        ".XXXXX.",
        ".......",
        ".......",
        "X.....X",
        "X.....X",
        "XXXXXXX",
    ]
    static let glass = [
        "XXXXXXX",
        "X....XX",
        "X...X.X",
        "X..X..X",
        "X.X...X",
        "XX....X",
        "XXXXXXX",
    ]
    static let sliders = [
        ".X.....",
        "XXXXXXX",
        ".X.....",
        ".......",
        ".....X.",
        "XXXXXXX",
        ".....X.",
    ]
    static let widget = [
        "XXX.XXX",
        "X.X.X.X",
        "XXX.XXX",
        ".......",
        "XXXXXXX",
        "X.....X",
        "XXXXXXX",
    ]
    /// 插头：AI 页「接入」。
    static let plug = [
        "..X.X..",
        "..X.X..",
        ".XXXXX.",
        ".X...X.",
        "..XXX..",
        "...X...",
        "...X...",
    ]
}

// MARK: - 夜色背景（静态，零重绘）

struct NightBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Night.bgTop, Night.bgBottom], startPoint: .top, endPoint: .bottom)

            // 极暗海平线微光
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: Night.seaGlow.opacity(0.45), location: 0.5),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 120)
            .position(x: Night.windowWidth / 2, y: 392)

            // 24 颗固定位置的 2pt 网格像素星点
            Canvas(rendersAsynchronously: false) { gc, _ in
                var seed: UInt64 = 0x9E3779B97F4A7C15
                func rnd() -> Double {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    return Double(seed >> 33) / Double(1 << 31)
                }
                for _ in 0..<24 {
                    let x = (rnd() * Double(Night.windowWidth) / 2).rounded(.down) * 2
                    let y = (rnd() * 48 / 2).rounded(.down) * 2 + 4
                    let big = rnd() > 0.82
                    let a = 0.10 + rnd() * 0.15
                    let s: CGFloat = big ? 2 : 1
                    gc.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(Color.white.opacity(a)))
                }
            }
        }
        .frame(width: Night.windowWidth, height: Night.windowHeight)
        .allowsHitTesting(false)
    }
}

// MARK: - 夜岛玻璃面板修饰器

struct NightPanelModifier: ViewModifier {
    var radius: CGFloat = 22
    var highlighted: Bool = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(Color.white.opacity(0.045)))
            .overlay(
                shape.strokeBorder(
                    Color.white.opacity(highlighted ? 0.16 : 0.10),
                    lineWidth: 0.5
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.08), location: 0),
                            .init(color: .clear, location: 0.06),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            )
    }
}

extension View {
    func nightPanel(radius: CGFloat = 22, highlighted: Bool = false) -> some View {
        modifier(NightPanelModifier(radius: radius, highlighted: highlighted))
    }
}

// MARK: - 系统字体大数字（数字与单位分号，等宽数字）

struct NightMetricText: View {
    let text: String
    var size: CGFloat = 28
    var unitSize: CGFloat? = nil
    var weight: Font.Weight = .semibold
    var color: Color = Night.ink

    private var split: (number: String, unit: String) {
        guard let last = text.last, last == "%" || last == "K" || last == "M" || last == "B" || last == "T" else {
            return (text, "")
        }
        return (String(text.dropLast()), String(last))
    }

    var body: some View {
        let parts = split
        let uSize = unitSize ?? max(11, (size * 0.62).rounded())
        HStack(alignment: .firstTextBaseline, spacing: parts.unit == "%" ? 1.5 : 1) {
            Text(parts.number)
                .font(.system(size: size, weight: weight, design: .rounded).monospacedDigit())
                .foregroundStyle(color)
                .tracking(-0.3)
            if !parts.unit.isEmpty {
                Text(parts.unit)
                    .font(.system(size: uSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(color.opacity(0.76))
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 像素刻度条与地平线

struct NightPixBar: View {
    let value: Double
    var color: Color
    var cellW: CGFloat = 2
    var gap: CGFloat = 3
    var height: CGFloat = 8
    var count: Int
    var off: Color = Night.tickOff

    var body: some View {
        let v = max(0, min(1, value))
        let filled = v <= 0 ? 0 : max(1, Int((Double(count) * v).rounded()))
        Canvas(rendersAsynchronously: false) { gc, _ in
            var on = Path(), offPath = Path()
            for i in 0..<count {
                let r = CGRect(x: CGFloat(i) * (cellW + gap), y: 0, width: cellW, height: height)
                if i < filled { on.addRect(r) } else { offPath.addRect(r) }
            }
            gc.fill(offPath, with: .color(off))
            gc.fill(on, with: .color(color))
        }
        .frame(width: CGFloat(count) * (cellW + gap) - gap, height: height)
    }
}

struct NightFlexBar: View {
    let value: Double
    var color: Color
    var cellW: CGFloat = 2
    var gap: CGFloat = 3
    var height: CGFloat = 8
    var off: Color = Night.tickOff

    var body: some View {
        GeometryReader { geo in
            let n = max(4, Int((geo.size.width + gap) / (cellW + gap)))
            NightPixBar(value: value, color: color, cellW: cellW, gap: gap, height: height, count: n, off: off)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: height)
    }
}

/// 吉祥物脚下 2pt 网格的渐隐地平线。
struct NightHorizon: View {
    let color: Color
    let width: CGFloat

    var body: some View {
        Canvas(rendersAsynchronously: false) { gc, _ in
            let n = max(4, Int(width / 2))
            for i in 0..<n {
                let edge = min(i, n - 1 - i)
                let a: Double = edge >= 4 ? 0.55 : (edge >= 2 ? (i % 2 == 0 ? 0.40 : 0) : (i % 2 == 0 ? 0.20 : 0))
                if a > 0 {
                    gc.fill(Path(CGRect(x: CGFloat(i) * 2, y: 0, width: 2, height: 2)), with: .color(color.opacity(a)))
                }
            }
        }
        .frame(width: width, height: 2)
    }
}

/// 静态像素吉祥物站在自己的地平线上（不启动定时器或 60fps 时钟）。
struct NightStandingMascot: View {
    let agent: AgentKind
    var px: CGFloat
    var horizonWidth: CGFloat = 52

    var body: some View {
        VStack(spacing: 2) {
            PixelSprite(agent: agent, px: px)
            NightHorizon(color: agent.accent, width: horizonWidth)
        }
    }
}

extension AgentKind {
    /// 卡片中让三只吉祥物视觉高度接近 ~36-40pt 的整数倍像素格尺寸。
    var nightBlockPx: CGFloat {
        switch self {
        case .claude: return 4      // 11x8 -> 44x32
        case .codex: return 4       // 11x10 -> 44x40
        case .antigravity: return 3 // 13x13 -> 39x39
        }
    }

    /// 聚焦整宽卡片中的放大像素格尺寸。
    var nightFocusedPx: CGFloat {
        switch self {
        case .claude: return 6      // 66x48
        case .codex: return 5       // 55x50
        case .antigravity: return 4 // 52x52
        }
    }

    /// 顶部小岛中的像素格尺寸。
    var nightIslandPx: CGFloat {
        switch self {
        case .claude: return 3      // 33x24
        case .codex: return 2       // 22x20
        case .antigravity: return 2 // 26x26
        }
    }

    /// 顶部小岛聚焦态下未选中 AI 的缩略尺寸（整数倍像素格）。
    var nightIslandDimPx: CGFloat {
        switch self {
        case .claude: return 1
        case .codex: return 1
        case .antigravity: return 1
        }
    }
}

// MARK: - 文本切换器（每天 / 每周 / 累计，选中下方 2pt 薄荷像素线）

struct NightWordSwitch<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ForEach(items, id: \.self) { item in
                let selected = item == selection
                Button {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : PalMotion.lensLead) {
                        selection = item
                    }
                } label: {
                    VStack(spacing: 4) {
                        Text(title(item))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(selected ? Night.ink : Night.ink3)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Color.clear
                            .frame(width: 22, height: 2)
                            .matchedGeometryEffect(id: item, in: ns, isSource: true)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background {
            NightPixBar(
                value: 1,
                color: Night.mint,
                cellW: 2,
                gap: 2,
                height: 2,
                count: 6,
                off: .clear
            )
            .matchedGeometryEffect(id: selection, in: ns, isSource: false)
        }
    }
}

// MARK: - 薄荷色开关

struct NightMintToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) {
                configuration.isOn.toggle()
            }
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Night.mint.opacity(0.85) : Color.white.opacity(0.14))
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .padding(1)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
            }
            .frame(width: 36, height: 20)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 可交互像素刻度滑块

struct NightInteractiveSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var disabled: Bool = false
    var label: String = ""
    let formatValue: (Double) -> String

    private let count = 30
    private let pitch: CGFloat = 5
    private var trackWidth: CGFloat { CGFloat(count) * pitch - 1 }

    private var frac: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return max(0, min(1, (value - range.lowerBound) / span))
    }

    private func stepDelta() -> Double {
        if let step, step > 0 { return step }
        return (range.upperBound - range.lowerBound) / Double(count)
    }

    private func adjust(by delta: Double) {
        guard !disabled else { return }
        var next = value + delta
        if let step, step > 0 {
            next = (next / step).rounded() * step
        }
        next = max(range.lowerBound, min(range.upperBound, next))
        if next != value {
            value = next
        }
    }

    private func update(forX x: CGFloat) {
        guard !disabled else { return }
        let ratio = max(0, min(1, Double(x / trackWidth)))
        var next = range.lowerBound + ratio * (range.upperBound - range.lowerBound)
        if let step, step > 0 {
            next = (next / step).rounded() * step
        }
        next = max(range.lowerBound, min(range.upperBound, next))
        if next != value {
            value = next
        }
    }

    var body: some View {
        let filled = Int((Double(count) * frac).rounded())
        HStack(spacing: 12) {
            Canvas(rendersAsynchronously: false) { gc, _ in
                var on = Path(), off = Path()
                let y0: CGFloat = 5
                for i in 0..<count {
                    let r = CGRect(x: CGFloat(i) * pitch, y: y0 + 2, width: 2, height: 8)
                    if i < filled { on.addRect(r) } else { off.addRect(r) }
                }
                gc.fill(off, with: .color(Color.white.opacity(0.14)))
                gc.fill(on, with: .color(Color.white.opacity(disabled ? 0.35 : 0.78)))
                let tx = max(0, min(trackWidth - 4, CGFloat(filled) * pitch - 1))
                gc.fill(Path(CGRect(x: tx, y: y0, width: 4, height: 12)), with: .color(Color.white.opacity(disabled ? 0.45 : 0.92)))
            }
            .frame(width: trackWidth, height: 22)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in update(forX: g.location.x) }
            )

            Text(formatValue(value))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(disabled ? Night.ink3 : Night.ink)
                .frame(width: 48, alignment: .trailing)
                .lineLimit(1)
        }
        .opacity(disabled ? 0.55 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(formatValue(value))
        .accessibilityAdjustableAction { dir in
            guard !disabled else { return }
            let d = stepDelta()
            switch dir {
            case .increment: adjust(by: d)
            case .decrement: adjust(by: -d)
            @unknown default: break
            }
        }
        .disabled(disabled)
        .focusable(!disabled)
        .onKeyPress(.leftArrow) {
            guard !disabled else { return .ignored }
            adjust(by: -stepDelta())
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard !disabled else { return .ignored }
            adjust(by: stepDelta())
            return .handled
        }
    }
}
