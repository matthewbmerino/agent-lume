import Foundation
import Darwin

#if canImport(AgentLumeEngine)
import AgentLumeEngine
#endif

// MARK: - Login LaunchAgent

/// The one-shot `launchd` job that re-heals agent-lume after every GUI login.
///
/// Deliberately `RunAtLoad` only: the job runs `<binary> boot` once (~30 ms),
/// repairs whatever drifted and exits. There is no `KeepAlive`, so nothing is
/// left resident in the background.
public enum LoginAgent {
    public static let label = "com.agent-lume.login"
    public static let plistFileName = "com.agent-lume.login.plist"

    public static func plistURL(homeDir: URL) -> URL {
        homeDir
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent(plistFileName)
    }

    /// Canonical `ProgramArguments` for `launchd`:
    /// - Empty `agents` => `[binaryPath, "boot"]` (auto-heal every detected agent)
    /// - Non-empty `agents` => `[binaryPath, "boot", ...]`, deduplicated and
    ///   emitted in `SetupAgent.allCases` order so the plist is byte-stable
    ///   regardless of the order the user typed the names in.
    public static func programArguments(binaryPath: String, agents: [SetupAgent] = []) -> [String] {
        var arguments = [binaryPath, "boot"]
        for agent in SetupAgent.allCases where agents.contains(agent) {
            arguments.append(agent.rawValue)
        }
        return arguments
    }

    /// Renders a valid XML property list via `PropertyListSerialization`.
    /// `KeepAlive` is intentionally absent: this job must never be restarted.
    public static func renderPlist(binaryPath: String, agents: [SetupAgent] = []) throws -> Data {
        let propertyList: [String: Any] = [
            "Label": label,
            "ProgramArguments": programArguments(binaryPath: binaryPath, agents: agents),
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Background",
            "Nice": 10,
        ]
        return try PropertyListSerialization.data(
            fromPropertyList: propertyList,
            format: .xml,
            options: 0
        )
    }
}

// MARK: - Manager

/// Installs / removes `~/Library/LaunchAgents/com.agent-lume.login.plist`.
/// Every write is atomic and lands at mode 0644; a dry run touches nothing.
public struct LoginAgentManager {
    public let homeDir: URL
    public let binaryPath: String
    public let dryRun: Bool
    private let fileManager: FileManager

    public init(
        homeDir: URL,
        binaryPath: String,
        dryRun: Bool = false,
        fileManager: FileManager = .default
    ) {
        self.homeDir = homeDir
        self.binaryPath = binaryPath
        self.dryRun = dryRun
        self.fileManager = fileManager
    }

    public var plistURL: URL { LoginAgent.plistURL(homeDir: homeDir) }

    public func isInstalled() -> Bool {
        fileManager.fileExists(atPath: plistURL.path)
    }

    /// Idempotent install/update. Missing => `.created`, byte-identical =>
    /// `.unchanged` (no write at all), different or unreadable => `.updated`.
    public func install(agents: [SetupAgent] = []) -> SetupChange {
        let path = plistURL.path
        let rendered: Data
        do {
            rendered = try LoginAgent.renderPlist(binaryPath: binaryPath, agents: agents)
        } catch {
            return SetupChange(
                path: path,
                status: .skipped,
                detail: "could not render the login LaunchAgent: \(error.localizedDescription)"
            )
        }

        let exists = fileManager.fileExists(atPath: plistURL.path)
        if let existing = try? Data(contentsOf: plistURL), existing == rendered {
            return SetupChange(path: path, status: .unchanged)
        }

        let status: SetupStatus = exists ? .updated : .created
        if dryRun { return SetupChange(path: path, status: status) }
        do {
            try write(rendered)
        } catch {
            return SetupChange(path: path, status: .skipped, detail: "could not write: \(error.localizedDescription)")
        }
        return SetupChange(path: path, status: status)
    }

    /// Removes the plist if present. A dry run reports what it would do and
    /// leaves the file alone.
    public func remove() -> SetupChange {
        let path = plistURL.path
        guard isInstalled() else { return SetupChange(path: path, status: .absent) }
        if dryRun { return SetupChange(path: path, status: .removed) }
        do {
            try fileManager.removeItem(at: plistURL)
        } catch {
            return SetupChange(path: path, status: .skipped, detail: "could not remove: \(error.localizedDescription)")
        }
        return SetupChange(path: path, status: .removed)
    }

    /// Atomic write, then an explicit 0644 so the mode never depends on umask.
    private func write(_ data: Data) throws {
        try fileManager.createDirectory(
            at: plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: plistURL, options: .atomic)
        try? fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: 0o644)],
            ofItemAtPath: plistURL.path
        )
    }
}

// MARK: - Boot report

/// Everything `agent-lume boot` noticed, so the CLI can print it under
/// `--verbose` / `--dry-run` and stay silent otherwise.
public struct BootReport: Equatable {
    public var healedAgents: [SetupAgent]
    public var unchangedAgents: [SetupAgent]
    public var skippedAgents: [SetupAgent]
    public var cleanedStaleAwakePID: Bool
    public var cleanedExpiredAwakeStore: Bool
    public var cleanedStaleActiveAura: Bool
    public var pendingRevisitCount: Int
    public var startedRevisitWatcher: Bool

    public init(
        healedAgents: [SetupAgent] = [],
        unchangedAgents: [SetupAgent] = [],
        skippedAgents: [SetupAgent] = [],
        cleanedStaleAwakePID: Bool = false,
        cleanedExpiredAwakeStore: Bool = false,
        cleanedStaleActiveAura: Bool = false,
        pendingRevisitCount: Int = 0,
        startedRevisitWatcher: Bool = false
    ) {
        self.healedAgents = healedAgents
        self.unchangedAgents = unchangedAgents
        self.skippedAgents = skippedAgents
        self.cleanedStaleAwakePID = cleanedStaleAwakePID
        self.cleanedExpiredAwakeStore = cleanedExpiredAwakeStore
        self.cleanedStaleActiveAura = cleanedStaleActiveAura
        self.pendingRevisitCount = pendingRevisitCount
        self.startedRevisitWatcher = startedRevisitWatcher
    }
}

// MARK: - Boot runner

/// The idempotent login self-heal: re-wire hooks, sweep state left behind by a
/// reboot, and resume any glow that was still waiting to be replayed.
public struct BootRunner {
    public let homeDir: URL
    public let stateDir: URL
    public let binaryPath: String
    public let config: PulseConfig
    public let dryRun: Bool
    private let fileManager: FileManager
    /// Injected so tests (and the CLI) control how `revisit watch` is spawned.
    public let startRevisitWatcher: (() -> Bool)?

    public init(
        homeDir: URL,
        stateDir: URL,
        binaryPath: String,
        config: PulseConfig = .defaultConfig,
        dryRun: Bool = false,
        fileManager: FileManager = .default,
        startRevisitWatcher: (() -> Bool)? = nil
    ) {
        self.homeDir = homeDir
        self.stateDir = stateDir
        self.binaryPath = binaryPath
        self.config = config
        self.dryRun = dryRun
        self.fileManager = fileManager
        self.startRevisitWatcher = startRevisitWatcher
    }

    public func run(
        explicitAgents: [SetupAgent] = [],
        now: Double = Date().timeIntervalSince1970
    ) -> BootReport {
        var report = BootReport()

        let setup = SetupManager(
            homeDir: homeDir,
            binaryPath: binaryPath,
            dryRun: dryRun,
            fileManager: fileManager
        )
        let targets = explicitAgents.isEmpty ? setup.detectedAgents() : explicitAgents
        for outcome in setup.install(agents: targets) {
            if outcome.changes.contains(where: { $0.status.isWrite }) {
                report.healedAgents.append(outcome.agent)
            } else if outcome.isConfigured {
                report.unchangedAgents.append(outcome.agent)
            } else {
                report.skippedAgents.append(outcome.agent)
            }
        }

        cleanStaleAwakeState(now: now, report: &report)
        // A pre-reboot `active.json` names a dead aura owner; sweep it so the
        // first glow after login is never yielded to a ghost.
        report.cleanedStaleActiveAura = AuraCoordinator(directory: stateDir)
            .cleanStale(dryRun: dryRun, now: now)
        resumePendingRevisit(now: now, report: &report)
        return report
    }

    /// Drops the pid file and the expired lease store a previous boot left
    /// behind — but only while no live holder owns `awake.lock`.
    private func cleanStaleAwakeState(now: Double, report: inout BootReport) {
        guard !AwakeController().isHolding(stateDir: stateDir) else { return }

        let pidURL = stateDir.appendingPathComponent(AwakeController.pidFileName)
        let store = AwakeLeaseStore(directory: stateDir)
        let hasStalePID = fileManager.fileExists(atPath: pidURL.path)
        let hasExpiredStore = fileManager.fileExists(atPath: store.fileURL.path)
            && store.activeLeases(now: now).isEmpty
        guard hasStalePID || hasExpiredStore else { return }

        if dryRun {
            report.cleanedStaleAwakePID = hasStalePID
            report.cleanedExpiredAwakeStore = hasExpiredStore
            return
        }

        // Hold the holder lock for the sweep so a keep-awake process cannot
        // start (and own these files) while we delete them. Busy means somebody
        // is genuinely holding the Mac awake: back off.
        let lockURL = stateDir.appendingPathComponent(AwakeController.lockName)
        guard let lock = FileLockHandle(url: lockURL) else { return }
        switch lock.attemptLock() {
        case .acquired:
            break
        case .busy, .failed:
            lock.close()
            return
        }
        defer { lock.close() }

        // `awake start` serialises on awake-leases.lock, not awake.lock, so hold
        // both while re-reading and sweeping: an upsert landing in this window
        // must never have its live lease deleted underneath it. Failing to take
        // the store lock means somebody is mutating it — leave everything alone.
        guard let storeLock = FileLockHandle(url: stateDir.appendingPathComponent(AwakeLeaseStore.lockName)),
              storeLock.lockBlocking() else { return }
        defer { storeLock.close() }

        // Re-read under the locks: a lease may have been upserted between the
        // probe above and here, and a live one must survive.
        let pidIsStale = fileManager.fileExists(atPath: pidURL.path)
        let storeIsExpired = fileManager.fileExists(atPath: store.fileURL.path)
            && store.activeLeases(now: now).isEmpty
        guard pidIsStale || storeIsExpired else { return }

        if pidIsStale {
            do {
                try fileManager.removeItem(at: pidURL)
                report.cleanedStaleAwakePID = true
            } catch {
                // An unremovable pid file is not worth failing the login over.
            }
        }
        if storeIsExpired {
            store.clearUnlocked()
            report.cleanedExpiredAwakeStore = true
        }
    }

    /// Restarts the replay waiter when unexpired glows survived the reboot.
    private func resumePendingRevisit(now: Double, report: inout BootReport) {
        let queue = PendingQueue(directory: stateDir)
        let pending = queue.all(
            maxWaitSeconds: config.resolvedRevisitMaxWaitSeconds,
            now: now
        )
        report.pendingRevisitCount = pending.count
        guard !pending.isEmpty, !dryRun else { return }
        guard !RevisitWaiter.isWatcherRunning(stateDir: stateDir) else { return }
        report.startedRevisitWatcher = startRevisitWatcher?() ?? false
    }
}

// MARK: - launchd helper

/// Best-effort live `launchctl` helper. Only the CLI calls this, and only on a
/// real `setup --remove`; tests never touch it.
public enum Launchctl {
    /// Runs `/bin/launchctl bootout gui/<uid> <plistPath>` with stdio silenced.
    /// Failures (not loaded, sandboxed, older macOS) are ignored: the plist is
    /// deleted either way and launchd drops it on the next login regardless.
    public static func bootout(plistURL: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(getuid())", plistURL.path]
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        process.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        process.standardError = FileHandle(forWritingAtPath: "/dev/null")
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            // launchd will not have the job loaded; removing the plist is enough.
        }
    }
}
