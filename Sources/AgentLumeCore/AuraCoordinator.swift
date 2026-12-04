import Foundation
import Darwin

// MARK: - Lease

/// The single process currently allowed to own the screen, as stored in
/// `stateDir/active.json`. `priority` follows the glow hierarchy and `isHold`
/// marks a live `--hold` aura that must never be preempted by a transient glow.
public struct ActiveAuraLease: Codable, Equatable {
    public var pid: Int32
    public var priority: Int
    public var isHold: Bool
    public var startedAt: Double
    /// `ProcessInfo.systemUptime` when the lease was written. The wall clock keeps
    /// advancing while the Mac sleeps but the aura's own render clock does not, so
    /// this keeps a hold that is still painting from ageing out overnight.
    public var uptimeAtStart: Double?
    /// Short process name (`p_comm`) of the writer, so a preemption can tell a live
    /// `agent-lume` from a recycled pid that now belongs to another program.
    public var ownerCommand: String?

    public init(
        pid: Int32,
        priority: Int,
        isHold: Bool,
        startedAt: Double,
        uptimeAtStart: Double? = nil,
        ownerCommand: String? = nil
    ) {
        self.pid = pid
        self.priority = priority
        self.isHold = isHold
        self.startedAt = startedAt
        self.uptimeAtStart = uptimeAtStart
        self.ownerCommand = ownerCommand
    }
}

public enum AuraClaimOutcome: Equatable {
    /// This process owns the screen. `preemptedPID` names the outgoing window
    /// owner that was asked to dissolve, if any.
    case claimed(preemptedPID: Int32?)
    /// A higher-priority (or live `--hold`) aura owns the screen; draw nothing.
    case yielded
}

// MARK: - Coordinator

/// Coordinates overlapping detached `agent-lume` processes via a short-locked
/// `active.json` record in `stateDir` (no daemon required).
///
/// Every mutation runs under `active.lock` so two hooks firing at the same
/// instant cannot both believe they won. A lease older than
/// `maxAgeSeconds` is treated as stale, which defends against PID reuse after
/// a crash or reboot.
public struct AuraCoordinator {
    public static let fileName = "active.json"
    public static let lockName = "active.lock"
    /// Any active lease older than this is treated as stale (guards PID reuse after crash/reboot).
    public static let maxAgeSeconds: Double = 200.0

    public let directory: URL
    public let isAlive: (Int32) -> Bool
    public let signalTerminate: (Int32) -> Void

    public var fileURL: URL { directory.appendingPathComponent(AuraCoordinator.fileName) }
    public var lockURL: URL { directory.appendingPathComponent(AuraCoordinator.lockName) }

    public init(
        directory: URL,
        isAlive: @escaping (Int32) -> Bool = AuraCoordinator.defaultIsAlive,
        signalTerminate: @escaping (Int32) -> Void = AuraCoordinator.defaultSignalTerminate
    ) {
        self.directory = directory
        self.isAlive = isAlive
        self.signalTerminate = signalTerminate
    }

    /// `--hold` (4) outranks approvals (3), errors (2) and completions (1).
    public static func priority(for agent: String, hold: Bool) -> Int {
        hold ? 4 : PendingAura.priority(for: agent)
    }

    public static func defaultIsAlive(_ pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        if kill(pid, 0) == 0 { return true }
        // EPERM means the process exists but belongs to another user.
        return errno == EPERM
    }

    public static func defaultSignalTerminate(_ pid: Int32) {
        guard pid > 1 else { return }
        _ = kill(pid, SIGTERM)
    }

    /// Short process name (`p_comm`) through the public `sysctl` interface.
    /// Returns nil when the pid is gone or unreadable.
    static func commandName(of pid: Int32) -> String? {
        guard pid > 1 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        return withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    /// Acquires screen ownership for this process.
    ///
    /// Rules under `active.lock`:
    /// 1. A live foreign lease (`pid > 1 && pid != myPID && age <= maxAgeSeconds && isAlive`,
    ///    still running the binary that wrote it):
    ///    - live `--hold` vs anything that is not a hold => `.yielded`
    ///    - higher priority than ours => `.yielded`
    ///    - otherwise => record it as preempted and `SIGTERM` it after our lease is on disk.
    /// 2. Our lease is written atomically and `.claimed(preemptedPID:)` returned.
    public func acquire(
        agent: String,
        hold: Bool,
        myPID: Int32 = getpid(),
        now: Double = Date().timeIntervalSince1970
    ) -> AuraClaimOutcome {
        let incoming = AuraCoordinator.priority(for: agent, hold: hold)
        // Fail closed: without the lock the probe + write is not atomic, and two
        // hooks could both believe they won. Dropping one glow beats stacking two
        // full-screen overlays.
        guard let lock = FileLockHandle(url: lockURL), lock.lockBlocking() else {
            PulseLog.warn("aura: could not take \(AuraCoordinator.lockName); yielding")
            return .yielded
        }
        defer { lock.close() }

        var preempted: Int32?
        if let existing = storedLease(),
           existing.pid != myPID,
           isLive(existing, now: now) {
            if existing.isHold && !hold { return .yielded }
            if existing.priority > incoming { return .yielded }
            preempted = existing.pid
        }

        let lease = ActiveAuraLease(
            pid: myPID,
            priority: incoming,
            isHold: hold,
            startedAt: now,
            uptimeAtStart: ProcessInfo.processInfo.systemUptime,
            ownerCommand: AuraCoordinator.commandName(of: myPID)
        )
        // The lease file is the contract: an unpersisted claim cannot be honoured
        // or released, so report the truth instead of painting uncoordinated. The
        // incumbent is only asked to dissolve once our ownership is on disk.
        guard write(lease) else { return .yielded }
        if let preempted { signalTerminate(preempted) }
        return .claimed(preemptedPID: preempted)
    }

    /// Releases `active.json` ONLY if the stored `pid == myPID`, so a process that
    /// was preempted never deletes the newer owner's lease.
    public func release(myPID: Int32 = getpid()) {
        guard let lock = FileLockHandle(url: lockURL), lock.lockBlocking() else { return }
        defer { lock.close() }

        guard let stored = storedLease(), stored.pid == myPID else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Drops a dead or expired `active.json` record (used by `BootRunner`).
    /// Returns true if a stale record existed (and was removed when `!dryRun`).
    /// Nothing is created or written while probing, so a dry run is read-only.
    @discardableResult
    public func cleanStale(dryRun: Bool = false, now: Double = Date().timeIntervalSince1970) -> Bool {
        guard hasLeaseFile() else { return false }

        // Corrupt JSON counts as stale: nothing can own the screen through it.
        let stale = storedLease().map { !isLive($0, now: now) } ?? true
        guard stale else { return false }
        if dryRun { return true }

        // Re-read under the lock: a fresh aura may have claimed in the meantime.
        guard let lock = FileLockHandle(url: lockURL), lock.lockBlocking() else { return false }
        defer { lock.close() }

        let confirmed: Bool
        if let stored = storedLease() {
            confirmed = !isLive(stored, now: now)
        } else {
            confirmed = hasLeaseFile()
        }
        guard confirmed else { return false }
        // Only report the sweep when the record is actually gone; `try?` would say
        // "cleaned" while leaving a ghost lease behind.
        do {
            try FileManager.default.removeItem(at: fileURL)
            return true
        } catch {
            return !hasLeaseFile()
        }
    }

    // MARK: Storage

    private func hasLeaseFile() -> Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    private func storedLease() -> ActiveAuraLease? {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(ActiveAuraLease.self, from: data)
    }

    /// A lease only counts while it is owned by a real, live process whose age is
    /// inside the staleness window. Age is measured on whichever clock is younger:
    /// the wall clock keeps running through system sleep while the aura's own
    /// render clock stalls, so a hold that is still painting never ages out.
    private func isLive(_ lease: ActiveAuraLease, now: Double) -> Bool {
        guard lease.pid > 1 else { return false }
        guard ageSeconds(lease, now: now) <= AuraCoordinator.maxAgeSeconds else { return false }
        guard isAlive(lease.pid) else { return false }
        if !isOwner(lease) {
            PulseLog.debug("aura: pid \(lease.pid) is no longer \(lease.ownerCommand ?? "agent-lume"); treating as stale")
            return false
        }
        return true
    }

    /// True unless the live pid has positively been recycled by another program.
    /// A lease from an older version records no owner name, so it keeps the
    /// historical behaviour (treated as ours).
    private func isOwner(_ lease: ActiveAuraLease) -> Bool {
        guard let expected = lease.ownerCommand else { return true }
        guard let actual = AuraCoordinator.commandName(of: lease.pid) else { return true }
        return actual == expected
    }

    private func ageSeconds(_ lease: ActiveAuraLease, now: Double) -> Double {
        let wallAge = now - lease.startedAt
        guard let uptimeAtStart = lease.uptimeAtStart else { return wallAge }
        let uptimeAge = ProcessInfo.processInfo.systemUptime - uptimeAtStart
        // A negative delta means the Mac rebooted since the lease was written, so
        // the wall clock is the only meaningful age.
        guard uptimeAge >= 0 else { return wallAge }
        return min(wallAge, uptimeAge)
    }

    @discardableResult
    private func write(_ lease: ActiveAuraLease) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(lease).write(to: fileURL, options: .atomic)
            return true
        } catch {
            PulseLog.warn("aura: could not write \(AuraCoordinator.fileName) (\(error.localizedDescription))")
            return false
        }
    }
}
