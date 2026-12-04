import Foundation
import Darwin
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

// MARK: - Power state

/// Battery / AC reading used to decide when keep-awake must back off.
public struct PowerSnapshot: Equatable {
    public var onBattery: Bool
    public var batteryPercent: Int?

    public init(onBattery: Bool, batteryPercent: Int?) {
        self.onBattery = onBattery
        self.batteryPercent = batteryPercent
    }

    /// True only on battery power with a known charge below the floor.
    /// AC power and desktop Macs (no battery) never trip the floor.
    public func shouldReleaseForBattery(minBatteryPercent: Int) -> Bool {
        guard onBattery, minBatteryPercent > 0, let percent = batteryPercent else { return false }
        return percent < minBatteryPercent
    }
}

public protocol PowerProvider {
    func snapshot() -> PowerSnapshot
}

/// IOKit power-source keys are C macros, so they are spelled out here.
private enum PowerSourceKey {
    static let transport = "Transport Type"
    static let internalTransport = "Internal"
    static let capacity = "Current Capacity"
    static let state = "Power Source State"
    static let batteryState = "Battery Power"
}

public struct LivePowerProvider: PowerProvider {
    public init() {}

    public func snapshot() -> PowerSnapshot {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return PowerSnapshot(onBattery: false, batteryPercent: nil)
        }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?
                .takeUnretainedValue() as? [String: Any] else { continue }
            guard description[PowerSourceKey.transport] as? String == PowerSourceKey.internalTransport else { continue }
            return PowerSnapshot(
                onBattery: description[PowerSourceKey.state] as? String == PowerSourceKey.batteryState,
                batteryPercent: description[PowerSourceKey.capacity] as? Int
            )
        }
        return PowerSnapshot(onBattery: false, batteryPercent: nil)
    }
}

// MARK: - Power assertion

public protocol PowerAssertion: AnyObject {
    func acquire(reason: String) -> Bool
    func release()
}

/// `PreventUserIdleSystemSleep` assertion — the machine stays awake, the display may not.
public final class LiveIOPMAssertion: PowerAssertion {
    private var assertionID = IOPMAssertionID(0)

    public init() {}

    public func acquire(reason: String) -> Bool {
        guard assertionID == 0 else { return true }
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &id
        )
        guard result == kIOReturnSuccess else {
            PulseLog.warn("awake: could not create power assertion (IOReturn \(result))")
            return false
        }
        assertionID = id
        return true
    }

    public func release() {
        guard assertionID != 0 else { return }
        _ = IOPMAssertionRelease(assertionID)
        assertionID = 0
    }

    deinit {
        release()
    }
}

// MARK: - Lease store

public struct AwakeLease: Codable, Equatable {
    public var session: String
    public var createdAt: Double
    public var expiresAt: Double
    public var minBatteryPercent: Int

    public init(session: String, createdAt: Double, expiresAt: Double, minBatteryPercent: Int) {
        self.session = session
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.minBatteryPercent = minBatteryPercent
    }
}

/// Refcounted keep-awake leases at `stateDir/awake-leases.json`.
public struct AwakeLeaseStore {
    static let lockName = "awake-leases.lock"

    public let directory: URL

    public var fileURL: URL { directory.appendingPathComponent("awake-leases.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    /// Live leases only (expired ones are dropped on read).
    public func activeLeases(now: Double = Date().timeIntervalSince1970) -> [AwakeLease] {
        load()
            .filter { $0.expiresAt > now }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// Adds a lease, or refreshes its deadline when the session already holds one.
    @discardableResult
    public func upsert(
        session: String,
        ttlSeconds: Int,
        minBatteryPercent: Int,
        now: Double = Date().timeIntervalSince1970
    ) throws -> AwakeLease {
        guard let lock = lockStore() else { throw CocoaError(.fileLocking) }
        defer { lock.close() }

        let ttl = max(ttlSeconds, 1)
        let lease = AwakeLease(
            session: session,
            createdAt: now,
            expiresAt: now + Double(ttl),
            minBatteryPercent: min(max(minBatteryPercent, 0), 100)
        )
        var leases = activeLeases(now: now).filter { $0.session != session }
        leases.append(lease)
        try save(leases)
        return lease
    }

    /// Drops one session's lease. Returns how many leases remain active.
    @discardableResult
    public func remove(session: String, now: Double = Date().timeIntervalSince1970) throws -> Int {
        guard let lock = lockStore() else { throw CocoaError(.fileLocking) }
        defer { lock.close() }

        var leases = activeLeases(now: now)
        let before = leases.count
        leases.removeAll { $0.session == session }
        if leases.count != before {
            try save(leases)
        }
        return leases.count
    }

    /// The battery level at which the last lease still wants the machine awake, i.e.
    /// the point below which the holder may release.
    ///
    /// Leases are additive: while any lease still wants a hold, the hold survives. So
    /// the release point is the least restrictive positive floor, and a lease with
    /// `minBatteryPercent == 0` is an explicit "ignore the battery" that disables the
    /// floor entirely. (Taking the strictest floor instead would let one demanding
    /// lease cut off a session that asked never to yield, and then erase its lease.)
    public func effectiveMinBattery(now: Double = Date().timeIntervalSince1970) -> Int {
        let floors = activeLeases(now: now).map { $0.minBatteryPercent }
        guard !floors.isEmpty else { return AwakeConfig.defaultMinBatteryPercent }
        guard !floors.contains(0) else { return 0 }
        return floors.min() ?? AwakeConfig.defaultMinBatteryPercent
    }

    public func clear() {
        let lock = lockStore()
        defer { lock?.close() }
        clearUnlocked()
    }

    /// Caller already holds `awake-leases.lock` (e.g. the boot sweep).
    func clearUnlocked() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: Storage

    /// Short blocking lock around the lease read-modify-write, so two agents starting
    /// a hold at the same instant cannot drop each other's lease. Deliberately not
    /// `awake.lock`: the holder keeps that one for its whole lifetime. Nil when the
    /// lock cannot be taken at all — callers fail closed instead of racing.
    private func lockStore() -> FileLockHandle? {
        guard let lock = FileLockHandle(url: directory.appendingPathComponent(AwakeLeaseStore.lockName)) else {
            return nil
        }
        guard lock.lockBlocking() else {
            lock.close()
            return nil
        }
        return lock
    }

    private func load() -> [AwakeLease] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([AwakeLease].self, from: data)) ?? []
    }

    private func save(_ leases: [AwakeLease]) throws {
        if leases.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(leases).write(to: fileURL, options: .atomic)
    }
}

// MARK: - Awake controller

public struct AwakeController {
    public static let pollIntervalSeconds: TimeInterval = 0.5
    public static let pidFileName = "awake.pid"
    public static let lockName = "awake.lock"

    public init() {}

    /// Singleton holder loop: keeps the assertion only while leases exist and the
    /// battery is above their floor. Exits 0 as soon as it has nothing to do.
    @discardableResult
    public func hold(
        stateDir: URL,
        power: PowerProvider = LivePowerProvider(),
        assertion: PowerAssertion = LiveIOPMAssertion()
    ) -> Int32 {
        let lockURL = stateDir.appendingPathComponent(AwakeController.lockName)
        guard let lock = FileLockHandle(url: lockURL) else { return 0 }
        defer { lock.close() }
        switch lock.attemptLock() {
        case .acquired:
            break
        case .busy, .failed:
            // Someone else is already holding the machine awake.
            return 0
        }
        defer { lock.unlock() }

        let pidURL = stateDir.appendingPathComponent(AwakeController.pidFileName)
        try? "\(getpid())".write(to: pidURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: pidURL) }
        defer { assertion.release() }

        let store = AwakeLeaseStore(directory: stateDir)
        var acquired = false
        var warned = false
        while !CancelFlag.shared.isCancelled {
            if store.activeLeases().isEmpty {
                PulseLog.debug("awake: no active leases; releasing")
                return 0
            }
            let floor = store.effectiveMinBattery()
            if power.snapshot().shouldReleaseForBattery(minBatteryPercent: floor) {
                PulseLog.warn("awake: battery below \(floor)%; releasing keep-awake")
                store.clear()
                return 0
            }
            if !acquired {
                acquired = assertion.acquire(reason: "agent-lume awake")
                if !acquired, !warned {
                    PulseLog.warn("awake: could not create the power assertion; retrying")
                    warned = true
                }
            }
            sleepInterruptibly(AwakeController.pollIntervalSeconds)
        }
        return 0
    }

    /// True while a holder process owns the keep-awake lock.
    public func isHolding(stateDir: URL) -> Bool {
        FileLockHandle.isHeld(stateDir.appendingPathComponent(AwakeController.lockName))
    }

    /// Terminates a stale holder (e.g. leases all removed while it was wedged).
    public func stopHolderIfNeeded(stateDir: URL) {
        let pidURL = stateDir.appendingPathComponent(AwakeController.pidFileName)
        guard let text = try? String(contentsOf: pidURL, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else { return }
        guard FileLockHandle.isHeld(stateDir.appendingPathComponent(AwakeController.lockName)) else { return }
        guard kill(pid, 0) == 0 else {
            try? FileManager.default.removeItem(at: pidURL)
            return
        }
        // The pid file can outlive a crashed holder; never signal a recycled pid that
        // now belongs to some other program. Compared case-insensitively on the
        // basename so a renamed install (`AgentLume`) still self-heals.
        guard let path = AwakeController.processPath(pid: pid),
              AwakeController.isOurProcessPath(path) else { return }
        kill(pid, SIGTERM)
    }

    /// True when `path` is an agent-lume executable of any capitalisation.
    public static func isOurProcessPath(_ path: String) -> Bool {
        let name = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        return name == SetupCommand.binaryName
    }

    /// Absolute path of a running process, used to confirm a pid is still our holder.
    static func processPath(pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096) // PROC_PIDPATHINFO_MAXSIZE
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(bytes: buffer[0..<Int(length)], encoding: .utf8)
    }

    /// Runs a child while holding the assertion. The child is never killed: when the
    /// TTL (`--ttl`, assertion only), the battery floor or a signal trips, only the
    /// sleep assertion is released and the child keeps running to completion.
    public func runCommand(
        _ argv: [String],
        ttlSeconds: Int,
        minBatteryPercent: Int,
        power: PowerProvider = LivePowerProvider(),
        assertion: PowerAssertion = LiveIOPMAssertion()
    ) -> Int32 {
        guard let executable = argv.first, !executable.isEmpty else {
            PulseLog.warn("awake: no command given")
            return 2
        }

        let process = Process()
        if executable.contains("/") {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = Array(argv.dropFirst())
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = argv
        }
        process.standardInput = FileHandle.standardInput
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError

        var holding = assertion.acquire(reason: "agent-lume awake: \(argv.joined(separator: " "))")
        defer { if holding { assertion.release() } }

        do {
            try process.run()
        } catch {
            PulseLog.warn("awake: could not launch \(executable) (\(error.localizedDescription))")
            return 2
        }

        let deadline = ttlSeconds > 0 ? Date().addingTimeInterval(Double(ttlSeconds)) : nil
        while process.isRunning {
            if holding, CancelFlag.shared.isCancelled {
                holding = false
                assertion.release()
            }
            if holding, power.snapshot().shouldReleaseForBattery(minBatteryPercent: minBatteryPercent) {
                PulseLog.warn("awake: battery below \(minBatteryPercent)%; releasing keep-awake")
                holding = false
                assertion.release()
            }
            if holding, let deadline, Date() >= deadline {
                PulseLog.debug("awake: ttl expired; releasing keep-awake")
                holding = false
                assertion.release()
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Sleep in slices so a SIGTERM still breaks out within ~50ms.
    private func sleepInterruptibly(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if CancelFlag.shared.isCancelled { return }
            Thread.sleep(forTimeInterval: min(0.05, max(deadline.timeIntervalSinceNow, 0)))
        }
    }
}
