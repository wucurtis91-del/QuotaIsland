import AppKit
import ServiceManagement
import SwiftUI

// MARK: - 表单共用部件

struct NightGroupTitle: View {
    let icon: [String]
    let title: String
    var trailing: String? = nil
    var onTrailing: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            PixelIcon(rows: icon, px: 2, color: Night.ink2)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Night.ink)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let trailing {
                if let onTrailing {
                    Button(action: onTrailing) {
                        Text(trailing)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Night.ink2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .modifier(PalControlGlass(shape: RoundedRectangle(cornerRadius: 6, style: .continuous), selected: false))
                } else {
                    Text(trailing)
                        .font(.system(size: 11))
                        .foregroundStyle(Night.ink3)
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 20)
    }
}

struct NightFormRow<Control: View>: View {
    let title: String
    var sub: String? = nil
    var last: Bool = false
    var minHeight: CGFloat = 56
    @ViewBuilder let control: () -> Control

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Night.ink)
                        .lineLimit(1)
                    if let sub {
                        Text(sub)
                            .font(.system(size: 11))
                            .foregroundStyle(Night.ink3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                control()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: minHeight)

            if !last {
                Rectangle()
                    .fill(Night.hair)
                    .frame(height: 1)
                    .padding(.leading, 16)
            }
        }
    }
}

private struct NightPopUpMenu<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let shortTitle: (Item) -> String
    let menuTitle: (Item) -> String
    @State private var isHovered = false

    var body: some View {
        Menu {
            ForEach(items, id: \.self) { item in
                Button {
                    selection = item
                } label: {
                    if item == selection {
                        Label(menuTitle(item), systemImage: "checkmark")
                    } else {
                        Text(menuTitle(item))
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(shortTitle(selection))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Night.ink)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                PixelIcon(rows: NightGlyph.chevronUpDown, px: 2, color: isHovered ? Night.ink2 : Night.ink3)
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(isHovered ? 0.13 : 0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.white.opacity(isHovered ? 0.16 : 0.09), lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
    }
}

struct NightActionButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Night.ink)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .modifier(PalControlGlass(shape: RoundedRectangle(cornerRadius: 10, style: .continuous), selected: false))
    }
}

// MARK: - 外观页（试一试 + 灵动岛 + 玻璃与胶囊）

struct LookTabView: View {
    let store: SessionStore
    @ObservedObject var model: IslandModel
    let enabledAgents: [AgentKind]
    @ObservedObject var settings = Settings.shared

    private func placementShort(_ p: IslandPlacement) -> String {
        switch p {
        case .topCenter: return L("顶部", "Top")
        case .topLeft: return L("左上角", "Top-Left")
        case .topRight: return L("右上角", "Top-Right")
        case .bottomLeft: return L("左下角", "Bottom-Left")
        case .bottomRight: return L("右下角", "Bottom-Right")
        }
    }

    private func styleShort(_ s: StylePreference) -> String {
        switch s {
        case .auto: return L("自动", "Auto")
        case .island: return L("灵动岛", "Island")
        case .notch: return L("刘海", "Notch")
        }
    }

    private func appearanceShort(_ a: IslandAppearance) -> String {
        switch a {
        case .liquidGlass: return L("玻璃", "Glass")
        case .classicSolid: return L("纯黑", "Solid")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部：试一试
            NightGroupTitle(icon: NightGlyph.spark, title: L("试一试", "Try It"))
            Spacer().frame(height: 8)

            HStack(alignment: .center, spacing: 22) {
                NightPreviewStage(
                    enabledAgents: enabledAgents,
                    placement: settings.placement,
                    appearance: settings.appearance,
                    glassOpacity: settings.glassOpacity,
                    pillHeight: settings.pillHeight,
                    systemReserve: settings.systemReserve
                )

                VStack(alignment: .leading, spacing: 14) {
                    PalGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            NightActionButton(title: L("3 任务", "3 Tasks")) {
                                store.demo(kind: "three", agent: nil)
                            }
                            NightActionButton(title: L("Grill 弹窗", "Grill")) {
                                store.demo(kind: "grill", agent: .claude)
                            }
                            NightActionButton(title: L("完成波纹", "Done")) {
                                store.demo(kind: "done", agent: .claude)
                            }
                            NightActionButton(title: L("收起", "Clear")) {
                                store.demo(kind: "clear", agent: nil)
                            }
                        }
                    }
                    // 菜单栏图标多的时候，QuotaIsland 的小螃蟹会被挤到岛下面点不到，所以出岛演示在这里也放一份。
                    PalGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            NightActionButton(title: L("出岛：周边", "Outing: Nearby")) {
                                store.demo(kind: "outing-perimeter", agent: nil)
                            }
                            NightActionButton(title: L("出岛：满屏", "Outing: Full Screen")) {
                                store.demo(kind: "outing-fullscreen", agent: nil)
                            }
                        }
                    }
                    Text(L("在灵动岛上预演，35 秒后自动清理", "Preview on the island, auto-clears in 35s"))
                        .font(.system(size: 11))
                        .foregroundStyle(Night.ink3)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(height: 136)
            .nightPanel()

            Spacer().frame(height: 24)

            // 下半：两列玻璃表单面板
            HStack(alignment: .top, spacing: Night.gap) {
                // 左列：灵动岛
                VStack(alignment: .leading, spacing: 8) {
                    NightGroupTitle(icon: NightGlyph.island, title: L("灵动岛", "Island"))

                    VStack(spacing: 0) {
                        NightFormRow(
                            title: L("停靠位置", "Dock Placement"),
                            sub: settings.placement.isCorner
                                ? L("停靠在屏幕角落，不与系统声音胶囊冲突", "Docks in a corner, clear of the system pill")
                                : L("贴合顶部灵动岛或刘海", "Hugs top Dynamic Island or Notch")
                        ) {
                            NightPopUpMenu(
                                items: IslandPlacement.allCases,
                                selection: $settings.placement,
                                shortTitle: placementShort,
                                menuTitle: \.label
                            )
                        }

                        NightFormRow(
                            title: L("硬件形态", "Hardware Style"),
                            sub: model.geo.hasCutout
                                ? L("开孔：\(Int(model.geo.cutout.width))×\(Int(model.geo.cutout.height)) pt",
                                    "Cutout: \(Int(model.geo.cutout.width))×\(Int(model.geo.cutout.height)) pt")
                                : L("当前屏幕无开孔，顶部居中悬浮", "No cutout; floats at top center")
                        ) {
                            NightPopUpMenu(
                                items: StylePreference.allCases,
                                selection: $settings.style,
                                shortTitle: styleShort,
                                menuTitle: \.label
                            )
                        }

                        NightFormRow(
                            title: L("展开卡片材质", "Expanded Material"),
                            sub: settings.appearance.subtitle
                        ) {
                            // PalSegmented 绝不放进 PalGlassGroup
                            PalSegmented(
                                items: IslandAppearance.allCases,
                                selection: $settings.appearance,
                                hPad: 10,
                                vPad: 4
                            ) { item, on in
                                Text(appearanceShort(item))
                                    .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                                    .foregroundStyle(on ? Night.ink : Night.ink3)
                            }
                        }

                        NightFormRow(
                            title: L("界面语言", "Language"),
                            sub: L("灵动岛、设置和小组件一起切换", "Applies to Island, Settings & Widget"),
                            last: true
                        ) {
                            NightPopUpMenu(
                                items: AppLanguage.allCases,
                                selection: Binding(
                                    get: { settings.language },
                                    set: { newVal in
                                        settings.language = newVal
                                        WidgetSync.shared.syncNow(force: true)
                                    }
                                ),
                                shortTitle: \.label,
                                menuTitle: \.label
                            )
                        }
                    }
                    .nightPanel()
                }
                .frame(maxWidth: .infinity)

                // 右列：玻璃与胶囊
                VStack(alignment: .leading, spacing: 8) {
                    NightGroupTitle(
                        icon: NightGlyph.glass,
                        title: L("玻璃与胶囊", "Glass & Pill"),
                        trailing: L("恢复默认", "Reset")
                    ) {
                        settings.glassOpacity = 0.62
                        settings.pillHeight = 35
                        settings.pillOffset = 0
                        settings.systemReserve = 140
                    }

                    VStack(spacing: 0) {
                        NightFormRow(
                            title: L("玻璃暗色", "Glass Shade"),
                            sub: settings.appearance == .liquidGlass
                                ? L("玻璃底面渐黑的浓度", "Dark gradient density on glass")
                                : L("仅液态玻璃材质生效", "Only for Liquid Glass")
                        ) {
                            NightInteractiveSlider(
                                value: $settings.glassOpacity,
                                range: 0.25...0.85,
                                step: nil,
                                disabled: settings.appearance != .liquidGlass,
                                label: L("玻璃暗色", "Glass Shade")
                            ) { v in
                                "\(Int((Pal.shade(forGlassOpacity: v) * 100).rounded()))%"
                            }
                        }

                        NightFormRow(title: L("胶囊高度", "Pill Height")) {
                            NightInteractiveSlider(
                                value: $settings.pillHeight,
                                range: 26...40,
                                step: 1,
                                label: L("胶囊高度", "Pill Height")
                            ) { v in
                                "\(Int(v)) pt"
                            }
                        }

                        NightFormRow(title: L("上下微调", "Vertical Offset")) {
                            NightInteractiveSlider(
                                value: $settings.pillOffset,
                                range: -4...8,
                                step: 1,
                                label: L("上下微调", "Vertical Offset")
                            ) { v in
                                "\(Int(v)) pt"
                            }
                        }

                        NightFormRow(
                            title: L("菜单栏图标让位", "Make Room in Menu Bar"),
                            sub: L("岛亮着时，把挤到开孔旁的图标收进「«」", "Tucks crowding icons into « while the island is on")
                        ) {
                            Toggle("", isOn: $settings.tidyMenuBar)
                                .labelsHidden()
                                .toggleStyle(NightMintToggleStyle())
                        }

                        NightFormRow(title: L("系统开孔预留宽度", "Cutout Reserve Width"), last: true) {
                            NightInteractiveSlider(
                                value: $settings.systemReserve,
                                range: 80...220,
                                step: 1,
                                label: L("系统开孔预留宽度", "Cutout Reserve Width")
                            ) { v in
                                "\(Int(v)) pt"
                            }
                        }
                    }
                    .nightPanel()
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// 实时反映当前停靠位置、材质、胶囊高度与启用 AI 的夜色预览小舞台（纯静态，零定时器）。
private struct NightPreviewStage: View {
    let enabledAgents: [AgentKind]
    let placement: IslandPlacement
    let appearance: IslandAppearance
    let glassOpacity: Double
    let pillHeight: Double
    let systemReserve: Double

    private var summaryLine: String {
        let pos: String = {
            switch placement {
            case .topCenter: return L("顶部", "Top")
            case .topLeft: return L("左上角", "Top-Left")
            case .topRight: return L("右上角", "Top-Right")
            case .bottomLeft: return L("左下角", "Bottom-Left")
            case .bottomRight: return L("右下角", "Bottom-Right")
            }
        }()
        let mat = appearance == .liquidGlass
            ? L("玻璃 \(Int((Pal.shade(forGlassOpacity: glassOpacity) * 100).rounded()))%",
                "Glass \(Int((Pal.shade(forGlassOpacity: glassOpacity) * 100).rounded()))%")
            : L("纯黑", "Solid")
        return L("\(pos) · \(mat) · 胶囊 \(Int(pillHeight)) pt", "\(pos) · \(mat) · Pill \(Int(pillHeight)) pt")
    }

    var body: some View {
        let previewAgents = enabledAgents.isEmpty ? [.claude, .antigravity] : enabledAgents
        let leftAgent = previewAgents.first ?? .claude
        let rightAgent = previewAgents.count > 1 ? previewAgents.last : nil
        let scaledH = max(24, min(36, CGFloat(pillHeight) * 0.9))
        let scaledGap = max(84, min(176, CGFloat(systemReserve) * 0.9))

        let cardSample = HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(leftAgent.accent.opacity(0.85))
                .frame(width: 14, height: 4)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.white.opacity(0.28))
                .frame(width: 68, height: 4)
            Spacer(minLength: 0)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.white.opacity(0.18))
                .frame(width: 24, height: 4)
        }
        .padding(.horizontal, 12)
        .frame(width: 180, height: 30)
        .background(
            LiquidGlassSurface(
                shape: RoundedRectangle(cornerRadius: 12, style: .continuous),
                appearance: appearance,
                glassDarkness: glassOpacity,
                topBlackHeight: 0
            )
        )

        ZStack(alignment: stageAlignment) {
            ZStack {
                LinearGradient(colors: [Night.bgTop, Night.stageBottom], startPoint: .top, endPoint: .bottom)
                // 柔和底光，方便区分液态玻璃暗度与纯黑材质
                RadialGradient(
                    colors: [Night.seaGlow.opacity(0.85), Color.clear],
                    center: placement.isBottom ? .bottom : .center,
                    startRadius: 8,
                    endRadius: 150
                )
            }

            if placement.isCorner {
                VStack(alignment: placement.isRight ? .trailing : .leading, spacing: 5) {
                    if placement.isBottom {
                        cardSample
                    }
                    HStack(spacing: 10) {
                        ForEach(previewAgents, id: \.self) { a in
                            PixelSprite(agent: a, px: a == .antigravity ? 1.5 : 2)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: min(30, scaledH))
                    .background(Capsule().fill(Color.black))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(appearance == .liquidGlass ? 0.16 : 0.08), lineWidth: 0.5))
                    if !placement.isBottom {
                        cardSample
                    }
                }
                .padding(.horizontal, 12)
                .padding(placement.isBottom ? .bottom : .top, 8)
            } else {
                VStack(spacing: 6) {
                    HStack(alignment: .center, spacing: 0) {
                        PixelSprite(agent: leftAgent, px: leftAgent == .antigravity ? 1.5 : 2)
                        Spacer().frame(width: scaledGap)
                        if let rightAgent {
                            PixelSprite(agent: rightAgent, px: rightAgent == .antigravity ? 1.5 : 2)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: scaledH)
                    .background(NotchShape(radius: 12, fillet: 6).fill(Color.black))

                    cardSample
                }
            }

            Text(summaryLine)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(Night.ink4)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: placement.isBottom ? .top : .bottom)
                .padding(placement.isBottom ? .top : .bottom, 8)
        }
        .frame(width: 386, height: 104)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
        )
    }

    private var stageAlignment: Alignment {
        switch placement {
        case .topCenter: return .top
        case .topLeft: return .topLeading
        case .topRight: return .topTrailing
        case .bottomLeft: return .bottomLeading
        case .bottomRight: return .bottomTrailing
        }
    }
}

// MARK: - 交互页（与系统灵动岛共处 + 行为与偏好）

struct InteractTabView: View {
    let systemTrusted: () -> Bool
    @ObservedObject var settings = Settings.shared
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled

    var body: some View {
        let trusted = systemTrusted()

        VStack(alignment: .leading, spacing: 24) {
            // 第一组：与系统灵动岛共处 + 辅助功能权限
            VStack(alignment: .leading, spacing: 8) {
                NightGroupTitle(icon: NightGlyph.interact, title: L("与系统灵动岛（播放音乐等）共处", "System Coexistence"))
                Text(L("解决切桌面不跟随、和音乐灵动岛抢位冲突", "Resolve Space-switching and system music pill conflicts"))
                    .font(.system(size: 11))
                    .foregroundStyle(Night.ink3)
                    .padding(.horizontal, 4)

                VStack(spacing: 0) {
                    ForEach(Array(CoexistenceMode.allCases.enumerated()), id: \.element) { idx, mode in
                        let selected = settings.coexistence == mode
                        Button {
                            settings.coexistence = mode
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                // 像素风单选点
                                ZStack {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(selected ? Night.mint : Color.white.opacity(0.24), lineWidth: 1.5)
                                        .frame(width: 14, height: 14)
                                    if selected {
                                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                            .fill(Night.mint)
                                            .frame(width: 6, height: 6)
                                    }
                                }
                                .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mode.label)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Night.ink)
                                    Text(mode.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Night.ink3)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(selected ? Color.white.opacity(0.035) : Color.clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Rectangle()
                            .fill(Night.hair)
                            .frame(height: 1)
                            .padding(.leading, idx == CoexistenceMode.allCases.count - 1 ? 0 : 16)
                    }

                    // 辅助功能权限行
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("辅助功能权限", "Accessibility Permission"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Night.ink)
                            Text(trusted
                                 ? L("已授权，可精准识别系统音乐灵动岛位置并自动避让",
                                     "Granted — detects system music pill position accurately")
                                 : L("未授权：开启后才能感知系统音乐灵动岛位置",
                                     "Not granted — enable to detect system music pill"))
                                .font(.system(size: 11))
                                .foregroundStyle(trusted ? Night.mint : Color(red: 1, green: 0.62, blue: 0.52))
                        }
                        Spacer(minLength: 8)
                        if !trusted {
                            NightActionButton(title: L("去系统设置打开", "Open System Settings")) {
                                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(u)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .nightPanel()
            }

            // 第二组：行为与偏好开关
            VStack(alignment: .leading, spacing: 8) {
                NightGroupTitle(icon: NightGlyph.sliders, title: L("行为与偏好", "Behavior"))

                VStack(spacing: 0) {
                    toggleRow(
                        L("跟随当前桌面与鼠标所在屏幕", "Follow Active Space & Pointer Display"),
                        sub: L("切 Space 或跨外接屏移动时，灵动岛自动跟过去", "Moves automatically when switching Spaces or monitors"),
                        isOn: $settings.followPointerDisplay
                    )
                    toggleRow(
                        L("鼠标滑到岛上展开任务（一键大图标跳转）", "Hover Island to Expand Tasks"),
                        sub: L("有任务在跑时滑到胶囊上展开，点卡片直接跳回对应会话", "Hover the pill while tasks run to expand and jump back"),
                        isOn: $settings.hoverPeek
                    )
                    toggleRow(
                        L("展开任务卡片底部显示紧凑额度条", "Compact Quota Bar in Task Card"),
                        sub: L("在任务卡片最底留一行超细额度条", "Shows a slim quota bar at the bottom of the Tasks tab"),
                        isOn: $settings.showPeekQuotaBar
                    )
                    toggleRow(
                        L("完成后保留在列表里", "Keep Finished Sessions in List"),
                        sub: L("做完的会话留在任务页底部方便跳回，随时可一键清除", "Keeps finished sessions in the Tasks list for quick jumping until cleared"),
                        isOn: $settings.keepFinishedCards
                    )
                    toggleRow(
                        L("跨桌面 Grill / 审批自动弹出小窗", "Cross-Space Quick Reply Popup"),
                        sub: L("可在岛上回答 Codex、Antigravity 的提问。Claude 和审批请求在切走后提醒。关闭卡片可回原应用处理。", "Answer Codex and Antigravity questions here. Claude and approval prompts appear when away. Close a card to reply in the app."),
                        isOn: $settings.autoQuickReply
                    )
                    toggleRow(
                        L("任务完成时轻响提示音", "Play Sound on Task Completion"),
                        sub: nil,
                        isOn: $settings.sound
                    )
                    toggleRow(
                        L("开机自动启动", "Launch at Login"),
                        sub: nil,
                        last: true,
                        isOn: Binding(
                            get: { loginEnabled },
                            set: { newVal in
                                do {
                                    if newVal { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                                    loginEnabled = SMAppService.mainApp.status == .enabled
                                } catch {
                                    loginEnabled = SMAppService.mainApp.status == .enabled
                                }
                            }
                        )
                    )
                }
                .nightPanel()
            }

            // 第三组：出岛与鼠标互动
            VStack(alignment: .leading, spacing: 8) {
                NightGroupTitle(icon: NightGlyph.spark, title: L("出岛与鼠标互动", "Outings & Mouse"))

                VStack(spacing: 0) {
                    NightFormRow(
                        title: L("出岛", "Off-Island Outings"),
                        sub: L("吉祥物偶尔从灵动岛跑出来活动；开启系统减弱动态效果时自动停用",
                               "Mascots occasionally step out of the island; pauses when Reduce Motion is enabled")
                    ) {
                        NightPopUpMenu(
                            items: StageEscapeMode.allCases,
                            selection: $settings.stageEscapeMode,
                            shortTitle: \.shortLabel,
                            menuTitle: \.label
                        )
                    }
                    NightFormRow(
                        title: L("自动出岛间隔", "Time Between Outings"),
                        sub: L("从回岛开始计时；移到最左使用随机出岛", "Starts on return. Move fully left for spontaneous outings.")
                    ) {
                        NightInteractiveSlider(value: $settings.outingIntervalMinutes, range: 0...120, step: 1,
                                               disabled: settings.stageEscapeMode == .off,
                                               label: L("自动出岛间隔", "Time Between Outings")) { v in
                            v == 0 ? L("自动", "Auto") : L("\(Int(v)) 分", "\(Int(v)) min")
                        }
                    }
                    NightFormRow(
                        title: L("岛外停留时间", "Time Away"),
                        sub: L("自动出岛后在目的地停留的时间；手动拖出后从最后一次互动计时。选「不限时」就一直待着，拎回岛上才回去",
                               "Time at the destination. For dragged mascots, starts after the last interaction. With No Limit, it stays until you carry it back.")
                    ) {
                        NightInteractiveSlider(value: outingStayStop,
                                               range: 0...Double(Settings.outingStayStops.count - 1), step: 1,
                                               label: L("岛外停留时间", "Time Away")) { v in
                            Self.outingStayLabel(Settings.outingStayStops[min(Settings.outingStayStops.count - 1, max(0, Int(v.rounded())))])
                        }
                    }
                    toggleRow(
                        L("允许出现在截图和录屏里", "Allow in Screenshots & Recordings"),
                        sub: L("关闭时系统截图与录屏不会拍到出岛的吉祥物",
                               "When off, off-island mascots stay hidden from system captures"),
                        isOn: $settings.stageAllowCapture
                    )
                    toggleRow(
                        L("鼠标互动", "Mouse Interaction"),
                        sub: L("岛内点一下摸头、连点五下出彩蛋；出岛后可拎起与甩出",
                               "Click to pet or 5-click for an Easter egg; grab and toss mascots when off-island"),
                        last: true,
                        isOn: $settings.mouseInteractionEnabled
                    )
                }
                .nightPanel()
            }
        }
    }

    /// 停留时间滑块按档位走（不是按秒），档位从几秒到几小时，最后一档不限时。
    private var outingStayStop: Binding<Double> {
        Binding(
            get: { Double(Settings.outingStayStopIndex(for: settings.outingStaySeconds)) },
            set: { i in
                let stops = Settings.outingStayStops
                settings.outingStaySeconds = stops[min(stops.count - 1, max(0, Int(i.rounded())))]
            }
        )
    }

    static func outingStayLabel(_ seconds: Double) -> String {
        if seconds < 0 { return L("不限时", "No limit") }
        if seconds == 0 { return L("自动", "Auto") }
        if seconds < 120 { return L("\(Int(seconds)) 秒", "\(Int(seconds)) s") }
        if seconds < 3600 { return L("\(Int(seconds / 60)) 分", "\(Int(seconds / 60)) min") }
        return L("\(Int(seconds / 3600)) 小时", "\(Int(seconds / 3600)) h")
    }

    private func toggleRow(_ title: String, sub: String?, last: Bool = false, isOn: Binding<Bool>) -> some View {
        NightFormRow(title: title, sub: sub, last: last, minHeight: sub == nil ? 48 : 56) {
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(NightMintToggleStyle())
        }
    }
}

// MARK: - AI 页（各家 AI 显示配置 + 桌面小组件预览）

struct AgentsTabView: View {
    @ObservedObject var settings = Settings.shared
    @ObservedObject var monitor = MonitorHub.shared
    @ObservedObject var analytics = TokenAnalyticsStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 接入：把钩子写进各家 AI 的配置（DMG 安装的用户只能在这里接入）
            HookSetupGroup(model: HookSetupModel.shared)

            // Antigravity 在岛上点过「总是允许」的命令，可以一条条删掉
            AgyAllowListGroup()

            // 各家 AI 显示配置
            VStack(alignment: .leading, spacing: 6) {
                NightGroupTitle(
                    icon: NightGlyph.ai,
                    title: L("各家 AI 显示配置", "Agent Visibility"),
                    trailing: L("立刻刷新额度", "Refresh Quotas")
                ) {
                    MonitorModule.refreshNow()
                    analytics.refreshNow()
                    WidgetSync.shared.syncNow(force: true)
                }

                Text(L("比如现在不用 Codex，就把小组件里的 Codex 关掉，桌面只看 Claude 和 Antigravity",
                       "Toggle each agent independently for the Island and Desktop Widget"))
                    .font(.system(size: 11))
                    .foregroundStyle(Night.ink3)
                    .padding(.horizontal, 4)

                VStack(spacing: 0) {
                    // 表头
                    HStack {
                        Text(L("AI 助手", "Agent"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(L("灵动岛", "Island"))
                            .frame(width: 72, alignment: .center)
                        Text(L("桌面小组件", "Widget"))
                            .frame(width: 88, alignment: .center)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Night.ink3)
                    .padding(.horizontal, 16)
                    .frame(height: 36)

                    Rectangle().fill(Night.hair).frame(height: 1)

                    ForEach(Array(AgentKind.allCases.enumerated()), id: \.element) { idx, agent in
                        let q = monitor.ringQuota(for: agent)
                        let u = analytics.summary(for: agent)
                        let qStr = q.map {
                            L("\(localizeWindow($0.window)) 剩 \(Int($0.remainingPercent.rounded()))%",
                              "\(localizeWindow($0.window)) \(Int($0.remainingPercent.rounded()))% left")
                        } ?? L("暂无额度", "No quota")
                        let tStr = u.todayTokens > 0
                            ? L(" · 今日 \(formatTokens(u.todayTokens))", " · Today \(formatTokens(u.todayTokens))")
                            : ""

                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(agent.accent.opacity(0.16))
                                PixelSprite(agent: agent, px: agent == .antigravity ? 1.5 : 2)
                            }
                            .frame(width: 34, height: 34)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(agent.displayName)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Night.ink)
                                Text(qStr + tStr)
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(Night.ink3)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 8)

                            Toggle("", isOn: Binding(
                                get: { settings.isEnabled(agent) },
                                set: { _ in settings.toggle(agent) }
                            ))
                            .labelsHidden()
                            .toggleStyle(NightMintToggleStyle())
                            .frame(width: 72)

                            Toggle("", isOn: Binding(
                                get: { settings.isWidgetEnabled(agent) },
                                set: { _ in
                                    settings.toggleWidget(agent)
                                    WidgetSync.shared.syncNow(force: true)
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(NightMintToggleStyle())
                            .frame(width: 88)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 58)

                        if idx < AgentKind.allCases.count - 1 {
                            Rectangle()
                                .fill(Night.hair)
                                .frame(height: 1)
                                .padding(.leading, 16)
                        }
                    }
                }
                .nightPanel()
            }

            // 第二组：桌面小组件预览（新「额度」中号小组件静态缩略版，整体停在距底边 68pt 安全线以上）
            VStack(alignment: .leading, spacing: 6) {
                NightGroupTitle(
                    icon: NightGlyph.widget,
                    title: L("桌面小组件预览（已选 \(settings.enabledWidgetAgents.count) 家）",
                             "Desktop Widget Preview (\(settings.enabledWidgetAgents.count) selected)")
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text(L("在 macOS 桌面右键 →「编辑小组件」搜索「QuotaIsland」或「额度岛」即可添加到桌面",
                           "Right-click Desktop → Edit Widgets → search \"QuotaIsland\" to add"))
                        .font(.system(size: 11))
                        .foregroundStyle(Night.ink3)

                    Rectangle().fill(Night.hair).frame(height: 1)

                    WidgetMediumPreviewTile(
                        agents: settings.enabledWidgetAgents,
                        monitor: monitor,
                        analytics: analytics
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .nightPanel()
            }
        }
    }
}

/// AI 页「接入」：每家一行（状态 + 一个按钮），标题右边「一键接入全部」；按完在行里显示几秒结果。
private struct HookSetupGroup: View {
    @ObservedObject var model: HookSetupModel

    private static let warn = Color(red: 1, green: 0.62, blue: 0.52)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NightGroupTitle(
                icon: NightGlyph.plug,
                title: L("接入", "Connect"),
                trailing: L("一键接入全部", "Connect All")
            ) {
                model.installAll()
            }

            Text(L("把钩子写进各家 AI 的配置文件，灵动岛才能显示它们的任务和审批。写之前先备份原文件，只改自己那几条。",
                   "Adds hooks to each AI's config file so the island can show their tasks and approvals. Backs up the file first and only changes its own entries."))
                .font(.system(size: 11))
                .foregroundStyle(Night.ink3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)

            if let problem = model.locationProblem {
                Text(HookSetupModel.locationText(problem))
                    .font(.system(size: 11))
                    .foregroundStyle(Self.warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            VStack(spacing: 0) {
                ForEach(Array(HookAgent.allCases.enumerated()), id: \.element) { idx, agent in
                    row(agent, last: idx == HookAgent.allCases.count - 1)
                }
            }
            .nightPanel()
        }
        .onAppear { model.refresh() }
        // 页面开着时在别处改了配置（命令行里跑了安装脚本、切回来）：App 回到前台或设置窗口重新拿到键盘就再查一次。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { n in
            if !(n.object is IslandPanel) { model.refresh() }   // 岛上批准卡片拿键盘不算
        }
    }

    private func row(_ agent: HookAgent, last: Bool) -> some View {
        let status = model.statuses[agent]
        let result = model.results[agent]
        return NightFormRow(title: HookSetupModel.title(agent), sub: subText(agent, status), last: last) {
            HStack(spacing: 12) {
                Group {
                    if let result {
                        Text(HookSetupModel.resultText(result))
                            .foregroundStyle(resultColor(result.outcome))
                    } else if let status {
                        Text(HookSetupModel.stateText(status.state))
                            .foregroundStyle(stateColor(status.state))
                    }
                }
                .font(.system(size: 12))
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 300, alignment: .trailing)
                .transition(.opacity)

                if let status, let action = HookSetupModel.actionTitle(status.state) {
                    NightActionButton(title: action) {
                        model.performRowAction(agent)
                    }
                    .disabled(model.busy)
                    .opacity(model.busy ? 0.5 : 1)
                }
            }
        }
    }

    private func subText(_ agent: HookAgent, _ status: HookAgentStatus?) -> String {
        var lines = [HookSetupModel.displayPath(status?.configPath ?? HookInstaller.shared.configURL(agent).path)]
        if agent == .codex {
            lines.append(L("接入或更新后要在 Codex 里信任一次：命令行输入 /hooks，桌面版在 设置 › Hooks",
                           "After connecting or updating, trust the hooks in Codex: type /hooks in the CLI, or open Settings › Hooks in the desktop app"))
        }
        if let status, status.state == .outdated,
           let other = status.hookBinaries.first(where: { $0 != HookInstaller.shared.hookBinary }) {
            let suffix = "/Contents/MacOS/islandpals-hook"
            let app = other.hasSuffix(suffix) ? String(other.dropLast(suffix.count)) : other
            lines.append(L("现在指向另一份 App：\(HookSetupModel.displayPath(app))",
                           "Currently points to another copy: \(HookSetupModel.displayPath(app))"))
        }
        if case .invalidConfig(let p)? = status?.state {
            lines.append(HookSetupModel.problemText(p))
        }
        return lines.joined(separator: "\n")
    }

    private func stateColor(_ state: HookInstallState) -> Color {
        switch state {
        case .current: return Night.mint
        case .outdated, .invalidConfig: return Self.warn
        case .notInstalled, .toolMissing: return Night.ink3
        }
    }

    private func resultColor(_ outcome: HookOutcome) -> Color {
        switch outcome {
        case .installed, .updated, .removed: return Night.mint
        case .alreadyCurrent, .nothingToRemove, .toolMissing: return Night.ink2
        case .invalidConfig, .appNotInPlace, .writeFailed: return Self.warn
        }
    }
}

/// AI 页「Antigravity 总是允许的命令」：在岛上给 Antigravity 点过「总是允许」的命令前缀，每条可以删掉。
/// 列表存在 UserDefaults（Approvals 管），打开页面、App 回到前台、设置窗口拿到键盘时重新读。
private struct AgyAllowListGroup: View {
    @State private var prefixes: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NightGroupTitle(
                icon: NightGlyph.interact,
                title: L("Antigravity 总是允许的命令", "Antigravity Always-Allowed Commands"),
                trailing: prefixes.isEmpty ? nil : L("\(prefixes.count) 条", "\(prefixes.count)")
            )

            Text(L("以这些开头的命令，QuotaIsland 会直接替你允许；带 &&、管道等连接符的不会。",
                   "Commands starting with these are allowed by QuotaIsland for you; commands chained with &&, pipes and the like are not."))
                .font(.system(size: 11))
                .foregroundStyle(Night.ink3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                if prefixes.isEmpty {
                    Text(L("还没有。在岛上给 Antigravity 的命令点「总是允许」后，会列在这里。",
                           "None yet. Commands you mark Always Allow for Antigravity on the island are listed here."))
                        .font(.system(size: 12))
                        .foregroundStyle(Night.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .frame(minHeight: 52)
                } else {
                    ForEach(Array(prefixes.enumerated()), id: \.element) { idx, prefix in
                        row(prefix, last: idx == prefixes.count - 1)
                    }
                }
            }
            .nightPanel()
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { n in
            if !(n.object is IslandPanel) { reload() }
        }
    }

    private func row(_ prefix: String, last: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text(prefix)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Night.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(prefix)
                Spacer(minLength: 8)
                NightActionButton(title: L("删除", "Remove")) {
                    Approvals.forgetAgyAllow(prefix)
                    reload()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 48)

            if !last {
                Rectangle()
                    .fill(Night.hair)
                    .frame(height: 1)
                    .padding(.leading, 16)
            }
        }
    }

    private func reload() {
        let now = Approvals.agyAllowedPrefixes()
        if now != prefixes { prefixes = now }
    }
}

/// 设置页「AI」底部的新「额度」中号小组件静态缩略预览（照 lab/Quota/QuotaMedium 版式缩小，静态无动画，各栏等高）。
private struct WidgetMediumPreviewTile: View {
    let agents: [AgentKind]
    @ObservedObject var monitor: MonitorHub
    @ObservedObject var analytics: TokenAnalyticsStore

    private func previewAccent(_ agent: AgentKind) -> Color {
        if agent == .codex {
            return Color(red: 56.0 / 255.0, green: 168.0 / 255.0, blue: 1.0) // #38A8FF
        }
        return agent.accent
    }

    private func windows(for agent: AgentKind) -> [(title: String, percent: Double, resetsAt: Date?)] {
        let mon = monitor.quotas.filter { $0.agent == agent }
        if !mon.isEmpty {
            return mon.filter { !$0.isAwaitingRefresh }.map { ($0.window, $0.remainingPercent, $0.resetsAt) }
        }
        let extra = analytics.summary(for: agent).extraWindows.filter { ($0.resetsAt ?? .distantFuture) > Date() }
        if !extra.isEmpty {
            return extra.map { ($0.title, $0.remainingPercent, $0.resetsAt) }
        }
        if let p = monitor.ringQuota(for: agent) {
            return [(p.window, p.remainingPercent, p.resetsAt)]
        }
        return []
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Group {
            if agents.isEmpty {
                VStack(spacing: 6) {
                    PixelSprite(agent: .claude, px: 2)
                    Text(L("还没有额度数据", "No quota data yet"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Night.ink)
                    Text(L("开启任意一家 AI 即可在桌面显示", "Enable an AI above to show on Desktop"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Night.ink3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(agents.enumerated()), id: \.element) { idx, agent in
                            if idx > 0 {
                                Rectangle()
                                    .fill(Color.white.opacity(0.11))
                                    .frame(width: 1)
                                    .padding(.vertical, 2)
                                    .padding(.horizontal, 14)
                            }
                            previewColumn(agent)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    Rectangle()
                        .fill(Color.white.opacity(0.11))
                        .frame(height: 1)
                        .padding(.top, 6)
                        .padding(.bottom, 6)

                    HStack(spacing: 0) {
                        ForEach(Array(agents.enumerated()), id: \.element) { idx, agent in
                            if idx > 0 {
                                Spacer().frame(width: 29)
                            }
                            previewFooter(agent)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 126)
        .background(
            shape.fill(
                LinearGradient(
                    colors: [
                        Color(red: 29.0 / 255.0, green: 30.0 / 255.0, blue: 37.0 / 255.0),
                        Color(red: 18.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0),
                        Color(red: 11.0 / 255.0, green: 12.0 / 255.0, blue: 16.0 / 255.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        )
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.24), Color.white.opacity(0.06)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.75
            )
        )
    }

    private func previewColumn(_ agent: AgentKind) -> some View {
        let q = monitor.ringQuota(for: agent)
        let wins = windows(for: agent)
        let primaryTitle = q?.window ?? wins.first?.title ?? L("额度", "Quota")
        let pct = q?.remainingPercent ?? wins.first?.percent
        let resetsAt = q?.resetsAt ?? wins.first?.resetsAt
        let pctInt = pct.map { max(0, min(100, Int($0.rounded()))) }
        let isLow = (pctInt ?? 100) < 20
        let accent = isLow ? Night.red : previewAccent(agent)
        let secondary = wins
            .filter { $0.title != primaryTitle }
            .sorted { $0.percent < $1.percent }
            .first

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(agent.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Night.ink.opacity(0.94))
                    .lineLimit(1)
                Text(UsageNaming.statusWord(for: pct))
                    .font(.system(size: 10))
                    .foregroundStyle(Night.ink3)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 14)

            // 吉祥物站在分段额度条左端，大数字 + 「剩余」在右端
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom, spacing: 6) {
                    PixelSprite(agent: agent, px: agent == .antigravity ? 1.5 : 2)
                    Spacer(minLength: 4)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        NightMetricText(
                            text: pctInt.map { "\($0)%" } ?? "--",
                            size: agents.count >= 3 ? 18 : 22,
                            unitSize: agents.count >= 3 ? 11 : 12,
                            weight: .semibold,
                            color: isLow ? Night.red : Night.ink
                        )
                        if agents.count < 3 {
                            Text(L("剩余", "left"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Night.ink2)
                                .lineLimit(1)
                        }
                    }
                    .padding(.bottom, 2)
                }
                .frame(height: 26, alignment: .bottom)

                NightFlexBar(
                    value: max(0, min(1, (pct ?? 0) / 100)),
                    color: accent,
                    cellW: 4,
                    gap: 2,
                    height: 5,
                    off: Color.white.opacity(0.10)
                )
            }
            .padding(.top, 4)

            Text("\(localizeWindow(primaryTitle)) · \(PalUsageFormat.resetLabel(resetsAt))")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(Night.ink2)
                .lineLimit(1)
                .padding(.top, 5)

            if agents.count <= 2, let sec = secondary {
                HStack(spacing: 4) {
                    Text(localizeWindow(sec.title))
                        .font(.system(size: 10))
                        .foregroundStyle(Night.ink3)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(max(0, min(100, Int(sec.percent.rounded()))))%")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(sec.percent < 20 ? Night.red : Night.ink2)
                        .lineLimit(1)
                }
                .padding(.top, 4)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func previewFooter(_ agent: AgentKind) -> some View {
        let u = analytics.summary(for: agent)
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(L("今日", "Today"))
                .font(.system(size: 10))
                .foregroundStyle(Night.ink3)
            Text(formatTokens(u.todayTokens))
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Night.ink.opacity(0.92))
            Spacer(minLength: 4)
            if agents.count < 3 {
                Text(formatUSD(u.todayCostUSD))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Night.ink.opacity(0.92))
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 13)
    }
}
