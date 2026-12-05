import Foundation
import Darwin

#if canImport(AgentLumeEngine)
import AgentLumeEngine
#endif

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
    public var hold: Bool = false
    public var dryRun: Bool = false
    /// nil keeps the configured mode.
    public var mode: NotificationMode?
    /// Caller agent identity for calm-mode filtering (e.g. "hermes" when firing "error").
    public var source: String?
    /// nil keeps the configured display.
    public var display: DisplayTarget?
    /// nil keeps the configured behaviour; true forces revisit, false never defers.
    public var revisit: Bool?
    public var revisitIdleSeconds: Int?
    /// nil keeps the configured shape (`bezel` by default).
    public var shape: AuraShape?
    public init() {}
}

public struct ShowcaseOptions: Equatable {
    /// nil cycles every brand palette; otherwise play just this preset.
    public var agent: String?
    public var colors: String?
    public var display: DisplayTarget?
    /// nil keeps the configured shape.
    public var shape: AuraShape?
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
    /// Optional mode to write during setup (nil prompts interactively or keeps default/existing).
    public var mode: NotificationMode?
    /// Skip installing the macOS login self-heal LaunchAgent.
    public var noLogin: Bool = false
    public init() {}
}

public struct BootOptions: Equatable {
    /// Empty means auto-heal every detected agent.
    public var agents: [SetupAgent] = []
    public var dryRun: Bool = false
    public var verbose: Bool = false
    public var binary: String?
    public init() {}
}

public enum RevisitAction: Equatable {
    case status
    case replay
    case clear
    case watch(idleSeconds: Int?, maxWaitSeconds: Int?)
}

public enum AwakeAction: Equatable {
    case start
    case stop
    case status
    case clear
    case hold
    case run
}

public struct AwakeOptions: Equatable {
    public var action: AwakeAction = .status
    public var session: String?
    public var ttlSeconds: Int?
    public var minBatteryPercent: Int?
    public var command: [String] = []
    public init(action: AwakeAction = .status) {
        self.action = action
    }
}

/// `agent-lume run` — wrap a long command and glow when it finishes.
public struct RunOptions: Equatable {
    /// Glows only when the command took at least this many seconds.
    public var minDurationSeconds: Double = 0
    /// Hold a keep-awake assertion for the command's lifetime.
    public var keepAwake: Bool = false
    /// Preset for a successful exit (an error preset is used on failure).
    public var agent: String = "custom"
    /// nil keeps the configured display.
    public var display: DisplayTarget?
    /// nil keeps the configured shape.
    public var shape: AuraShape?
    /// The command, verbatim from after `--`.
    public var command: [String] = []
    public init() {}
}

public enum CLICommand: Equatable {
    case help
    case version
    case notify(NotifyOptions)
    case showcase(ShowcaseOptions)
    case setup(SetupOptions)
    case boot(BootOptions)
    case mode(NotificationMode?)
    case hook(HookCLIKind, dryRun: Bool)
    case revisit(RevisitAction)
    case awake(AwakeOptions)
    case run(RunOptions)
    case status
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
    agent-lume — a screen-edge glow for AI agents

    USAGE
      agent-lume notify --agent <antigravity|hermes|claude|codex|grok|gemini|approval|error|custom> [options]
      agent-lume showcase [--agent <name>] [--colors <csv>] [--display <all|cursor|main|window>] [--shape <bezel|notch|pointer>]
      agent-lume setup [claude|antigravity|codex|hermes|cursor|gemini|opencode ...] [options]
      agent-lume boot [claude|antigravity|codex|hermes|cursor|gemini|opencode ...] [--dry-run] [--verbose]
      agent-lume mode [calm|lively]
      agent-lume hook-agy [--dry-run]
      agent-lume hook-hermes [--dry-run]
      agent-lume revisit <status|replay|clear|watch> [options]
      agent-lume awake <start|stop|status|clear|hold> [options]
      agent-lume awake [--ttl <sec>] [--min-battery <pct>] -- <command...>
      agent-lume run [--min-duration <sec>] [--awake] [--agent <preset>] [--display <target>] [--shape <bezel|notch|pointer>] -- <command...>
      agent-lume status | doctor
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
      --display <all|cursor|main|window>  Display to glow on (default: all)
      --shape <bezel|notch|pointer>        Halo surface: full-perimeter bezel (default), the
                                   tight camera housing, or a pointer halo centered on the
                                   cursor (falls back to bezel when it cannot resolve)
      --mode <calm|lively>         Override mode (calm = top-level only, lively = all agents)
      --source <agent>             Caller agent identity (used by hooks for calm filtering)
      --no-revisit         Glow right away, even while you are away
      --revisit            Defer while away, then replay when you are back
      --revisit-idle <sec> Idle time before "away" (0 = only when locked or asleep);
                           not valid together with --no-revisit
      --detach             Re-exec in the background and return immediately
      --hold               Keep breathing gently until SIGTERM/SIGINT (capped at 180s)
      --dry-run            Print the resolved plan, draw nothing

    REVISIT
      agent-lume revisit status                          Queued glows, waiter state
      agent-lume revisit replay                          Paint the queued glow now
      agent-lume revisit clear                           Drop the queue
      agent-lume revisit watch [--idle <sec>] [--max-wait <sec>]
                                                         Wait for wake or unlock, then replay

    AWAKE
      agent-lume awake start [--session <id>] [--ttl <sec>] [--min-battery <pct>]
      agent-lume awake stop [--session <id>]
      agent-lume awake status
      agent-lume awake clear
      agent-lume awake hold                              Internal singleton holder
      agent-lume awake [--ttl <sec>] [--min-battery <pct>] -- <command...>
                                                         Keep the Mac awake while a command runs
      leases are keyed by --session (default "default"): concurrent agents should
      pass their own id, since a second start on the same id refreshes the first.

    SETUP OPTIONS
      <agent>              claude, antigravity, codex, hermes, cursor, gemini, opencode
                           (aliases accepted)
      --yes, -y            Apply without asking
      --dry-run            Show what would change, write nothing
      --remove             Remove agent-lume hooks again
      --binary <path>      Hook command to write (default: this executable)
      --mode <calm|lively> Set notification mode without prompting (default: calm)
      --no-preview         Skip the celebratory aura
      --no-login           Skip installing the macOS login self-heal LaunchAgent
    SETUP EXAMPLES
      agent-lume setup
      agent-lume setup claude codex --yes
      agent-lume setup --mode lively --yes
      agent-lume setup --remove

    BOOT
      agent-lume boot [agent ...]   Re-wire hooks, drop stale awake state and
                                    resume pending glows after a login. Runs
                                    silently and exits; installed automatically
                                    as the com.agent-lume.login LaunchAgent.
      --dry-run            Print the plan, write nothing
      --verbose, -v        Print the report even when nothing changed
      --binary <path>      Binary path to wire (default: this executable)

    MODE
      agent-lume mode                Show the active mode (calm or lively)
      agent-lume mode calm           Only the top-level agent glows (+ approvals)
      agent-lume mode lively         Every agent and subagent glows as it finishes

    RUN
      agent-lume run [--min-duration <sec>] [--awake] [--agent <preset>] [--display <target>] [--shape <bezel|notch|pointer>] -- <command...>
                                                         Run a command and glow when it finishes.
                                                         Exits with the command's own status code.
      --min-duration <sec> Only glow when the command took at least this long (default: 0)
      --awake              Keep the Mac awake for the command's lifetime
      --agent <preset>     Preset for success (default: custom); failures always glow error
      --display <target>   Display to glow on (default: configured)
      --shape <bezel|notch|pointer>  Halo surface (default: configured)

    STATUS
      agent-lume status            One-screen, read-only self-diagnostic
      agent-lume doctor            Alias for status

    EXAMPLES
      agent-lume showcase
      agent-lume notify --agent claude --detach
      agent-lume notify --agent claude --display window
      agent-lume notify --agent claude --shape notch
      agent-lume notify --agent claude --shape pointer
      agent-lume notify --agent claude --shape pointer --hold
      agent-lume notify --agent custom --colors '#FF9F0A,#FFD60A' --duration 2600
      agent-lume awake -- ./run-tests.sh
      agent-lume run --agent claude --min-duration 20 -- ./scripts/build.sh
      agent-lume status
      echo '{"terminationReason":"ERROR"}' | agent-lume hook-agy
    """

    public static func parse(_ arguments: [String]) throws -> CLICommand {
        var args = arguments
        guard !args.isEmpty else { return .help }

        // `-h`/`--help` must only short-circuit our own flags: `awake -- make -h`
        // passes the rest of the argv to the wrapped command.
        let head = args.prefix { $0 != "--" }
        if head.contains("--help") || head.contains("-h") || args[0] == "help" {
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
        case "boot":
            return .boot(try parseBoot(args))
        case "mode":
            return .mode(try parseMode(args))
        case "hook-agy":
            return .hook(.agy, dryRun: try parseHookFlags(args))
        case "hook-hermes":
            return .hook(.hermes, dryRun: try parseHookFlags(args))
        case "revisit":
            return .revisit(try parseRevisit(args))
        case "awake":
            return .awake(try parseAwake(args))
        case "run":
            return .run(try parseRun(args))
        case "status", "doctor":
            if let extra = args.first { throw CLIError.unknownFlag(extra) }
            return .status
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
            case "--display":
                options.display = try displayTarget(args, &index, flag: flag)
            case "--shape", "--surface":
                options.shape = try auraShape(args, &index, flag: flag)
            case "--mode":
                options.mode = try notificationMode(args, &index, flag: flag)
            case "--source":
                options.source = try value(args, &index, flag: flag).lowercased()
            case "--revisit":
                options.revisit = true
                index += 1
            case "--no-revisit":
                options.revisit = false
                index += 1
            case "--revisit-idle", "--revisit-idle-seconds":
                let raw = try value(args, &index, flag: flag)
                guard let seconds = Int(raw), seconds >= 0 else {
                    throw CLIError.invalidValue(flag: flag, value: raw)
                }
                options.revisitIdleSeconds = seconds
            case "--detach":
                options.detach = true
                index += 1
            case "--hold":
                options.hold = true
                index += 1
            case "--dry-run", "--dryrun":
                options.dryRun = true
                index += 1
            default:
                if flag.hasPrefix("-") { throw CLIError.unknownFlag(flag) }
                throw CLIError.unknownCommand(flag)
            }
        }
        if options.revisit == false, let idle = options.revisitIdleSeconds {
            throw CLIError.invalidValue(flag: "--revisit-idle", value: "\(idle) with --no-revisit")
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
            case "--display":
                options.display = try displayTarget(args, &index, flag: flag)
            case "--shape", "--surface":
                options.shape = try auraShape(args, &index, flag: flag)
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
            case "--no-login":
                options.noLogin = true
                index += 1
            case "--binary", "--path":
                options.binary = try value(args, &index, flag: flag)
            case "--mode":
                options.mode = try notificationMode(args, &index, flag: flag)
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

    private static func parseBoot(_ args: [String]) throws -> BootOptions {
        var options = BootOptions()
        var index = 0
        while index < args.count {
            let flag = args[index]
            switch flag {
            case "--dry-run", "--dryrun":
                options.dryRun = true
                index += 1
            case "--verbose", "-v":
                options.verbose = true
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

    private static func parseMode(_ args: [String]) throws -> NotificationMode? {
        guard !args.isEmpty else { return nil }
        let raw = args[0]
        if raw.hasPrefix("-") { throw CLIError.unknownFlag(raw) }
        guard let mode = NotificationMode.resolve(raw) else {
            throw CLIError.invalidValue(flag: "mode", value: raw)
        }
        if args.count > 1 {
            let extra = args[1]
            if extra.hasPrefix("-") { throw CLIError.unknownFlag(extra) }
            throw CLIError.unknownCommand(extra)
        }
        return mode
    }

    private static func notificationMode(_ args: [String], _ index: inout Int, flag: String) throws -> NotificationMode {
        let raw = try value(args, &index, flag: flag)
        guard let mode = NotificationMode.resolve(raw) else {
            throw CLIError.invalidValue(flag: flag, value: raw)
        }
        return mode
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

    private static func parseRevisit(_ args: [String]) throws -> RevisitAction {
        guard let sub = args.first, !sub.hasPrefix("-") else {
            throw CLIError.missingValue("revisit <status|replay|clear|watch>")
        }
        var index = 1
        switch sub {
        case "watch":
            var idle: Int?
            var maxWait: Int?
            while index < args.count {
                let flag = args[index]
                switch flag {
                case "--idle", "--revisit-idle":
                    let raw = try value(args, &index, flag: flag)
                    guard let seconds = Int(raw), seconds >= 0 else {
                        throw CLIError.invalidValue(flag: flag, value: raw)
                    }
                    idle = seconds
                case "--max-wait", "--max-wait-seconds":
                    let raw = try value(args, &index, flag: flag)
                    guard let seconds = Int(raw), seconds > 0 else {
                        throw CLIError.invalidValue(flag: flag, value: raw)
                    }
                    maxWait = seconds
                default:
                    throw CLIError.unknownFlag(flag)
                }
            }
            return .watch(idleSeconds: idle, maxWaitSeconds: maxWait)
        case "status", "replay", "clear":
            if index < args.count { throw CLIError.unknownFlag(args[index]) }
            if sub == "status" { return .status }
            return sub == "replay" ? .replay : .clear
        default:
            throw CLIError.unknownCommand("revisit \(sub)")
        }
    }

    private static func parseAwake(_ args: [String]) throws -> AwakeOptions {
        var options = AwakeOptions()
        guard !args.isEmpty else { return options }

        if let separator = args.firstIndex(of: "--") {
            let flags = Array(args[..<separator])
            let command = Array(args[(separator + 1)...])
            guard !command.isEmpty else { throw CLIError.missingValue("awake -- <command>") }
            try applyAwakeFlags(flags, to: &options)
            options.action = .run
            options.command = command
            return options
        }

        guard let sub = args.first, !sub.hasPrefix("-") else {
            throw CLIError.missingValue("awake <start|stop|status|clear|hold>")
        }
        switch sub {
        case "start": options.action = .start
        case "stop": options.action = .stop
        case "status": options.action = .status
        case "clear": options.action = .clear
        case "hold": options.action = .hold
        default: throw CLIError.unknownCommand("awake \(sub)")
        }
        try applyAwakeFlags(Array(args.dropFirst()), to: &options)
        return options
    }

    private static func applyAwakeFlags(_ args: [String], to options: inout AwakeOptions) throws {
        var index = 0
        while index < args.count {
            let flag = args[index]
            switch flag {
            case "--session":
                options.session = try value(args, &index, flag: flag)
            case "--ttl", "--ttl-seconds":
                let raw = try value(args, &index, flag: flag)
                guard let seconds = Int(raw), seconds > 0 else {
                    throw CLIError.invalidValue(flag: flag, value: raw)
                }
                options.ttlSeconds = seconds
            case "--min-battery", "--min-battery-percent":
                let raw = try value(args, &index, flag: flag)
                guard let percent = Int(raw), percent >= 0, percent <= 100 else {
                    throw CLIError.invalidValue(flag: flag, value: raw)
                }
                options.minBatteryPercent = percent
            default:
                throw CLIError.unknownFlag(flag)
            }
        }
    }

    /// `run [flags] -- <command...>`. Everything after the separator is executed
    /// verbatim, so a wrapped command may carry its own flags.
    private static func parseRun(_ args: [String]) throws -> RunOptions {
        var options = RunOptions()
        var flagArgs = args
        var command: [String] = []
        if let separator = args.firstIndex(of: "--") {
            flagArgs = Array(args[..<separator])
            command = Array(args[(separator + 1)...])
        }
        var index = 0
        while index < flagArgs.count {
            let flag = flagArgs[index]
            switch flag {
            case "--min-duration", "--min-duration-seconds":
                let raw = try value(flagArgs, &index, flag: flag)
                guard let seconds = Double(raw), seconds.isFinite, seconds >= 0 else {
                    throw CLIError.invalidValue(flag: flag, value: raw)
                }
                options.minDurationSeconds = seconds
            case "--awake":
                options.keepAwake = true
                index += 1
            case "--agent", "-a":
                options.agent = try value(flagArgs, &index, flag: flag).lowercased()
            case "--display":
                options.display = try displayTarget(flagArgs, &index, flag: flag)
            case "--shape", "--surface":
                options.shape = try auraShape(flagArgs, &index, flag: flag)
            default:
                if flag.hasPrefix("-") { throw CLIError.unknownFlag(flag) }
                throw CLIError.unknownCommand("run \\(flag)")
            }
        }
        guard !command.isEmpty else { throw CLIError.missingValue("run -- <command>") }
        options.command = command
        return options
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

    private static func displayTarget(_ args: [String], _ index: inout Int, flag: String) throws -> DisplayTarget {
        let raw = try value(args, &index, flag: flag)
        guard let target = DisplayTarget.resolve(raw) else {
            throw CLIError.invalidValue(flag: flag, value: raw)
        }
        return target
    }

    private static func auraShape(_ args: [String], _ index: inout Int, flag: String) throws -> AuraShape {
        let raw = try value(args, &index, flag: flag)
        guard let shape = AuraShape.resolve(raw) else {
            // Report the spelling the user actually typed (`--shape` or `--surface`).
            throw CLIError.invalidValue(flag: flag, value: raw)
        }
        return shape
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
        return spawn(arguments: arguments)
    }

    /// Unconditional spawn of a background helper. Used for `awake hold`, which must
    /// still start from inside an already-detached hook process.
    @discardableResult
    public static func spawn(arguments: [String]) -> Bool {
        guard let executable = executablePath() else {
            PulseLog.warn("detach: cannot resolve own executable path; running inline")
            return false
        }
        return spawnProcess(executable: executable, arguments: argumentsWithoutDetach(arguments))
    }

    /// The one spawn path every detached child goes through.
    ///
    /// All three standard descriptors are `/dev/null`, so a child that lives for
    /// up to 180 s (`--hold`) can never keep the *hook runner's* stdout pipe open
    /// — that would make Antigravity / Claude Code / Hermes block until their 5 s
    /// hook timeout. `FileHandle.nullDevice` is non-optional on purpose:
    /// `FileHandle(forWritingAtPath:)` returns nil on failure, and a nil
    /// `standardOutput` would silently fall back to inheriting our pipe.
    /// Foundation spawns through `posix_spawn` with `POSIX_SPAWN_CLOEXEC_DEFAULT`,
    /// so no other descriptor of ours leaks into the child either.
    @discardableResult
    public static func spawnProcess(executable: String, arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment[environmentKey] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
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
    if signalNumber == SIGUSR1 {
        CancelFlag.shared.requestApprove()
    } else {
        CancelFlag.shared.request()
    }
}

public enum SignalTrap {
    public static func install() {
        // Touch the shared flag before installing handlers: a signal landing
        // between install() and the first ordinary read must never trigger the
        // lazy `swift_once` + allocation inside an async-signal handler.
        _ = CancelFlag.shared.isCancelled
        // A hook runner that stops draining our stdout must not kill us with
        // SIGPIPE: the contract is "always exit 0 and print valid JSON".
        signal(SIGPIPE, SIG_IGN)
        for sig in [SIGINT, SIGTERM, SIGHUP, SIGUSR1] {
            signal(sig, agentPulseSignalHandler)
        }
    }
}

// MARK: - Stdin

public enum StdInReader {
    /// Largest hook payload we keep. One decision needs the head of one JSON
    /// object; anything beyond this is a runaway producer and simply ignored.
    public static let defaultPayloadLimit = 1 << 20

    /// Reads stdin until EOF or `timeoutMs`, never blocking a hook indefinitely.
    ///
    /// - closed stdin / `/dev/null` returns immediately with no data.
    /// - partial reads are concatenated; `EINTR` retries instead of truncating.
    /// - the result is capped at `payloadLimit` bytes.
    public static func readAll(
        timeoutMs: Int = 500,
        descriptor: Int32 = STDIN_FILENO,
        payloadLimit: Int = StdInReader.defaultPayloadLimit
    ) -> Data {
        var data = Data()
        let limit = max(payloadLimit, 1)
        var buffer = [UInt8](repeating: 0, count: 8192)
        let deadline = Date().addingTimeInterval(Double(max(timeoutMs, 50)) / 1000.0)
        while Date() < deadline {
            var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pollDescriptor, 1, 25)
            if ready > 0 {
                let count = read(descriptor, &buffer, buffer.count)
                if count > 0 {
                    data.append(contentsOf: buffer[0..<count])
                    if data.count >= limit {
                        data = data.prefix(limit)
                        break
                    }
                    continue
                }
                if count < 0, errno == EINTR { continue }
                break // EOF, or a read error we cannot recover from
            } else if ready == 0 {
                continue
            } else if errno == EINTR {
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
    public var presenceProvider: PresenceProvider
    public var stateDir: URL
    public var environment: [String: String]
    /// Test seam: when set, an away glow is handed over instead of spawning a
    /// waiter or drawing, so the whole defer path runs hermetically.
    public var onDefer: ((PendingAura) -> Void)?
    /// Test seam: called when calm mode suppresses a delegated/subagent glow.
    public var onSuppress: ((String) -> Void)?
    /// Test seam: called when a higher-priority (or live `--hold`) aura owns the
    /// screen, so overlap yielding can be asserted without drawing.
    public var onYield: (() -> Void)?
    /// Test seam: replaces the on-screen aura so the draw path stays hermetic.
    public var onDraw: ((PulseRequest) -> Void)?
    /// Test seam: replaces the live full-screen presentation probe, so cinema
    /// etiquette can be asserted without opening Keynote.
    public var presentationProvider: (() -> Bool)?

    public init(
        config: PulseConfig = .defaultConfig,
        presenceProvider: PresenceProvider = LivePresenceProvider(),
        stateDir: URL = StateDirectory.defaultURL(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        onDefer: ((PendingAura) -> Void)? = nil,
        onSuppress: ((String) -> Void)? = nil,
        onYield: (() -> Void)? = nil,
        onDraw: ((PulseRequest) -> Void)? = nil,
        presentationProvider: (() -> Bool)? = nil
    ) {
        self.config = config
        self.presenceProvider = presenceProvider
        self.stateDir = stateDir
        self.environment = environment
        self.onDefer = onDefer
        self.onSuppress = onSuppress
        self.onYield = onYield
        self.onDraw = onDraw
        self.presentationProvider = presentationProvider
    }

    /// Draws the aura for the request, or stashes it when nobody is at the machine.
    /// AppKit work runs on the main thread; the call returns after ~durationMs.
    /// Soft-fails (0) without a window server so hooks never report failure.
    @discardableResult
    public func execute(_ request: PulseRequest) -> Int32 {
        SignalTrap.install()
        guard !CancelFlag.shared.isCancelled else { return 0 }

        if !request.hold,
           let reason = DelegationFilter.suppressionReason(
            mode: request.mode,
            preset: request.agent,
            sourceAgent: request.sourceAgent,
            environment: environment
        ) {
            PulseLog.debug("notify: suppressed (\(reason))")
            onSuppress?(reason)
            return 0
        }

        // A live `--hold` aura is the user's hands-free anchor: it is never
        // deferred into `revisit`, even after the idle threshold has passed.
        if !request.hold,
           request.revisit,
           presenceProvider.snapshot().isAway(idleThresholdSeconds: request.revisitIdleSeconds) {
            return deferGlow(request)
        }

        // Cinema etiquette: a Keynote deck, a full-screen video or a TV show owns
        // the display. Routine completions wait it out (or vanish); approvals and
        // errors always break through, because a stalled prompt is worse than a
        // glow over a slide.
        if !request.hold,
           Preset.canonicalName(request.agent) != "approval",
           Preset.canonicalName(request.agent) != "error",
           presentationIsActive() {
            if request.revisit { return deferGlow(request) }
            PulseLog.debug("runner: deferred/skipped during full-screen presentation")
            return 0
        }

        // Cross-process handoff: only the highest-priority live aura may own the
        // screen, so overlapping detached hooks never stack full-screen windows.
        return coordinatedDraw(request)
    }

    /// Queues the glow and arranges for it to be replayed on return.
    private func deferGlow(_ request: PulseRequest) -> Int32 {
        let now = Date().timeIntervalSince1970
        let pending = PendingAura(
            agent: request.agent,
            colorHex: request.colorHex,
            colors: request.colors,
            durationMs: request.durationMs,
            display: request.display,
            createdAt: now,
            // Anchor the wait window to the machine's own uptime clock too, so a
            // glow queued before an overnight sleep is not expired by morning.
            uptimeAtCreatedAt: ProcessInfo.processInfo.systemUptime,
            shape: request.shape
        )
        let maxWait = config.resolvedRevisitMaxWaitSeconds
        do {
            try PendingQueue(directory: stateDir).record(pending, maxWaitSeconds: maxWait)
        } catch {
            PulseLog.warn("revisit: could not queue glow (\(error.localizedDescription)); glowing now")
            return coordinatedDraw(request)
        }

        if let onDefer {
            onDefer(pending)
            return 0
        }
        if Detacher.isAlreadyDetached() {
            return RevisitWaiter.watchAndReplay(
                stateDir: stateDir,
                maxWaitSeconds: maxWait,
                idleThresholdSeconds: request.revisitIdleSeconds,
                presence: presenceProvider,
                onReplay: { item in replayUnderLease(item) }
            )
        }
        // Foreground call: hand the wait to a background watcher so the shell returns.
        // A waiter already on duty will pick the new entry up on its next poll.
        if !RevisitWaiter.isWatcherRunning(stateDir: stateDir) {
            _ = Detacher.respawn(arguments: [
                "revisit", "watch",
                "--idle", "\(request.revisitIdleSeconds)",
                "--max-wait", "\(maxWait)",
            ])
        }
        return 0
    }

    /// Full-screen presentation / cinema probe. The injected seam and
    /// `AGENT_LUME_PRESENTATION` both short-circuit the live window-server query.
    private func presentationIsActive() -> Bool {
        if let presentationProvider { return presentationProvider() }
        return OverlayEtiquette.livePresentationActive(environment: environment)
    }

    /// Replays a queued glow under the cross-process lease, so the inline detached
    /// waiter can never paint on top of a live `--hold`.
    private func replayUnderLease(_ item: PendingAura) {
        let coordinator = AuraCoordinator(directory: stateDir)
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
                hapticsEnabled: config.resolvedHapticsEnabled,
                shape: PendingAura.replayShape(for: item.shape ?? config.resolvedShape)
            )
        )
    }

    /// Claims screen ownership and paints, or yields to a higher-priority aura.
    /// Shared by the normal path and the queue-failure fallback so a glow is never
    /// painted uncoordinated on top of a live `--hold`.
    private func coordinatedDraw(_ request: PulseRequest) -> Int32 {
        let coordinator = AuraCoordinator(directory: stateDir)
        switch coordinator.acquire(agent: request.agent, hold: request.hold) {
        case .yielded:
            PulseLog.debug("notify: yielded to higher-priority active aura")
            onYield?()
            return 0
        case .claimed:
            defer { coordinator.release() }
            paint(request)
            return 0
        }
    }

    /// Draw path shared by the claim and the queue-failure fallback, so a test
    /// seam can stand in for the real overlay.
    private func paint(_ request: PulseRequest) {
        if let onDraw {
            onDraw(request)
            return
        }
        draw(request)
    }

    private func draw(_ request: PulseRequest) {
        let drew = ScreenEdgeGlowActuator().flash(
            .init(
                colorHex: request.colorHex,
                colors: request.colors,
                durationMs: request.durationMs,
                display: request.display,
                hold: request.hold,
                agent: request.agent,
                motionStyle: AuraMotionStyle.resolve(preset: request.agent, hold: request.hold),
                hapticsEnabled: config.resolvedHapticsEnabled,
                shape: request.shape
            )
        )
        if !drew { PulseLog.debug("aura: skipped") }
    }

    /// Human-readable plan used by --dry-run (nothing is drawn).
    public func describe(_ request: PulseRequest) -> String {
        var parts = [
            "agent=\(request.agent)",
            "color=\(request.colorHex)",
            "colors=\(request.colors.count)",
            "durationMs=\(request.durationMs)",
            "detach=\(request.detach)",
            "mode=\(request.mode.rawValue)",
            "display=\(request.display.rawValue)",
            "revisit=\(request.revisit)",
            "revisitIdleSeconds=\(request.revisitIdleSeconds)",
            "shape=\(request.shape.rawValue)",
        ]
        if let source = request.sourceAgent {
            parts.append("source=\(source)")
        }
        return parts.joined(separator: " ")
    }
}

// MARK: - Long command runner

/// What a finished `agent-lume run` should announce.
public struct LongCommandOutcome: Equatable {
    public var exitCode: Int32
    public var elapsedSeconds: Double
    /// Preset that should glow, or nil when nothing should be announced.
    public var notifyPreset: String?

    public init(exitCode: Int32, elapsedSeconds: Double, notifyPreset: String? = nil) {
        self.exitCode = exitCode
        self.elapsedSeconds = elapsedSeconds
        self.notifyPreset = notifyPreset
    }
}

public enum LongCommand {
    /// Status for a command that could not be launched at all.
    public static let commandNotFoundExitCode: Int32 = 127

    /// Pure decision table. A success glows the requested preset; a failure always
    /// glows `error`. Commands shorter than the floor stay silent.
    public static func notifyPreset(
        exitCode: Int32,
        elapsedSeconds: Double,
        minDurationSeconds: Double,
        successPreset: String
    ) -> String? {
        guard elapsedSeconds >= max(minDurationSeconds, 0) else { return nil }
        return exitCode == 0 ? Preset.canonicalName(successPreset) : "error"
    }

    /// `128 + signal` when the child died on a signal, its own status otherwise.
    public static func exitCode(for terminationStatus: Int32, reason: Process.TerminationReason) -> Int32 {
        reason == .uncaughtSignal ? 128 + max(terminationStatus, 0) : terminationStatus
    }

    /// The detached notifier arguments for a preset.
    public static func notifyArguments(
        preset: String,
        display: DisplayTarget?,
        shape: AuraShape? = nil
    ) -> [String] {
        var arguments = ["notify", "--agent", preset, "--detach"]
        if let display {
            arguments.append(contentsOf: ["--display", display.rawValue])
        }
        if let shape {
            arguments.append(contentsOf: ["--shape", shape.rawValue])
        }
        return arguments
    }
}

/// Runs a wrapped command with inherited stdio, optionally holding a keep-awake
/// assertion for its lifetime, then asks for the finishing glow exactly once.
public struct LongCommandRunner {
    /// Spawns the detached `notify` child. Injectable so tests stay hermetic.
    public let notify: ([String]) -> Bool
    /// Creates the keep-awake assertion (`--awake` only).
    public let makeAssertion: () -> PowerAssertion

    public init(
        notify: @escaping ([String]) -> Bool = { Detacher.spawn(arguments: $0) },
        makeAssertion: @escaping () -> PowerAssertion = { LiveIOPMAssertion() }
    ) {
        self.notify = notify
        self.makeAssertion = makeAssertion
    }

    /// Runs `options.command` to completion. Never kills the child: the assertion is
    /// released in `defer` no matter how this returns.
    public func run(_ options: RunOptions) -> LongCommandOutcome {
        guard let executable = options.command.first, !executable.isEmpty else {
            PulseLog.warn("run: no command given")
            return LongCommandOutcome(exitCode: 2, elapsedSeconds: 0)
        }

        let process = Process()
        if executable.contains("/") {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = Array(options.command.dropFirst())
        } else {
            // A bare name goes through PATH the way a shell would.
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = options.command
        }
        process.standardInput = FileHandle.standardInput
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError

        var assertion: PowerAssertion?
        if options.keepAwake {
            let candidate = makeAssertion()
            if candidate.acquire(reason: "agent-lume run: \(executable)") {
                assertion = candidate
            }
        }
        defer { assertion?.release() }

        let started = ProcessInfo.processInfo.systemUptime
        do {
            try process.run()
        } catch {
            PulseLog.warn("run: could not launch \(executable) (\(error.localizedDescription))")
            return LongCommandOutcome(exitCode: LongCommand.commandNotFoundExitCode, elapsedSeconds: 0)
        }
        process.waitUntilExit()
        let elapsed = max(ProcessInfo.processInfo.systemUptime - started, 0)
        let code = LongCommand.exitCode(for: process.terminationStatus, reason: process.terminationReason)

        let preset = LongCommand.notifyPreset(
            exitCode: code,
            elapsedSeconds: elapsed,
            minDurationSeconds: options.minDurationSeconds,
            successPreset: options.agent
        )
        if let preset {
            _ = notify(LongCommand.notifyArguments(preset: preset, display: options.display, shape: options.shape))
        }
        return LongCommandOutcome(exitCode: code, elapsedSeconds: elapsed, notifyPreset: preset)
    }
}
