import Foundation
import SwiftUI

/// 加载后一次性建立的枚举下标索引，保证每帧绘制不查字符串字典。
final class PackIndex {
    let pack: CompiledPack
    let activity: [Activity: Variants]
    let burst: [BurstKind: Variants]
    let moodIdle: [PalMood: Variants]
    let moodTempo: [PalMood: Float]
    let fidgetsByMood: [PalMood: [(clip: Variants, weight: Double)]]
    let eggs: [String: Variants]
    let standGrid: PixelGrid
    let standFrames: [PixelGrid]

    // 视线方向姿势下标（-1 表示未绑定）
    let eyeFront: Int32
    let eyeLeft: Int32
    let eyeRight: Int32
    let eyeUp: Int32
    let eyeDown: Int32
    let eyeUpLeft: Int32
    let eyeUpRight: Int32
    let eyeDownLeft: Int32
    let eyeDownRight: Int32

    init(_ p: CompiledPack) {
        self.pack = p

        var act: [Activity: Variants] = [:]
        for a in Activity.allCases {
            if let v = p.activity[a.rawValue] { act[a] = v }
        }
        self.activity = act

        var bst: [BurstKind: Variants] = [:]
        for k in [BurstKind.hello, .done, .archived, .restored, .deleted, .stopped, .waiting, .error, .compacting, .push] {
            if let v = p.burst[k.rawValue] { bst[k] = v }
        }
        bst[.started] = act[.thinking]
        self.burst = bst

        var mi: [PalMood: Variants] = [:]
        var mt: [PalMood: Float] = [:]
        for m in [PalMood.normal, .tired, .exhausted, .refreshed] {
            if let v = p.moodIdle[m.rawValue] { mi[m] = v }
            if let t = p.moodTempo[m.rawValue] { mt[m] = t }
        }
        self.moodIdle = mi
        self.moodTempo = mt

        var fm: [PalMood: [(clip: Variants, weight: Double)]] = [:]
        for m in [PalMood.normal, .tired, .exhausted, .refreshed] {
            fm[m] = p.fidgets.compactMap { item in
                (item.moods.isEmpty || item.moods.contains(m.rawValue)) ? (item.clip, item.weight) : nil
            }
        }
        self.fidgetsByMood = fm

        var eg: [String: Variants] = [:]
        for e in p.eggs { eg[e.id] = e.clip }
        self.eggs = eg

        self.eyeFront = p.eyes["front"] ?? p.stand
        self.eyeLeft = p.eyes["left"] ?? self.eyeFront
        self.eyeRight = p.eyes["right"] ?? self.eyeFront
        self.eyeUp = p.eyes["up"] ?? self.eyeFront
        self.eyeDown = p.eyes["down"] ?? self.eyeFront
        self.eyeUpLeft = p.eyes["upLeft"] ?? -1
        self.eyeUpRight = p.eyes["upRight"] ?? -1
        self.eyeDownLeft = p.eyes["downLeft"] ?? -1
        self.eyeDownRight = p.eyes["downRight"] ?? -1

        let grid = Self.makeGrid(p, pose: p.stand)
        self.standGrid = grid
        self.standFrames = [grid, grid, grid]
    }

    private static func makeGrid(_ p: CompiledPack, pose idx: Int32) -> PixelGrid {
        let pose = p.poses[Int(idx)]
        let colors: [Color] = p.palette.map { rgba in
            let r = Double((rgba >> 24) & 0xFF) / 255.0
            let g = Double((rgba >> 16) & 0xFF) / 255.0
            let b = Double((rgba >> 8) & 0xFF) / 255.0
            let a = Double(rgba & 0xFF) / 255.0
            return Color(red: r, green: g, blue: b, opacity: a)
        }
        var grid: PixelGrid = []
        grid.reserveCapacity(pose.h)
        for r in 0..<pose.h {
            var row: [Color?] = []
            row.reserveCapacity(pose.w)
            let base = r * pose.w
            for c in 0..<pose.w {
                let ci = pose.cells[base + c]
                row.append(ci == 0 ? nil : colors[Int(ci) - 1])
            }
            grid.append(row)
        }
        return grid
    }
}

enum MascotPacks {
    private static var loaded = false
    private static var indices: [AgentKind: PackIndex] = [:]
    private(set) static var loadedAt: Date = Date()

    /// 启动预加载（同步读三份动作包并编译，避免首帧卡顿）。
    static func preload() {
        loadOnce()
    }

    /// 首次调用时读三份文件；只在主线程。失败时该只回退手绘画法，整个进程只记一次 NSLog。
    static func loadOnce() {
        guard !loaded else { return }
        loaded = true
        loadedAt = Date()

        for ch in MascotCharacter.allCases {
            var resource = Bundle.main.url(forResource: ch.rawValue, withExtension: "json", subdirectory: "Mascots")
            #if DEBUG
            // SwiftPM test runners do not have the app bundle assembled by build.sh.
            if resource == nil {
                let root = (0..<4).reduce(URL(fileURLWithPath:#filePath)) { url,_ in url.deletingLastPathComponent() }
                let file = root.appendingPathComponent("Resources/Mascots/\(ch.rawValue).json")
                if FileManager.default.fileExists(atPath:file.path) { resource = file }
            }
            #endif
            guard let url = resource else {
                NSLog("IslandPals: 动作包 %@ 未找到，回退手绘画法", ch.rawValue)
                continue
            }
            do {
                let data = try Data(contentsOf: url)
                let pack = try CompiledPack.compile(data)
                guard pack.character == ch else {
                    NSLog("IslandPals: 动作包 %@ 角色不匹配（得到 %@），回退手绘画法", ch.rawValue, pack.character.rawValue)
                    continue
                }
                indices[ch.agent] = PackIndex(pack)
            } catch {
                NSLog("IslandPals: 动作包 %@ 加载失败，回退手绘画法：%@", ch.rawValue, String(describing: error))
            }
        }
    }

    static func pack(_ a: AgentKind) -> CompiledPack? {
        loadOnce()
        return indices[a]?.pack
    }

    static func index(_ a: AgentKind) -> PackIndex? {
        loadOnce()
        return indices[a]
    }

    static func standGrid(_ a: AgentKind) -> PixelGrid? {
        loadOnce()
        return indices[a]?.standGrid
    }

    static func standFrames(_ a: AgentKind) -> [PixelGrid]? {
        loadOnce()
        return indices[a]?.standFrames
    }

    /// 查询某只吉祥物某类 burst 片段在 60Hz 下的时长（秒）；没加载成功返回 nil。
    static func burstClipSeconds(for agent: AgentKind, kind: BurstKind, variant: Int = 0) -> Double? {
        loadOnce()
        if kind == .hello {
            guard let iCrab = indices[.claude], let iRobot = indices[.codex], let iStar = indices[.antigravity] else {
                return nil
            }
            let allowed: Set<RoomClass> = [.collapsed, .any]
            var maxTicks = 0
            for idx in [iCrab, iRobot, iStar] {
                guard let v = idx.burst[.hello] else { return nil }
                let cid = PackMath.pick(v, in: idx.pack, roomL: 7, roomR: 7, allowed: allowed, rotate: 0)
                maxTicks = max(maxTicks, idx.pack.clips[Int(cid)].totalTicks)
            }
            return Double(maxTicks) / 60.0
        }
        guard let idx = indices[agent], let v = idx.burst[kind] else { return nil }
        let cid = PackMath.pick(v, in: idx.pack, roomL: 16, roomR: 16, allowed: [.collapsed, .any, .solo], rotate: variant)
        return Double(idx.pack.clips[Int(cid)].totalTicks) / 60.0
    }

    /// 计算 burst 最终展示时长：max(原时长, min(3.4, 片段时长 + 0.2))；包未加载则用原时长。
    static func burstDuration(for agent: AgentKind, kind: BurstKind, base: Double, variant: Int = 0) -> Double {
        guard let clipSec = burstClipSeconds(for: agent, kind: kind, variant: variant) else { return base }
        return max(base, min(3.4, clipSec + 0.2))
    }
}
