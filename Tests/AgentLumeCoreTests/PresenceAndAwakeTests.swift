/// Display targeting, presence, the revisit queue and keep-awake leases.

import Foundation
import Darwin
import SQLite3
import AppKit
import AgentLumeCore

extension TestSpec {
    static let presenceAndAwakeCases: [TestCase] = [

        // MARK: - v1.2: display targeting

        TestCase("displayTargetSelection") { t in
            t.equal(DisplayTarget.allCases.count, 3, "three targets")
            t.equal(DisplayTarget.resolve("cursor"), .cursor, "lowercase value")
            t.equal(DisplayTarget.resolve("  MAIN "), .main, "trimmed and lowercased")
            t.equal(DisplayTarget.resolve("ALL"), .all, "uppercase value")
            t.isNil(DisplayTarget.resolve("secondary"), "unknown target is nil")
            t.isNil(DisplayTarget.resolve(""), "empty target is nil")
            t.equal(DisplayTarget.cursor.rawValue, "cursor", "raw value round trip")

            let frames = [
                CGRect(x: 0, y: 0, width: 1920, height: 1080),
                CGRect(x: 1920, y: 0, width: 1280, height: 800),
            ]
            t.equal(DisplayTarget.selectIndices(frames: frames, target: .all, mouseLocation: nil, mainIndex: 0), [0, 1], "all keeps screen order")
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .cursor, mouseLocation: CGPoint(x: 2000, y: 100), mainIndex: 0),
                [1],
                "cursor hits the secondary display"
            )
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .cursor, mouseLocation: CGPoint(x: 50, y: 50), mainIndex: 1),
                [0],
                "cursor hits the primary display"
            )
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .cursor, mouseLocation: CGPoint(x: 9000, y: 9000), mainIndex: 1),
                [1],
                "cursor miss falls back to main"
            )
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .cursor, mouseLocation: nil, mainIndex: 1),
                [1],
                "nil cursor falls back to main"
            )
            t.equal(DisplayTarget.selectIndices(frames: frames, target: .main, mouseLocation: nil, mainIndex: 1), [1], "main index")
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .main, mouseLocation: nil, mainIndex: 9),
                [0],
                "main out of range falls back to 0"
            )
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .cursor, mouseLocation: .zero, mainIndex: nil),
                [0],
                "missing main index falls back to 0"
            )
            t.equal(DisplayTarget.selectIndices(frames: [], target: .all, mouseLocation: nil, mainIndex: nil), [], "no screens: all is empty")
            t.equal(DisplayTarget.selectIndices(frames: [], target: .cursor, mouseLocation: .zero, mainIndex: 0), [], "no screens: cursor is empty")
            t.equal(DisplayTarget.selectIndices(frames: [], target: .main, mouseLocation: nil, mainIndex: 0), [], "no screens: main is empty")
        },

        // MARK: - v1.2: presence

        TestCase("presenceAwayDetection") { t in
            func snapshot(locked: Bool = false, asleep: Bool = false, console: Bool = true, idle: Double = 10) -> PresenceSnapshot {
                PresenceSnapshot(isScreenLocked: locked, isDisplayAsleep: asleep, isOnConsole: console, idleSeconds: idle)
            }
            t.expect(!snapshot().isAway(idleThresholdSeconds: 180), "present and recently active")
            t.expect(snapshot(locked: true).isAway(idleThresholdSeconds: 180), "locked is away")
            t.expect(snapshot(asleep: true).isAway(idleThresholdSeconds: 180), "display asleep is away")
            t.expect(snapshot(console: false).isAway(idleThresholdSeconds: 180), "off console is away")
            t.expect(snapshot(idle: 180).isAway(idleThresholdSeconds: 180), "idle at the threshold is away")
            t.expect(snapshot(idle: 180.1).isAway(idleThresholdSeconds: 180), "idle past the threshold is away")
            t.expect(!snapshot(idle: 179.9).isAway(idleThresholdSeconds: 180), "idle just under the threshold is present")

            let barelyActive = snapshot(idle: 179)
            t.expect(!barelyActive.isAway(idleThresholdSeconds: 180), "idle below the threshold is present")
            t.expect(!snapshot(idle: 5000).isAway(idleThresholdSeconds: 0), "zero threshold ignores idle time")
            t.expect(!snapshot(idle: 0).isAway(idleThresholdSeconds: 0), "zero threshold with no idle time")
            t.expect(snapshot(locked: true, idle: 0).isAway(idleThresholdSeconds: 0), "zero threshold still catches a locked screen")
            t.expect(!snapshot(idle: 3).isAway(idleThresholdSeconds: -5), "negative threshold behaves like zero")
        },

        // MARK: - v1.2: revisit replay policy

        TestCase("revisitReplayPolicy") { t in
            func snapshot(locked: Bool = false, asleep: Bool = false, console: Bool = true, idle: Double = 120) -> PresenceSnapshot {
                PresenceSnapshot(isScreenLocked: locked, isDisplayAsleep: asleep, isOnConsole: console, idleSeconds: idle)
            }

            t.expect(
                !RevisitWaiter.shouldReplay(snapshot: snapshot(), wasTriggeredByWakeOrUnlock: false, idleThresholdSeconds: 180),
                "still idle 120s does not replay"
            )
            t.expect(
                RevisitWaiter.shouldReplay(snapshot: snapshot(), wasTriggeredByWakeOrUnlock: true, idleThresholdSeconds: 180),
                "a wake or unlock event replays"
            )
            t.expect(
                RevisitWaiter.shouldReplay(snapshot: snapshot(idle: 2), wasTriggeredByWakeOrUnlock: false, idleThresholdSeconds: 180),
                "fresh HID under 5s replays"
            )
            t.expect(
                !RevisitWaiter.shouldReplay(snapshot: snapshot(idle: 4.9), wasTriggeredByWakeOrUnlock: false, idleThresholdSeconds: 1),
                "idle above a 1s threshold waits"
            )
            t.expect(
                RevisitWaiter.shouldReplay(snapshot: snapshot(idle: 0.4), wasTriggeredByWakeOrUnlock: false, idleThresholdSeconds: 0),
                "zero threshold replays as soon as the user is back"
            )
            t.expect(
                !RevisitWaiter.shouldReplay(snapshot: snapshot(locked: true, idle: 0), wasTriggeredByWakeOrUnlock: true, idleThresholdSeconds: 180),
                "locking never replays, even on a wake notification"
            )
            t.expect(
                !RevisitWaiter.shouldReplay(snapshot: snapshot(asleep: true, idle: 0), wasTriggeredByWakeOrUnlock: true, idleThresholdSeconds: 180),
                "a sleeping display never replays"
            )
            t.expect(
                !RevisitWaiter.shouldReplay(snapshot: snapshot(console: false, idle: 0), wasTriggeredByWakeOrUnlock: true, idleThresholdSeconds: 180),
                "an off-console session never replays"
            )
        },

        TestCase("revisitWatcherLock") { t in
            let dir = makeTempDir("revisit-lock")
            defer { removeTempDir(dir) }
            let lockURL = dir.appendingPathComponent(RevisitWaiter.lockName)

            t.expect(!RevisitWaiter.isWatcherRunning(stateDir: dir), "no lock file means no waiter")
            t.expect(!FileManager.default.fileExists(atPath: lockURL.path), "probing for a waiter writes nothing")

            let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
            t.expect(descriptor >= 0, "lock file opened")
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }

            t.equal(flock(descriptor, LOCK_EX | LOCK_NB), 0, "test takes the waiter lock")
            t.expect(RevisitWaiter.isWatcherRunning(stateDir: dir), "a held lock reports a running waiter")
            t.equal(flock(descriptor, LOCK_UN), 0, "test releases the waiter lock")
            t.expect(!RevisitWaiter.isWatcherRunning(stateDir: dir), "a released lock reports stopped")
        },

        // MARK: - v1.2: pending queue

        TestCase("pendingQueuePriority") { t in
            let dir = makeTempDir("pending-priority")
            defer { removeTempDir(dir) }
            let queue = PendingQueue(directory: dir)

            t.equal(queue.all(maxWaitSeconds: 3600, now: 1000).count, 0, "empty queue reads as empty")
            t.isNil(queue.top(maxWaitSeconds: 3600, now: 1000), "no top entry when empty")

            let claude = PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200, createdAt: 100)
            let error = PendingAura(agent: "error", colorHex: "#C1121F", colors: ["#C1121F"], durationMs: 2400, createdAt: 200)
            let approval = PendingAura(agent: "approval", colorHex: "#FFD60A", colors: ["#FFD60A"], durationMs: 2400, createdAt: 300)
            try? queue.record(claude, maxWaitSeconds: 3600, now: 1000)
            try? queue.record(error, maxWaitSeconds: 3600, now: 1000)
            try? queue.record(approval, maxWaitSeconds: 3600, now: 1000)

            t.equal(queue.all(maxWaitSeconds: 3600, now: 1000).map { $0.agent }, ["approval", "error", "claude"], "approval > error > claude")
            t.equal(queue.all(maxWaitSeconds: 3600, now: 1000).map { $0.priority }, [3, 2, 1], "priority values")
            t.equal(queue.top(maxWaitSeconds: 3600, now: 1000)?.agent, "approval", "top entry is the approval")

            try? queue.record(PendingAura(agent: "codex", colorHex: "#6366F1", colors: ["#6366F1"], durationMs: 2200, createdAt: 400), maxWaitSeconds: 3600, now: 1000)
            t.equal(
                queue.all(maxWaitSeconds: 3600, now: 1000).map { $0.agent },
                ["approval", "error", "codex", "claude"],
                "same priority is ordered newest first"
            )

            try? queue.record(PendingAura(agent: "claude-code", colorHex: "#00FF00", colors: ["#00FF00"], durationMs: 2200, createdAt: 500), maxWaitSeconds: 3600, now: 1000)
            let deduped = queue.all(maxWaitSeconds: 3600, now: 1000)
            t.equal(deduped.count, 4, "claude-code collapses onto claude")
            t.equal(
                deduped.first { Preset.canonicalName($0.agent) == "claude" }?.colorHex,
                "#00FF00",
                "the newer event wins the dedupe"
            )

            try? queue.record(PendingAura(agent: "claude", colorHex: "#111111", colors: ["#111111"], durationMs: 2200, createdAt: 10), maxWaitSeconds: 3600, now: 1000)
            t.equal(
                queue.all(maxWaitSeconds: 3600, now: 1000).first { Preset.canonicalName($0.agent) == "claude" }?.colorHex,
                "#00FF00",
                "an older duplicate is ignored"
            )

            let taken = queue.takeTopAndClear(maxWaitSeconds: 3600, now: 1000)
            t.equal(taken?.agent, "approval", "takeTopAndClear returns the top entry")
            t.equal(queue.all(maxWaitSeconds: 3600, now: 1000).count, 0, "takeTopAndClear clears the backlog")
            t.expect(!FileManager.default.fileExists(atPath: queue.fileURL.path), "an emptied queue removes pending.json")
            t.isNil(queue.takeTopAndClear(maxWaitSeconds: 3600, now: 1000), "taking from an empty queue is nil")
        },

        TestCase("pendingQueueExpiryAndCap") { t in
            let expiryDir = makeTempDir("pending-expiry")
            defer { removeTempDir(expiryDir) }
            let queue = PendingQueue(directory: expiryDir)
            try? queue.record(PendingAura(agent: "hermes", colorHex: "#0A84FF", colors: ["#0A84FF"], durationMs: 2200, createdAt: 0), maxWaitSeconds: 600, now: 0)
            t.equal(queue.all(maxWaitSeconds: 600, now: 599).count, 1, "live just before the window closes")
            t.equal(queue.all(maxWaitSeconds: 600, now: 601).count, 0, "pruned once the window closes")
            try? queue.record(PendingAura(agent: "hermes", colorHex: "#0A84FF", colors: ["#0A84FF"], durationMs: 2200, createdAt: 700), maxWaitSeconds: 600, now: 700)
            t.equal(queue.all(maxWaitSeconds: 600, now: 700).count, 1, "a fresh event survives alongside the stale one")
            t.isNil(queue.top(maxWaitSeconds: 600, now: 5000), "everything expires eventually")

            // A corrupt queue is discarded (not resurrected) and the next event saves cleanly.
            let brokenDir = makeTempDir("pending-broken")
            defer { removeTempDir(brokenDir) }
            let broken = PendingQueue(directory: brokenDir)
            try? "{ not json".write(to: broken.fileURL, atomically: true, encoding: .utf8)
            t.equal(broken.all(maxWaitSeconds: 600, now: 100).count, 0, "a corrupt queue reads as empty")
            try? broken.record(PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200, createdAt: 100), maxWaitSeconds: 600, now: 100)
            let repaired = broken.all(maxWaitSeconds: 600, now: 100)
            t.equal(repaired.count, 1, "a corrupt backlog is dropped on the next save")
            t.equal(repaired.first?.agent, "claude", "only the new event survives")

            let capDir = makeTempDir("pending-cap")
            defer { removeTempDir(capDir) }
            let capped = PendingQueue(directory: capDir)
            for index in 0..<10 {
                try? capped.record(
                    PendingAura(agent: "agent\(index)", colorHex: "#0A84FF", colors: ["#0A84FF"], durationMs: 2200, createdAt: Double(index)),
                    maxWaitSeconds: 3600,
                    now: 100
                )
            }
            let survivors = capped.all(maxWaitSeconds: 3600, now: 100)
            t.equal(survivors.count, PendingQueue.maxEntries, "queue is capped")
            t.equal(survivors.first?.agent, "agent9", "newest entry leads")
            t.expect(!survivors.contains { $0.agent == "agent0" }, "the oldest entries are dropped")
            capped.clear()
            t.expect(!FileManager.default.fileExists(atPath: capped.fileURL.path), "clear removes the file")
        },

        TestCase("pendingQueueSleepSafeExpiry") { t in
            let anchor = ProcessInfo.processInfo.systemUptime
            let item = PendingAura(
                agent: "claude",
                colorHex: "#D97757",
                colors: ["#D97757"],
                durationMs: 2200,
                createdAt: 0,
                uptimeAtCreatedAt: 100
            )
            t.equal(item.ageSeconds(now: 1000, uptime: 150), 50, "the younger uptime clock wins")
            t.equal(item.ageSeconds(now: 1000, uptime: 5000), 1000, "the younger wall clock wins")
            t.equal(item.ageSeconds(now: 1000, uptime: 50), 1000, "uptime going backwards (reboot) falls back to the wall clock")
            let legacy = PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200, createdAt: 0)
            t.equal(legacy.ageSeconds(now: 1000, uptime: 50), 1000, "a legacy entry has only the wall clock")

            let dir = makeTempDir("pending-sleep")
            defer { removeTempDir(dir) }
            let queue = PendingQueue(directory: dir)

            // Queued before an overnight sleep: the wall clock races ahead but the
            // machine's uptime says only a minute has passed, so the glow survives.
            try? queue.record(
                PendingAura(agent: "approval", colorHex: "#FFD60A", colors: ["#FFD60A"], durationMs: 2400, createdAt: 100, uptimeAtCreatedAt: anchor - 60),
                maxWaitSeconds: 600,
                now: 100
            )
            t.equal(queue.all(maxWaitSeconds: 600, now: 100_000).count, 1, "an overnight sleep does not expire the glow")

            // A genuine 2-hour-old entry still expires.
            try? queue.record(
                PendingAura(agent: "hermes", colorHex: "#0A84FF", colors: ["#0A84FF"], durationMs: 2200, createdAt: 100, uptimeAtCreatedAt: anchor - 7200),
                maxWaitSeconds: 600,
                now: 100
            )
            let live = queue.all(maxWaitSeconds: 600, now: 100_000)
            t.equal(live.map { $0.agent }, ["approval"], "the genuinely old entry is pruned")

            // Approval priority is independent of arrival order.
            try? queue.record(
                PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200, createdAt: 900),
                maxWaitSeconds: 3600,
                now: 1000
            )
            t.equal(queue.top(maxWaitSeconds: 3600, now: 1000)?.agent, "approval", "the older approval still outranks a newer completion")
            t.equal(queue.takeTopAndClear(maxWaitSeconds: 3600, now: 1000)?.agent, "approval", "replay takes the approval first")
            t.equal(queue.all(maxWaitSeconds: 3600, now: 1000).count, 0, "the backlog is dropped after replay")
        },

        // MARK: - v1.2: battery floor

        TestCase("powerBatteryFloor") { t in
            t.expect(PowerSnapshot(onBattery: true, batteryPercent: 12).shouldReleaseForBattery(minBatteryPercent: 20), "below the floor on battery")
            t.expect(!PowerSnapshot(onBattery: true, batteryPercent: 20).shouldReleaseForBattery(minBatteryPercent: 20), "at the floor keeps holding")
            t.expect(!PowerSnapshot(onBattery: true, batteryPercent: 80).shouldReleaseForBattery(minBatteryPercent: 20), "above the floor keeps holding")
            t.expect(!PowerSnapshot(onBattery: false, batteryPercent: 5).shouldReleaseForBattery(minBatteryPercent: 20), "AC power ignores the floor")
            t.expect(!PowerSnapshot(onBattery: true, batteryPercent: nil).shouldReleaseForBattery(minBatteryPercent: 20), "a desktop with no battery ignores the floor")
            t.expect(!PowerSnapshot(onBattery: true, batteryPercent: 3).shouldReleaseForBattery(minBatteryPercent: 0), "a zero floor disables the check")
            t.expect(!PowerSnapshot(onBattery: true, batteryPercent: 3).shouldReleaseForBattery(minBatteryPercent: -5), "a negative floor disables the check")
            t.expect(PowerSnapshot(onBattery: true, batteryPercent: 12).shouldReleaseForBattery(minBatteryPercent: 13), "one percent under a tight floor trips")
        },

        // MARK: - v1.2: awake leases

        TestCase("awakeLeaseStore") { t in
            let dir = makeTempDir("awake-leases")
            defer { removeTempDir(dir) }
            let store = AwakeLeaseStore(directory: dir)

            t.equal(store.activeLeases(now: 1000).count, 0, "no leases to start")
            t.equal(store.effectiveMinBattery(now: 1000), AwakeConfig.defaultMinBatteryPercent, "default floor without leases")

            t.equal(try? store.upsert(session: "a", ttlSeconds: 60, minBatteryPercent: 15, now: 1000).expiresAt, 1060, "ttl applied")
            t.equal(store.activeLeases(now: 1000).count, 1, "one lease")
            t.equal(store.effectiveMinBattery(now: 1000), 15, "floor from a single lease")

            _ = try? store.upsert(session: "b", ttlSeconds: 600, minBatteryPercent: 40, now: 1000)
            t.equal(store.activeLeases(now: 1000).count, 2, "two leases")
            t.equal(store.effectiveMinBattery(now: 1000), 15, "the release point follows the least restrictive lease")

            t.equal(try? store.upsert(session: "a", ttlSeconds: 300, minBatteryPercent: 15, now: 1010).expiresAt, 1310, "refresh extends the lease")
            t.equal(store.activeLeases(now: 1010).count, 2, "refresh never duplicates a session")

            _ = try? store.upsert(session: "opt-out", ttlSeconds: 600, minBatteryPercent: 0, now: 1010)
            t.equal(store.effectiveMinBattery(now: 1010), 0, "a zero-floor lease disables the battery floor")
            t.expect(
                !PowerSnapshot(onBattery: true, batteryPercent: 4).shouldReleaseForBattery(minBatteryPercent: store.effectiveMinBattery(now: 1010)),
                "a zero-floor lease keeps the hold alive at any charge"
            )
            t.equal(try? store.remove(session: "opt-out", now: 1010), 2, "the opt-out lease is removed")

            t.equal(store.activeLeases(now: 1400).count, 1, "expired leases are pruned")
            t.equal(store.effectiveMinBattery(now: 1400), 40, "the floor follows the live lease")
            t.equal(try? store.remove(session: "b", now: 1400), 0, "remove returns the remaining count")
            t.equal(store.activeLeases(now: 1400).count, 0, "the last lease is gone")
            t.equal(try? store.remove(session: "nobody", now: 1400), 0, "removing an unknown session is harmless")

            _ = try? store.upsert(session: "c", ttlSeconds: 60, minBatteryPercent: 10, now: 3000)
            t.equal(store.activeLeases(now: 3000).count, 1, "lease written again")
            store.clear()
            t.equal(store.activeLeases(now: 3000).count, 0, "clear empties the store")
            t.expect(!FileManager.default.fileExists(atPath: store.fileURL.path), "clear removes the lease file")

            t.equal(try? store.upsert(session: "d", ttlSeconds: 0, minBatteryPercent: 500, now: 4000).expiresAt, 4001, "ttl has a one second floor")
            t.equal(store.activeLeases(now: 4000).first?.minBatteryPercent, 100, "battery percent is clamped")
            store.clear()
        },

        TestCase("awakeControllerLifecycle") { t in
            let dir = makeTempDir("awake-hold")
            defer { removeTempDir(dir) }
            let controller = AwakeController()
            let acPower = MockPower(snapshotValue: PowerSnapshot(onBattery: false, batteryPercent: nil))
            let empty = MockAssertion()

            t.equal(controller.hold(stateDir: dir, power: acPower, assertion: empty), 0, "the holder exits when no leases exist")
            t.equal(empty.acquires, 0, "nothing is asserted for an empty queue")
            t.expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(AwakeController.pidFileName).path), "the pid file is cleaned up")
            t.expect(!controller.isHolding(stateDir: dir), "the lock is released")

            let lockPath = dir.appendingPathComponent(AwakeController.lockName).path
            let descriptor = open(lockPath, O_CREAT | O_RDWR, 0o644)
            guard descriptor >= 0 else { t.expect(false, "awake lock opened"); return }
            t.equal(flock(descriptor, LOCK_EX | LOCK_NB), 0, "test takes the awake lock")
            _ = try? AwakeLeaseStore(directory: dir).upsert(session: "s", ttlSeconds: 60, minBatteryPercent: 20, now: Date().timeIntervalSince1970)
            t.equal(controller.hold(stateDir: dir, power: acPower, assertion: MockAssertion()), 0, "a second holder bows out")
            t.expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("awake-leases.json").path), "the busy holder left the leases alone")
            flock(descriptor, LOCK_UN)
            close(descriptor)

            _ = try? AwakeLeaseStore(directory: dir).upsert(session: "s", ttlSeconds: 60, minBatteryPercent: 40, now: Date().timeIntervalSince1970)
            let lowBattery = MockAssertion()
            let drained = controller.hold(
                stateDir: dir,
                power: MockPower(snapshotValue: PowerSnapshot(onBattery: true, batteryPercent: 5)),
                assertion: lowBattery
            )
            t.equal(drained, 0, "the battery floor exits cleanly")
            t.equal(lowBattery.acquires, 0, "nothing is asserted below the floor")
            t.equal(AwakeLeaseStore(directory: dir).activeLeases().count, 0, "the battery floor clears the leases")

            // Stale-holder detection compares the executable basename, case-insensitively.
            t.expect(AwakeController.isOurProcessPath("/usr/local/bin/agent-lume"), "our binary is recognised")
            t.expect(AwakeController.isOurProcessPath("/opt/Agent-Lume"), "capitalisation still self-heals")
            t.expect(!AwakeController.isOurProcessPath("/usr/local/bin/agent-lume-helper"), "a helper is never signalled")
            t.expect(!AwakeController.isOurProcessPath("/usr/local/bin/my-agent-lume"), "a lookalike is never signalled")
            t.expect(!AwakeController.isOurProcessPath("/bin/sh"), "an unrelated process is never signalled")
        },

        TestCase("awakeRunCommand") { t in
            let controller = AwakeController()
            let acPower = MockPower(snapshotValue: PowerSnapshot(onBattery: false, batteryPercent: nil))

            let assertion = MockAssertion()
            let status = controller.runCommand(
                ["/bin/sh", "-c", "exit 7"],
                ttlSeconds: 60,
                minBatteryPercent: 20,
                power: acPower,
                assertion: assertion
            )
            t.equal(status, 7, "the child's exit code is returned")
            t.equal(assertion.acquires, 1, "the assertion is taken once")
            t.equal(assertion.releases, 1, "the assertion is released")

            let breaching = MockAssertion()
            let started = Date()
            let code = controller.runCommand(
                ["/bin/sh", "-c", "sleep 0.3; exit 0"],
                ttlSeconds: 60,
                minBatteryPercent: 50,
                power: MockPower(snapshotValue: PowerSnapshot(onBattery: true, batteryPercent: 3)),
                assertion: breaching
            )
            t.equal(code, 0, "the child still reports its own status")
            t.equal(breaching.releases, 1, "the battery floor dropped the assertion exactly once")
            t.expect(Date().timeIntervalSince(started) >= 0.25, "the child was not killed by the floor")
        },

        // MARK: - v1.2: waiter replay & holder safety

        TestCase("revisitWatchReplay") { t in
            let dir = makeTempDir("revisit-replay")
            defer { removeTempDir(dir) }
            let queue = PendingQueue(directory: dir)
            try? queue.record(
                PendingAura(agent: "approval", colorHex: "#FFD60A", colors: Preset.approvalPalette, durationMs: 2400, display: .main),
                maxWaitSeconds: 60
            )

            let present = MockPresence(snapshotValue: PresenceSnapshot(
                isScreenLocked: false,
                isDisplayAsleep: false,
                isOnConsole: true,
                idleSeconds: 0.2
            ))
            var replayed: PendingAura?
            let code = RevisitWaiter.watchAndReplay(
                stateDir: dir,
                maxWaitSeconds: 60,
                idleThresholdSeconds: 180,
                presence: present
            ) { replayed = $0 }

            t.equal(code, 0, "replay exits 0")
            t.equal(replayed?.agent, "approval", "the queued glow is replayed")
            t.equal(replayed?.display, .main, "the display target survives the queue")
            t.equal(replayed?.priority, 3, "the priority survives the queue")
            t.equal(queue.all(maxWaitSeconds: 60).count, 0, "a replay clears the backlog")
            t.expect(!RevisitWaiter.isWatcherRunning(stateDir: dir), "the waiter releases its lock")

            // A second waiter must bow out rather than double up.
            try? queue.record(PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200), maxWaitSeconds: 60)
            let lockPath = dir.appendingPathComponent(RevisitWaiter.lockName).path
            let descriptor = open(lockPath, O_CREAT | O_RDWR, 0o644)
            guard descriptor >= 0 else { t.expect(false, "waiter lock opened"); return }
            t.equal(flock(descriptor, LOCK_EX | LOCK_NB), 0, "test takes the waiter lock")
            var secondReplay = false
            let busyCode = RevisitWaiter.watchAndReplay(
                stateDir: dir,
                maxWaitSeconds: 60,
                idleThresholdSeconds: 180,
                presence: present
            ) { _ in secondReplay = true }
            t.equal(busyCode, 0, "a second waiter exits cleanly")
            t.expect(!secondReplay, "only one waiter ever replays")
            t.equal(queue.all(maxWaitSeconds: 60).count, 1, "the backlog waits for the live waiter")
            flock(descriptor, LOCK_UN)
            close(descriptor)
        },

        TestCase("awakeStopHolderSafety") { t in
            let dir = makeTempDir("awake-stop")
            defer { removeTempDir(dir) }
            let controller = AwakeController()
            let pidURL = dir.appendingPathComponent(AwakeController.pidFileName)

            // No lock held: the pid file is historical, nothing to signal.
            try? "\(getpid())".write(to: pidURL, atomically: true, encoding: .utf8)
            controller.stopHolderIfNeeded(stateDir: dir)
            t.expect(FileManager.default.fileExists(atPath: pidURL.path), "a pid file without a live lock is left alone")

            let lockPath = dir.appendingPathComponent(AwakeController.lockName).path
            let descriptor = open(lockPath, O_CREAT | O_RDWR, 0o644)
            guard descriptor >= 0 else { t.expect(false, "awake lock opened"); return }
            t.equal(flock(descriptor, LOCK_EX | LOCK_NB), 0, "test holds the awake lock")

            // Lock held, pid long gone: the stale file is swept away.
            try? "999999".write(to: pidURL, atomically: true, encoding: .utf8)
            controller.stopHolderIfNeeded(stateDir: dir)
            t.expect(!FileManager.default.fileExists(atPath: pidURL.path), "a dead pid is swept away")

            // Lock held, live pid belonging to another program: never signalled.
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sleep")
            child.arguments = ["5"]
            try? child.run()
            defer { child.terminate() }
            try? "\(child.processIdentifier)".write(to: pidURL, atomically: true, encoding: .utf8)
            controller.stopHolderIfNeeded(stateDir: dir)
            t.expect(child.isRunning, "a recycled pid belonging to another program is never signalled")

            flock(descriptor, LOCK_UN)
            close(descriptor)
        },

        // MARK: - v1.2: runner deferral

        TestCase("runnerDefersAwayGlow") { t in
            let dir = makeTempDir("runner-defer")
            defer { removeTempDir(dir) }

            let away = MockPresence(snapshotValue: PresenceSnapshot(
                isScreenLocked: true,
                isDisplayAsleep: false,
                isOnConsole: true,
                idleSeconds: 0
            ))
            var deferred: PendingAura?
            let runner = Runner(config: .defaultConfig, presenceProvider: away, stateDir: dir) { pending in
                deferred = pending
            }

            guard let preset = Preset.builtin("approval") else { t.expect(false, "approval preset missing"); return }
            let request = PulseRequest(preset: preset, detach: false, display: .cursor, revisit: true, revisitIdleSeconds: 180)

            t.equal(runner.execute(request), 0, "a deferred glow still exits 0")
            t.equal(deferred?.agent, "approval", "the handler saw the pending glow")
            t.equal(deferred?.display, .cursor, "the display target travels with the glow")
            t.equal(deferred?.priority, PendingAura.priority(for: "approval"), "the approval priority is attached")

            let stashed = PendingQueue(directory: dir).all(maxWaitSeconds: Runner(config: .defaultConfig).config.resolvedRevisitMaxWaitSeconds)
            t.equal(stashed.count, 1, "exactly one glow is stashed")
            t.equal(stashed.first?.agent, "approval", "the stashed agent")
            t.equal(stashed.first?.colorHex, "#FFD60A", "the stashed colour")
            t.equal(stashed.first?.colors, Preset.approvalPalette, "the stashed palette")
            t.equal(stashed.first?.durationMs, 2400, "the stashed duration")

            let description = runner.describe(request)
            t.expect(description.contains("display=cursor"), "describe names the display")
            t.expect(description.contains("revisit=true"), "describe names the revisit state")
            t.expect(description.contains("revisitIdleSeconds=180"), "describe names the idle threshold")
            t.expect(description.contains("mode=calm"), "describe names the mode")
        },

        // MARK: - v1.3.2 deep-work hardening (hermetic)

        TestCase("runnerHoldBypassesRevisitWhenAway") { t in
            let dir = makeTempDir("runner-hold-revisit")
            defer { removeTempDir(dir) }

            let away = MockPresence(snapshotValue: PresenceSnapshot(
                isScreenLocked: true,
                isDisplayAsleep: false,
                isOnConsole: true,
                idleSeconds: 0
            ))
            var deferred: PendingAura?
            var drawn: [String] = []
            let runner = Runner(
                config: .defaultConfig,
                presenceProvider: away,
                stateDir: dir,
                onDefer: { deferred = $0 },
                onDraw: { drawn.append($0.agent) }
            )

            guard let preset = Preset.builtin("approval") else { t.expect(false, "approval preset missing"); return }

            let held = PulseRequest(
                preset: preset, detach: false, hold: true, display: .main,
                revisit: true, revisitIdleSeconds: 180
            )
            t.equal(runner.execute(held), 0, "a held glow exits 0")
            t.equal(drawn, ["approval"], "--hold draws even while the user is away")
            t.isNil(deferred, "--hold is never deferred into revisit")
            t.expect(
                !FileManager.default.fileExists(atPath: PendingQueue(directory: dir).fileURL.path),
                "a held glow is never queued"
            )
            t.expect(
                !FileManager.default.fileExists(atPath: dir.appendingPathComponent(AuraCoordinator.fileName).path),
                "the lease is released after the draw"
            )

            let transient = PulseRequest(
                preset: preset, detach: false, display: .main,
                revisit: true, revisitIdleSeconds: 180
            )
            t.equal(runner.execute(transient), 0, "a transient glow exits 0")
            t.equal(deferred?.agent, "approval", "a non-hold glow still defers while away")
            t.equal(drawn.count, 1, "nothing extra was drawn")
        },
    ]
}
