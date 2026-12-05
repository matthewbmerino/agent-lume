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
    ///   - maxHoldSeconds: safety ceiling for a hold, so a signal can never stay
    ///     lit because the focus probe missed. Defaults to two minutes.
    ///   - onComplete: called once when this cue ends — after its natural
    ///     playback, on `stop()`, on a focus dismiss, or when a newer `play()`
    ///     supersedes it.
    /// - Returns: `true` when a Metal surface set started. `false` means Metal
    ///   was unavailable or no surface resolved, and nothing was drawn.
    @discardableResult
    public func play(
        _ options: ScreenEdgeGlowActuator.Options,
        dismissOnWindowFocus: Bool = false,
        maxHoldSeconds: TimeInterval = 120,
        onComplete: (() -> Void)? = nil
    ) -> Bool {
        supersedeActive()

        // Resolve the window identity once, before the session exists, so the
        // "already focused" decision and the halo's own tracking agree.
        let windowTarget = options.resolvedSurfaces.contains(.window)
            ? MetalBorderAura.resolveTrackedWindow(options)
            : nil
        var effective = options
        if FocusDismissPolicy.downgradesHold(
            hold: options.hold,
            dismissOnWindowFocus: dismissOnWindowFocus,
            isTargetFocused: windowTarget.map {
                $0.isTrackable && WindowLocator.isWindowFocused($0.windowID, ownerPID: $0.pid)
            } ?? false
        ) {
            // A signal for the window you are already in plays its normal timed
            // glow instead of waiting for a focus change that already happened.
            effective.hold = false
        }
        let focusTarget = (effective.hold && dismissOnWindowFocus && windowTarget != nil)
            ? windowTarget
            : nil

        guard let session = PlaybackSession(
            options: effective,
            onComplete: onComplete,
            focusTarget: focusTarget,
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

/// The three decisions behind "hold until focused", kept pure so they can be
/// exercised without a window, a run loop or a Metal surface.
public enum FocusDismissPolicy {
    /// True when a `hold` cue must downgrade to its normal timed playback because
    /// the window it would wait for is already the one in front.
    public static func downgradesHold(
        hold: Bool,
        dismissOnWindowFocus: Bool,
        isTargetFocused: Bool
    ) -> Bool {
        hold && dismissOnWindowFocus && isTargetFocused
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
    private let context: MetalBorderAura.FrameContext
    private let tracker = MetalBorderAura.PointerTracker()
    /// Follows the `.window` surface's tracked `CGWindowID` every frame.
    private let windowTracker: MetalBorderAura.WindowTracker?
    private let tracksPointer: Bool
    private let startTime: CFTimeInterval
    private let duration: CFTimeInterval
    private let onComplete: (() -> Void)?
    /// The background window a `hold` cue is waiting for, or nil for a plain cue.
    private let focusTarget: WindowLocator.TrackedWindow?
    /// Safety ceiling for a hold.
    private let maxHoldSeconds: CFTimeInterval
    /// The workspace observer that re-checks focus the instant another app
    /// activates. Removed exactly once, in `finishNow()` or `deinit`.
    private var focusObserver: NSObjectProtocol?
    private var lastFocusCheckAt: CFTimeInterval
    /// Called after the cue has fully ended, however it ended.
    var onEnd: (() -> Void)?

    private var items: [MetalBorderAura.RenderItem]
    private var timer: Timer?
    private var fadeStart: CFTimeInterval?
    private var finished = false

    /// Builds the Metal environment and the requested surface set. Nil when Metal
    /// is unavailable or nothing could be drawn, so the host can stay silent
    /// instead of showing half a cue.
    init?(
        options: ScreenEdgeGlowActuator.Options,
        onComplete: (() -> Void)?,
        focusTarget: WindowLocator.TrackedWindow? = nil,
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
    }

    deinit {
        timer?.invalidate()
        removeFocusObserver()
        MetalBorderAura.closeWindows(items)
    }

    /// Starts the main-run-loop clock at the fastest attached display's cadence,
    /// so a 120 Hz panel gets 120 Hz frames and a 60 Hz panel does not spin.
    func start() {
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
        MetalBorderAura.closeWindows(items)
        items = []
        onComplete?()
        onEnd?()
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
    /// were waiting for, or when that window closed, minimized or left this
    /// Space. A closed window is indistinguishable from "handled" here, and
    /// either way the hold has done its job.
    private func checkFocus(now: CFTimeInterval = CACurrentMediaTime()) {
        guard !finished, fadeStart == nil, let focusTarget else { return }
        lastFocusCheckAt = now
        if WindowLocator.isWindowFocused(focusTarget.windowID, ownerPID: focusTarget.pid) {
            dissolve()
            return
        }
        if WindowLocator.liveWindowFrame(for: focusTarget.windowID) == nil {
            dissolve()
        }
    }

    // MARK: Frames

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
        // A focus-watching hold also ends the instant the human focuses the
        // target window or that window goes away.
        if focusTarget != nil,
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
        if tracksPointer {
            tracker.update(items: &items, now: now, reduceMotion: environment.reduceMotion)
        }
        windowTracker?.update(items: &items, now: now)
        for item in items {
            MetalBorderAura.drawFrame(item, context: context, now: now, alpha: alpha)
        }
    }
}
