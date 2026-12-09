import Foundation
import AppKit
import CoreGraphics
import Darwin

// MARK: - Window candidate

/// One on-screen window, straight out of `CGWindowListCopyWindowInfo`.
///
/// `boundsCG` is in CoreGraphics global top-left coordinates, exactly as the
/// window server reports it. `windowID` is the server's stable identity, so a
/// live cue can keep tracking the same window while it moves or resizes.
public struct WindowCandidate: Equatable {
    public var pid: pid_t
    public var layer: Int
    public var boundsCG: CGRect
    public var alpha: Double
    /// `kCGWindowNumber`; `kCGNullWindowID` when the server did not report one,
    /// which makes the candidate untrackable by `liveWindowFrame(for:)`.
    public var windowID: CGWindowID
    /// `kCGWindowIsOnscreen`: false for minimized, hidden or other-Space windows.
    public var isOnScreen: Bool

    public init(
        pid: pid_t,
        layer: Int,
        boundsCG: CGRect,
        alpha: Double = 1.0,
        windowID: CGWindowID = kCGNullWindowID,
        isOnScreen: Bool = true
    ) {
        self.pid = pid
        self.layer = layer
        self.boundsCG = boundsCG
        self.alpha = alpha
        self.windowID = windowID
        self.isOnScreen = isOnScreen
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
    /// A window the aura is locked onto: server identity, owner, and its AppKit
    /// frame. The identity is what keeps a halo glued to the window across
    /// drags, resizes, display changes and Space switches.
    public struct TrackedWindow: Equatable {
        public var windowID: CGWindowID
        public var pid: pid_t
        /// Global AppKit bottom-left frame (`NSScreen` coordinate space).
        public var frameAppKit: CGRect

        public init(windowID: CGWindowID, pid: pid_t, frameAppKit: CGRect) {
            self.windowID = windowID
            self.pid = pid
            self.frameAppKit = frameAppKit
        }

        /// False for a window the server gave no number: the frame is a one-shot
        /// snapshot and cannot be polled again.
        public var isTrackable: Bool {
            windowID != kCGNullWindowID
        }
    }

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

    /// Every window the window server will tell us about.
    ///
    /// `includingOffscreen: false` keeps the historical on-screen-only scan.
    /// `true` drops `.optionOnScreenOnly` (keeping `.excludeDesktopElements`), so
    /// minimized and other-Space windows are visible too. That second query is
    /// the difference between framing the agent's own window on Space A and
    /// framing an unrelated Safari window on Space B.
    public static func liveWindowCandidates(includingOffscreen: Bool = false) -> [WindowCandidate] {
        let options: CGWindowListOption = includingOffscreen
            ? [.excludeDesktopElements]
            : [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(
            options,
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
            let windowID = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? kCGNullWindowID
            // CoreGraphics omits `kCGWindowIsOnscreen` for off-screen, minimized,
            // and other-Space windows when `.optionOnScreenOnly` is not set.
            let onScreen = (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            return WindowCandidate(
                pid: pid,
                layer: layerNumber.intValue,
                boundsCG: rect,
                alpha: alpha,
                windowID: windowID,
                isOnScreen: onScreen
            )
        }
    }

    /// Live geometry of one window, straight from a single-window window-server
    /// query (`~0.08 ms`, cheap enough for 120 Hz).
    ///
    /// Returns nil, cleanly and without logging, when the window is closed,
    /// minimized, hidden, on another Space (`kCGWindowIsOnscreen` is not true),
    /// collapsed below `minimumWidth x minimumHeight`, or fading out. The result
    /// is in AppKit bottom-left coordinates on the primary display.
    public static func liveWindowFrame(
        for windowID: CGWindowID,
        primaryScreenHeight: CGFloat? = nil
    ) -> CGRect? {
        guard windowID != kCGNullWindowID,
              let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]] else {
            return nil
        }
        // `.optionIncludingWindow` can still answer with an unrelated window on
        // some builds, so match the identity again instead of trusting index 0.
        guard let entry = raw.first(where: {
            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID
        }),
            let onScreen = entry[kCGWindowIsOnscreen as String] as? NSNumber, onScreen.boolValue,
            let bounds = entry[kCGWindowBounds as String] as? [String: Any],
            let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
            rect.width >= minimumWidth, rect.height >= minimumHeight else {
            return nil
        }
        let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
        guard alpha > minimumAlpha else { return nil }
        guard let height = primaryScreenHeight ?? livePrimaryScreenHeight(), height > 1 else { return nil }
        return cgRectToAppKit(rect, primaryScreenHeight: height)
    }

    /// True while a window with this server identity still exists — whether or
    /// not it is on screen.
    ///
    /// `liveWindowFrame(for:)` deliberately answers nil for a minimized, hidden
    /// or other-Space window, because a halo has nowhere to draw. A hold must not
    /// read that as "the window is gone": switching Spaces or minimizing the
    /// target is not the human acknowledging the signal. This probe matches the
    /// identity only, so it is `true` for exactly as long as the window server
    /// still lists the window.
    public static func windowExists(_ windowID: CGWindowID) -> Bool {
        guard windowID != kCGNullWindowID,
              let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]] else {
            return false
        }
        return raw.contains {
            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID
        }
    }

    /// Resolves one window by server identity even when it is minimized, hidden,
    /// or on another Space.
    ///
    /// Used by hold focus-tracking (`LumePlaybackController`): when a hook hands
    /// us an explicit `CGWindowID` resolved on another Space, we must keep
    /// watching *that* window instead of letting an on-screen-only scan fall back
    /// to whichever unrelated browser happens to be in front on the current Space.
    public static func trackedWindow(
        for windowID: CGWindowID,
        primaryScreenHeight: CGFloat? = nil
    ) -> TrackedWindow? {
        guard windowID != kCGNullWindowID,
              let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let entry = raw.first(where: {
                  ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID
              }),
              let pidNumber = entry[kCGWindowOwnerPID as String] as? NSNumber,
              let bounds = entry[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              rect.width >= minimumWidth, rect.height >= minimumHeight else {
            return nil
        }
        let pid = pid_t(pidNumber.int32Value)
        guard pid > 0 else { return nil }
        guard let height = primaryScreenHeight ?? livePrimaryScreenHeight(), height > 1 else { return nil }
        return TrackedWindow(
            windowID: windowID,
            pid: pid,
            frameAppKit: cgRectToAppKit(rect, primaryScreenHeight: height)
        )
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

    /// The window this process should frame, with the identity the renderer
    /// needs to keep tracking it after the cue starts.
    ///
    /// Resolution order:
    ///   1. `explicitWindowID`: a host-pinned `CGWindowID` (Agent Lume.app).
    ///      `kCGNullWindowID` asks for the frontmost qualifying window instead.
    ///   2. `AGENT_LUME_WINDOW_PID`: an explicitly targeted owner pid.
    ///   3. The caller's ancestors, largest qualifying window first.
    ///
    /// `fallbackToFrontmost` applies to the explicit path only. When the pinned
    /// window is gone, or the host asked for "whatever is in front", the first
    /// qualifying layer-0 window in front-to-back order wins, excluding this
    /// process. That is how an agent URL frames the user's active editor without
    /// Accessibility permission.
    public static func resolveTargetWindow(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        windows: [WindowCandidate]? = nil,
        primaryScreenHeight: CGFloat? = nil,
        ancestors: [pid_t]? = nil,
        parentOf: (pid_t) -> pid_t? = WindowLocator.defaultParentPID,
        explicitWindowID: CGWindowID? = nil,
        fallbackToFrontmost: Bool = false
    ) -> TrackedWindow? {
        let all = windows ?? liveWindowCandidates()
        guard let height = primaryScreenHeight ?? livePrimaryScreenHeight(), height > 1 else { return nil }

        if let explicitWindowID {
            if let match = all.first(where: {
                $0.windowID == explicitWindowID
                    && $0.windowID != kCGNullWindowID
                    && $0.isOnScreen
                    && $0.isQualifying
            }) {
                return tracked(match, primaryScreenHeight: height)
            }
            guard fallbackToFrontmost else { return nil }
            return frontmostQualifyingWindow(
                excludingPID: getpid(),
                windows: all,
                primaryScreenHeight: height
            )
        }

        let candidates = all.filter { $0.isQualifying && $0.isOnScreen }
        guard !candidates.isEmpty else { return nil }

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
            return tracked(best, primaryScreenHeight: height)
        }
        return nil
    }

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
        resolveTargetWindow(
            environment: environment,
            windows: windows,
            primaryScreenHeight: primaryScreenHeight,
            ancestors: ancestors,
            parentOf: parentOf
        )?.frameAppKit
    }

    /// The frontmost qualifying window: the first entry in
    /// `CGWindowListCopyWindowInfo` front-to-back order that is a full-size,
    /// opaque, on-screen layer-0 window, skipping `excludingPID`'s own windows.
    ///
    /// This is the AppKit-free alternative to Accessibility hit-testing: a host
    /// that knows the user's intent (an agent URL fired) can frame whatever the
    /// human is looking at without any permission prompt.
    public static func frontmostQualifyingWindow(
        excludingPID: pid_t? = nil,
        windows: [WindowCandidate]? = nil,
        primaryScreenHeight: CGFloat? = nil
    ) -> TrackedWindow? {
        let candidates = windows ?? liveWindowCandidates()
        guard let height = primaryScreenHeight ?? livePrimaryScreenHeight(), height > 1 else { return nil }
        for candidate in candidates where candidate.isQualifying && candidate.isOnScreen {
            if let excludingPID, candidate.pid == excludingPID { continue }
            // A candidate with no server identity can never be polled again.
            guard candidate.windowID != kCGNullWindowID else { continue }
            return tracked(candidate, primaryScreenHeight: height)
        }
        return nil
    }

    // MARK: Bundle & terminal programs

    /// `TERM_PROGRAM` values, mapped to the bundle identifier the window server
    /// reports for the app that actually owns the terminal window.
    ///
    /// A hook fires from inside the shell, so it only knows `TERM_PROGRAM`. The
    /// window server only knows bundle identifiers. This table is the bridge
    /// between the two, and it is deliberately a pure function so every mapping
    /// is unit-tested without a window, an app, or a terminal.
    public static func bundleIdentifier(forTermProgram termProgram: String?) -> String? {
        guard let raw = termProgram?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        switch raw {
        case "apple_terminal": return "com.apple.Terminal"
        case "iterm.app": return "com.googlecode.iterm2"
        case "ghostty": return "com.mitchellh.ghostty"
        case "wezterm": return "com.github.wez.wezterm"
        case "warpterminal": return "dev.warp.Warp-Terminal"
        case "vscode": return "com.microsoft.VSCode"
        case "cursor": return "com.todesktop.230313mzl4w4u92"
        case "antigravity": return "com.google.antigravity"
        default: return nil
        }
    }

    /// Every running process that owns a window for `bundleID`.
    ///
    /// Injected in tests, so the resolution rules stay hermetic.
    public static func defaultRunningPIDs(forBundleIdentifier bundleID: String) -> [pid_t] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .map(\.processIdentifier)
    }

    /// The window a hook from `bundleIdentifier` (or `termProgram`) should frame.
    ///
    /// Resolution order:
    ///   0. `bundleIdentifier` outranks `termProgram`. A hook fired from Cursor's
    ///      integrated shell reports `TERM_PROGRAM=vscode`, but the window belongs
    ///      to Cursor, so the real bundle identifier wins (Hermes' `TERM_PROGRAM`
    ///      may be set by an embedded terminal too).
    ///   1. The frontmost *on-screen* qualifying window owned by one of that app's
    ///      running processes, never counting this process. A hook reports the
    ///      terminal or editor that spawned it, so the halo lands on the window
    ///      the human is working in — and the front-to-back scan means two
    ///      terminals of the same app still resolve to the one in front.
    ///   2. Any qualifying window of those processes, on screen or not (another
    ///      Space, minimized, hidden). An agent on Space A must never frame the
    ///      frontmost Safari window on Space B just because its own window was
    ///      not in the on-screen list.
    ///   3. `frontmostQualifyingWindow`, when that app has no qualifying window
    ///      at all.
    /// Normalizes a bundle identifier reported by a child helper process (for
    /// example `com.google.antigravity.helper` or `...helper.renderer`) back to
    /// its host app's bundle identifier, while also preserving the raw value so
    /// exact matches still win first.
    public static func normalizedBundleCandidates(
        bundleIdentifier: String?,
        termProgram: String? = nil
    ) -> [String] {
        var candidates: [String] = []
        func append(_ value: String?) {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  !candidates.contains(trimmed) else { return }
            candidates.append(trimmed)
        }
        if let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            append(raw)
            // Electron / Chromium helper apps append `.helper` or `.helper.<role>`
            // (case-insensitively) to the host bundle identifier.
            let parts = raw.split(separator: ".")
            if let helperIndex = parts.firstIndex(where: { $0.lowercased() == "helper" }), helperIndex >= 2 {
                append(parts[..<helperIndex].joined(separator: "."))
            }
        }
        append(self.bundleIdentifier(forTermProgram: termProgram))
        return candidates
    }

    public static func resolveWindow(
        bundleIdentifier: String?,
        termProgram: String? = nil,
        excludingPID: pid_t = getpid(),
        windows: [WindowCandidate]? = nil,
        primaryScreenHeight: CGFloat? = nil,
        fallbackToFrontmost: Bool = true,
        runningPIDsForBundle: (String) -> [pid_t] = WindowLocator.defaultRunningPIDs(forBundleIdentifier:)
    ) -> TrackedWindow? {
        let candidateBundles = normalizedBundleCandidates(
            bundleIdentifier: bundleIdentifier,
            termProgram: termProgram
        )

        let all = windows ?? liveWindowCandidates()
        guard let height = primaryScreenHeight ?? livePrimaryScreenHeight(), height > 1 else { return nil }

        for candidateBundle in candidateBundles {
            let pids = Set(runningPIDsForBundle(candidateBundle)).subtracting([excludingPID])
            guard !pids.isEmpty else { continue }
            let qualifies: (WindowCandidate) -> Bool = {
                $0.isQualifying && $0.windowID != kCGNullWindowID && pids.contains($0.pid)
            }
            if let match = all.first(where: { $0.isOnScreen && qualifies($0) }) {
                return tracked(match, primaryScreenHeight: height)
            }
            // No on-screen window of the agent's own app. Look at every
            // window, including other Spaces and minimized ones, before
            // settling for whatever happens to be in front here. Pick the
            // largest qualifying window so hidden Electron 500x500 utility
            // windows never beat the real main window on another Space.
            let everything = windows ?? liveWindowCandidates(includingOffscreen: true)
            if let match = everything.filter(qualifies).max(by: { area($0) < area($1) }) {
                return tracked(match, primaryScreenHeight: height)
            }
        }

        guard fallbackToFrontmost else { return nil }
        return frontmostQualifyingWindow(
            excludingPID: excludingPID,
            windows: all,
            primaryScreenHeight: height
        )
    }

    /// True when the human is already looking at exactly this window.
    ///
    /// macOS has no public "is this window key" query without Accessibility, so
    /// the test is the pair that is publicly visible: the owning app is frontmost
    /// (or, for `kCGNullWindowID`, that alone is the answer) and the frontmost
    /// qualifying window on screen is this one — not another window of the same
    /// app.
    public static func isWindowFocused(
        _ windowID: CGWindowID,
        ownerPID: pid_t,
        frontmostPID: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier,
        windows: [WindowCandidate]? = nil
    ) -> Bool {
        guard let frontmostPID, frontmostPID == ownerPID else { return false }
        guard windowID != kCGNullWindowID else { return true }
        let all = windows ?? liveWindowCandidates()
        guard let front = all.first(where: { $0.pid == ownerPID && $0.isOnScreen && $0.isQualifying }) else { return false }
        return front.windowID == windowID
    }

    /// True when `point` (AppKit bottom-left coordinates) hits an opaque
    /// on-screen window owned by `ownerPID` as the **topmost** visible window
    /// at that point (front-to-back z-order, skipping this process's click-through
    /// overlays and desktop elements).
    ///
    /// Checking z-order prevents scrolling or clicking an occluding browser on
    /// another monitor from falsely dismissing a hold for an occluded target app
    /// underneath it, while still matching sheets, popovers, and dialogs owned
    /// by a frontmost Electron or native app.
    public static func containsPointInAppWindow(
        _ point: CGPoint,
        ownerPID: pid_t,
        excludingPID: pid_t = getpid(),
        windows: [WindowCandidate]? = nil,
        primaryScreenHeight: CGFloat? = nil
    ) -> Bool {
        guard ownerPID > 0,
              let height = primaryScreenHeight ?? livePrimaryScreenHeight(),
              height > 1 else {
            return false
        }
        let all = windows ?? liveWindowCandidates()
        guard let topmost = all.first(where: { candidate in
            candidate.pid != excludingPID
                && candidate.isOnScreen
                && candidate.layer >= 0
                && candidate.alpha > minimumAlpha
                && candidate.boundsCG.width >= 20
                && candidate.boundsCG.height >= 20
                && cgRectToAppKit(candidate.boundsCG, primaryScreenHeight: height).contains(point)
        }) else {
            return false
        }
        return topmost.pid == ownerPID
    }

    private static func tracked(_ candidate: WindowCandidate, primaryScreenHeight: CGFloat) -> TrackedWindow {
        TrackedWindow(
            windowID: candidate.windowID,
            pid: candidate.pid,
            frameAppKit: cgRectToAppKit(candidate.boundsCG, primaryScreenHeight: primaryScreenHeight)
        )
    }

    private static func area(_ candidate: WindowCandidate) -> CGFloat {
        max(candidate.boundsCG.width, 0) * max(candidate.boundsCG.height, 0)
    }
}

// MARK: - Frame smoothing

/// Frame-rate-independent smoothing for a moving window, plus the visibility
/// fade used when the window is minimized, closed, hidden or Space-switched.
///
/// Pure value semantics, zero AppKit: every rule below is unit-tested with
/// hand-fed timestamps and rectangles.
///
/// The window server reports geometry in quantised points, so a raw frame at
/// 120 Hz can stair-step by a fraction of a point. Exponential smoothing with a
/// tight `tau = 14 ms` filters that jitter while staying inside one display
/// refresh of the real window: at 120 Hz the halo is already 45% of the way to
/// each new position on the very next frame, and it snaps the last 0.25 pt.
public struct WindowFrameSmoother {
    /// Time constant of the exponential chase. Small enough to feel glued to a
    /// fast drag, large enough to erase one-frame window-server quantisation.
    public static let tau: TimeInterval = 0.014
    /// A minimized / closed / hidden window dissolves over 140 ms.
    public static let fadeDuration: TimeInterval = 0.140
    /// Below a quarter point the residual is invisible: snap instead of chase.
    public static let snapDistancePt: CGFloat = 0.25

    /// Smoothed frame, nil until the first sample and again once fully hidden.
    public private(set) var frame: CGRect?
    /// 0…1 halo weight. 1 while the window is on screen; ramps to 0 over 140 ms
    /// after it disappears, and back up when it returns.
    public private(set) var visibility: Float = 0
    /// Read-only alias in the vocabulary of the disappear fade contract.
    public var visibilityFade: Float { visibility }
    /// True after the first frame ever fed in, so the first sample snaps.
    public private(set) var hasSampled = false

    public init() {}

    /// `1 - exp(-dt / tau)`: the exact fraction of the remaining distance to
    /// cover this frame, independent of the frame rate. Zero for a zero-length
    /// frame, so two display links firing in the same instant cannot double-step.
    public static func smoothingFactor(dt: TimeInterval) -> CGFloat {
        guard dt.isFinite, dt > 0 else { return 0 }
        return CGFloat(1.0 - exp(-min(dt, 0.1) / tau))
    }

    /// Visibility change for one frame: a flat 140 ms ramp in either direction,
    /// clamped so a stalled run loop cannot skip the dissolve.
    public static func visibilityStep(dt: TimeInterval) -> Float {
        guard dt.isFinite, dt > 0 else { return 0 }
        return Float(min(dt, 0.1) / fadeDuration)
    }

    /// True when every edge of `a` is within the snap distance of `b`.
    public static func isSnapDistance(_ a: CGRect, _ b: CGRect) -> Bool {
        let deltas = [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height]
        return deltas.allSatisfy { abs($0) < snapDistancePt }
    }

    /// Advances one frame and returns the smoothed frame (nil once hidden).
    ///
    /// - First sample: snap exactly, visible immediately (a cue's own envelope
    ///   handles the bloom-in).
    /// - Moving/resizing: exponential chase of origin *and* size, so a
    ///   simultaneous drag + resize tracks both edges with one time constant.
    /// - `nil` target: hold the last frame while visibility ramps to 0, then
    ///   forget it. The next real target snaps, so a restored window never flies
    ///   in from its old position.
    @discardableResult
    public mutating func advance(target: CGRect?, dt: TimeInterval) -> CGRect? {
        guard let target, target.width > 0, target.height > 0, target.isSmoothingFinite else {
            visibility = max(0, visibility - Self.visibilityStep(dt: dt))
            if visibility <= 0 {
                visibility = 0
                frame = nil
            }
            return frame
        }

        guard hasSampled else {
            hasSampled = true
            frame = target
            visibility = 1
            return frame
        }

        if let current = frame {
            let factor = Self.smoothingFactor(dt: dt)
            let stepped = CGRect(
                x: current.minX + (target.minX - current.minX) * factor,
                y: current.minY + (target.minY - current.minY) * factor,
                width: current.width + (target.width - current.width) * factor,
                height: current.height + (target.height - current.height) * factor
            )
            frame = Self.isSnapDistance(stepped, target) ? target : stepped
        } else {
            // Reappeared after a full dissolve: snap, then bloom back in.
            frame = target
        }
        visibility = min(1, visibility + Self.visibilityStep(dt: dt))
        return frame
    }

    /// Forgets the current window entirely, as a fresh cue would.
    public mutating func reset() {
        frame = nil
        visibility = 0
        hasSampled = false
    }
}

private extension CGRect {
    /// Component-wise finiteness: `CGRect` has no `isFinite` of its own, and a
    /// NaN frame must never reach a uniform buffer.
    var isSmoothingFinite: Bool {
        origin.x.isFinite && origin.y.isFinite && width.isFinite && height.isFinite
    }
}

// MARK: - Window surface layout

/// Pure geometry for the stationary full-screen window surfaces: where a
/// tracked window sits inside one display's drawable, and whether that display
/// is worth drawing at all.
///
/// Coordinate contract, verified against the shipped shader: `causticVertex`
/// maps clip-space `(-1, -1)` to `uv (0, 0)` and `clip (3, 3)` to `uv (1.5, 1.5)`,
/// so `uv.y = 1` is the TOP of the drawable. `causticFragment` then computes
/// `p = uv * resolution - resolution * 0.5`, whose `+y` is therefore also the
/// top of the display. AppKit's global space is Y-up too (`maxY` is the top of a
/// screen), so a window's offset from the screen centre can be used directly:
/// no vertical flip anywhere.
public enum WindowSurfaceLayout {
    /// How far past a display's edge a window can bleed before that display is
    /// skipped: the halo's outer falloff plus a little breathing room.
    public static let bleedPt: CGFloat = 48.0

    /// `notchRect` for one display: `(centerXPx, centerYPx, halfWidthPx,
    /// halfHeightPx)`, relative to the display centre in Y-up drawable pixels.
    ///
    /// Returns `(0, 0, 0, 0)` when the window is fully invisible, which is the
    /// shader's two-instruction early-out, or when either frame is degenerate.
    public static func shaderVector(
        windowFrameAppKit: CGRect,
        screenFrameAppKit: CGRect,
        scale: CGFloat,
        visibility: Float = 1.0
    ) -> SIMD4<Float> {
        guard visibility > 0.001,
              windowFrameAppKit.isSmoothingFinite,
              screenFrameAppKit.isSmoothingFinite,
              windowFrameAppKit.width >= 1,
              windowFrameAppKit.height >= 1,
              screenFrameAppKit.width >= 1,
              screenFrameAppKit.height >= 1 else {
            return SIMD4<Float>(0, 0, 0, 0)
        }
        let s = Float(max(1.0, scale.isFinite ? scale : 1.0))
        let centerX = Float(windowFrameAppKit.midX - screenFrameAppKit.midX) * s
        let centerY = Float(windowFrameAppKit.midY - screenFrameAppKit.midY) * s
        let halfWidth = Float(windowFrameAppKit.width * 0.5) * s
        let halfHeight = Float(windowFrameAppKit.height * 0.5) * s
        return SIMD4<Float>(centerX, centerY, halfWidth, halfHeight)
    }

    /// Whether a display should carry a window surface at all: the window plus
    /// its halo bleed must overlap the display's frame.
    public static func intersectsScreen(
        windowFrameAppKit: CGRect,
        screenFrameAppKit: CGRect,
        bleedPt: CGFloat = WindowSurfaceLayout.bleedPt
    ) -> Bool {
        guard windowFrameAppKit.isSmoothingFinite,
              screenFrameAppKit.isSmoothingFinite,
              windowFrameAppKit.width > 0,
              windowFrameAppKit.height > 0,
              screenFrameAppKit.width > 0,
              screenFrameAppKit.height > 0 else {
            return false
        }
        let bleed = max(bleedPt, 0)
        return windowFrameAppKit.insetBy(dx: -bleed, dy: -bleed).intersects(screenFrameAppKit)
    }
}
