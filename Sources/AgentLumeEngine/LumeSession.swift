import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import Metal

// MARK: - Playback controller

/// Non-blocking driver for a single aura, built for a native SwiftUI host.
///
/// `ScreenEdgeGlowActuator.flash` owns the main RunLoop until a glow ends, which
/// is exactly right for a one-shot CLI hook and exactly wrong for an app drawing
/// a Studio preview. This controller reuses the same Metal environment, surface
/// set, frame shader and pointer tracking, but advances them from a `Timer` on
/// the main run loop: buttons stay responsive, and a new cue supersedes the old
/// one mid-dissolve.
///
/// All methods must be called on the main thread.
@MainActor
public final class LumePlaybackController {
    /// The cue currently playing, if any.
    private var active: PlaybackSession?
    /// Superseded cues still dissolving; held so their windows outlive the swap.
    private var dissolving: [PlaybackSession] = []

    public init() {}

    /// True while a cue is actively playing (a superseded cue may still be
    /// dissolving its last 140 ms).
    public var isPlaying: Bool { active != nil }

    /// Starts `options` immediately, dissolving any cue already on screen.
    ///
    /// - Parameters:
    ///   - dismissOnWindowFocus: for a `hold` cue on the `.window` surface, keep
    ///     the halo lit only while the target window stays in the background and
    ///     dissolve it the moment the human focuses it. A cue for the window the
    ///     human is *already* looking at downgrades to its normal timed playback
    ///     instead of holding forever.
    ///   - dismissOnInteraction: the Pointer Ribbon path. A `hold` cue on this
    ///     path keeps trailing the cursor until the human actually interacts with
    ///     the target window — it never downgrades just because that window is
    ///     already in front, and it never dismisses on a focus change the human
    ///     did not make. Dismissal is a real mouse click, watched with
    ///     permission-free mouse-only `NSEvent` monitors.
    ///   - maxHoldSeconds: safety ceiling for a hold, so a signal can never stay
    ///     lit because the focus probe missed. Defaults to two minutes; sleep and
    ///     screen-lock time never counts against it.
    ///   - onComplete: called once when this cue ends — after its natural
    ///     playback, on `stop()`, on a focus dismiss, or when a newer `play()`
    ///     supersedes it.
    /// - Returns: `true` when a Metal surface set started. `false` means Metal
    ///   was unavailable or no surface resolved, and nothing was drawn.
    @discardableResult
    public func play(
        _ options: ScreenEdgeGlowActuator.Options,
        dismissOnWindowFocus: Bool = false,
        dismissOnInteraction: Bool = false,
        maxHoldSeconds: TimeInterval = 120,
        onComplete: (() -> Void)? = nil
    ) -> Bool {
        supersedeActive()

        // Resolve the window identity once, before the session exists, so the
        // "already focused" decision, the click test and the halo's own tracking
        // agree. A Pointer-only or Bezel+Pointer hold still needs to know which
        // window to watch, even though it never paints a `.window` surface.
        // When the caller handed us an explicit window ID (for instance, an agent
        // window on another Space), look it up directly including off-screen
        // windows so we never fall back to an unrelated frontmost browser.
        let tracksWindow = options.resolvedSurfaces.contains(.window)
            || (options.hold && (dismissOnWindowFocus || dismissOnInteraction))
        let windowTarget: WindowLocator.TrackedWindow?
        if tracksWindow {
            if let explicitID = options.targetWindowID,
               explicitID != kCGNullWindowID,
               let direct = WindowLocator.trackedWindow(for: explicitID) {
                windowTarget = direct
            } else {
                windowTarget = MetalBorderAura.resolveTrackedWindow(options)
            }
        } else {
            windowTarget = nil
        }

        let interactionHold = FocusDismissPolicy.keepsHoldForInteraction(
            hold: options.hold,
            dismissOnInteraction: dismissOnInteraction
        )
        let targetFocused = windowTarget.map { target in
            guard target.isTrackable else { return false }
            if interactionHold {
                return NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
            }
            return WindowLocator.isWindowFocused(target.windowID, ownerPID: target.pid)
        } ?? false

        var effective = options
        if FocusDismissPolicy.shouldDowngradeHold(
            hold: options.hold,
            dismissOnWindowFocus: dismissOnWindowFocus,
            dismissOnInteraction: dismissOnInteraction,
            isTargetFocused: targetFocused
        ) {
            // A signal for the window you are already in plays its normal timed
            // glow instead of waiting for a focus change that already happened.
            effective.hold = false
        }

        // A window without a server identity can never be polled again, so it
        // counts as "no target": the click monitor treats every click as the
        // acknowledgement.
        let watchTarget = windowTarget.flatMap { $0.isTrackable ? $0 : nil }
        let focusTarget: WindowLocator.TrackedWindow?
        let startedAlreadyFocused: Bool
        if interactionHold {
            // Never downgrade. The ribbon trails the cursor until a real click,
            // so an already-frontmost window must not eat it at cue start.
            focusTarget = watchTarget
            startedAlreadyFocused = FocusDismissPolicy.startedAlreadyFocused(
                hasTarget: watchTarget != nil,
                isTargetFocused: targetFocused
            )
        } else {
            focusTarget = (effective.hold && dismissOnWindowFocus) ? watchTarget : nil
            startedAlreadyFocused = false
        }

        guard let session = PlaybackSession(
            options: effective,
            onComplete: onComplete,
            focusTarget: focusTarget,
            startedAlreadyFocused: startedAlreadyFocused,
            dismissOnInteraction: dismissOnInteraction,
            maxHoldSeconds: maxHoldSeconds
        ) else {
            return false
        }
        session.onEnd = { [weak self, weak session] in
            guard let self, let session else { return }
            self.forget(session)
        }
        active = session
        session.start()
        return true
    }

    /// Ends the current cue. `animated` plays the same 140 ms dissolve the Metal
    /// path uses on preemption; `false` removes it on the spot.
    public func stop(animated: Bool = true) {
        guard let session = active else { return }
        active = nil
        if animated {
            dissolving.append(session)
            session.dissolve()
        } else {
            session.finishNow()
        }
    }

    // MARK: Sleep & wake

    /// Pauses a holding cue for sleep or screen lock without ending it.
    ///
    /// The hold stays armed: its display timer stops, its surfaces go dark, and
    /// `pausedAt` starts a clock whose elapsed time is subtracted again on wake.
    /// A timed (non-hold) cue has nothing worth resuming, so it stops at once.
    public func pauseForSleep() {
        guard let session = active else { return }
        if session.isHold {
            session.pauseForSleep()
        } else {
            stop(animated: false)
        }
    }

    /// Resumes a holding cue paused by `pauseForSleep()`.
    ///
    /// Time spent asleep is added to the cue's start and focus clocks, so a
    /// two-minute ceiling is two minutes of *awake* time, and the render clock
    /// picks up exactly where the hold paused.
    public func resumeAfterWake() {
        active?.resumeAfterWake()
    }

    // MARK: Bookkeeping

    private func supersedeActive() {
        guard let session = active else { return }
        active = nil
        dissolving.append(session)
        session.dissolve()
    }

    private func forget(_ session: PlaybackSession) {
        if active === session { active = nil }
        dissolving.removeAll { $0 === session }
    }
}

// MARK: - Focus dismiss policy

/// The decisions behind "hold until the human interacts", kept pure so they can
/// be exercised without a window, a run loop or a Metal surface.
public enum FocusDismissPolicy {
    /// Clicks during the first moments of a cue are ignored: an in-flight click
    /// that started the run must not eat the ribbon it just raised.
    public static let clickGraceSeconds: TimeInterval = 0.35

    /// True when a `hold` cue must downgrade to its normal timed playback because
    /// the window it would wait for is already the one in front.
    public static func downgradesHold(
        hold: Bool,
        dismissOnWindowFocus: Bool,
        isTargetFocused: Bool
    ) -> Bool {
        hold && dismissOnWindowFocus && isTargetFocused
    }

    /// True for the Pointer Ribbon path: a hold that dismisses on a real click is
    /// never downgraded, whatever the focus state was at cue start.
    public static func keepsHoldForInteraction(
        hold: Bool,
        dismissOnInteraction: Bool
    ) -> Bool {
        hold && dismissOnInteraction
    }

    /// The `play()` gate for downgrading a hold to timed playback.
    ///
    /// The interaction path is exempt: the ribbon trails the cursor until the
    /// human clicks, so a window that is already in front changes nothing.
    public static func shouldDowngradeHold(
        hold: Bool,
        dismissOnWindowFocus: Bool,
        dismissOnInteraction: Bool,
        isTargetFocused: Bool
    ) -> Bool {
        guard !keepsHoldForInteraction(hold: hold, dismissOnInteraction: dismissOnInteraction) else {
            return false
        }
        return downgradesHold(
            hold: hold,
            dismissOnWindowFocus: dismissOnWindowFocus,
            isTargetFocused: isTargetFocused
        )
    }

    /// True when the cue started with the human already in the target window, or
    /// with no target at all (in which case any click is the acknowledgement).
    public static func startedAlreadyFocused(
        hasTarget: Bool,
        isTargetFocused: Bool
    ) -> Bool {
        !hasTarget || isTargetFocused
    }

    /// One throttled focus probe's verdict: true means dissolve.
    ///
    /// - A target that no longer exists is genuinely closed; the hold is done.
    /// - A target that exists but is not on screen (another Space, minimized,
    ///   hidden) is *not* gone, so the hold survives the Space switch.
    /// - Focus only dismisses a hold that was waiting for a change; a ribbon that
    ///   started inside the target waits for a click instead.
    public static func dissolvesOnFocusProbe(
        startedAlreadyFocused: Bool,
        isTargetFocused: Bool,
        windowExists: Bool
    ) -> Bool {
        if !windowExists { return true }
        if startedAlreadyFocused { return false }
        return isTargetFocused
    }

    /// Maximum age of a polled HID event that still counts as a live
    /// interaction during the 8 Hz focus probe (0.12 s cadence): gives >8×
    /// headroom for scheduling jitter while ensuring stale pre-sleep or
    /// prior-app events never trigger a false dismissal.
    public static let recentInteractionWindow: TimeInterval = 1.0

    /// True when a mouse-down ends the ribbon.
    ///
    /// Clicks inside the grace window never count. After it, any click ends a
    /// ribbon with no resolvable target, and a click inside the target window's
    /// live frame ends one that has a target.
    public static func clickDissolves(
        elapsed: TimeInterval,
        hasFocusTarget: Bool,
        insideTargetFrame: Bool
    ) -> Bool {
        guard elapsed.isFinite, elapsed >= clickGraceSeconds else { return false }
        return !hasFocusTarget || insideTargetFrame
    }

    /// True when a zero-TCC HID idle-time query (`CGEventSource.secondsSinceLastEventType`)
    /// proves a real click, key press, or scroll happened strictly after the
    /// grace window while the human was interacting with the target app.
    public static func hidInteractionDissolves(
        elapsed: TimeInterval,
        secondsSinceInteraction: TimeInterval,
        hasFocusTarget: Bool,
        isTargetFocused: Bool
    ) -> Bool {
        guard elapsed.isFinite,
              secondsSinceInteraction.isFinite,
              secondsSinceInteraction >= 0,
              secondsSinceInteraction <= recentInteractionWindow,
              elapsed >= clickGraceSeconds,
              (elapsed - secondsSinceInteraction) >= clickGraceSeconds else {
            return false
        }
        return !hasFocusTarget || isTargetFocused
    }

    /// Shifts a clock forward by the time spent asleep. Non-finite inputs and
    /// backwards clocks are left alone, so a bogus timestamp can never burn or
    /// extend a hold.
    public static func shiftAfterSleep(
        _ time: CFTimeInterval,
        pausedAt: CFTimeInterval,
        resumedAt: CFTimeInterval
    ) -> CFTimeInterval {
        guard time.isFinite, pausedAt.isFinite, resumedAt.isFinite else { return time }
        return time + max(0, resumedAt - pausedAt)
    }

    /// True once a hold has reached its safety ceiling.
    public static func shouldRelease(
        now: CFTimeInterval,
        startTime: CFTimeInterval,
        maxHoldSeconds: TimeInterval
    ) -> Bool {
        guard now.isFinite, startTime.isFinite, maxHoldSeconds.isFinite else { return false }
        return now - startTime >= max(maxHoldSeconds, 1)
    }

    /// Throttle for the focus probe: roughly eight checks a second, never one per
    /// frame, so a 120 Hz hold costs nothing measurable.
    public static func shouldCheckFocus(
        now: CFTimeInterval,
        lastCheckAt: CFTimeInterval,
        interval: TimeInterval
    ) -> Bool {
        guard now.isFinite, lastCheckAt.isFinite else { return false }
        let gate = interval.isFinite ? max(interval, 0.03) : PlaybackSession.defaultFocusCheckInterval
        return now - lastCheckAt >= gate
    }
}

// MARK: - One cue

/// One non-blocking glow: environment, surfaces, timer and dissolve state.
/// Main-thread only; owned by `LumePlaybackController`.
final class PlaybackSession {
    /// Preemption dissolve, matching `MetalBorderAura`'s 140 ms fade.
    static let dissolveDuration: CFTimeInterval = 0.14
    /// How often a holding cue re-checks focus and the target's existence.
    static let defaultFocusCheckInterval: TimeInterval = 0.120

    private let options: ScreenEdgeGlowActuator.Options
    private let environment: MetalBorderAura.RenderEnvironment
    /// Mutable: the start clock is shifted forward when a hold resumes from sleep,
    /// so sleep time never counts against `maxHoldSeconds` or the shader clock.
    private var context: MetalBorderAura.FrameContext
    /// One tracker per cue, never per surface rebuild: the pointer history walks
    /// straight through a display hot-plug onto the newly attached screen.
    private let tracker = MetalBorderAura.PointerTracker()
    /// Follows the `.window` surface's tracked `CGWindowID` every frame.
    private let windowTracker: MetalBorderAura.WindowTracker?
    /// The window every rebuilt surface re-targets, so a hot-plug keeps framing
    /// the same window.
    private let windowTarget: WindowLocator.TrackedWindow?
    private let tracksPointer: Bool
    private var startTime: CFTimeInterval
    private let duration: CFTimeInterval
    private let onComplete: (() -> Void)?
    /// The window a `hold` cue is watching, or nil for a plain cue.
    private let focusTarget: WindowLocator.TrackedWindow?
    /// Pointer Ribbon path: dismiss on a real click, never on starting focus.
    private let interactionHold: Bool
    /// True while the cue started inside the target window and the user has not
    /// yet switched away from it. Once they leave, returning to the window is a
    /// real acknowledgement.
    private var startedAlreadyFocused: Bool
    /// Safety ceiling for a hold.
    private let maxHoldSeconds: CFTimeInterval
    /// The workspace observer that re-checks focus the instant another app
    /// activates. Removed exactly once, in `finishNow()` or `deinit`.
    private var focusObserver: NSObjectProtocol?
    /// Permission-free mouse-only monitors: no Accessibility, no Input Monitoring.
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    /// Display hot-plug rebuild.
    private var screenObserver: NSObjectProtocol?
    private var lastFocusCheckAt: CFTimeInterval
    /// Non-nil while a hold is paused for sleep / screen lock.
    private var pausedAt: CFTimeInterval?
    /// Called after the cue has fully ended, however it ended.
    var onEnd: (() -> Void)?

    private var items: [MetalBorderAura.RenderItem]
    private var timer: Timer?
    private var fadeStart: CFTimeInterval?
    private var finished = false

    /// True for a hold, which is the only cue that may be paused for sleep.
    var isHold: Bool { options.hold }

    /// Builds the Metal environment and the requested surface set. Nil when Metal
    /// is unavailable or nothing could be drawn, so the host can stay silent
    /// instead of showing half a cue.
    init?(
        options: ScreenEdgeGlowActuator.Options,
        onComplete: (() -> Void)?,
        focusTarget: WindowLocator.TrackedWindow? = nil,
        startedAlreadyFocused: Bool = false,
        dismissOnInteraction: Bool = false,
        maxHoldSeconds: TimeInterval = 120
    ) {
        let palette = ScreenEdgeGlowActuator.resolvedPalette(from: options)
        guard !palette.isEmpty,
              let environment = MetalBorderAura.prepareEnvironment(palette: palette, options: options) else {
            return nil
        }
        // The window identity is resolved once and shared by every rebuilt
        // surface, so a live `.window` cue keeps following the same window.
        let windowTarget = options.resolvedSurfaces.contains(.window)
            ? MetalBorderAura.resolveTrackedWindow(options)
            : nil
        let items = MetalBorderAura.buildSurfaces(
            environment,
            display: options.display,
            shape: options.shape,
            hold: options.hold,
            surfaces: options.surfaces,
            windowTarget: windowTarget
        )
        guard !items.isEmpty else { return nil }

        let start = CACurrentMediaTime()
        let playback = ScreenEdgeGlowActuator.playbackSeconds(options.durationMs)
        let padded = MetalBorderAura.paddedPalette(palette)

        self.options = options
        self.environment = environment
        self.items = items
        self.windowTarget = windowTarget
        self.startTime = start
        self.duration = playback
        self.onComplete = onComplete
        self.tracksPointer = options.resolvedSurfaces.contains(.pointer) && options.display != .window
        if let windowTarget, windowTarget.isTrackable {
            self.windowTracker = MetalBorderAura.WindowTracker(windowID: windowTarget.windowID)
        } else {
            self.windowTracker = nil
        }
        self.context = MetalBorderAura.FrameContext(
            queue: environment.queue,
            startTime: start,
            shaderDuration: options.hold ? -1.0 : Float(playback),
            reduceMotion: environment.reduceMotion,
            lightMode: environment.lightMode,
            motionStyle: environment.motionStyle,
            palette: { _ in padded }
        )
        let tracked = focusTarget.flatMap { $0.isTrackable ? $0 : nil }
        self.focusTarget = tracked
        self.interactionHold = dismissOnInteraction && options.hold
        self.startedAlreadyFocused = startedAlreadyFocused
        self.maxHoldSeconds = maxHoldSeconds.isFinite
            ? min(max(maxHoldSeconds, 1), 3_600)
            : 120
        // The first probe waits one interval, so a hold does not race its own
        // first frame; the shader is still fading in.
        self.lastFocusCheckAt = start

        if tracked != nil {
            self.focusObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                // Fires the instant another app comes forward, which is exactly
                // when the user has just clicked the window we were waiting for.
                self?.checkFocus()
            }
        }
        if self.interactionHold {
            installClickMonitors()
        }
        installScreenObserver()
    }

    deinit {
        timer?.invalidate()
        removeFocusObserver()
        removeClickMonitors()
        removeScreenObserver()
        MetalBorderAura.closeWindows(items)
    }

    /// Starts the main-run-loop clock at the fastest attached display's cadence,
    /// so a 120 Hz panel gets 120 Hz frames and a 60 Hz panel does not spin.
    func start() {
        restartTimer()
        render(alpha: 1, now: startTime)
    }

    /// Begins the preemption dissolve. Idempotent, so a double swap cannot stack
    /// two fades on one cue.
    func dissolve() {
        guard !finished, fadeStart == nil else { return }
        fadeStart = CACurrentMediaTime()
    }

    /// Tears the surfaces down now, firing the completion exactly once.
    func finishNow() {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        removeFocusObserver()
        removeClickMonitors()
        removeScreenObserver()
        pausedAt = nil
        MetalBorderAura.closeWindows(items)
        items = []
        onComplete?()
        onEnd?()
    }

    // MARK: Sleep & wake

    /// Stops the render clock and darkens every surface without dissolving the
    /// hold. `pausedAt` is the reference point `resumeAfterWake()` subtracts.
    func pauseForSleep() {
        guard !finished, options.hold, pausedAt == nil else { return }
        pausedAt = CACurrentMediaTime()
        timer?.invalidate()
        timer = nil
        for item in items {
            item.window.alphaValue = 0
        }
    }

    /// Restarts the render clock and shifts every clock forward by the sleep, so
    /// a hold resumes exactly where it paused and its ceiling is awake time.
    func resumeAfterWake() {
        let now = CACurrentMediaTime()
        guard !finished, options.hold, let pausedAt else { return }
        startTime = FocusDismissPolicy.shiftAfterSleep(
            startTime,
            pausedAt: pausedAt,
            resumedAt: now
        )
        lastFocusCheckAt = FocusDismissPolicy.shiftAfterSleep(
            lastFocusCheckAt,
            pausedAt: pausedAt,
            resumedAt: now
        )
        context.startTime = startTime
        self.pausedAt = nil
        restartTimer()
        if fadeStart == nil {
            render(alpha: 1, now: now)
        }
    }

    // MARK: Focus dismiss

    /// Drops the workspace observer. Idempotent, so `finishNow()` and `deinit`
    /// can both call it without ever removing twice.
    private func removeFocusObserver() {
        guard let focusObserver else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(focusObserver)
        self.focusObserver = nil
    }

    /// One throttled probe: dissolve when the human has focused the window we
    /// were waiting for, when that window is genuinely closed, or (for a Pointer
    /// Ribbon hold) when a zero-TCC HID idle-time query detects a click, key
    /// press, or scroll in the target app. A window on another Space or
    /// minimized still exists, so the hold survives the switch.
    private func checkFocus(now: CFTimeInterval = CACurrentMediaTime()) {
        guard !finished, fadeStart == nil, (focusTarget != nil || interactionHold) else { return }
        lastFocusCheckAt = now

        let focused: Bool
        if let focusTarget {
            if interactionHold {
                focused = NSWorkspace.shared.frontmostApplication?.processIdentifier == focusTarget.pid
            } else {
                focused = WindowLocator.isWindowFocused(focusTarget.windowID, ownerPID: focusTarget.pid)
            }
            let exists = WindowLocator.windowExists(focusTarget.windowID)
            if startedAlreadyFocused && !focused {
                startedAlreadyFocused = false
            }
            if FocusDismissPolicy.dissolvesOnFocusProbe(
                startedAlreadyFocused: startedAlreadyFocused,
                isTargetFocused: focused,
                windowExists: exists
            ) {
                dissolve()
                return
            }
        } else {
            focused = false
        }

        guard interactionHold else { return }
        let elapsed = now - startTime
        let keyAge = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let clickAge = min(
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown),
            min(
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .rightMouseDown),
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .otherMouseDown)
            )
        )
        let scrollAge = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel)

        if let focusTarget {
            // Typing goes directly to the focused app, so any post-grace keyDown
            // while the agent's app is in front is an unambiguous interaction.
            if FocusDismissPolicy.hidInteractionDissolves(
                elapsed: elapsed,
                secondsSinceInteraction: keyAge,
                hasFocusTarget: true,
                isTargetFocused: focused
            ) {
                dissolve()
                return
            }
            // Clicks and scrolls additionally verify the cursor is over a window
            // of the target app so a click on an external-monitor browser right
            // before macOS switches focus never falsely clears the ribbon.
            let pointerAge = min(clickAge, scrollAge)
            let insideApp = focused && WindowLocator.containsPointInAppWindow(
                NSEvent.mouseLocation,
                ownerPID: focusTarget.pid
            )
            if FocusDismissPolicy.hidInteractionDissolves(
                elapsed: elapsed,
                secondsSinceInteraction: pointerAge,
                hasFocusTarget: true,
                isTargetFocused: insideApp
            ) {
                dissolve()
                return
            }
        } else {
            let anyAge = min(keyAge, min(clickAge, scrollAge))
            if FocusDismissPolicy.hidInteractionDissolves(
                elapsed: elapsed,
                secondsSinceInteraction: anyAge,
                hasFocusTarget: false,
                isTargetFocused: false
            ) {
                dissolve()
                return
            }
        }
    }

    // MARK: Mouse dismiss

    /// Permission-free click watching: global mouse-down events need no
    /// Accessibility or Input Monitoring grant, and the local monitor catches
    /// clicks inside this process (the agent window itself).
    private func installClickMonitors() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            self?.handleMouseClick()
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleMouseClick()
            return event
        }
    }

    /// Removes both monitors exactly once. Called from `finishNow()` and `deinit`.
    private func removeClickMonitors() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        globalClickMonitor = nil
        localClickMonitor = nil
    }

    /// A real mouse-down after the grace window ends the ribbon: anywhere when no
    /// window resolved, and inside any on-screen window of the target app when
    /// that app is actually in front (so clicking an occluding browser sitting on
    /// top of the target's coordinates does not falsely dismiss the ribbon).
    private func handleMouseClick(now: CFTimeInterval = CACurrentMediaTime()) {
        guard interactionHold, !finished, fadeStart == nil else { return }
        var insideTarget = false
        if let focusTarget,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == focusTarget.pid {
            insideTarget = WindowLocator.containsPointInAppWindow(
                NSEvent.mouseLocation,
                ownerPID: focusTarget.pid
            )
        }
        guard FocusDismissPolicy.clickDissolves(
            elapsed: now - startTime,
            hasFocusTarget: focusTarget != nil,
            insideTargetFrame: insideTarget
        ) else { return }
        dissolve()
    }

    // MARK: Display changes

    /// A display hot-plug during a long hold must rebuild surfaces without
    /// touching hold state or the pointer history.
    private func installScreenObserver() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.rebuildAfterScreenChange()
        }
    }

    private func removeScreenObserver() {
        guard let screenObserver else { return }
        NotificationCenter.default.removeObserver(screenObserver)
        self.screenObserver = nil
    }

    /// Rebuilds the surface set for the current display arrangement. The shared
    /// `PointerTracker` (and so the ribbon's path history) and the tracked window
    /// identity are preserved, so the ribbon continues seamlessly on a newly
    /// attached display instead of resetting.
    private func rebuildAfterScreenChange(now: CFTimeInterval = CACurrentMediaTime()) {
        guard !finished else { return }
        let rebuilt = MetalBorderAura.buildSurfaces(
            environment,
            display: options.display,
            shape: options.shape,
            hold: options.hold,
            surfaces: options.surfaces,
            windowTarget: windowTarget
        )
        guard !rebuilt.isEmpty else { return }
        MetalBorderAura.closeWindows(items)
        items = rebuilt
        if pausedAt != nil {
            for item in items {
                item.window.alphaValue = 0
            }
            return
        }
        // A newly attached panel may have a different cadence ceiling.
        restartTimer()
        if fadeStart == nil {
            render(alpha: 1, now: now)
        }
    }

    // MARK: Frames

    private func restartTimer() {
        timer?.invalidate()
        let ceiling = items.map { $0.maxFramesPerSecond }.max() ?? 60
        let framesPerSecond = min(max(ceiling, 60), 120)
        let timer = Timer(timeInterval: 1.0 / Double(framesPerSecond), repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            self.tick()
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tick(now: CFTimeInterval = CACurrentMediaTime()) {
        guard !finished else { return }
        if let fadeStart {
            let progress = (now - fadeStart) / PlaybackSession.dissolveDuration
            if progress >= 1 {
                finishNow()
                return
            }
            let alpha = CGFloat(1.0 - MetalBorderAura.smoothstep(0.0, 1.0, progress))
            render(alpha: alpha, now: now)
            return
        }
        // Every holding cue respects its safety ceiling — even when no window
        // resolved (locked screen / headless) so a hold can never burn forever.
        if options.hold, FocusDismissPolicy.shouldRelease(
            now: now,
            startTime: startTime,
            maxHoldSeconds: maxHoldSeconds
        ) {
            dissolve()
            return
        }
        // A focus-watching or interaction hold also ends the instant the human
        // focuses/interacts with the target window or that window goes away.
        if (focusTarget != nil || interactionHold),
           FocusDismissPolicy.shouldCheckFocus(
               now: now,
               lastCheckAt: lastFocusCheckAt,
               interval: PlaybackSession.defaultFocusCheckInterval
           ) {
            checkFocus(now: now)
            if fadeStart != nil { return }
        }
        // The shader's own envelope is already dark at `duration`, so closing on
        // the same frame is seamless rather than abrupt.
        if !options.hold, now - startTime >= duration {
            finishNow()
            return
        }
        render(alpha: 1, now: now)
    }

    private func render(alpha: CGFloat, now: CFTimeInterval) {
        // Read Reduce Motion live, not the cached startup value: toggling it
        // mid-hold must calm a moving ribbon on the very next frame.
        context.reduceMotion = OverlayEtiquette.liveReduceMotion()
        if tracksPointer {
            tracker.update(items: &items, now: now, reduceMotion: context.reduceMotion)
        }
        windowTracker?.update(items: &items, now: now)
        for item in items {
            MetalBorderAura.drawFrame(item, context: context, now: now, alpha: alpha)
        }
    }
}
