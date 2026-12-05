import Foundation
import AppKit

// MARK: - Haptic cues

/// A subtle Force Touch trackpad tick that matches the visual cue.
/// Routine completions stay silent: only interruptions of the human's day
/// (approval, error) and the greenlight morph earn a tap.
public enum HapticCue: Equatable {
    case none
    case approval
    case error
    case greenlight
}

/// Force Touch trackpad feedback via the public `NSHapticFeedbackManager`.
///
/// Never throws, never blocks the render loop, and degrades to a silent no-op on
/// Macs (or external trackpads) without a Force Touch sensor.
public enum TrackpadHaptics {
    /// Delay between the two `.generic` taps of the approval heartbeat.
    public static let approvalSecondTapDelay: TimeInterval = 0.14

    static let disableValues: Set<String> = ["0", "false", "off", "no", "disabled"]
    static let enableValues: Set<String> = ["1", "true", "on", "yes", "enabled"]

    /// Approval and error map to their own cues; everything else is silent.
    public static func cue(for preset: String) -> HapticCue {
        switch Preset.canonicalName(preset) {
        case "approval": return .approval
        case "error": return .error
        case "greenlight": return .greenlight
        default: return .none
        }
    }

    /// `AGENT_LUME_HAPTICS=0|false|off` disables, `1|true|on` enables, anything
    /// else (or no variable) falls back to the configured value.
    public static func isEnabled(
        configEnabled: Bool,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard let raw = environment["AGENT_LUME_HAPTICS"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(), !raw.isEmpty else {
            return configEnabled
        }
        if disableValues.contains(raw) { return false }
        if enableValues.contains(raw) { return true }
        return configEnabled
    }

    /// Performs `cue` unless it is `.none` or haptics are off. Playback happens on
    /// the main thread either way, so callers may invoke it from any thread.
    public static func perform(_ cue: HapticCue, enabled: Bool = true) {
        guard enabled, cue != .none else { return }
        if Thread.isMainThread {
            performNow(cue)
        } else {
            DispatchQueue.main.async { performNow(cue) }
        }
    }

    private static func performNow(_ cue: HapticCue) {
        switch cue {
        case .approval:
            // A polite lub-dub, matching the visual double heartbeat.
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            DispatchQueue.main.asyncAfter(deadline: .now() + approvalSecondTapDelay) {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            }
        case .error:
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        case .greenlight:
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        case .none:
            break
        }
    }
}
