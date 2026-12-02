import Foundation
import Darwin
import AppKit
import AgentLumeCore

private func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data(("agent-lume: " + message + "\n").utf8))
    FileHandle.standardError.write(Data((CLIParser.usageText + "\n").utf8))
    exit(code)
}

private let version = "1.1.0"

// Parse first so even --help/--dry-run paths are cheap and side-effect free.
let rawArguments = Array(CommandLine.arguments.dropFirst())
let command: CLICommand
do {
    command = try CLIParser.parse(rawArguments)
} catch {
    let description = (error as? CLIError)?.description ?? "\(error)"
    fail(description)
}

SignalTrap.install()

switch command {
case .help:
    print(CLIParser.usageText)
    exit(0)

case .version:
    print("agent-lume \(version)")
    exit(0)

case let .notify(options):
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
        detach: options.detach
    ) else {
        fail("invalid --colors or --duration value")
    }

    if options.dryRun {
        print(Runner(config: loaded.config).describe(request))
        exit(0)
    }

    if request.detach, Detacher.respawn(arguments: rawArguments) {
        exit(0)
    }

    exit(Runner(config: loaded.config).execute(request))

case let .showcase(options):
    let configURL = ConfigLoader.defaultConfigURL()
    let loaded = ConfigLoader.load(from: configURL)
    if let warning = loaded.warning { PulseLog.warn(warning) }

    let names = options.agent.map { [Preset.canonicalName($0)] } ?? Preset.showcaseNames
    for name in names {
        if CancelFlag.shared.isCancelled { break }
        guard loaded.config.isKnown(name) else { fail("unknown agent preset '\(name)'") }
        let preset = loaded.config.preset(for: name, colorsOverride: options.colors)
        print("→ \(preset.name)")
        fflush(stdout)
        _ = ScreenEdgeGlowActuator().flash(
            .init(
                colorHex: preset.colorHex,
                colors: preset.colors,
                durationMs: preset.durationMs
            )
        )
        if !CancelFlag.shared.isCancelled {
            usleep(300_000)
        }
    }
    exit(0)

case let .setup(options):
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    let binary = SetupManager.resolveBinaryPath(
        override: options.binary,
        homeDir: home,
        executablePath: Detacher.executablePath()
    )
    let manager = SetupManager(homeDir: home, binaryPath: binary, dryRun: options.dryRun)
    let installed = manager.detectedAgents()

    var targets = options.agents
    if targets.isEmpty { targets = installed }

    if targets.isEmpty {
        let looked = SetupAgent.allCases.map { "\($0.rawValue) (~/\($0.detectionPath))" }
        print("agent-lume setup")
        print("")
        print("  No supported agents found in \(home.path).")
        print("  Looks for: \(looked.joined(separator: ", "))")
        print("")
        print("  Run `agent-lume setup <claude|antigravity|codex|hermes>` to configure one anyway.")
        exit(1)
    }

    print(options.remove ? "agent-lume setup — removing agent-lume hooks" : "agent-lume setup")
    print("")
    for agent in targets {
        let mark = installed.contains(agent) ? "detected" : "not detected"
        print("  \(agent.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0))\(agent.displayName) — \(mark)")
        if agent == .hermes, installed.contains(agent) {
            let profiles = manager.hermesHomes().dropFirst().map { $0.label }
            if !profiles.isEmpty {
                print("  \(String(repeating: " ", count: 12))profiles: \(profiles.joined(separator: ", "))")
            }
        }
    }
    print("")
    print("  binary    \(binary)")
    if let config = targets.first?.configPath {
        print("  config    ~/\(config)\(targets.count > 1 ? " (+\(targets.count - 1) more)" : "")")
    }
    if options.dryRun {
        print("  dry run   nothing will be written")
    }

    if !options.dryRun && !options.assumeYes {
        guard isatty(STDIN_FILENO) == 1 else {
            fflush(stdout)
            FileHandle.standardError.write(Data("agent-lume: non-interactive shell — re-run with --yes to apply\n".utf8))
            exit(1)
        }
        print("")
        print(options.remove ? "  Remove these hooks? [Y/n] " : "  Configure these hooks? [Y/n] ", terminator: "")
        fflush(stdout)
        guard SetupPrompt.confirmed(readLine()) else {
            print("")
            print("  nothing changed")
            exit(0)
        }
    }

    print("")
    let outcomes = options.remove ? manager.remove(agents: targets) : manager.install(agents: targets)
    for outcome in outcomes {
        for change in outcome.changes {
            print(SetupFormat.changeLine(agent: outcome.agent, change: change, homeDir: home))
        }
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
            print("  done — \(names) \(configured.count == 1 ? "is" : "are") wired up")
        }
    }

    if !options.remove && !options.dryRun && !options.noPreview,
       let first = configured.first,
       !NSScreen.screens.isEmpty,
       !Detacher.isAlreadyDetached() {
        _ = Detacher.respawn(arguments: ["notify", "--agent", first.rawValue, "--detach"])
    }
    exit(0)

case let .hook(kind, dryRun):
    let payload = StdInReader.readAll(timeoutMs: 500)
    let decision: NotificationDecision
    switch kind {
    case .agy: decision = HookDecision.antigravity(payload: payload)
    case .hermes: decision = HookDecision.hermes(payload: payload)
    }

    if dryRun {
        // Hooks must always answer `{}` on stdout and exit 0, even in dry-run.
        FileHandle.standardError.write(Data(("agent-lume: dry-run \(kind.rawValue): \(decision.reason)\n").utf8))
        print("{}")
        exit(0)
    }

    if let forwarded = HookDecision.notifyArguments(for: decision, detach: true) {
        // Fire-and-forget: print {} immediately and let the detached child do the work.
        if Detacher.respawn(arguments: forwarded) == false {
            PulseLog.warn("hook: could not detach notifier; notification skipped")
        }
    } else {
        FileHandle.standardError.write(Data(("agent-lume: no-op (\(decision.reason))\n").utf8))
    }
    print("{}")
    exit(0)

case .configShow(let path):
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

case let .configInit(path, overwrite):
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
