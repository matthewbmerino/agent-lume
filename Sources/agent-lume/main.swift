import Foundation
import AgentLumeCore

private func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data(("agent-lume: " + message + "\n").utf8))
    FileHandle.standardError.write(Data((CLIParser.usageText + "\n").utf8))
    exit(code)
}

private let version = "1.0.0"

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
