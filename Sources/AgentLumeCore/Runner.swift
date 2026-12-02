import Foundation
import Darwin

// MARK: - CLI model

public enum HookCLIKind: String, Equatable {
    case agy
    case hermes
}

public struct NotifyOptions: Equatable {
    public var agent: String = "custom"
    public var colors: String?
    public var durationMs: Int?
    public var detach: Bool = false
    public var dryRun: Bool = false
    public init() {}
}

public struct ShowcaseOptions: Equatable {
    /// nil cycles every brand palette; otherwise play just this preset.
    public var agent: String?
    public var colors: String?
    public init() {}
}

public struct SetupOptions: Equatable {
    /// Empty means auto-detect every installed agent.
    public var agents: [SetupAgent] = []
    public var assumeYes: Bool = false
    public var dryRun: Bool = false
    public var remove: Bool = false
    public var noPreview: Bool = false
    public var binary: String?
    public init() {}
}

public enum CLICommand: Equatable {
    case help
    case version
    case notify(NotifyOptions)
    case showcase(ShowcaseOptions)
    case setup(SetupOptions)
    case hook(HookCLIKind, dryRun: Bool)
    case configShow(path: String?)
    case configInit(path: String?, overwrite: Bool)
}

public enum CLIError: Error, Equatable, CustomStringConvertible {
    case unknownCommand(String)
    case unknownFlag(String)
    case missingValue(String)
    case invalidValue(flag: String, value: String)
    case unknownAgent(String)

    public var description: String {
        switch self {
        case let .unknownCommand(c): return "unknown command '\(c)'"
        case let .unknownFlag(f): return "unknown option '\(f)'"
        case let .missingValue(f): return "option '\(f)' requires a value"
        case let .invalidValue(flag, value): return "invalid value '\(value)' for \(flag)"
        case let .unknownAgent(a): return "unknown agent '\(a)' (expected \(SetupAgent.names))"
        }
    }
}

public enum CLIParser {
    public static let usageText = """
    agent-lume — a screen-edge glow for AI coding agents

    USAGE
      agent-lume notify --agent <antigravity|hermes|claude|codex|grok|gemini|approval|error|custom> [options]
      agent-lume showcase [--agent <name>] [--colors <csv>]
      agent-lume setup [claude|antigravity|codex|hermes ...] [options]
      agent-lume hook-agy [--dry-run]
      agent-lume hook-hermes [--dry-run]
      agent-lume config <init|show> [--path <file>] [--force]
      agent-lume help | version

    PRESETS
      antigravity (agy)                     Google rainbow spectrum
      hermes                                White and electric blue
      claude (claude-code, anthropic)       Anthropic terracotta
      codex (chatgpt, openai)               OpenAI indigo
      grok (grok-build, xai, cursor)        Grok Build obsidian and chrome
      gemini (gemini-cli, google)           Google rainbow spectrum (same as Antigravity)
      approval (attention, waiting, input)  Bright yellow, waiting on you
      error                                 Deep crimson, slightly longer
      custom                                Your own palette

    NOTIFY OPTIONS
      --agent <name>       Preset to fire (see PRESETS; aliases accepted)
      --colors <csv>       Override the palette, e.g. '#4285F4,#34A853,#FBBC05'
      --duration <ms>      Aura length in milliseconds (300-15000, default 2200)
      --detach             Re-exec in the background and return immediately
      --dry-run            Print the resolved plan, draw nothing

    SETUP OPTIONS
      <agent>              claude, antigravity, codex, hermes (aliases accepted)
      --yes, -y            Apply without asking
      --dry-run            Show what would change, write nothing
      --remove             Remove agent-lume hooks again
      --binary <path>      Hook command to write (default: this executable)
      --no-preview         Skip the celebratory aura
    SETUP EXAMPLES
      agent-lume setup
      agent-lume setup claude codex --yes
      agent-lume setup --remove

    EXAMPLES
      agent-lume showcase
      agent-lume notify --agent claude --detach
      agent-lume notify --agent custom --colors '#FF9F0A,#FFD60A' --duration 2600
      echo '{"terminationReason":"ERROR"}' | agent-lume hook-agy
    """

    public static func parse(_ arguments: [String]) throws -> CLICommand {
        var args = arguments
        guard !args.isEmpty else { return .help }

        if args.contains("--help") || args.contains("-h") || args[0] == "help" {
            return .help
        }
        if args[0] == "version" || args[0] == "--version" {
            return .version
        }

        let command = args.removeFirst()
        switch command {
        case "notify":
            return .notify(try parseNotify(args))
        case "showcase":
            return .showcase(try parseShowcase(args))
        case "setup":
            return .setup(try parseSetup(args))
        case "hook-agy":
            return .hook(.agy, dryRun: try parseHookFlags(args))
        case "hook-hermes":
            return .hook(.hermes, dryRun: try parseHookFlags(args))
        case "config":
            return try parseConfig(args)
        default:
            throw CLIError.unknownCommand(command)
        }
    }

    private static func parseNotify(_ args: [String]) throws -> NotifyOptions {
        var options = NotifyOptions()
        var index = 0
        while index < args.count {
            let flag = args[index]
            switch flag {
            case "--agent", "-a":
                options.agent = try value(args, &index, flag: flag).lowercased()
            case "--colors", "--color", "--colours", "--colour":
                options.colors = try value(args, &index, flag: flag)
            case "--duration", "--duration-ms":
                let raw = try value(args, &index, flag: flag)
                guard let ms = Int(raw), ms > 0 else {
                    throw CLIError.invalidValue(flag: flag, value: raw)
                }
                options.durationMs = ms
            case "--detach":
                options.detach = true
                index += 1
            case "--dry-run", "--dryrun":
                options.dryRun = true
                index += 1
            default:
                if flag.hasPrefix("-") { throw CLIError.unknownFlag(flag) }
                throw CLIError.unknownCommand(flag)
            }
        }
        return options
    }

    private static func parseShowcase(_ args: [String]) throws -> ShowcaseOptions {
        var options = ShowcaseOptions()
        var index = 0
        while index < args.count {
            let flag = args[index]
            switch flag {
            case "--agent", "-a":
                options.agent = try value(args, &index, flag: flag).lowercased()
            case "--colors", "--color", "--colours", "--colour":
                options.colors = try value(args, &index, flag: flag)
            default:
                if flag.hasPrefix("-") { throw CLIError.unknownFlag(flag) }
                throw CLIError.unknownCommand(flag)
            }
        }
        return options
    }

    private static func parseSetup(_ args: [String]) throws -> SetupOptions {
        var options = SetupOptions()
        var index = 0
        while index < args.count {
            let flag = args[index]
            switch flag {
            case "--yes", "-y":
                options.assumeYes = true
                index += 1
            case "--dry-run", "--dryrun":
                options.dryRun = true
                index += 1
            case "--remove", "--uninstall":
                options.remove = true
                index += 1
            case "--no-preview":
                options.noPreview = true
                index += 1
            case "--binary", "--path":
                options.binary = try value(args, &index, flag: flag)
            default:
                if flag.hasPrefix("-") { throw CLIError.unknownFlag(flag) }
                guard let agent = SetupAgent.resolve(flag) else {
                    throw CLIError.unknownAgent(flag)
                }
                if !options.agents.contains(agent) { options.agents.append(agent) }
                index += 1
            }
        }
        return options
    }

    private static func parseHookFlags(_ args: [String]) throws -> Bool {
        var dryRun = false
        for flag in args {
            switch flag {
            case "--dry-run", "--dryrun":
                dryRun = true
            default:
                throw CLIError.unknownFlag(flag)
            }
        }
        return dryRun
    }

    private static func parseConfig(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            throw CLIError.missingValue("config <init|show>")
        }
        var path: String?
        var overwrite = false
        var index = 1
        while index < args.count {
            let flag = args[index]
            switch flag {
            case "--path":
                path = try value(args, &index, flag: flag)
            case "--force", "--overwrite":
                overwrite = true
                index += 1
            default:
                throw CLIError.unknownFlag(flag)
            }
        }
        switch sub {
        case "show": return .configShow(path: path)
        case "init": return .configInit(path: path, overwrite: overwrite)
        default: throw CLIError.unknownCommand("config \(sub)")
        }
    }

    private static func value(_ args: [String], _ index: inout Int, flag: String) throws -> String {
        let next = index + 1
        guard next < args.count else { throw CLIError.missingValue(flag) }
        index = next + 1
        return args[next]
    }
}

// MARK: - Detach

public enum Detacher {
    /// Set on the child so it never re-detaches (no fork bomb).
    public static let environmentKey = "AGENT_LUME_DETACHED"

    public static func executablePath() -> String? {
        if let path = Bundle.main.executablePath, !path.isEmpty {
            return path
        }
        guard let first = CommandLine.arguments.first, !first.isEmpty else { return nil }
        if first.hasPrefix("/") { return first }
        let cwd = FileManager.default.currentDirectoryPath
        return (cwd as NSString).appendingPathComponent(first)
    }

    /// Pure: strips `--detach` from an argv tail.
    public static func argumentsWithoutDetach(_ arguments: [String]) -> [String] {
        arguments.filter { $0 != "--detach" }
    }

    public static func isAlreadyDetached(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[environmentKey] == "1"
    }

    /// Spawns the same binary with stdio on /dev/null and an inherited environment.
    /// Returns false (and lets the caller run inline) if the spawn fails.
    @discardableResult
    public static func respawn(arguments: [String]) -> Bool {
        guard !isAlreadyDetached() else { return false }
        guard let executable = executablePath() else {
            PulseLog.warn("detach: cannot resolve own executable path; running inline")
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = argumentsWithoutDetach(arguments)
        var environment = ProcessInfo.processInfo.environment
        environment[environmentKey] = "1"
        process.environment = environment
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        process.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        process.standardError = FileHandle(forWritingAtPath: "/dev/null")
        do {
            try process.run()
            return true
        } catch {
            PulseLog.warn("detach: spawn failed (\(error.localizedDescription)); running inline")
            return false
        }
    }
}

// MARK: - Signals

private func agentPulseSignalHandler(_ signalNumber: Int32) {
    CancelFlag.shared.request()
}

public enum SignalTrap {
    public static func install() {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, agentPulseSignalHandler)
        }
    }
}

// MARK: - Stdin

public enum StdInReader {
    /// Reads stdin until EOF or `timeoutMs`, never blocking a hook indefinitely.
    public static func readAll(timeoutMs: Int = 500) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        let deadline = Date().addingTimeInterval(Double(max(timeoutMs, 50)) / 1000.0)
        while Date() < deadline {
            var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 25)
            if ready > 0 {
                let count = read(STDIN_FILENO, &buffer, buffer.count)
                if count > 0 {
                    data.append(contentsOf: buffer[0..<count])
                    continue
                }
                break // EOF or read error
            } else if ready == 0 {
                continue
            } else {
                break
            }
        }
        return data
    }
}

// MARK: - Runner

public struct Runner {
    public var config: PulseConfig

    public init(config: PulseConfig = .defaultConfig) {
        self.config = config
    }

    /// Draws the aura for the request. AppKit work runs on the main thread; the
    /// call returns after ~durationMs. Soft-fails (0) without a window server so
    /// hooks never report failure.
    @discardableResult
    public func execute(_ request: PulseRequest) -> Int32 {
        SignalTrap.install()
        guard !CancelFlag.shared.isCancelled else { return 0 }

        let drew = ScreenEdgeGlowActuator().flash(
            .init(
                colorHex: request.colorHex,
                colors: request.colors,
                durationMs: request.durationMs
            )
        )
        if !drew { PulseLog.debug("aura: skipped") }
        return 0
    }

    /// Human-readable plan used by --dry-run (nothing is drawn).
    public func describe(_ request: PulseRequest) -> String {
        [
            "agent=\(request.agent)",
            "color=\(request.colorHex)",
            "colors=\(request.colors.count)",
            "durationMs=\(request.durationMs)",
            "detach=\(request.detach)",
        ].joined(separator: " ")
    }
}
