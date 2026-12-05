import Foundation
import CoreGraphics

#if canImport(AgentLumeEngine)
import AgentLumeEngine
#endif

// MARK: - Hook health

/// Doctor glyph for one agent's hook install.
public enum HookHealth: String, Equatable, CaseIterable {
    /// Detected and byte-identical to what setup would write.
    case intact
    /// Detected, but the hooks are missing or drifted (`setup` / `boot` heals it).
    case drifted
    /// The agent is not installed on this Mac.
    case absent

    public var glyph: String {
        switch self {
        case .intact: return "✓"
        case .drifted: return "!"
        case .absent: return "—"
        }
    }
}

public struct StatusHooksEntry: Equatable {
    public var agent: SetupAgent
    public var health: HookHealth

    public init(agent: SetupAgent, health: HookHealth) {
        self.agent = agent
        self.health = health
    }
}

// MARK: - Report

/// Everything `agent-lume status` prints, gathered read-only.
public struct StatusReport: Equatable {
    public var version: String
    public var binaryPath: String
    /// Other installs (curl + Homebrew) that would fight over the same hooks.
    public var otherBinaries: [String] = []
    public var mode: NotificationMode = .calm
    /// Optical surface the configured auras paint on.
    public var shape: AuraShape = .bezel
    public var hapticsEnabled: Bool = true
    /// nil when the login LaunchAgent is not installed.
    public var loginPlistPath: String?
    /// nil when `NSScreen.screens` is empty (headless).
    public var profile: DisplayProfile?
    public var lightMode: Bool = false
    public var lowPowerMode: Bool = false
    public var reduceMotion: Bool = false
    public var hooks: [StatusHooksEntry] = []
    public var pendingRevisitCount: Int = 0
    public var revisitWatcherRunning: Bool = false
    public var awakeLeaseCount: Int = 0
    public var power: PowerSnapshot = PowerSnapshot(onBattery: false, batteryPercent: nil)

    public init(version: String, binaryPath: String) {
        self.version = version
        self.binaryPath = binaryPath
    }
}

// MARK: - Formatter

/// Pure, aligned rendering of a `StatusReport`. No AppKit, no filesystem reads.
public enum StatusFormatter {
    public static let labelWidth = 11

    public static func displayText(_ report: StatusReport) -> String {
        guard let profile = report.profile else { return "headless (no displays)" }
        var parts: [String] = []
        let width = Int(profile.resolutionPx.width.rounded())
        let height = Int(profile.resolutionPx.height.rounded())
        parts.append("\(width)×\(height) @\(scaleText(profile.backingScaleFactor))x")
        if profile.notch.isPresent {
            let notchWidth = Int(profile.notch.widthPx.rounded())
            let notchHeight = Int(profile.notch.heightPx.rounded())
            parts.append("notch \(notchWidth)×\(notchHeight) px")
        } else {
            parts.append("no notch")
        }
        if profile.usesEDR {
            parts.append(String(format: "XDR %.2f", Double(profile.edrHeadroom)))
        } else {
            parts.append("SDR")
        }
        parts.append("\(profile.maxFramesPerSecond) Hz")
        parts.append(report.lightMode ? "Light Mode" : "Dark Mode")
        if report.lowPowerMode { parts.append("Low Power Mode") }
        if report.reduceMotion { parts.append("Reduce Motion") }
        return parts.joined(separator: " · ")
    }

    public static func hooksText(_ hooks: [StatusHooksEntry]) -> String {
        hooks.map { "\($0.agent.rawValue) \($0.health.glyph)" }.joined(separator: "  ")
    }

    public static func revisitText(_ report: StatusReport) -> String {
        let count = report.pendingRevisitCount
        let queue = count == 0 ? "queue empty" : "\(count) pending"
        let watcher = report.revisitWatcherRunning ? "watcher running" : "watcher stopped"
        return "\(queue) · \(watcher)"
    }

    public static func awakeText(_ report: StatusReport) -> String {
        let leases = report.awakeLeaseCount
        let leaseText = leases == 0 ? "no leases" : "\(leases) lease\(leases == 1 ? "" : "s")"
        let percent = report.power.batteryPercent.map { "\($0)%" } ?? "n/a"
        let power = "\(report.power.onBattery ? "battery" : "AC power") \(percent)"
        return "\(leaseText) · \(power)"
    }

    public static func modeText(_ mode: NotificationMode) -> String {
        mode == .calm
            ? "calm — only the top-level agent glows (switch with `agent-lume mode`)"
            : "lively — every agent and subagent glows (switch with `agent-lume mode`)"
    }

    public static func render(_ report: StatusReport, homeDir: URL) -> String {
        var lines: [String] = []
        lines.append("agent-lume \(report.version)")
        lines.append("")
        lines.append(row("binary", SetupFormat.shorten(report.binaryPath, homeDir: homeDir)))
        for other in report.otherBinaries {
            lines.append(row("", "another agent-lume at \(SetupFormat.shorten(other, homeDir: homeDir))"))
        }
        lines.append(row("mode", modeText(report.mode)))
        lines.append(row("shape", report.shape.rawValue))
        lines.append(row("haptics", report.hapticsEnabled ? "on" : "off"))
        if let plist = report.loginPlistPath {
            lines.append(row("login", "installed (\(SetupFormat.shorten(plist, homeDir: homeDir)))"))
        } else {
            lines.append(row("login", "not installed"))
        }
        lines.append(row("display", displayText(report)))
        lines.append(row("hooks", hooksText(report.hooks)))
        lines.append(row("revisit", revisitText(report)))
        lines.append(row("awake", awakeText(report)))
        return lines.joined(separator: "\n")
    }

    static func row(_ label: String, _ value: String) -> String {
        let padded = label.padding(toLength: max(labelWidth, label.count), withPad: " ", startingAt: 0)
        return "  " + padded + value
    }

    static func scaleText(_ scale: CGFloat) -> String {
        let value = Double(scale)
        guard value.isFinite else { return "1" }
        return value == value.rounded() ? String(Int(value)) : String(format: "%g", value)
    }
}
