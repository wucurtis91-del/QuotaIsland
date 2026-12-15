import AppKit
import Foundation
import CoreGraphics

final class MascotDirector {
    static let shared = MascotDirector()

    private static let compactAllowed: Set<RoomClass> = [.collapsed, .any, .solo]

    private enum Phase {
        case work
        case idle
        case play
    }

    private struct SessionMascot {
        var phase: Phase = .work
        var lastBase: Activity? = nil
        var lockedPlayBase: Activity = .walk
        var activeMood: PalMood = .normal
        var phaseStart: Double = 0
        var playCount: Int = 0
        var mainCursor: ClipCursor = ClipCursor()
        var mainLastCycle: Int = 0
        var oneShotCursor: ClipCursor = ClipCursor()
        var oneShotInterruptible: Bool = true
        var requestCursor: ClipCursor = ClipCursor()
        var nextFidgetAt: Double = 0
        var lastRoomL: Int = -1
        var lastRoomR: Int = -1
        var seenStamp: UInt64 = 0
    }

    private var states: [String: SessionMascot] = [:]
    private var frameStamp: UInt64 = 1
    private var lastVisibleCount: Int = 0
    private var frameClaudeCount: Int = 0
    private var lastClaudeVisibleCount: Int = 0

    // 包 05 预留状态
    private struct PendingRequest {
        let variants: Variants
        let requestedAt: Double?
        /// 指定轮到第几个变体（连击反应轮着演）；nil 时照旧按播放次数轮换
        var rotate: Int? = nil
    }
    private var detachedAgents: Set<AgentKind> = []
    private var frozenAgents: Set<AgentKind> = []
    /// 从展开面板里拖出去的那几只（按会话认，同一家开了两个会话也分得清）。
    private var detachedSessions: Set<String> = []
    private var frozenSessions: Set<String> = []
    private var pendingRequests: [AgentKind: PendingRequest] = [:]

    // 每帧缓存一次的鼠标与时钟（避免 60fps 重复查询 / 分配）
    private var frameSampled = false
    private var frameHasMouse = false
    private var frameMouseStageX: CGFloat = 0
    private var frameMouseStageY: CGFloat = 0
    private var framePinwheelTriggered = false
    private var lastMouseScreenX: CGFloat = 0
    private var lastMouseTime: Double = 0

    private var cachedMinuteBucket: Int = Int.min
    private var cachedYear: Int = 0
    private var cachedMonth: Int = 0
    private var cachedDay: Int = 0
    private var cachedHour: Int = 0
    private var cachedMinute: Int = 0
    private var cachedDayKey: String = ""

    // 彩蛋内存缓存（惰性加载 UserDefaults，触发时写回）
    private var eggsLoaded = false
    private var moltPending = false
    private var currentBundleVersion: String? = nil
    private var lastFiddlerAt: Double = 0
    private var lastIdleEggRollAt: Double = 0
    private var lastElevenElevenDay: String = ""
    private var lastBuriedTreasureAt: Double = 0
    private var lastArchiveDay: String = ""
    private var lastCoinOverflowDay: String = ""
    private var commitDay: String = ""
    private var commitCountToday: Int = 0
    private var coinOverflowPending = false
    private var lastHighTideAt: Double = 0
    private var lastRobot1234Day: String = ""
    private var uptime7dFiredThisRun = false
    private var lastPinwheelAt: Double = 0
    private var lastMirror2222Day: String = ""
    private var lastBirthdayYear: String = ""
    private var lastGeminidsNight: String = ""
    private var eclipsePending = false
    private var lastEclipseAt: Double = 0
    private var lastScreensaverCheckAt: Double = 0
    private var lastScreensaverRollAt: Double = 0
    private var screensaverFiredThisIdle = false

    private init() {}

    // MARK: - 公开接口

    /// 收起态 / 顶栏舞台里一只。返回 nil = 这只没有包，调用方走旧画法。
    func drawCompact(_ P: Painter, session s: PalSession, index i: Int, base: Activity, mood: PalMood,
                     now: Date, homeX: CGFloat, baseY: CGFloat, cell: CGFloat,
                     roomL: Int, roomR: Int, opacity: Double, isPrimary: Bool = true) -> MascotBox? {
        guard let idx = MascotPacks.index(s.agent) else { return nil }
        let pack = idx.pack

        if s.agent == .claude { frameClaudeCount += 1 }
        if (isPrimary && isDetached(s.agent)) || detachedSessions.contains(s.key) {
            return MascotBox(x: homeX, y: baseY, w: 0, h: 0)
        }
        if (isPrimary && isFrozen(s.agent)) || frozenSessions.contains(s.key) {
            P.packPose(pack, pose: pack.stand, homeX: homeX, baseY: baseY, cell: cell, flipX: false, alpha: opacity)
            return PackPainterMath.poseBox(pack.poses[Int(pack.stand)], homeX: homeX, baseY: baseY, cell: cell)
        }

        let nowT = now.timeIntervalSinceReferenceDate
        sampleFrameIfNeeded(now: now, nowT: nowT)
        ensureEggsLoaded()

        var st = states[s.key] ?? SessionMascot()
        st.seenStamp = frameStamp
        defer { states[s.key] = st }

        // 2. 包 05 的单次 request 优先放完（带时间戳的演示强制彩蛋超过 5 秒未画出来则丢弃）
        if let pending = pendingRequests.removeValue(forKey: s.agent),
           pending.requestedAt.map({ nowT - $0 <= 5.0 }) ?? true {
            st.playCount += 1
            let cid = PackMath.pick(pending.variants, in: pack, roomL: roomL, roomR: roomR,
                                    allowed: Self.compactAllowed, rotate: pending.rotate ?? (i + st.playCount))
            st.requestCursor = ClipCursor(clip: cid, start: nowT, tempo: 1.0, path: 0)
        }
        if st.requestCursor.clip >= 0 {
            let state = ClipPlayer.state(pack, st.requestCursor, now: nowT)
            if !state.finished {
                return P.packFrame(pack, clip: st.requestCursor.clip, frame: state.frame,
                                   homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
            }
            st.requestCursor.clip = -1
            st.mainCursor.start = nowT
            st.mainLastCycle = 0
        }

        let isPlayBase = (base == .walk || base == .ball || base == .dance || base == .signature)

        // 3. 正在放的单次片段（彩蛋 / 小动作）
        if st.oneShotCursor.clip >= 0 {
            if st.oneShotInterruptible && !isPlayBase {
                st.oneShotCursor.clip = -1
            } else if !st.oneShotInterruptible && base == .waiting {
                st.oneShotCursor.clip = -1
            } else {
                let state = ClipPlayer.state(pack, st.oneShotCursor, now: nowT)
                if !state.finished {
                    return P.packFrame(pack, clip: st.oneShotCursor.clip, frame: state.frame,
                                       homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
                }
                st.oneShotCursor.clip = -1
                st.mainCursor.start = nowT
                st.mainLastCycle = 0
            }
        }

        // 即时彩蛋（coin_overflow / 1234 / uptime_7d / mirror_2222）
        if base != .waiting, let egg = checkImmediateEgg(agent: s.agent, idx: idx, nowT: nowT, allowTimed: isPlayBase) {
            st.playCount += 1
            let cid = PackMath.pick(egg.variants, in: pack, roomL: roomL, roomR: roomR,
                                    allowed: Self.compactAllowed, rotate: i + st.playCount)
            st.oneShotCursor = ClipCursor(clip: cid, start: nowT, tempo: 1.0, path: 0)
            st.oneShotInterruptible = egg.interruptible
            return ClipPlayer.draw(P, pack, st.oneShotCursor, now: nowT, homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
        }

        // 星 pinwheel 彩蛋（玩耍 / 空闲阶段可触发）
        if Settings.shared.mouseInteractionEnabled && s.agent == .antigravity && isPlayBase && framePinwheelTriggered && (nowT - lastPinwheelAt) >= 20.0,
           let v = idx.eggs["pinwheel"] {
            lastPinwheelAt = nowT
            UserDefaults.standard.set(nowT, forKey: "mascot.egg.star.pinwheel")
            st.playCount += 1
            let cid = PackMath.pick(v, in: pack, roomL: roomL, roomR: roomR,
                                    allowed: Self.compactAllowed, rotate: i + st.playCount)
            st.oneShotCursor = ClipCursor(clip: cid, start: nowT, tempo: 1.0, path: 0)
            st.oneShotInterruptible = true
            return ClipPlayer.draw(P, pack, st.oneShotCursor, now: nowT, homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
        }

        // 5. 干活类 / waiting / dizzy / squish
        if !isPlayBase {
            let needSwitch = (st.phase != .work || st.lastBase != base || st.mainCursor.clip < 0)
            // Let a waiting loop finish before changing gestures.
            var changeWaitLoop = false
            if !needSwitch, base == .waiting {
                let seconds = Double(pack.clips[Int(st.mainCursor.clip)].totalTicks) / 60
                let cycles = max(1, ceil(5 / seconds))
                changeWaitLoop = nowT - st.mainCursor.start >= seconds * cycles
            }
            if needSwitch || changeWaitLoop, let v = idx.activity[base] {
                st.phase = .work
                st.lastBase = base
                st.playCount += 1
                let cid = PackMath.pick(v, in: pack, roomL: roomL, roomR: roomR,
                                        allowed: Self.compactAllowed, rotate: i + st.playCount)
                st.mainCursor = ClipCursor(clip: cid, start: nowT, tempo: 1.0, path: 0)
                st.mainLastCycle = 0
                st.lastRoomL = roomL
                st.lastRoomR = roomR
            } else if (roomL != st.lastRoomL || roomR != st.lastRoomR),
                      let v = idx.activity[base],
                      !clipFits(pack, st.mainCursor.clip, roomL: roomL, roomR: roomR) {
                st.lastRoomL = roomL
                st.lastRoomR = roomR
                let cid = PackMath.pick(v, in: pack, roomL: roomL, roomR: roomR,
                                        allowed: Self.compactAllowed, rotate: i + st.playCount)
                if cid != st.mainCursor.clip {
                    st.mainCursor = ClipCursor(clip: cid, start: nowT, tempo: 1.0, path: 0)
                    st.mainLastCycle = 0
                }
            }
            return ClipPlayer.draw(P, pack, st.mainCursor, now: nowT, homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
        }

        // 6 & 7. 玩耍阶段：前 >=10s 心情待机（含小动作与空闲彩蛋），后 >=5s 锁定 play 片段
        if st.phase == .work || st.mainCursor.clip < 0 {
            enterIdle(&st, idx: idx, mood: mood, nowT: nowT, seed: i, roomL: roomL, roomR: roomR)
        }

        if st.phase == .idle {
            if st.activeMood != mood {
                st.activeMood = mood
                if let v = idx.moodIdle[mood] {
                    st.playCount += 1
                    let cid = PackMath.pick(v, in: pack, roomL: roomL, roomR: roomR,
                                            allowed: Self.compactAllowed, rotate: i + st.playCount)
                    st.mainCursor = ClipCursor(clip: cid, start: nowT, tempo: idx.moodTempo[mood] ?? 1.0, path: 0)
                    st.mainLastCycle = 0
                    st.lastRoomL = roomL
                    st.lastRoomR = roomR
                }
            } else if (roomL != st.lastRoomL || roomR != st.lastRoomR),
                      let v = idx.moodIdle[mood],
                      !clipFits(pack, st.mainCursor.clip, roomL: roomL, roomR: roomR) {
                st.lastRoomL = roomL
                st.lastRoomR = roomR
                let cid = PackMath.pick(v, in: pack, roomL: roomL, roomR: roomR,
                                        allowed: Self.compactAllowed, rotate: i + st.playCount)
                if cid != st.mainCursor.clip {
                    st.mainCursor = ClipCursor(clip: cid, start: nowT, tempo: idx.moodTempo[mood] ?? 1.0, path: 0)
                    st.mainLastCycle = 0
                }
            }

            let clip = pack.clips[Int(st.mainCursor.clip)]
            let total = PackMath.totalTicks(clip, tempo: st.mainCursor.tempo)
            let tick = max(0, Int(floor((nowT - st.mainCursor.start) * 60.0)))
            let cycle = total > 0 ? (tick / total) : 0
            let completedLoop = cycle > st.mainLastCycle
            if completedLoop { st.mainLastCycle = cycle }

            // 空闲段彩蛋（蟹 molt / eleven_eleven / fiddler / buried_treasure / high_tide；机 screensaver_corner；星 geminids / eclipse）
            if let eggVariants = checkIdleEgg(agent: s.agent, idx: idx, state: &st, nowT: nowT) {
                st.playCount += 1
                let cid = PackMath.pick(eggVariants, in: pack, roomL: roomL, roomR: roomR,
                                        allowed: Self.compactAllowed, rotate: i + st.playCount)
                st.oneShotCursor = ClipCursor(clip: cid, start: nowT, tempo: 1.0, path: 0)
                st.oneShotInterruptible = true
                return ClipPlayer.draw(P, pack, st.oneShotCursor, now: nowT, homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
            }

            if completedLoop {
                // 待机满 >=10s 且非 tired / exhausted → 切到 play 段（锁定当前 base）
                if (nowT - st.phaseStart) >= 10.0 && mood != .tired && mood != .exhausted {
                    // 星 zero_g：轮到 signature 时 1/40 换成彩蛋
                    if s.agent == .antigravity && base == .signature && Int.random(in: 0..<40) == 0,
                       let zv = idx.eggs["zero_g"] {
                        UserDefaults.standard.set(nowT, forKey: "mascot.egg.star.zero_g")
                        st.phaseStart = nowT
                        st.playCount += 1
                        let cid = PackMath.pick(zv, in: pack, roomL: roomL, roomR: roomR,
                                                allowed: Self.compactAllowed, rotate: i + st.playCount)
                        st.oneShotCursor = ClipCursor(clip: cid, start: nowT, tempo: 1.0, path: 0)
                        st.oneShotInterruptible = true
                        return ClipPlayer.draw(P, pack, st.oneShotCursor, now: nowT, homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
                    }
                    if let v = idx.activity[base] {
                        st.phase = .play
                        st.phaseStart = nowT
                        st.lockedPlayBase = base
                        st.playCount += 1
                        let cid = PackMath.pick(v, in: pack, roomL: roomL, roomR: roomR,
                                                allowed: Self.compactAllowed, rotate: i + st.playCount)
                        st.mainCursor = ClipCursor(clip: cid, start: nowT, tempo: 1.0, path: 0)
                        st.mainLastCycle = 0
                        st.lastRoomL = roomL
                        st.lastRoomR = roomR
                        return ClipPlayer.draw(P, pack, st.mainCursor, now: nowT, homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
                    }
                } else if nowT >= st.nextFidgetAt {
                    st.nextFidgetAt = nowT + Double.random(in: 6.0...14.0)
                    if let fv = pickFidget(idx: idx, mood: mood) {
                        st.playCount += 1
                        let cid = PackMath.pick(fv, in: pack, roomL: roomL, roomR: roomR,
                                                allowed: Self.compactAllowed, rotate: i + st.playCount)
                        st.oneShotCursor = ClipCursor(clip: cid, start: nowT, tempo: 1.0, path: 0)
                        st.oneShotInterruptible = true
                        return ClipPlayer.draw(P, pack, st.oneShotCursor, now: nowT, homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
                    }
                }
            }

            // 4. 看鼠标（仅在空闲段、鼠标互动开启、指针离 body 矩形 <= 60pt）
            if Settings.shared.mouseInteractionEnabled && frameHasMouse {
                let standPose = pack.poses[Int(pack.stand)]
                let bodyBox = PackPainterMath.poseBox(standPose, homeX: homeX, baseY: baseY, cell: cell)
                let rect = CGRect(x: bodyBox.x, y: bodyBox.y, width: bodyBox.w, height: bodyBox.h)
                let cx = min(max(frameMouseStageX, rect.minX), rect.maxX)
                let cy = min(max(frameMouseStageY, rect.minY), rect.maxY)
                let dist = hypot(frameMouseStageX - cx, frameMouseStageY - cy)
                if dist <= 60.0 {
                    let eyePose = chooseEyePose(idx: idx, rect: rect, mx: frameMouseStageX, my: frameMouseStageY)
                    P.packPose(pack, pose: eyePose, homeX: homeX, baseY: baseY, cell: cell, flipX: false, alpha: opacity)
                    return PackPainterMath.poseBox(pack.poses[Int(eyePose)], homeX: homeX, baseY: baseY, cell: cell)
                }
            }

            return ClipPlayer.draw(P, pack, st.mainCursor, now: nowT, homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
        } else {
            // .play 段：锁定 lockedPlayBase，满 >=5s（或心情变疲惫）且播完一整圈后回 idle
            let clip = pack.clips[Int(st.mainCursor.clip)]
            let total = PackMath.totalTicks(clip, tempo: 1.0)
            let tick = max(0, Int(floor((nowT - st.mainCursor.start) * 60.0)))
            let cycle = total > 0 ? (tick / total) : 0
            let completedLoop = cycle > st.mainLastCycle
            if completedLoop { st.mainLastCycle = cycle }

            if completedLoop && ((nowT - st.phaseStart) >= 5.0 || mood == .tired || mood == .exhausted) {
                enterIdle(&st, idx: idx, mood: mood, nowT: nowT, seed: i, roomL: roomL, roomR: roomR)
            } else if (roomL != st.lastRoomL || roomR != st.lastRoomR),
                      let v = idx.activity[st.lockedPlayBase],
                      !clipFits(pack, st.mainCursor.clip, roomL: roomL, roomR: roomR) {
                st.lastRoomL = roomL
                st.lastRoomR = roomR
                let cid = PackMath.pick(v, in: pack, roomL: roomL, roomR: roomR,
                                        allowed: Self.compactAllowed, rotate: i + st.playCount)
                if cid != st.mainCursor.clip {
                    st.mainCursor = ClipCursor(clip: cid, start: nowT, tempo: 1.0, path: 0)
                    st.mainLastCycle = 0
                }
            }
            return ClipPlayer.draw(P, pack, st.mainCursor, now: nowT, homeX: homeX, baseY: baseY, cell: cell, opacity: opacity)
        }
    }

    func endFrame(visibleKeys: Int) {
        lastClaudeVisibleCount = frameClaudeCount
        frameClaudeCount = 0
        frameSampled = false
        framePinwheelTriggered = false

        if visibleKeys != lastVisibleCount || states.count > visibleKeys {
            let stamp = frameStamp
            states = states.filter { $0.value.seenStamp == stamp }
            lastVisibleCount = visibleKeys
        }
        frameStamp &+= 1
    }

    // MARK: - 彩蛋事件通知

    func noteCommit(_ a: AgentKind) {
        guard a == .claude else { return }
        ensureEggsLoaded()
        let day = todayString(Date())
        if commitDay != day {
            commitDay = day
            commitCountToday = 0
        }
        commitCountToday += 1
        UserDefaults.standard.set("\(commitDay)|\(commitCountToday)", forKey: "mascot.egg.crab.coin_overflow.count")
        if commitCountToday == 10 && lastCoinOverflowDay != day {
            coinOverflowPending = true
        }
    }

    func noteArchive() {
        ensureEggsLoaded()
        lastArchiveDay = todayString(Date())
        UserDefaults.standard.set(lastArchiveDay, forKey: "mascot.egg.crab.buried_treasure.archiveDay")
    }

    static func safeModeDue(_ agent:AgentKind, now:Date = Date(), roll:Int = Int.random(in:0..<200),
                            defaults:UserDefaults = .standard) -> Bool {
        let key = "mascot.egg.robot.safe_mode"
        guard agent == .codex, roll == 0,
              now.timeIntervalSince1970 - defaults.double(forKey:key) >= 86400 else { return false }
        defaults.set(now.timeIntervalSince1970,forKey:key)
        return true
    }

    func noteFinish() {
        ensureEggsLoaded()
        guard !eclipsePending else { return }
        let nowT = Date().timeIntervalSinceReferenceDate
        if lastEclipseAt > 0 && (nowT - lastEclipseAt) < 90.0 * 86400.0 {
            return
        }
        if Int.random(in: 0..<8000) == 0 {
            eclipsePending = true
            UserDefaults.standard.set(true, forKey: "mascot.egg.star.eclipse.pending")
        }
    }

    /// 今天是生日且今年尚未放过时返回 true，并立即记下今年已播。
    func consumeBirthdayIfDue(now: Date = Date()) -> Bool {
        ensureEggsLoaded()
        guard let raw = UserDefaults.standard.string(forKey: "mascot.birthday"),
              let (bMonth, bDay) = Self.parseBirthdayMMdd(raw) else {
            return false
        }
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        guard let year = comps.year, let month = comps.month, let day = comps.day else {
            return false
        }
        let isLeap: Bool
        if let feb1 = cal.date(from: DateComponents(year: year, month: 2, day: 1)),
           let range = cal.range(of: .day, in: .month, for: feb1) {
            isLeap = (range.count == 29)
        } else {
            isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
        }
        let targetDay = (bMonth == 2 && bDay == 29 && !isLeap) ? 28 : bDay
        guard month == bMonth && day == targetDay else { return false }

        let yearKey = String(format: "%04d", year)
        guard lastBirthdayYear != yearKey else { return false }
        lastBirthdayYear = yearKey
        UserDefaults.standard.set(yearKey, forKey: "mascot.egg.robot.birthday")
        return true
    }

    /// 生日卡片展示时长：生日片段时长 + 0.4 秒，最多 6 秒。
    func birthdayBurstDuration() -> Double {
        guard let idx = MascotPacks.index(.codex) else { return 3.2 }
        if let cid = MascotStage.pickBirthdayRobotClip(idx) {
            let sec = Double(idx.pack.clips[Int(cid)].totalTicks) / 60.0
            return min(6.0, sec + 0.4)
        }
        if let v = idx.burst[.hello] {
            let cid = PackMath.pick(v, in: idx.pack, roomL: 7, roomR: 7, allowed: [.collapsed, .any], rotate: 0)
            let sec = Double(idx.pack.clips[Int(cid)].totalTicks) / 60.0
            return min(6.0, sec + 0.4)
        }
        return 3.2
    }

    /// 演示入口：强制播一次指定彩蛋，不读不写任何已播记录。
    func forceEgg(_ a: AgentKind, id: String) {
        guard let idx = MascotPacks.index(a), let v = idx.eggs[id] else { return }
        pendingRequests[a] = PendingRequest(variants: v, requestedAt: Date().timeIntervalSinceReferenceDate)
    }

    // MARK: - 留给包 05 的接口

    func request(_ a: AgentKind, path: String, rotate: Int? = nil) -> Bool {
        guard let pack = MascotPacks.pack(a), let v = pack.variants(path: path) else { return false }
        pendingRequests[a] = PendingRequest(variants: v, requestedAt: nil, rotate: rotate)
        return true
    }

    func setDetached(_ a: AgentKind, _ on: Bool) {
        if on { detachedAgents.insert(a) } else { detachedAgents.remove(a) }
    }

    func isDetached(_ a: AgentKind) -> Bool {
        detachedAgents.contains(a)
    }

    func setFrozen(_ a: AgentKind, _ on: Bool) {
        if on { frozenAgents.insert(a) } else { frozenAgents.remove(a) }
    }

    func isFrozen(_ a: AgentKind) -> Bool {
        frozenAgents.contains(a)
    }

    func setDetached(session key: String, _ on: Bool) {
        if on { detachedSessions.insert(key) } else { detachedSessions.remove(key) }
    }

    func setFrozen(session key: String, _ on: Bool) {
        if on { frozenSessions.insert(key) } else { frozenSessions.remove(key) }
    }

    // MARK: - 内部逻辑

    private func enterIdle(_ st: inout SessionMascot, idx: PackIndex, mood: PalMood, nowT: Double,
                           seed: Int, roomL: Int, roomR: Int) {
        st.phase = .idle
        st.phaseStart = nowT
        st.activeMood = mood
        st.lastBase = nil
        st.playCount += 1
        if let v = idx.moodIdle[mood] {
            let cid = PackMath.pick(v, in: idx.pack, roomL: roomL, roomR: roomR,
                                    allowed: Self.compactAllowed, rotate: seed + st.playCount)
            st.mainCursor = ClipCursor(clip: cid, start: nowT, tempo: idx.moodTempo[mood] ?? 1.0, path: 0)
        } else {
            st.mainCursor = ClipCursor(clip: 0, start: nowT, tempo: 1.0, path: 0)
        }
        st.mainLastCycle = 0
        st.lastRoomL = roomL
        st.lastRoomR = roomR
        st.nextFidgetAt = nowT + Double.random(in: 6.0...14.0)
    }

    @inline(__always)
    private func clipFits(_ p: CompiledPack, _ clip: Int32, roomL: Int, roomR: Int) -> Bool {
        let ci = Int(clip)
        guard ci >= 0, ci < p.clips.count else { return false }
        let ext = p.clips[ci].extent
        return ext.min >= -roomL && ext.max <= roomR
    }

    private func sampleFrameIfNeeded(now: Date, nowT: Double) {
        guard !frameSampled else { return }
        frameSampled = true

        // 1. 鼠标（每帧读一次 NSEvent.mouseLocation）
        let rect = PixelStageView.drawingScreenRect
        if rect.width > 0 && rect.height > 0 {
            let pt = NSEvent.mouseLocation
            frameHasMouse = true
            frameMouseStageX = pt.x - rect.minX
            frameMouseStageY = rect.maxY - pt.y

            let dt = nowT - lastMouseTime
            if dt > 0.001 && dt < 0.25 {
                let vx = abs(pt.x - lastMouseScreenX) / CGFloat(dt)
                let inBand = pt.x >= rect.minX - 60 && pt.x <= rect.maxX + 60
                    && pt.y < rect.minY && pt.y >= rect.minY - 60
                if inBand && vx > 2000 {
                    framePinwheelTriggered = true
                }
            }
            lastMouseScreenX = pt.x
            lastMouseTime = nowT
        } else {
            frameHasMouse = false
        }

        // 2. 本地时间（每分钟算一次，避免每帧分配 DateComponents / 字符串）
        let bucket = Int(floor(nowT / 60.0))
        if bucket != cachedMinuteBucket {
            cachedMinuteBucket = bucket
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: now)
            cachedYear = comps.year ?? 0
            cachedMonth = comps.month ?? 0
            cachedDay = comps.day ?? 0
            cachedHour = comps.hour ?? 0
            cachedMinute = comps.minute ?? 0
            cachedDayKey = String(format: "%04d-%02d-%02d", cachedYear, cachedMonth, cachedDay)
            if screensaverFiredThisIdle && Etiquette.secondsSinceAnyInput() < 600.0 {
                screensaverFiredThisIdle = false
            }
        }
    }

    private func todayString(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    private func ensureEggsLoaded() {
        guard !eggsLoaded else { return }
        eggsLoaded = true
        let ud = UserDefaults.standard

        if let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, !ver.isEmpty {
            currentBundleVersion = ver
            if let prev = ud.string(forKey: "mascot.egg.crab.molt") {
                if prev != ver { moltPending = true }
            } else {
                ud.set(ver, forKey: "mascot.egg.crab.molt")
            }
        }
        lastFiddlerAt = ud.double(forKey: "mascot.egg.crab.fiddler")
        lastElevenElevenDay = ud.string(forKey: "mascot.egg.crab.eleven_eleven") ?? ""
        lastBuriedTreasureAt = ud.double(forKey: "mascot.egg.crab.buried_treasure")
        lastArchiveDay = ud.string(forKey: "mascot.egg.crab.buried_treasure.archiveDay") ?? ""
        lastCoinOverflowDay = ud.string(forKey: "mascot.egg.crab.coin_overflow") ?? ""
        if let savedCommit = ud.string(forKey: "mascot.egg.crab.coin_overflow.count") {
            let parts = savedCommit.split(separator: "|")
            if parts.count == 2, let count = Int(parts[1]) {
                commitDay = String(parts[0])
                commitCountToday = count
            }
        }
        lastHighTideAt = ud.double(forKey: "mascot.egg.crab.high_tide")
        lastRobot1234Day = ud.string(forKey: "mascot.egg.robot.1234") ?? ""
        lastPinwheelAt = ud.double(forKey: "mascot.egg.star.pinwheel")
        lastMirror2222Day = ud.string(forKey: "mascot.egg.star.mirror_2222") ?? ""
        lastBirthdayYear = ud.string(forKey: "mascot.egg.robot.birthday") ?? ""
        lastGeminidsNight = ud.string(forKey: "mascot.egg.star.geminids") ?? ""
        eclipsePending = ud.bool(forKey: "mascot.egg.star.eclipse.pending")
        lastEclipseAt = ud.double(forKey: "mascot.egg.star.eclipse")
    }

    private static func parseBirthdayMMdd(_ raw: String) -> (month: Int, day: Int)? {
        let bytes = Array(raw.utf8)
        guard bytes.count == 5, bytes[2] == 0x2D else { return nil } // '-'
        for idx in [0, 1, 3, 4] {
            guard bytes[idx] >= 0x30 && bytes[idx] <= 0x39 else { return nil }
        }
        let month = Int(bytes[0] - 0x30) * 10 + Int(bytes[1] - 0x30)
        let day = Int(bytes[3] - 0x30) * 10 + Int(bytes[4] - 0x30)
        let maxDays = [0, 31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard month >= 1 && month <= 12 && day >= 1 && day <= maxDays[month] else { return nil }
        return (month, day)
    }

    private func currentGeminidsNightKey() -> String? {
        guard cachedMonth == 12 else { return nil }
        if cachedDay == 13 && cachedHour >= 18 {
            return String(format: "%04d-12-13", cachedYear)
        }
        if cachedDay == 14 {
            if cachedHour < 6 { return String(format: "%04d-12-13", cachedYear) }
            if cachedHour >= 18 { return String(format: "%04d-12-14", cachedYear) }
        }
        if cachedDay == 15 && cachedHour < 6 {
            return String(format: "%04d-12-14", cachedYear)
        }
        return nil
    }

    private func checkImmediateEgg(agent: AgentKind, idx: PackIndex, nowT: Double, allowTimed: Bool) -> (variants: Variants, interruptible: Bool)? {
        switch agent {
        case .claude:
            if coinOverflowPending, let v = idx.eggs["coin_overflow"] {
                coinOverflowPending = false
                lastCoinOverflowDay = cachedDayKey
                UserDefaults.standard.set(cachedDayKey, forKey: "mascot.egg.crab.coin_overflow")
                return (v, false)
            }
        case .codex:
            guard allowTimed else { return nil }
            if cachedHour == 12 && cachedMinute == 34 && lastRobot1234Day != cachedDayKey,
               let v = idx.eggs["1234"] {
                lastRobot1234Day = cachedDayKey
                UserDefaults.standard.set(cachedDayKey, forKey: "mascot.egg.robot.1234")
                return (v, true)
            }
            if !uptime7dFiredThisRun && (nowT - MascotPacks.loadedAt.timeIntervalSinceReferenceDate) >= 7.0 * 86400.0,
               let v = idx.eggs["uptime_7d"] {
                uptime7dFiredThisRun = true
                UserDefaults.standard.set(nowT, forKey: "mascot.egg.robot.uptime_7d")
                return (v, true)
            }
        case .antigravity:
            guard allowTimed else { return nil }
            if cachedHour == 22 && cachedMinute == 22 && lastMirror2222Day != cachedDayKey,
               let v = idx.eggs["mirror_2222"] {
                lastMirror2222Day = cachedDayKey
                UserDefaults.standard.set(cachedDayKey, forKey: "mascot.egg.star.mirror_2222")
                return (v, true)
            }
        }
        return nil
    }

    private func checkIdleEgg(agent: AgentKind, idx: PackIndex, state: inout SessionMascot, nowT: Double) -> Variants? {
        switch agent {
        case .claude:
            if moltPending, let ver = currentBundleVersion, let v = idx.eggs["molt"] {
                moltPending = false
                UserDefaults.standard.set(ver, forKey: "mascot.egg.crab.molt")
                return v
            }
            if cachedHour == 11 && cachedMinute == 11 && lastElevenElevenDay != cachedDayKey,
               let v = idx.eggs["eleven_eleven"] {
                lastElevenElevenDay = cachedDayKey
                UserDefaults.standard.set(cachedDayKey, forKey: "mascot.egg.crab.eleven_eleven")
                return v
            }

            // 概率型彩蛋每秒全局检一次，按实际经过时间折算每分钟概率
            if lastIdleEggRollAt == 0 {
                lastIdleEggRollAt = nowT
                return nil
            }
            let dt = nowT - lastIdleEggRollAt
            guard dt >= 1.0 else { return nil }
            lastIdleEggRollAt = nowT
            let minutes = min(dt, 60.0) / 60.0

            let claudeCount = max(frameClaudeCount, lastClaudeVisibleCount)
            if claudeCount >= 2 && (nowT - lastFiddlerAt) >= 3600.0,
               let v = idx.eggs["fiddler"] {
                let p = 1.0 - pow(1.0 - 1.0 / 10.0, minutes)
                if Double.random(in: 0..<1) < p {
                    lastFiddlerAt = nowT
                    UserDefaults.standard.set(nowT, forKey: "mascot.egg.crab.fiddler")
                    return v
                }
            }
            if lastArchiveDay == cachedDayKey && (nowT - lastBuriedTreasureAt) >= 86400.0,
               let v = idx.eggs["buried_treasure"] {
                let p = 1.0 - pow(1.0 - 1.0 / 300.0, minutes)
                if Double.random(in: 0..<1) < p {
                    lastBuriedTreasureAt = nowT
                    UserDefaults.standard.set(nowT, forKey: "mascot.egg.crab.buried_treasure")
                    return v
                }
            }
            if (nowT - lastHighTideAt) >= 86400.0,
               let v = idx.eggs["high_tide"] {
                let p = 1.0 - pow(1.0 - 1.0 / 400.0, minutes)
                if Double.random(in: 0..<1) < p {
                    lastHighTideAt = nowT
                    UserDefaults.standard.set(nowT, forKey: "mascot.egg.crab.high_tide")
                    return v
                }
            }
            return nil

        case .codex:
            if (nowT - lastScreensaverCheckAt) < 1.0 { return nil }
            lastScreensaverCheckAt = nowT
            let idleSec = Etiquette.secondsSinceAnyInput()
            if idleSec < 600.0 {
                screensaverFiredThisIdle = false
                return nil
            }
            guard !screensaverFiredThisIdle, idleSec > 600.0 else { return nil }
            guard (nowT - lastScreensaverRollAt) >= 20.0 else { return nil }
            lastScreensaverRollAt = nowT
            if Int.random(in: 0..<40) == 0, let v = idx.eggs["screensaver_corner"] {
                screensaverFiredThisIdle = true
                return v
            }
            return nil

        case .antigravity:
            if eclipsePending, let v = idx.eggs["eclipse"] {
                eclipsePending = false
                lastEclipseAt = nowT
                UserDefaults.standard.removeObject(forKey: "mascot.egg.star.eclipse.pending")
                UserDefaults.standard.set(nowT, forKey: "mascot.egg.star.eclipse")
                return v
            }
            if let night = currentGeminidsNightKey(), lastGeminidsNight != night,
               let v = idx.eggs["geminids"] {
                lastGeminidsNight = night
                UserDefaults.standard.set(night, forKey: "mascot.egg.star.geminids")
                return v
            }
            return nil
        }
    }

    private func pickFidget(idx: PackIndex, mood: PalMood) -> Variants? {
        guard let list = idx.fidgetsByMood[mood], !list.isEmpty else { return nil }
        var total = 0.0
        for item in list { total += item.weight }
        guard total > 0 else { return nil }
        var r = Double.random(in: 0..<total)
        for item in list {
            r -= item.weight
            if r <= 0 { return item.clip }
        }
        return list.last?.clip
    }

    private func chooseEyePose(idx: PackIndex, rect: CGRect, mx: CGFloat, my: CGFloat) -> Int32 {
        if rect.contains(CGPoint(x: mx, y: my)) {
            return idx.eyeFront
        }
        let dx = mx - rect.midX
        let dy = my - rect.midY
        let ax = abs(dx)
        let ay = abs(dy)
        let hi = max(ax, ay)
        let lo = min(ax, ay)
        if hi > 0 && lo >= hi * 0.4 {
            let diag: Int32
            if dy < 0 {
                diag = dx < 0 ? idx.eyeUpLeft : idx.eyeUpRight
            } else {
                diag = dx < 0 ? idx.eyeDownLeft : idx.eyeDownRight
            }
            if diag >= 0 { return diag }
        }
        if ax >= ay {
            return dx < 0 ? idx.eyeLeft : idx.eyeRight
        } else {
            return dy < 0 ? idx.eyeUp : idx.eyeDown
        }
    }
}

// MARK: - 无状态舞台（角落气泡 / 事件大动画 / 迷你小图）

enum MascotStage {
    private static let bubbleAllowed: Set<RoomClass> = [.collapsed, .any]
    private static let burstAllowed: Set<RoomClass> = [.collapsed, .any, .solo]

    static func bubble(_ P: Painter, size: CGSize, now: Date, session: PalSession, mood: PalMood) -> Bool {
        guard let idx = MascotPacks.index(session.agent) else { return false }
        let pack = idx.pack
        let stand = pack.poses[Int(pack.stand)]

        P.rect(0, 0, size.width, size.height, .black)

        let cell = min(2, (size.height - 7) / CGFloat(stand.h))
        let homeX = (size.width - CGFloat(stand.w) * cell) / 2 + CGFloat(stand.ax) * cell
        let baseY = (size.height + CGFloat(stand.h) * cell) / 2 - CGFloat(stand.ay) * cell

        let variants: Variants?
        let tempo: Float
        let startT: Double
        if session.waiting {
            variants = idx.activity[.waiting]
            tempo = 1.0
            startT = session.activityAt.timeIntervalSinceReferenceDate
        } else {
            variants = idx.moodIdle[mood]
            tempo = idx.moodTempo[mood] ?? 1.0
            startT = session.enteredAt.timeIntervalSinceReferenceDate
        }
        if let v = variants {
            let cid = PackMath.pick(v, in: pack, roomL: 7, roomR: 7, allowed: bubbleAllowed, rotate: 0)
            let cursor = ClipCursor(clip: cid, start: startT, tempo: tempo, path: 0)
            ClipPlayer.draw(P, pack, cursor, now: now.timeIntervalSinceReferenceDate,
                            homeX: homeX, baseY: baseY, cell: cell, opacity: 1.0)
        } else {
            P.packPose(pack, pose: pack.stand, homeX: homeX, baseY: baseY, cell: cell, flipX: false, alpha: 1.0)
        }

        if session.waiting {
            P.circle(size.width - 5, 5, 4, MascotRenderer.red)
        }
        return true
    }

    static func pickBirthdayRobotClip(_ idx: PackIndex) -> Int32? {
        guard let bv = idx.eggs["birthday"] else { return nil }
        let cid = PackMath.pick(bv, in: idx.pack, roomL: 7, roomR: 7, allowed: bubbleAllowed, rotate: 0)
        let c = idx.pack.clips[Int(cid)]
        guard bubbleAllowed.contains(c.room) && c.extent.min >= -7 && c.extent.max <= 7 else { return nil }
        return cid
    }

    static func burst(_ P: Painter, burst: Burst, size: CGSize, now: Date) -> Bool {
        let nowT = now.timeIntervalSinceReferenceDate
        let startT = burst.start.timeIntervalSinceReferenceDate
        let baseY = size.height - 8

        if burst.kind == .hello {
            guard let iCrab = MascotPacks.index(.claude),
                  let iRobot = MascotPacks.index(.codex),
                  let iStar = MascotPacks.index(.antigravity) else {
                return false
            }
            let cell: CGFloat = 3
            let centerHome = ((size.width - cell) / 2).rounded(.down)
            let spacing: CGFloat = 14 * cell
            let trio: [(AgentKind, PackIndex, CGFloat)] = [
                (.claude, iCrab, centerHome - spacing),
                (.codex, iRobot, centerHome),
                (.antigravity, iStar, centerHome + spacing),
            ]
            for (agent, idx, hx) in trio {
                let pack = idx.pack
                var chosenCid: Int32? = nil
                if burst.isBirthday && agent == .codex {
                    chosenCid = pickBirthdayRobotClip(idx)
                }
                if chosenCid == nil, let v = idx.burst[.hello] {
                    chosenCid = PackMath.pick(v, in: pack, roomL: 7, roomR: 7, allowed: bubbleAllowed, rotate: 0)
                }
                if let cid = chosenCid {
                    let cursor = ClipCursor(clip: cid, start: startT, tempo: 1.0, path: 0)
                    let st = ClipPlayer.state(pack, cursor, now: nowT)
                    if st.finished {
                        P.packPose(pack, pose: pack.stand, homeX: hx, baseY: baseY, cell: cell, flipX: false, alpha: 1.0)
                    } else {
                        P.packFrame(pack, clip: cid, frame: st.frame, homeX: hx, baseY: baseY, cell: cell, opacity: 1.0)
                    }
                } else {
                    P.packPose(pack, pose: pack.stand, homeX: hx, baseY: baseY, cell: cell, flipX: false, alpha: 1.0)
                }
            }
            return true
        }

        guard let idx = MascotPacks.index(burst.agent),
              let v = burst.moment == .safeMode ? idx.eggs["safe_mode"] : idx.burst[burst.kind] else {
            return false
        }
        let pack = idx.pack
        let cell: CGFloat = 4
        let homeX = ((size.width - cell) / 2).rounded(.down)
        let roomL = max(0, Int(floor(homeX / cell)))
        let roomR = max(0, Int(floor((size.width - homeX) / cell)) - 1)
        let cid = PackMath.pick(v, in: pack, roomL: roomL, roomR: roomR, allowed: burstAllowed, rotate: burst.animationVariant)
        let cursor = ClipCursor(clip: cid, start: startT, tempo: 1.0, path: 0)
        let st = ClipPlayer.state(pack, cursor, now: nowT)
        if st.finished {
            P.packPose(pack, pose: pack.stand, homeX: homeX, baseY: baseY, cell: cell, flipX: false, alpha: 1.0)
        } else {
            P.packFrame(pack, clip: cid, frame: st.frame, homeX: homeX, baseY: baseY, cell: cell, opacity: 1.0)
        }
        return true
    }

    static func mini(_ P: Painter, size: CGSize, agent: AgentKind) -> Bool {
        guard let pack = MascotPacks.pack(agent) else { return false }
        let stand = pack.poses[Int(pack.stand)]
        let cell = min(2.2, min((size.width - 2) / CGFloat(stand.w), (size.height - 2) / CGFloat(stand.h)))
        let homeX = (size.width - CGFloat(stand.w) * cell) / 2 + CGFloat(stand.ax) * cell
        let baseY = size.height - 1 - CGFloat(stand.ay) * cell
        P.packPose(pack, pose: pack.stand, homeX: homeX, baseY: baseY, cell: cell, flipX: false, alpha: 1.0)
        return true
    }
}
