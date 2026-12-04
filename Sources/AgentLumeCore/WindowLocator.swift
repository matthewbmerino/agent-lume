import Foundation
import AppKit
import CoreGraphics
import Darwin

// MARK: - Window candidate

/// One on-screen window, straight out of `CGWindowListCopyWindowInfo`.
///
/// `boundsCG` is in CoreGraphics global top-left coordinates, exactly as the
/// window server reports it.
public struct WindowCandidate: Equatable {
    public var pid: pid_t
    public var layer: Int
    public var boundsCG: CGRect
    public var alpha: Double

    public init(pid: pid_t, layer: Int, boundsCG: CGRect, alpha: Double = 1.0) {
        self.pid = pid
        self.layer = layer
        self.boundsCG = boundsCG
        self.alpha = alpha
    }

    /// A plausible app window: opaque enough to be the thing the human watches,
    /// on the normal window layer, and big enough to be worth a halo.
    public var isQualifying: Bool {
        guard layer == 0, alpha > WindowLocator.minimumAlpha else { return false }
        return boundsCG.width >= WindowLocator.minimumWidth
            && boundsCG.height >= WindowLocator.minimumHeight
    }
}

// MARK: - Locator

/// Finds the window a hook should frame: the largest qualifying on-screen window
/// owned by the calling process or one of its ancestors.
///
/// Public CoreGraphics + `sysctl` only, no Accessibility permission and no
/// third-party code. Everything that depends on the window server is isolated in
/// `liveWindowCandidates()`, so the selection and coordinate maths stay pure and
/// unit-testable.
public enum WindowLocator {
    public static let minimumWidth: CGFloat = 120
    public static let minimumHeight: CGFloat = 80
    public static let minimumAlpha: Double = 0.05
    public static let maximumAncestorDepth = 16

    // MARK: Process ancestry

    /// Parent pid of a running process via `kinfo_proc.kp_eproc.e_ppid`.
    /// Nil when the process is gone, or when it is already `launchd` (pid 1).
    public static func defaultParentPID(of pid: pid_t) -> pid_t? {
        guard pid > 1 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        let parent = info.kp_eproc.e_ppid
        return parent > 1 ? parent : nil
    }

    /// The process itself followed by every ancestor up to `launchd`.
    ///
    /// A hook runs as a short-lived child of the agent, so the window worth
    /// framing belongs to one of the ancestors. `seen` makes a corrupt ancestry
    /// chain (or a pid cycle) terminate instead of looping.
    public static func ancestorPIDs(
        startingAt pid: pid_t = getpid(),
        maxDepth: Int = WindowLocator.maximumAncestorDepth,
        parentOf: (pid_t) -> pid_t? = WindowLocator.defaultParentPID
    ) -> [pid_t] {
        var chain: [pid_t] = []
        var seen: Set<pid_t> = []
        var current = pid
        var depth = 0
        let limit = max(maxDepth, 0)
        while current > 1, !seen.contains(current), depth < limit {
            chain.append(current)
            seen.insert(current)
            guard let parent = parentOf(current), parent > 1 else { break }
            current = parent
            depth += 1
        }
        return chain
    }

    // MARK: Coordinate conversion

    /// CoreGraphics top-left rectangle to AppKit bottom-left rectangle on the
    /// primary display. `primaryScreenHeight` is `NSScreen.screens[0].frame.height`.
    public static func cgRectToAppKit(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    /// Exact inverse of `cgRectToAppKit`, used to compare a CoreGraphics window
    /// rectangle against AppKit screen frames.
    public static func appKitRectToCG(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    // MARK: Live probe

    /// Every on-screen, non-desktop window the window server will tell us about.
    public static func liveWindowCandidates() -> [WindowCandidate] {
        guard let raw = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        return raw.compactMap { entry -> WindowCandidate? in
            guard let pidNumber = entry[kCGWindowOwnerPID as String] as? NSNumber,
                  let layerNumber = entry[kCGWindowLayer as String] as? NSNumber,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else {
                return nil
            }
            let pid = pid_t(pidNumber.int32Value)
            guard pid > 0 else { return nil }
            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            return WindowCandidate(pid: pid, layer: layerNumber.intValue, boundsCG: rect, alpha: alpha)
        }
    }

    /// Height of the primary display in AppKit points. Nil when there is no
    /// display at all, which is exactly the headless case the caller falls back on.
    static func livePrimaryScreenHeight() -> CGFloat? {
        let screens = NSScreen.screens
        guard let primary = screens.first ?? NSScreen.main, primary.frame.height > 1 else {
            return nil
        }
        return primary.frame.height
    }

    // MARK: Resolution

    /// The AppKit frame of the window this process should frame, or nil when no
    /// ancestor owns a qualifying on-screen window.
    ///
    /// `AGENT_LUME_WINDOW_PID` short-circuits the ancestry walk so a hook can
    /// target an explicit window (live testing, editor sidecars).
    public static func resolveTargetWindowFrame(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        windows: [WindowCandidate]? = nil,
        primaryScreenHeight: CGFloat? = nil,
        ancestors: [pid_t]? = nil,
        parentOf: (pid_t) -> pid_t? = WindowLocator.defaultParentPID
    ) -> CGRect? {
        let candidates = (windows ?? liveWindowCandidates()).filter { $0.isQualifying }
        guard !candidates.isEmpty else { return nil }
        guard let height = primaryScreenHeight ?? livePrimaryScreenHeight(), height > 1 else { return nil }

        var order: [pid_t] = []
        if let raw = environment["AGENT_LUME_WINDOW_PID"]?.trimmingCharacters(in: .whitespaces),
           let explicit = pid_t(raw), explicit > 0 {
            order.append(explicit)
        }
        let chain = ancestors ?? ancestorPIDs(startingAt: getpid(), parentOf: parentOf)
        for pid in chain where !order.contains(pid) {
            order.append(pid)
        }

        for pid in order {
            let owned = candidates.filter { $0.pid == pid }
            guard let best = owned.max(by: { area($0) < area($1) }) else { continue }
            return cgRectToAppKit(best.boundsCG, primaryScreenHeight: height)
        }
        return nil
    }

    private static func area(_ candidate: WindowCandidate) -> CGFloat {
        max(candidate.boundsCG.width, 0) * max(candidate.boundsCG.height, 0)
    }
}
