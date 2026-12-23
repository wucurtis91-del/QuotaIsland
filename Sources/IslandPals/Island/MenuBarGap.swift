import AppKit

/// 占位项该排在第几位：数越小越靠右，收进「«」的图标越多。从估计值开始一步步往右找，够用就停。
struct GapSearch: Equatable {
    enum Verdict { case settled, moved, gaveUp }
    static let step = 28.0
    /// 空出来的地方比需要的多出这么多，说明多收了两三个图标，往回放一步试试。
    static let looseSlack: CGFloat = 100

    private(set) var position: Double
    private var good: Double?
    private var bad: Double?

    init(position: Double) { self.position = position }

    mutating func observe(leadX: CGFloat, need: CGFloat) -> Verdict {
        if leadX < need {
            bad = min(bad ?? .infinity, position)
            position = good ?? position - Self.step
            return position < 40 ? .gaveUp : .moved
        }
        good = max(good ?? 0, position)
        guard leadX - need > Self.looseSlack, (bad ?? .infinity) - position > Self.step else { return .settled }
        position += Self.step
        return .moved
    }
}

protocol MenuBarGapItem: AnyObject {
    func place(position: Double, length: CGFloat)
    func resize(_ length: CGFloat)
    func remove()
}

final class StatusBarGapItem: MenuBarGapItem {
    private static let name = "QuotaIsland-gap"
    private var item: NSStatusItem?

    func place(position: Double, length: CGFloat) {
        remove()
        // 系统只在创建时读一次位置，换位置就得重建。
        UserDefaults.standard.set(position, forKey: "NSStatusItem Preferred Position \(Self.name)")
        let i = NSStatusBar.system.statusItem(withLength: length)
        i.autosaveName = Self.name
        i.isVisible = true
        i.button?.isEnabled = false
        i.button?.setAccessibilityElement(false)
        item = i
    }

    func resize(_ length: CGFloat) { if item?.length != length { item?.length = length } }

    func remove() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }
}

/// 岛亮着时，在菜单栏里占一段透明的位置。系统放不下它，就把它和它左边的图标一起收进「«」，
/// 开孔右边空出来给岛。岛收起几秒后撤掉，图标自己回来。只排自己的占位项，不碰别的应用。
final class MenuBarGap {
    enum State { case off, searching, settled, failed }
    private(set) var state = State.off
    /// 等系统重排完，量一次最左边图标的左边缘（全局坐标）。由岛窗口提供。
    var measure: ((@escaping (CGFloat?) -> Void) -> Void)?
    var onStateChange: (() -> Void)?

    private struct Target: Equatable { var need: CGFloat; var cutMaxX: CGFloat; var screenMaxX: CGFloat }
    static let key = "menuBarGapPosition"
    /// 实测超过一屏宽时系统会直接忽略它。
    private static let searchLength: CGFloat = 220
    private let bar: MenuBarGapItem
    private var search = GapSearch(position: 0)
    private var target: Target?
    private var round = 0
    private var hideWork: DispatchWorkItem?
    /// 没有占位项时图标排到哪；知道会挤，下次岛一出来就直接占位。
    private var naturalLead: CGFloat?
    /// 最近几次重新找位置的时间：一分钟里反复找，说明排不稳，图标会来回弹，这次运行就不再碰菜单栏。
    private var begins: [TimeInterval] = []
    private var blocked = false

    init(bar: MenuBarGapItem = StatusBarGapItem()) { self.bar = bar }

    func show(need: CGFloat, cutMaxX: CGFloat, screenMaxX: CGFloat, lead: CGFloat?) {
        hideWork?.cancel()
        hideWork = nil
        let t = Target(need: need, cutMaxX: cutMaxX, screenMaxX: screenMaxX)
        if t != target {
            if target != nil { remove() }
            target = t
        }
        if state == .off, let x = naturalLead ?? lead, x < need { begin() }
    }

    /// 图标自己变了（开关应用、角标变宽）。找位置的过程中不看，免得读到排了一半的结果。
    func iconsMoved(to lead: CGFloat) {
        guard let target, hideWork == nil else { return }
        switch state {
        case .off where lead < target.need, .settled where lead < target.need: begin()
        default: break
        }
    }

    func hide(after delay: TimeInterval = 30) {
        guard target != nil, hideWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let had = self.state == .settled || self.state == .searching
            self.remove()
            self.target = nil
            self.hideWork = nil
            if had { self.measure? { [weak self] x in if self?.state == .off { self?.naturalLead = x } } }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func begin() {
        guard let target, !blocked else { return }
        let now = ProcessInfo.processInfo.systemUptime
        begins = begins.filter { now - $0 < 60 } + [now]
        guard begins.count <= 3 else {
            blocked = true
            return fail()
        }
        let saved = UserDefaults.standard.double(forKey: Self.key)
        search = GapSearch(position: saved > 0 ? saved : Double(target.screenMaxX - target.need) * 0.75)
        state = .searching
        round = 0
        place()
        onStateChange?()
    }

    private func place() {
        bar.place(position: search.position, length: Self.searchLength)
        check()
    }

    private func check() {
        round += 1
        let n = round
        measure? { [weak self] x in
            guard let self, self.state == .searching, self.round == n, let target = self.target else { return }
            guard let x, n <= 16 else { return self.fail() }
            switch self.search.observe(leadX: x, need: target.need) {
            case .moved: self.place()
            case .gaveUp: self.fail()
            case .settled:
                UserDefaults.standard.set(self.search.position, forKey: Self.key)
                // 必须一直比空出来的地方长一截，不然系统放得下它，图标就全回来了。角标变宽变窄会差十几点。
                self.bar.resize(max(Self.searchLength, x - target.cutMaxX + 30))
                self.state = .settled
                slog("占位项排在 \(Int(self.search.position))，图标从 \(Int(x)) 开始，试了 \(n) 次")
                self.onStateChange?()
            }
        }
    }

    private func fail() {
        slog("占位项推不开菜单栏图标，岛改为收窄")
        remove()
        state = .failed
        onStateChange?()
    }

    private func remove() {
        bar.remove()
        round += 1
        state = .off
    }
}
