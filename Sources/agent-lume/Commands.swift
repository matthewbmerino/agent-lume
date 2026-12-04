import Foundation
import Darwin
import AppKit
import AgentLumeCore

// Command bodies for `agent-lume`. main.swift only parses and dispatches; every
// verb keeps its own exit codes and stdout/stderr streams here.

/// The one version string: `main.swift`'s `--version` and `status` both read it.
let agentLumeVersion = "1.5.0"

/// Prints `agent-lume: <message>` plus the usage block, then exits. The exit code
/// defaults to 2 (usage error); runtime failures pass 1.
func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data(("agent-lume: " + message + "\n").utf8))
    FileHandle.standardError.write(Data((CLIParser.usageText + "\n").utf8))
    exit(code)
}

/// Session id used by `agent-lume awake` leases.
private func defaultSessionID() -> String {
    if let session = ProcessInfo.processInfo.environment["AGENT_LUME_SESSION"], !session.isEmpty {
        return session
    }
    return "default"
}

private func batteryLine(_ snapshot: PowerSnapshot) -> String {
    let percent = snapshot.batteryPercent.map { "\($0)%" } ?? "n/a"
    return "\(snapshot.onBattery ? "battery" : "AC power") \(percent)"
}

private func secondsAgo(_ createdAt: Double) -> String {
    let seconds = max(0, Int(Date().timeIntervalSince1970 - createdAt))
    if seconds < 60 { return "\(seconds)s ago" }
    if seconds < 3600 { return "\(seconds / 60)m ago" }
    return "\(seconds / 3600)h ago"
}

/// The login LaunchAgent shares the setup table's column layout.
private func loginChangeLine(_ change: SetupChange, home: URL) -> String {
    let name = "login".padding(toLength: 12, withPad: " ", startingAt: 0)
    let status = change.status.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)
    var line = "  \(name)\(status)\(SetupFormat.shorten(change.path, homeDir: home))"
    if let detail = change.detail, !detail.isEmpty { line += " — \(detail)" }
    return line
}

private func bootAgentList(_ agents: [SetupAgent]) -> String {
    agents.isEmpty ? "none" : agents.map { $0.rawValue }.joined(separator: ", ")
}

private func bootAwakeLine(_ report: BootReport, dryRun: Bool) -> String {
    var parts: [String] = []
    if report.cleanedStaleAwakePID { parts.append(dryRun ? "would sweep stale pid" : "stale pid swept") }
    if report.cleanedExpiredAwakeStore { parts.append(dryRun ? "would clear expired leases" : "expired leases cleared") }
    return parts.isEmpty ? "clean" : parts.joined(separator: "; ")
}

private func bootAuraLine(_ report: BootReport, dryRun: Bool) -> String {
    guard report.cleanedStaleActiveAura else { return "clean" }
    return dryRun ? "would sweep stale aura lease" : "stale aura lease swept"
}

private func bootRevisitLine(_ report: BootReport) -> String {
    guard report.pendingRevisitCount > 0 else { return "queue empty" }
    let queue = "\(report.pendingRevisitCount) pending"
    return report.startedRevisitWatcher ? "\(queue); watcher started" : queue
}

/// Paints a queued glow under the cross-process lease, so a replay can never
/// stack on top of a live `--hold`.
private func replayGlow(_ item: PendingAura, hapticsEnabled: Bool, shape: AuraShape) {
    let coordinator = AuraCoordinator(directory: StateDirectory.defaultURL())
    guard case .claimed = coordinator.acquire(agent: item.agent, hold: false) else {
        PulseLog.debug("revisit: yielded to a higher-priority active aura")
        return
    }
    defer { coordinator.release() }
    _ = ScreenEdgeGlowActuator().flash(
        .init(
            colorHex: item.colorHex,
            colors: item.colors,
            durationMs: item.durationMs,
            display: item.display,
            agent: item.agent,
            motionStyle: AuraMotionStyle.resolve(preset: item.agent),
            hapticsEnabled: hapticsEnabled,
            shape: PendingAura.replayShape(for: item.shape ?? shape)
        )
    )
}

/// Paints one showcase aura under the same lease.
private func showcaseGlow(_ preset: Preset, display: DisplayTarget, hapticsEnabled: Bool, shape: AuraShape) {
    let coordinator = AuraCoordinator(directory: StateDirectory.defaultURL())
    guard case .claimed = coordinator.acquire(agent: preset.name, hold: false) else {
        PulseLog.debug("showcase: yielded to a higher-priority active aura")
        return
    }
    defer { coordinator.release() }
    _ = ScreenEdgeGlowActuator().flash(
        .init(
            colorHex: preset.colorHex,
            colors: preset.colors,
            durationMs: preset.durationMs,
            display: display,
            agent: preset.name,
            motionStyle: AuraMotionStyle.resolve(preset: preset.name),
            hapticsEnabled: hapticsEnabled,
            shape: shape
        )
    )
}

// MARK: - notify

func runNotify(_ options: NotifyOptions, rawArguments: [String]) -> Never {
    let configURL = ConfigLoader.defaultConfigURL()
    let loaded = ConfigLoader.load(from: configURL)
    if let warning = loaded.warning { PulseLog.warn(warning) }

    guard loaded.config.isKnown(options.agent) else {
        fail("unknown agent preset '\(options.agent)'")
    }

    let preset = loaded.config.preset(for: options.agent)
    guard let request = PulseRequest.resolve(
        preset: preset,
        colorsCSV: options.colors,
        durationMs: options.durationMs,
        detach: options.detach,
        hold: options.hold,
        mode: options.mode ?? loaded.config.resolvedMode,
        sourceAgent: options.source,
        display: options.display ?? loaded.config.resolvedDisplay,
        revisit: options.revisit ?? loaded.config.resolvedRevisitEnabled,
        revisitIdleSeconds: options.revisitIdleSeconds ?? loaded.config.resolvedRevisitIdleSeconds,
        shape: options.shape ?? loaded.config.resolvedShape
    ) else {
        fail("invalid --colors or --duration value")
    }

    if options.dryRun {
        print(Runner(config: loaded.config).describe(request))
        exit(0)
    }

    if !request.hold,
       let reason = DelegationFilter.suppressionReason(
        mode: request.mode,
        preset: request.agent,
        sourceAgent: request.sourceAgent
    ) {
        PulseLog.debug("notify: suppressed (\(reason))")
        exit(0)
    }

    if request.detach, Detacher.respawn(arguments: rawArguments) {
        exit(0)
    }

    exit(Runner(config: loaded.config).execute(request))
}

// MARK: - showcase

func runShowcase(_ options: ShowcaseOptions) -> Never {
    let configURL = ConfigLoader.defaultConfigURL()
    let loaded = ConfigLoader.load(from: configURL)
    if let warning = loaded.warning { PulseLog.warn(warning) }

    let display = options.display ?? loaded.config.resolvedDisplay
    let names = options.agent.map { [Preset.canonicalName($0)] } ?? Preset.showcaseNames
    for name in names {
        if CancelFlag.shared.isCancelled { break }
        guard loaded.config.isKnown(name) else { fail("unknown agent preset '\(name)'") }
        let preset = loaded.config.preset(for: name, colorsOverride: options.colors)
        print("→ \(preset.name)")
        fflush(stdout)
        showcaseGlow(
            preset,
            display: display,
            hapticsEnabled: loaded.config.resolvedHapticsEnabled,
            shape: options.shape ?? loaded.config.resolvedShape
        )
        if !CancelFlag.shared.isCancelled {
            usleep(300_000)
        }
    }
    exit(0)
}

// MARK: - revisit

func runRevisit(_ action: RevisitAction) -> Never {
    let stateDir = StateDirectory.defaultURL()
    let loaded = ConfigLoader.load(from: ConfigLoader.defaultConfigURL())
    if let warning = loaded.warning { PulseLog.warn(warning) }
    let maxWait = loaded.config.resolvedRevisitMaxWaitSeconds
    let idle = loaded.config.resolvedRevisitIdleSeconds
    let queue = PendingQueue(directory: stateDir)

    switch action {
    case .status:
        let pending = queue.all(maxWaitSeconds: maxWait)
        print("agent-lume revisit")
        print("")
        print("  state      \(stateDir.path)")
        print("  waiter     \(RevisitWaiter.isWatcherRunning(stateDir: stateDir) ? "running" : "stopped")")
        print("  idle       \(idle)s")
        print("  max wait   \(maxWait)s")
        if pending.isEmpty {
            print("  queue      empty")
        } else {
            print("  queue      \(pending.count) pending")
            for item in pending {
                let agent = item.agent.padding(toLength: 12, withPad: " ", startingAt: 0)
                print("    \(agent)\(item.colorHex)  \(item.display.rawValue)  \(secondsAgo(item.createdAt))")
            }
        }
        exit(0)

    case .replay:
        guard let item = queue.takeTopAndClear(maxWaitSeconds: maxWait) else {
            print("agent-lume: nothing queued")
            exit(0)
        }
        replayGlow(item, hapticsEnabled: loaded.config.resolvedHapticsEnabled, shape: loaded.config.resolvedShape)
        exit(0)

    case .clear:
        let count = queue.all(maxWaitSeconds: maxWait).count
        queue.clear()
        print("agent-lume: cleared \(count) pending glow\(count == 1 ? "" : "s")")
        exit(0)

    case let .watch(idleOverride, maxWaitOverride):
        exit(RevisitWaiter.watchAndReplay(
            stateDir: stateDir,
            maxWaitSeconds: maxWaitOverride ?? maxWait,
            idleThresholdSeconds: idleOverride ?? idle,
            onReplay: { item in
                replayGlow(item, hapticsEnabled: loaded.config.resolvedHapticsEnabled, shape: loaded.config.resolvedShape)
            }
        ))
    }
}

// MARK: - awake

func runAwake(_ options: AwakeOptions) -> Never {
    let stateDir = StateDirectory.defaultURL()
    let loaded = ConfigLoader.load(from: ConfigLoader.defaultConfigURL())
    if let warning = loaded.warning { PulseLog.warn(warning) }
    let store = AwakeLeaseStore(directory: stateDir)
    let controller = AwakeController()
    let ttl = options.ttlSeconds ?? loaded.config.resolvedAwakeTTLSeconds
    let floor = options.minBatteryPercent ?? loaded.config.resolvedAwakeMinBatteryPercent
    let session = options.session ?? defaultSessionID()

    switch options.action {
    case .start:
        do {
            let lease = try store.upsert(session: session, ttlSeconds: ttl, minBatteryPercent: floor)
            if !controller.isHolding(stateDir: stateDir) {
                _ = Detacher.spawn(arguments: ["awake", "hold"])
                // The holder is a fresh process (fork + exec), so give it a moment and
                // report a spawn that never came up instead of printing a false success.
                let deadline = Date().addingTimeInterval(2.0)
                while !controller.isHolding(stateDir: stateDir), Date() < deadline {
                    usleep(50_000)
                }
            }
            let lifetime = max(0, Int(lease.expiresAt - lease.createdAt))
            print("agent-lume awake: holding '\(lease.session)' for \(lifetime)s (floor \(lease.minBatteryPercent)%)")
            print("  leases     \(store.activeLeases().count)")
            guard controller.isHolding(stateDir: stateDir) else {
                FileHandle.standardError.write(Data(
                    "agent-lume: warning — the keep-awake holder did not start; the lease is recorded, re-run `agent-lume awake start`\n".utf8
                ))
                exit(1)
            }
            exit(0)
        } catch {
            fail("could not record awake lease: \(error.localizedDescription)", code: 1)
        }

    case .stop:
        do {
            let remaining = try store.remove(session: session)
            if remaining == 0 { controller.stopHolderIfNeeded(stateDir: stateDir) }
            print("agent-lume awake: released '\(session)' (\(remaining) lease\(remaining == 1 ? "" : "s") left)")
            exit(0)
        } catch {
            // Never pretend the hold ended: a failed write leaves the lease in place, so
            // the holder must keep running.
            fail("could not release awake lease: \(error.localizedDescription)", code: 1)
        }

    case .status:
        let leases = store.activeLeases()
        print("agent-lume awake")
        print("")
        print("  state      \(stateDir.path)")
        print("  holder     \(controller.isHolding(stateDir: stateDir) ? "running" : "stopped")")
        print("  power      \(batteryLine(LivePowerProvider().snapshot()))")
        if leases.isEmpty {
            print("  leases     none")
        } else {
            print("  leases     \(leases.count) (floor \(store.effectiveMinBattery())%)")
            let now = Date().timeIntervalSince1970
            for lease in leases {
                let name = lease.session.padding(toLength: 16, withPad: " ", startingAt: 0)
                print("    \(name)\(max(0, Int(lease.expiresAt - now)))s left, floor \(lease.minBatteryPercent)%")
            }
        }
        exit(0)

    case .clear:
        store.clear()
        controller.stopHolderIfNeeded(stateDir: stateDir)
        print("agent-lume awake: cleared all leases")
        exit(0)

    case .hold:
        exit(controller.hold(stateDir: stateDir))

    case .run:
        // No implicit TTL: the hold ends when the command exits unless --ttl caps it.
        exit(controller.runCommand(options.command, ttlSeconds: options.ttlSeconds ?? 0, minBatteryPercent: floor))
    }
}

// MARK: - run

/// Wraps a long command and announces how it ended. The child owns the terminal
/// verbatim (stdin/stdout/stderr are inherited), and its exit status is ours.
func runCommand(_ options: RunOptions) -> Never {
    let loaded = ConfigLoader.load(from: ConfigLoader.defaultConfigURL())
    if let warning = loaded.warning { PulseLog.warn(warning) }
    guard loaded.config.isKnown(options.agent) else {
        fail("unknown agent preset '\(options.agent)'")
    }

    let outcome = LongCommandRunner().run(options)
    if let preset = outcome.notifyPreset {
        PulseLog.debug(String(format: "run: %.1fs → %@", outcome.elapsedSeconds, preset))
    }
    exit(outcome.exitCode)
}

// MARK: - status

/// One agent's hook health, computed from a dry-run install: nothing is written,
/// so `status` stays strictly read-only.
private func hookHealth(manager: SetupManager, agent: SetupAgent) -> HookHealth {
    guard manager.isDetected(agent) else { return .absent }
    let changes = manager.install(agent: agent).changes
    return changes.allSatisfy { $0.status == .unchanged } ? .intact : .drifted
}

func runStatus() -> Never {
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    let loaded = ConfigLoader.load(from: ConfigLoader.defaultConfigURL())
    if let warning = loaded.warning { PulseLog.warn(warning) }
    let config = loaded.config
    let binary = SetupManager.resolveBinaryPath(
        homeDir: home,
        executablePath: Detacher.executablePath()
    )

    var report = StatusReport(version: agentLumeVersion, binaryPath: binary)
    report.otherBinaries = SetupManager.otherInstalledBinaries(activeBinaryPath: binary, homeDir: home)
    report.mode = config.resolvedMode
    report.shape = config.resolvedShape
    report.hapticsEnabled = TrackpadHaptics.isEnabled(configEnabled: config.resolvedHapticsEnabled)

    let login = LoginAgentManager(homeDir: home, binaryPath: binary, dryRun: true)
    report.loginPlistPath = login.isInstalled() ? login.plistURL.path : nil

    if let screen = NSScreen.screens.first {
        report.profile = DisplayProfile.from(screen: screen)
    }
    report.lightMode = OverlayEtiquette.liveLightMode()
    report.lowPowerMode = OverlayEtiquette.liveLowPowerMode()
    report.reduceMotion = OverlayEtiquette.liveReduceMotion()

    let manager = SetupManager(homeDir: home, binaryPath: binary, dryRun: true)
    report.hooks = SetupAgent.allCases.map {
        StatusHooksEntry(agent: $0, health: hookHealth(manager: manager, agent: $0))
    }

    let stateDir = StateDirectory.defaultURL()
    report.pendingRevisitCount = PendingQueue(directory: stateDir)
        .all(maxWaitSeconds: config.resolvedRevisitMaxWaitSeconds)
        .count
    report.revisitWatcherRunning = RevisitWaiter.isWatcherRunning(stateDir: stateDir)
    report.awakeLeaseCount = AwakeLeaseStore(directory: stateDir).activeLeases().count
    report.power = LivePowerProvider().snapshot()

    print(StatusFormatter.render(report, homeDir: home))
    exit(0)
}

// MARK: - mode

func runMode(_ newMode: NotificationMode?) -> Never {
    let configURL = ConfigLoader.defaultConfigURL()
    if let newMode {
        do {
            try ConfigLoader.setMode(newMode, at: configURL)
            let blurb = newMode == .calm
                ? "only the top-level agent glows when the full job finishes (approvals always glow)"
                : "every agent and delegated subagent glows as it finishes"
            print("agent-lume mode: \(newMode.rawValue) — \(blurb)")
            exit(0)
        } catch {
            fail("could not update \(configURL.path): \(error.localizedDescription)", code: 1)
        }
    } else {
        let loaded = ConfigLoader.load(from: configURL)
        if let warning = loaded.warning { PulseLog.warn(warning) }
        let current = loaded.config.resolvedMode
        let blurb = current == .calm
            ? "only the top-level agent glows when the full job finishes (approvals always glow)"
            : "every agent and delegated subagent glows as it finishes"
        print("agent-lume mode: \(current.rawValue) — \(blurb)")
        exit(0)
    }
}

// MARK: - setup

/// Everything `setup` resolves before it prints or writes anything.
private struct SetupRun {
    let home: URL
    let configURL: URL
    let defaultMode: NotificationMode
    let binary: String
    let manager: SetupManager
    let loginManager: LoginAgentManager
    let installed: [SetupAgent]
    let targets: [SetupAgent]
}

func runSetup(_ options: SetupOptions) -> Never {
    let run = makeSetupRun(options: options)
    var chosenMode: NotificationMode? = options.mode

    printSetupSummary(run, options: options, chosenMode: chosenMode)

    if !options.dryRun && !options.assumeYes {
        guard isatty(STDIN_FILENO) == 1 else {
            fflush(stdout)
            FileHandle.standardError.write(Data("agent-lume: non-interactive shell — re-run with --yes to apply\n".utf8))
            exit(1)
        }
        if !options.remove && chosenMode == nil {
            chosenMode = promptForMode(defaultMode: run.defaultMode)
        }
        confirmSetup(remove: options.remove)
    }

    persistMode(chosenMode: chosenMode, run: run, options: options)

    print("")
    let loginChange = applyLoginChange(run: run, options: options)
    let outcomes = options.remove ? run.manager.remove(agents: run.targets) : run.manager.install(agents: run.targets)
    let configured = printSetupOutcomes(
        outcomes,
        loginChange: loginChange,
        run: run,
        options: options,
        chosenMode: chosenMode
    )

    // First-glow preview: only on a real applied install, with a display present.
    if !options.remove && !options.dryRun && !options.noPreview,
       let first = configured.first,
       !NSScreen.screens.isEmpty,
       !Detacher.isAlreadyDetached() {
        _ = Detacher.respawn(arguments: ["notify", "--agent", first.rawValue, "--mode", "lively", "--detach"])
    }
    exit(0)
}

/// Resolves home, binary, managers and targets. Exits when there is nothing to do.
private func makeSetupRun(options: SetupOptions) -> SetupRun {
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    let configURL = ConfigLoader.defaultConfigURL()
    let loadedConfig = ConfigLoader.load(from: configURL)
    let binary = SetupManager.resolveBinaryPath(
        override: options.binary,
        homeDir: home,
        executablePath: Detacher.executablePath()
    )
    let manager = SetupManager(homeDir: home, binaryPath: binary, dryRun: options.dryRun)
    let loginManager = LoginAgentManager(homeDir: home, binaryPath: binary, dryRun: options.dryRun)
    let installed = manager.detectedAgents()

    var targets = options.agents
    if targets.isEmpty { targets = installed }

    // An install with nothing to install is a dead end, but removal must stay
    // reachable once the agent directories are gone — that is exactly when
    // people uninstall, and otherwise the login LaunchAgent is orphaned.
    if targets.isEmpty && !options.remove {
        let looked = SetupAgent.allCases.map { "\($0.rawValue) (~/\($0.detectionPath))" }
        print("agent-lume setup")
        print("")
        print("  No supported agents found in \(home.path).")
        print("  Looks for: \(looked.joined(separator: ", "))")
        print("")
        print("  Run `agent-lume setup <\(SetupAgent.names)>` to configure one anyway.")
        exit(1)
    }

    return SetupRun(
        home: home,
        configURL: configURL,
        defaultMode: loadedConfig.config.resolvedMode,
        binary: binary,
        manager: manager,
        loginManager: loginManager,
        installed: installed,
        targets: targets
    )
}

/// The plan table: what is detected, where the binary lives, and any second copy.
private func printSetupSummary(_ run: SetupRun, options: SetupOptions, chosenMode: NotificationMode?) {
    print(options.remove ? "agent-lume setup — removing agent-lume hooks" : "agent-lume setup")
    print("")
    for agent in run.targets {
        let mark = run.installed.contains(agent) ? "detected" : "not detected"
        print("  \(agent.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0))\(agent.displayName) — \(mark)")
        if agent == .hermes, run.installed.contains(agent) {
            let profiles = run.manager.hermesHomes().dropFirst().map { $0.label }
            if !profiles.isEmpty {
                print("  \(String(repeating: " ", count: 12))profiles: \(profiles.joined(separator: ", "))")
            }
        }
    }
    print("")
    print("  binary    \(run.binary)")
    if !options.remove {
        print("  mode      \((chosenMode ?? run.defaultMode).rawValue)")
    }
    if let config = run.targets.first?.configPath {
        print("  config    ~/\(config)\(run.targets.count > 1 ? " (+\(run.targets.count - 1) more)" : "")")
    }
    if options.dryRun {
        print("  dry run   nothing will be written")
    }
    if !options.remove {
        // Calm, non-destructive heads-up: a curl install and a Homebrew install
        // both wired into hooks would otherwise fight over every glow.
        let others = SetupManager.otherInstalledBinaries(activeBinaryPath: run.binary, homeDir: run.home)
        if !others.isEmpty {
            let list = others.map { SetupFormat.shorten($0, homeDir: run.home) }.joined(separator: ", ")
            let active = SetupFormat.shorten(run.binary, homeDir: run.home)
            print("  note      another agent-lume exists at \(list); hooks and login job point to \(active)")
        }
    }
}

/// Asks for the notification mode. EOF or an unrecognised answer exits without writing.
private func promptForMode(defaultMode: NotificationMode) -> NotificationMode {
    print("")
    print("  Notification mode:")
    print("    [1] calm\(defaultMode == .calm ? " (default)" : "")   — only the main agent glows when the full job finishes")
    print("    [2] lively\(defaultMode == .lively ? " (default)" : "") — every delegated agent & subagent glows as it finishes")
    print("")
    print("  Choose mode [1/2] (Enter for \(defaultMode.rawValue)): ", terminator: "")
    fflush(stdout)
    guard let picked = SetupPrompt.chooseMode(readLine(), fallback: defaultMode) else {
        print("")
        print("  nothing changed")
        exit(0)
    }
    return picked
}

/// `[Y/n]` gate. Enter means yes; anything starting with "n" aborts without writing.
private func confirmSetup(remove: Bool) {
    print("")
    print(remove ? "  Remove these hooks? [Y/n] " : "  Configure these hooks? [Y/n] ", terminator: "")
    fflush(stdout)
    guard SetupPrompt.confirmed(readLine()) else {
        print("")
        print("  nothing changed")
        exit(0)
    }
}

/// Records the mode, but only for a real applied install.
private func persistMode(chosenMode: NotificationMode?, run: SetupRun, options: SetupOptions) {
    guard !options.remove, !options.dryRun else { return }
    let finalMode = chosenMode ?? run.defaultMode
    guard chosenMode != nil || !FileManager.default.fileExists(atPath: run.configURL.path) else { return }
    do {
        try ConfigLoader.setMode(finalMode, at: run.configURL)
    } catch {
        PulseLog.warn("setup: could not save mode to \(run.configURL.path) (\(error.localizedDescription))")
    }
}

private func applyLoginChange(run: SetupRun, options: SetupOptions) -> SetupChange? {
    if options.remove {
        // Unload first so launchd never re-runs a job whose plist is gone.
        if !options.dryRun && run.loginManager.isInstalled() {
            Launchctl.bootout(plistURL: run.loginManager.plistURL)
        }
        let change = run.loginManager.remove()
        return change.status != .absent ? change : nil
    }
    guard !options.noLogin else { return nil }
    return run.loginManager.install(agents: options.agents)
}

/// Prints the per-file change table and the closing verdict; returns what it wired up.
@discardableResult
private func printSetupOutcomes(
    _ outcomes: [SetupAgentOutcome],
    loginChange: SetupChange?,
    run: SetupRun,
    options: SetupOptions,
    chosenMode: NotificationMode?
) -> [SetupAgent] {
    for outcome in outcomes {
        for change in outcome.changes {
            print(SetupFormat.changeLine(agent: outcome.agent, change: change, homeDir: run.home))
        }
    }
    if let loginChange {
        print(loginChangeLine(loginChange, home: run.home))
    }

    let configured = outcomes.filter { $0.isConfigured }.map { $0.agent }
    print("")
    if options.remove {
        print(options.dryRun ? "  dry run — would remove agent-lume hooks" : "  done — agent-lume hooks removed")
    } else if configured.isEmpty {
        print("  nothing to configure")
    } else {
        let names = configured.map { $0.rawValue }.joined(separator: ", ")
        if options.dryRun {
            print("  dry run — would wire up \(names)")
        } else {
            let finalMode = chosenMode ?? run.defaultMode
            print("  done — \(names) \(configured.count == 1 ? "is" : "are") wired up (mode: \(finalMode.rawValue); change anytime with `agent-lume mode`)")
        }
    }
    return configured
}

// MARK: - boot

func runBoot(_ options: BootOptions) -> Never {
    // Runs from launchd at login: silent on stdout unless asked to explain.
    let loaded = ConfigLoader.load(from: ConfigLoader.defaultConfigURL())
    if options.verbose, let warning = loaded.warning { PulseLog.warn(warning) }
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    let stateDir = StateDirectory.defaultURL()
    let binary = SetupManager.resolveBinaryPath(
        override: options.binary,
        homeDir: home,
        executablePath: Detacher.executablePath()
    )
    let idle = loaded.config.resolvedRevisitIdleSeconds
    let maxWait = loaded.config.resolvedRevisitMaxWaitSeconds
    let bootRunner = BootRunner(
        homeDir: home,
        stateDir: stateDir,
        binaryPath: binary,
        config: loaded.config,
        dryRun: options.dryRun,
        startRevisitWatcher: {
            Detacher.respawn(arguments: ["revisit", "watch", "--idle", "\(idle)", "--max-wait", "\(maxWait)"])
        }
    )
    let report = bootRunner.run(explicitAgents: options.agents)

    if options.dryRun || options.verbose {
        print("agent-lume boot")
        print("")
        print("  binary      \(binary)")
        print("  healed      \(bootAgentList(report.healedAgents))")
        print("  unchanged   \(bootAgentList(report.unchangedAgents))")
        if !report.skippedAgents.isEmpty {
            print("  skipped     \(bootAgentList(report.skippedAgents))")
        }
        print("  awake       \(bootAwakeLine(report, dryRun: options.dryRun))")
        print("  aura        \(bootAuraLine(report, dryRun: options.dryRun))")
        print("  revisit     \(bootRevisitLine(report))")
        if options.dryRun {
            print("  dry run     nothing will be written")
        }
    }
    exit(0)
}

// MARK: - hook

func runHook(_ kind: HookCLIKind, dryRun: Bool) -> Never {
    let payload = StdInReader.readAll(timeoutMs: 500)
    let decision: NotificationDecision
    let sourceName: String
    let response: String
    switch kind {
    case .agy:
        decision = HookDecision.antigravity(payload: payload)
        sourceName = "antigravity"
        // PreToolUse needs an explicit `{"decision":"allow"}`; Stop keeps `{}`.
        response = HookDecision.antigravityResponseJSON(payload: payload)
    case .hermes:
        decision = HookDecision.hermes(payload: payload)
        sourceName = "hermes"
        response = "{}"
    }

    let loaded = ConfigLoader.load(from: ConfigLoader.defaultConfigURL())
    let mode = loaded.config.resolvedMode
    let suppressed = decision.presetName.flatMap { preset in
        DelegationFilter.suppressionReason(
            mode: mode,
            preset: preset,
            sourceAgent: sourceName,
            payload: payload
        )
    }

    if dryRun {
        // Hooks must always answer on stdout and exit 0, even in dry-run.
        let note = suppressed.map { "suppressed (\($0))" } ?? decision.reason
        FileHandle.standardError.write(Data(("agent-lume: dry-run \(kind.rawValue): \(note)\n").utf8))
        print(response)
        exit(0)
    }

    if let suppressed {
        FileHandle.standardError.write(Data(("agent-lume: no-op (\(suppressed))\n").utf8))
    } else if let forwarded = HookDecision.notifyArguments(for: decision, source: sourceName, detach: true) {
        // Fire-and-forget: print the response immediately and let the detached
        // child do the work.
        if Detacher.respawn(arguments: forwarded) == false {
            PulseLog.warn("hook: could not detach notifier; notification skipped")
        }
    } else {
        FileHandle.standardError.write(Data(("agent-lume: no-op (\(decision.reason))\n").utf8))
    }
    print(response)
    exit(0)
}

// MARK: - config

func runConfigShow(_ path: String?) -> Never {
    if let path {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let loaded = ConfigLoader.load(from: url)
        if let warning = loaded.warning { PulseLog.warn(warning) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(loaded.config), let text = String(data: data, encoding: .utf8) {
            print(text)
        } else {
            print(ConfigLoader.defaultConfigJSON())
        }
    } else {
        print(ConfigLoader.defaultConfigJSON())
    }
    exit(0)
}

func runConfigInit(_ path: String?, overwrite: Bool) -> Never {
    let url = path.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? ConfigLoader.defaultConfigURL()
    do {
        let wrote = try ConfigLoader.writeDefaultConfig(to: url, overwrite: overwrite)
        if wrote {
            print("wrote \(url.path)")
        } else {
            print("\(url.path) already exists (pass --force to overwrite)")
        }
        exit(0)
    } catch {
        fail("could not write \(url.path): \(error.localizedDescription)", code: 1)
    }
}
