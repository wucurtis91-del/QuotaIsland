import Foundation

let rootPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath
let root = URL(fileURLWithPath: rootPath)
let resDir = root.appendingPathComponent("Resources/Mascots")
let brokenURL = root.appendingPathComponent("Tools/mascot-check/broken.json")

var failures = 0
var counts: [MascotCharacter: Int] = [:]

for ch in MascotCharacter.allCases {
    let url = resDir.appendingPathComponent("\(ch.rawValue).json")
    do {
        let data = try Data(contentsOf: url)
        let t0 = CFAbsoluteTimeGetCurrent()
        let pack = try CompiledPack.compile(data)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        guard pack.character == ch else {
            print("FAIL \(ch.rawValue): character mismatch (\(pack.character.rawValue))")
            failures += 1
            continue
        }

        let minTicks = pack.clips.map(\.totalTicks).min() ?? 0
        let maxTicks = pack.clips.map(\.totalTicks).max() ?? 0
        counts[ch] = pack.clips.count
        print(String(format: "OK %-5s clips=%d ticks=%d..%d compile=%.2fms",
                     (ch.rawValue as NSString).utf8String!, pack.clips.count, minTicks, maxTicks, elapsedMs))

        // Every new interaction must be independently selectable at the real compact width.
        for (path, minimum) in [("burst.done", 3), ("burst.waiting", 3), ("activity.waiting", 4), ("mouse.pet", 3)] {
            guard let variants = pack.variants(path: path) else {
                failures += 1
                print("FAIL \(ch.rawValue) missing \(path)")
                continue
            }
            let reachable = Set(variants.clips.indices.map {
                PackMath.pick(variants, in: pack, roomL: 7, roomR: 7, allowed: [.collapsed, .any], rotate: $0)
            })
            if reachable.count < minimum {
                failures += 1
                print("FAIL \(ch.rawValue) only \(reachable.count) reachable variants for \(path)")
            }
        }
        let tricks = ["stage.flourish", "stage.encore"].compactMap { pack.variants(path: $0)?.clips.first }
        if Set(tricks).count != 2 || tricks.contains(where: { pack.clips[Int($0)].loop }) {
            failures += 1
            print("FAIL \(ch.rawValue) needs two distinct one-shot outing tricks")
        }

        if ch == .crab {
            if let ci = pack.clipIndex(id: "browse_solo") {
                let ext = PackMath.computeExtent(pack, clip: Int(ci))
                if ext.min != -8 || ext.max != 9 {
                    print("FAIL crab browse_solo extent expected [-8, 9], got [\(ext.min), \(ext.max)]")
                    failures += 1
                } else {
                    print("OK crab browse_solo extent=[-8, 9]")
                }
            } else {
                print("FAIL crab missing clip browse_solo")
                failures += 1
            }
        }
    } catch {
        print("FAIL \(ch.rawValue): \(error)")
        failures += 1
    }
}

// 确认反例 broken.json 必须被拒
do {
    let brokenData = try Data(contentsOf: brokenURL)
    do {
        _ = try CompiledPack.compile(brokenData)
        print("FAIL broken.json unexpectedly compiled without error")
        failures += 1
    } catch {
        print("OK broken.json rejected: \(error)")
    }
} catch {
    print("FAIL could not read broken.json: \(error)")
    failures += 1
}

if failures == 0,
   let crabN = counts[.crab],
   let robotN = counts[.robot],
   let starN = counts[.star] {
    print("PACKS OK crab=\(crabN) robot=\(robotN) star=\(starN)")
} else {
    print("PACKS FAILED \(failures)")
    exit(1)
}
