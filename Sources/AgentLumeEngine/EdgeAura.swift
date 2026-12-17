import Foundation
import Darwin
import AppKit
import CoreGraphics
import CoreImage
import QuartzCore

// MARK: - Logging

public enum PulseLog {
    public static var verbose: Bool = ProcessInfo.processInfo.environment["AGENT_LUME_VERBOSE"] == "1"

    public static func warn(_ message: String) {
        FileHandle.standardError.write(Data(("agent-lume: " + message + "\n").utf8))
    }

    public static func debug(_ message: String) {
        guard verbose else { return }
        warn(message)
    }
}

// MARK: - Cancellation

/// Process-wide cancellation / resolution flag set from signal handlers.
///
/// The storage is a heap Int32: aligned 32-bit loads/stores are single-instruction
/// on arm64/x86_64, so a signal handler can set it without allocating or locking
/// (async-signal-safe) and the render loops observe it between frames.
///
/// Values:
///   0 = running
///   1 = cancelled (SIGINT/SIGTERM/SIGHUP -> fade out current color)
///   2 = approved  (SIGUSR1 -> fluidly morph to green and dissolve)
public final class CancelFlag {
    public static let shared = CancelFlag()
    private let storage: UnsafeMutablePointer<Int32>

    public init() {
        storage = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        storage.initialize(to: 0)
    }

    deinit {
        storage.deinitialize(count: 1)
        storage.deallocate()
    }

    public var isCancelled: Bool {
        storage.pointee != 0
    }

    public var isApproved: Bool {
        storage.pointee == 2
    }

    /// Async-signal-safe: single store, no allocation, no locks.
    public func request() {
        storage.pointee = 1
    }

    /// Async-signal-safe: signals a hold aura to morph to approval green and dissolve.
    public func requestApprove() {
        storage.pointee = 2
    }

    public func reset() {
        storage.pointee = 0
    }
}

// MARK: - Screen edge aura

/// Draws the aura on a full-screen click-through overlay, falling back to a
/// three-layer CoreAnimation border when Metal is unavailable.
public final class ScreenEdgeGlowActuator {
    public struct Options {
        public var colorHex: String
        public var colors: [String]
        public var durationMs: Int
        public var cornerRadius: CGFloat
        public var display: DisplayTarget
        /// When true, the aura stays gently breathing until SIGTERM/SIGINT (capped at 180s).
        public var hold: Bool
        /// Preset name, used to pick the matching Force Touch cue.
        public var agent: String
        /// Semantic choreography, shared with the Metal path.
        public var motionStyle: AuraMotionStyle
        /// Resolved haptics preference; still subject to `AGENT_LUME_HAPTICS`.
        public var hapticsEnabled: Bool
        /// Optical surface: full-perimeter bezel or tight camera notch halo.
        public var shape: AuraShape
        /// Optional composited surfaces, e.g. `[.notch, .pointer]`. `nil` keeps
        /// the v1.5.0 `display`/`shape` behaviour exactly; a non-empty list
        /// paints every requested surface at once.
        public var surfaces: [AuraSurface]? = nil
        /// Host-pinned window identity for the `.window` surface, e.g. from
        /// Agent Lume.app's agent URL.
        ///
        /// `nil` (the default) keeps the CLI's ancestor / `AGENT_LUME_WINDOW_PID`
        /// resolution. A real `CGWindowID` locks onto exactly that window and
        /// falls back to the frontmost qualifying window when it is gone;
        /// `kCGNullWindowID` asks for the frontmost qualifying window directly,
        /// which is how a host frames the user's active editor without needing
        /// Accessibility permission.
        public var targetWindowID: CGWindowID? = nil

        public init(
            colorHex: String,
            colors: [String]? = nil,
            durationMs: Int = Preset.defaultDurationMs,
            cornerRadius: CGFloat = 18,
            display: DisplayTarget = .all,
            hold: Bool = false,
            agent: String = "custom",
            motionStyle: AuraMotionStyle = .completion,
            hapticsEnabled: Bool = true,
            shape: AuraShape = AuraShape.defaultShape,
            surfaces: [AuraSurface]? = nil,
            targetWindowID: CGWindowID? = nil
        ) {
            self.colorHex = colorHex
            self.colors = (colors?.isEmpty == false) ? colors! : [colorHex]
            self.durationMs = durationMs
            self.cornerRadius = cornerRadius
            self.display = display
            self.hold = hold
            self.agent = agent
            self.motionStyle = motionStyle
            self.hapticsEnabled = hapticsEnabled
            self.shape = shape
            self.surfaces = surfaces
            self.targetWindowID = targetWindowID
        }

        /// The surfaces this aura paints, deduplicated and in request order.
        ///
        /// No explicit list keeps the v1.5.0 mapping: `.window` paints the
        /// window-locked halo, every other display paints `shape`. A non-empty
        /// list wins, so `surfaces: [.notch, .pointer]` paints both.
        public var resolvedSurfaces: [AuraSurface] {
            AuraSurface.resolved(surfaces, display: display, shape: shape)
        }
    }

    public init() {}

    /// Builds a smooth, closed palette of RGB stops for conic fluid rendering.
    /// If only one color is provided, synthesizes a luminous 6-stop gradient around it.
    public static func resolvedPalette(from options: Options) -> [RGB] {
        var parsed = options.colors.compactMap { RGB(hex: $0) }
        if parsed.isEmpty, let fallback = RGB(hex: options.colorHex) {
            parsed = [fallback]
        }
        guard !parsed.isEmpty else { return [] }
        if parsed.count == 1 {
            let base = parsed[0]
            let white = RGB(r: 1, g: 1, b: 1)
            let deep = RGB(r: base.r * 0.45, g: base.g * 0.45, b: base.b * 0.45)
            let bright = base.mixed(with: white, amount: 0.42)
            let crest = base.mixed(with: white, amount: 0.72)
            return [base, bright, crest, base, deep, bright]
        }
        return parsed
    }

    /// Runs the aura for ~durationMs on the main thread. Returns false (and does
    /// nothing) without a window server, e.g. headless SSH.
    @discardableResult
    public func flash(_ options: Options) -> Bool {
        if !Thread.isMainThread {
            var result = false
            DispatchQueue.main.sync { result = self.flashOnMain(options) }
            return result
        }
        return flashOnMain(options)
    }

    private func flashOnMain(_ options: Options) -> Bool {
        guard CGMainDisplayID() != 0 else {
            PulseLog.debug("aura: no main display; skipping")
            return false
        }
        guard !NSScreen.screens.isEmpty, NSScreen.main != nil else {
            PulseLog.debug("aura: no screens; skipping")
            return false
        }

        let palette = ScreenEdgeGlowActuator.resolvedPalette(from: options)
        guard !palette.isEmpty else {
            PulseLog.warn("aura: invalid colour '\(options.colorHex)'; skipping")
            return false
        }

        // `.window` frames the agent's own window (or the window a host pinned via
        // `targetWindowID`). When there is none (headless, minimized, another
        // Space) it degrades to the pointer's display rather than silently doing
        // nothing.
        let windowTarget = options.resolvedSurfaces.contains(.window)
            ? ScreenEdgeGlowActuator.resolvedWindowTarget(options)
            : nil
        let windowFrame = windowTarget?.frameAppKit
        var effective = options
        effective.display = ScreenEdgeGlowActuator.fallbackDisplay(for: options.display, windowFrame: windowFrame)

        // One Force Touch tick at glow onset, matching the visual cue.
        if TrackpadHaptics.isEnabled(configEnabled: effective.hapticsEnabled) {
            TrackpadHaptics.perform(TrackpadHaptics.cue(for: effective.agent), enabled: true)
        }

        _ = NSApplication.shared

        // Metal path.
        // AGENT_LUME_FORCE_AURORA=1 exercises the CoreAnimation fallback on a
        // Metal-capable machine (QA for the VM/unsupported-GPU path).
        let forceFallback = ProcessInfo.processInfo.environment["AGENT_LUME_FORCE_AURORA"] == "1"
        if !forceFallback, MetalBorderAura.render(palette: palette, options: effective) {
            return true
        }
        return renderAuroraFallback(palette: palette, options: effective, windowFrame: windowFrame)
    }

    /// `.window` degrades to `.cursor` when no ancestor window can be found.
    public static func fallbackDisplay(for target: DisplayTarget, windowFrame: CGRect?) -> DisplayTarget {
        (target == .window && windowFrame == nil) ? .cursor : target
    }

    /// The window a `.window` surface frames, honouring `targetWindowID`.
    ///
    /// `nil` keeps the CLI's ancestor / `AGENT_LUME_WINDOW_PID` resolution. A
    /// host-pinned `CGWindowID` wins and falls back to the frontmost qualifying
    /// window when it is gone; `kCGNullWindowID` asks for that frontmost window
    /// directly, which is how Agent Lume.app frames the user's active editor
    /// without Accessibility permission.
    public static func resolvedWindowTarget(_ options: Options) -> WindowLocator.TrackedWindow? {
        WindowLocator.resolveTargetWindow(
            explicitWindowID: options.targetWindowID,
            fallbackToFrontmost: options.targetWindowID != nil
        )
    }

    /// Light Mode dims the CoreAnimation fallback slightly: additive ribbons can
    /// blow out against a bright white document window.
    public static func lightModeOpacityScale(lightMode: Bool) -> CGFloat {
        lightMode ? 0.88 : 1.0
    }

    /// Opacity keyframe shape per motion style, so the fallback breathes the same
    /// way the Metal shader does.
    public static func envelopeShape(for style: AuraMotionStyle) -> (values: [Double], keyTimes: [Double]) {
        switch style {
        case .approval:
            // Two soft peaks: the lub-dub of the approval cue.
            return (
                [0.0, 1.0, 0.72, 1.0, 0.80, 1.0, 0.0],
                [0.0, 0.12, 0.24, 0.40, 0.58, 0.74, 1.0]
            )
        case .error:
            // Fast rise, long heavy settle.
            return (
                [0.0, 1.0, 0.94, 1.0, 0.0],
                [0.0, 0.11, 0.50, 0.72, 1.0]
            )
        case .completion, .greenlight:
            return (
                [0.0, 1.0, 0.86, 1.0, 0.0],
                [0.0, 0.14, 0.48, 0.72, 1.0]
            )
        }
    }

    /// Number of segment curves a `CAKeyframeAnimation` envelope needs: exactly one
    /// fewer than its value count. Kept pure so the fallback's timing array can be
    /// asserted without drawing.
    public static func envelopeSegmentCount(for style: AuraMotionStyle) -> Int {
        max(envelopeShape(for: style).values.count - 1, 0)
    }

    /// Playback length shared by both render paths, so `--duration 300` is 300 ms
    /// on Metal and on the CoreAnimation fallback alike.
    public static func playbackSeconds(_ durationMs: Int) -> Double {
        max(0.3, Double(durationMs) / 1000.0)
    }

    /// Post-loop fade. A preempted transient glow dissolves over 140 ms (matching
    /// the Metal path), while a `--hold` aura gets a softer 280 ms release.
    public static func fadeSeconds(hold: Bool) -> Double {
        hold ? 0.28 : 0.14
    }

    /// True when the animated ribbon layers should spin/orbit. Reduce Motion and
    /// Low Power Mode both fall back to a still life.
    public static func shouldAnimate(reduceMotion: Bool, lowPowerMode: Bool) -> Bool {
        !reduceMotion && !lowPowerMode
    }

    /// Palette and timing state shared by every screen in one fallback pass.
    private struct AuroraSpec {
        let primaryCG: [CGColor]
        let secondaryCG: [CGColor]
        let specularCG: [CGColor]
        let ribbonDuration: Double
        let repeats: Bool
        let animate: Bool
        let lowPowerMode: Bool
        let reduceMotion: Bool
        let hold: Bool
        let duration: Double
        let sharingType: NSWindow.SharingType
        let motionStyle: AuraMotionStyle
        let lightMode: Bool
        let opacityScale: CGFloat
        let agent: String
    }

    /// CoreAnimation fallback: three swirling conic gradient ribbons wrapped around
    /// the bezel. Used when Metal is unavailable (VM, unsupported GPU), and for the
    /// window-locked halo, where it frames the window instead of the display.
    private func renderAuroraFallback(palette: [RGB], options: Options, windowFrame: CGRect?) -> Bool {
        let spec = makeAuroraSpec(palette: palette, options: options)
        let windows = makeFallbackWindows(options: options, spec: spec, windowFrame: windowFrame)

        guard !windows.isEmpty else { return false }

        let maxDuration = options.hold ? 180.0 : (spec.duration + 0.08)
        let deadline = Date().addingTimeInterval(maxDuration)
        while Date() < deadline && !CancelFlag.shared.isCancelled {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.016))
        }

        // Always dissolve rather than snap: 140 ms on preemption (Metal parity),
        // 280 ms after a hold.
        fadeOut(windows, duration: ScreenEdgeGlowActuator.fadeSeconds(hold: options.hold))
        closeWindows(windows)
        return true
    }

    /// One overlay window per requested surface, so a composited set
    /// (`[.notch, .pointer]`) paints every surface exactly like the Metal path.
    private func makeFallbackWindows(
        options: Options,
        spec: AuroraSpec,
        windowFrame: CGRect?
    ) -> [NSWindow] {
        var requested = options.resolvedSurfaces
        // No ancestor window to frame: paint the perimeter bezel, matching the
        // single-surface `.window` degradation.
        if requested == [.window], windowFrame == nil {
            requested = [.bezel]
        }
        // The CoreAnimation pointer fallback is a static pool positioned once at
        // the cursor, which cannot trail a moving ribbon. A pointer-only hold on
        // this path becomes a breathing bezel hold instead of a frozen dot.
        if options.hold, requested == [.pointer] {
            requested = [.bezel]
        }

        var windows: [NSWindow] = []
        // A window-locked halo is screen-agnostic and resolved once.
        if requested.contains(.window), let windowFrame,
           let screen = NSScreen.screens.first(where: { $0.frame.intersects(windowFrame) }) ?? NSScreen.main,
           let window = makeAuroraWindow(
            frame: windowFrame,
            scale: max(1.0, screen.backingScaleFactor),
            radius: 12,
            spec: spec,
            surface: .window
           ) {
            windows.append(window)
        }
        if requested.contains(.pointer), let window = makePointerFallbackWindow(options: options, spec: spec) {
            windows.append(window)
        }
        for screen in DisplayTarget.selectScreens(from: NSScreen.screens, target: options.display) {
            let hasNotch = DisplayProfile.from(screen: screen).notch.isPresent
            for surface in AuraSurface.planned(requested, hasNotch: hasNotch) {
                switch surface {
                case .bezel:
                    if let window = makeAuroraWindow(screen: screen, spec: spec) {
                        windows.append(window)
                    }
                case .notch:
                    if let window = makeNotchWindow(screen: screen, spec: spec) {
                        windows.append(window)
                    }
                case .pointer, .window:
                    continue
                }
            }
        }
        if PulseLog.verbose, !windows.isEmpty {
            let summary = windows.map { window in
                let f = window.frame
                return "\(window.title)#\(window.windowNumber)@(\(Int(f.origin.x)),\(Int(f.origin.y)),\(Int(f.width))x\(Int(f.height)))"
            }.joined(separator: ", ")
            PulseLog.debug("overlay-fallback[\(spec.agent)]: \(summary)")
        }
        return windows
    }

    private func makeAuroraSpec(palette: [RGB], options: Options) -> AuroraSpec {
        let duration = ScreenEdgeGlowActuator.playbackSeconds(options.durationMs)
        let reduceMotion = OverlayEtiquette.liveReduceMotion()
        let lowPowerMode = OverlayEtiquette.liveLowPowerMode()
        let lightMode = OverlayEtiquette.liveLightMode()
        let animate = ScreenEdgeGlowActuator.shouldAnimate(reduceMotion: reduceMotion, lowPowerMode: lowPowerMode)

        // Build closed conic stop arrays (first color repeated at end for zero seam).
        let primaryCG = closedCGColors(palette)

        let shiftedPalette: [RGB] = {
            let shift = max(1, palette.count / 2)
            let rotated = Array(palette[shift...] + palette[..<shift])
            return rotated.reversed()
        }()
        let secondaryCG = closedCGColors(shiftedPalette)

        let white = RGB(r: 1, g: 1, b: 1)
        let specularPalette = palette.enumerated().map { idx, rgb in
            rgb.mixed(with: white, amount: idx.isMultiple(of: 2) ? 0.58 : 0.25)
        }
        let specularCG = closedCGColors(specularPalette)

        // A hold lives up to 180 s: its ribbons keep travelling the whole time
        // instead of freezing after one playback-length rotation.
        let ribbonDuration = options.hold ? 24.0 : duration

        return AuroraSpec(
            primaryCG: primaryCG,
            secondaryCG: secondaryCG,
            specularCG: specularCG,
            ribbonDuration: ribbonDuration,
            repeats: options.hold,
            animate: animate,
            lowPowerMode: lowPowerMode,
            reduceMotion: reduceMotion,
            hold: options.hold,
            duration: duration,
            sharingType: OverlayEtiquette.windowSharingType(),
            motionStyle: options.motionStyle,
            lightMode: lightMode,
            opacityScale: ScreenEdgeGlowActuator.lightModeOpacityScale(lightMode: lightMode),
            agent: options.agent
        )
    }

    /// Full-screen click-through window with the ribbons already assembled. Nil when
    /// the screen is degenerate or has no backing layer.
    private func makeAuroraWindow(screen: NSScreen, spec: AuroraSpec) -> NSWindow? {
        let profile = DisplayProfile.from(screen: screen)
        let radius = CGFloat(profile.cornerRadiusPx) / profile.backingScaleFactor
        return makeAuroraWindow(
            frame: screen.frame,
            scale: max(1.0, screen.backingScaleFactor),
            radius: radius,
            spec: spec
        )
    }

    /// One bezel window at `frame`. `radius` is in points, so a window halo gets
    /// the same soft 12 pt glass rounding the Metal path uses.
    private func makeAuroraWindow(
        frame: CGRect,
        scale: CGFloat,
        radius: CGFloat,
        spec: AuroraSpec,
        surface: AuraSurface = .bezel
    ) -> NSWindow? {
        guard frame.width > 1, frame.height > 1 else { return nil }

        let window = makeOverlayWindow(frame: frame, spec: spec, surface: surface)

        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        content.wantsLayer = true
        content.layerUsesCoreImageFilters = true

        guard let rootLayer = content.layer else {
            window.close()
            return nil
        }
        rootLayer.backgroundColor = NSColor.clear.cgColor
        rootLayer.masksToBounds = true
        rootLayer.contentsScale = scale

        let auroraRoot = CALayer()
        auroraRoot.frame = content.bounds
        auroraRoot.contentsScale = scale
        auroraRoot.opacity = 0
        rootLayer.addSublayer(auroraRoot)

        addRibbons(to: auroraRoot, bounds: content.bounds, scale: scale, radius: radius, spec: spec)
        addOpacityEnvelope(to: auroraRoot, spec: spec)

        window.contentView = content
        window.alphaValue = 1
        window.orderFrontRegardless()
        return window
    }

    /// Shared click-through overlay window configuration for both the full-screen
    /// aurora and the tight notch halo.
    private func makeOverlayWindow(frame: CGRect, spec: AuroraSpec, surface: AuraSurface) -> NSWindow {
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let cleanAgent = spec.agent.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = "agent-lume:\(surface.rawValue):\(cleanAgent.isEmpty ? "default" : cleanAgent)"
        window.title = tag
        window.identifier = NSUserInterfaceItemIdentifier(tag)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.animationBehavior = .none
        window.ignoresMouseEvents = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        // Stay invisible in Zoom/Meet/recordings unless explicitly opted in.
        window.sharingType = spec.sharingType
        return window
    }

    /// `--shape notch` on one screen: the tight halo, or nil when the display has
    /// no camera housing. The caller decides whether the bezel stands in, so a
    /// set that already asks for `.bezel` never stacks two of them on one screen.
    private func makeNotchWindow(screen: NSScreen, spec: AuroraSpec) -> NSWindow? {
        let profile = DisplayProfile.from(screen: screen)
        guard let layout = NotchSurfaceLayout.resolve(screenFrame: screen.frame, profile: profile) else {
            return nil
        }
        return makeNotchWindow(layout: layout, spec: spec)
    }

    /// One tight `.statusBar` window at `layout.frame`: a soft blurred ribbon plus a
    /// crisp inner rim, both following the left/bottom/right contour of the camera
    /// cutout (the top edge stays open, flush with the display bezel). No conic spin:
    /// the notch halo is a still, breathing stroke.
    private func makeNotchWindow(layout: NotchSurfaceLayout, spec: AuroraSpec) -> NSWindow? {
        let frame = layout.frame
        guard frame.width > 1, frame.height > 1 else { return nil }
        let scale = max(1.0, layout.profile.backingScaleFactor)

        let window = makeOverlayWindow(frame: frame, spec: spec, surface: .notch)

        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        content.wantsLayer = true
        content.layerUsesCoreImageFilters = true
        guard let root = content.layer else {
            window.close()
            return nil
        }
        root.backgroundColor = NSColor.clear.cgColor
        root.masksToBounds = true
        root.contentsScale = scale

        let contourResult = NotchSurfaceLayout.contour(bounds: content.bounds, profile: layout.profile)
        guard let contour = contourResult else {
            window.close()
            return nil
        }
        let holder = CALayer()
        holder.frame = content.bounds
        holder.contentsScale = scale
        holder.opacity = 0
        // Never paint over the camera housing: the fallback strokes are centred on
        // the contour, so clip the holder to the window minus the black cutout.
        holder.mask = makeHousingClip(bounds: content.bounds, housing: contour.housing, scale: scale)

        // Soft 10 pt ribbon: a palette gradient clipped to the stroked contour, then
        // blurred so the inner edge dissolves into the desktop.
        let ribbonMask = CAShapeLayer()
        ribbonMask.frame = content.bounds
        ribbonMask.contentsScale = scale
        ribbonMask.path = contour.outline
        ribbonMask.fillColor = NSColor.clear.cgColor
        ribbonMask.strokeColor = NSColor.white.cgColor
        ribbonMask.lineWidth = 10
        ribbonMask.lineJoin = .round
        ribbonMask.lineCap = .round

        let gradient = CAGradientLayer()
        gradient.frame = content.bounds
        gradient.contentsScale = scale
        gradient.colors = spec.primaryCG
        gradient.startPoint = CGPoint(x: 0, y: 1)
        gradient.endPoint = CGPoint(x: 1, y: 0)
        gradient.mask = ribbonMask

        let blurred = CALayer()
        blurred.frame = content.bounds
        blurred.contentsScale = scale
        if !spec.lowPowerMode, let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(5.0, forKey: kCIInputRadiusKey)
            blurred.filters = [blur]
        }
        if !spec.lowPowerMode, let blend = CIFilter(name: "CIScreenBlendMode") {
            blurred.compositingFilter = blend
        }
        blurred.addSublayer(gradient)
        holder.addSublayer(blurred)

        // Crisp 2.5 pt inner rim, exactly on the cutout contour.
        let rim = CAShapeLayer()
        rim.frame = content.bounds
        rim.contentsScale = scale
        rim.path = contour.outline
        rim.fillColor = NSColor.clear.cgColor
        rim.strokeColor = spec.specularCG.first ?? NSColor.white.cgColor
        rim.lineWidth = 2.5
        rim.lineJoin = .round
        rim.lineCap = .round
        rim.opacity = 0.9
        holder.addSublayer(rim)

        addOpacityEnvelope(to: holder, spec: spec)
        root.addSublayer(holder)

        window.contentView = content
        window.alphaValue = 1
        window.orderFrontRegardless()
        return window
    }

    /// Even-odd clip: the whole window minus the black camera housing. Keeps the
    /// centred fallback strokes from painting over the physical cutout.
    private func makeHousingClip(bounds: CGRect, housing: CGRect, scale: CGFloat) -> CAShapeLayer {
        let clip = CAShapeLayer()
        clip.frame = bounds
        clip.contentsScale = scale
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addRect(housing)
        clip.path = path
        clip.fillRule = .evenOdd
        clip.fillColor = NSColor.white.cgColor
        return clip
    }

    /// `--shape pointer`: a compact pool of light on the display under the cursor.
    /// Resolves the same pure layout the Metal path uses, then draws a blurred
    /// gradient ring plus a crisp specular hairline inside a tight `.statusBar`
    /// window. Nil when no screen resolves, which falls back to no aura.
    private func makePointerFallbackWindow(options: Options, spec: AuroraSpec) -> NSWindow? {
        let pointer = NSEvent.mouseLocation
        let screens = NSScreen.screens
        guard let screen = screens.first(where: {
            PointerSurfaceLayout.screenContains(pointer, screenFrame: $0.frame)
        }) ?? NSScreen.main ?? screens.first else { return nil }
        let profile = DisplayProfile.from(screen: screen)
        guard let layout = PointerSurfaceLayout.resolve(
            pointerPoint: pointer,
            screenFrame: screen.frame,
            profile: profile,
            hold: options.hold
        ) else { return nil }
        return makePointerWindow(layout: layout, spec: spec)
    }

    /// One tight `.statusBar` window at `layout.frame`, centred on the pointer: a
    /// 10 pt blurred gradient ribbon (`r = 22 pt`) with a 2.5 pt specular rim.
    private func makePointerWindow(layout: PointerSurfaceLayout, spec: AuroraSpec) -> NSWindow? {
        let frame = layout.frame
        guard frame.width > 1, frame.height > 1 else { return nil }
        let scale = max(1.0, layout.profile.backingScaleFactor)

        let window = makeOverlayWindow(frame: frame, spec: spec, surface: .pointer)

        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        content.wantsLayer = true
        content.layerUsesCoreImageFilters = true
        guard let root = content.layer else {
            window.close()
            return nil
        }
        root.backgroundColor = NSColor.clear.cgColor
        root.masksToBounds = true
        root.contentsScale = scale

        let holder = CALayer()
        holder.frame = content.bounds
        holder.contentsScale = scale
        holder.opacity = 0

        // The cursor sits off-centre whenever the window was edge-clamped, so the
        // pool is centred on the same offset the Metal path consumes, and the
        // completion scale-out breathes about the pool rather than the window.
        let center = PointerSurfaceLayout.localPointerPoint(
            shaderVector: layout.shaderVector,
            scale: scale,
            windowSize: frame.size
        )
        holder.anchorPoint = CGPoint(
            x: center.x / max(frame.width, 1),
            y: center.y / max(frame.height, 1)
        )
        holder.position = center

        let radius = CGFloat(PointerSurfaceLayout.ringRadiusPt)
        let circle = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        let ringPath = CGPath(ellipseIn: circle, transform: nil)

        let ribbonMask = CAShapeLayer()
        ribbonMask.frame = content.bounds
        ribbonMask.contentsScale = scale
        ribbonMask.path = ringPath
        ribbonMask.fillColor = NSColor.clear.cgColor
        ribbonMask.strokeColor = NSColor.white.cgColor
        ribbonMask.lineWidth = 9
        ribbonMask.strokeStart = 0.0
        ribbonMask.strokeEnd = 0.36
        ribbonMask.lineJoin = .round
        ribbonMask.lineCap = .round

        let gradient = CAGradientLayer()
        gradient.type = .conic
        // The mask is positioned in the gradient's own coordinate space, so both
        // layers must share the window bounds for the ring stroke to land.
        gradient.frame = content.bounds
        gradient.contentsScale = scale
        gradient.colors = spec.primaryCG
        gradient.startPoint = CGPoint(
            x: center.x / max(frame.width, 1),
            y: center.y / max(frame.height, 1)
        )
        gradient.endPoint = CGPoint(x: center.x / max(frame.width, 1), y: 1.0)
        gradient.mask = ribbonMask

        let blurred = CALayer()
        blurred.frame = content.bounds
        blurred.contentsScale = scale
        if !spec.lowPowerMode, let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(5.0, forKey: kCIInputRadiusKey)
            blurred.filters = [blur]
        }
        blurred.addSublayer(gradient)
        holder.addSublayer(blurred)

        let rim = CAShapeLayer()
        rim.frame = content.bounds
        rim.contentsScale = scale
        rim.path = ringPath
        rim.fillColor = NSColor.clear.cgColor
        rim.strokeColor = spec.specularCG.first ?? NSColor.white.cgColor
        rim.lineWidth = 2.2
        rim.strokeStart = 0.0
        rim.strokeEnd = 0.28
        rim.lineCap = .round
        rim.opacity = 0.9
        holder.addSublayer(rim)

        addOpacityEnvelope(to: holder, spec: spec)
        addPointerOrbit(to: holder, spec: spec)
        root.addSublayer(holder)

        window.contentView = content
        window.alphaValue = 1
        window.orderFrontRegardless()
        return window
    }

    /// Gently orbits the open brushstroke arc around the pointer when motion is
    /// allowed; Reduce Motion and Low Power Mode keep the arc calm in place.
    private func addPointerOrbit(to holder: CALayer, spec: AuroraSpec) {
        guard spec.animate else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0.0
        spin.toValue = Double.pi * 2.0
        spin.duration = spec.hold ? 6.0 : 3.2
        spin.repeatCount = spec.repeats ? .infinity : 1
        spin.timingFunction = CAMediaTimingFunction(name: .linear)
        holder.add(spin, forKey: "pointer-orbit")
    }

    private func addRibbons(to auroraRoot: CALayer, bounds: CGRect, scale: CGFloat, radius: CGFloat, spec: AuroraSpec) {
        // Light Mode dials the additive ribbons back so they stay elegant on a
        // bright white document window.
        let gain = Float(spec.opacityScale)
        // Layer 1: Wide ambient aurora spill radiating softly inward from the bezel.
        let ambientLayer = makeFluidRibbonLayer(
            bounds: bounds,
            scale: scale,
            colors: spec.primaryCG,
            lineWidth: 46,
            inset: -10,
            cornerRadius: radius,
            blurRadius: spec.lowPowerMode ? 0 : 34,
            baseOpacity: 0.86 * gain,
            rotationFrom: 0,
            rotationTo: spec.animate ? .pi * 1.45 : 0,
            orbitRadius: 0,
            duration: spec.ribbonDuration,
            repeats: spec.repeats,
            useScreenBlend: !spec.lowPowerMode
        )
        if spec.animate {
            addSwell(to: ambientLayer, duration: spec.ribbonDuration, repeats: spec.repeats)
        }
        auroraRoot.addSublayer(ambientLayer)

        // Layer 2: Counter-swirling, orbiting liquid mid-ribbon that pools & flows organically.
        let liquidLayer = makeFluidRibbonLayer(
            bounds: bounds,
            scale: scale,
            colors: spec.secondaryCG,
            lineWidth: 20,
            inset: -3,
            cornerRadius: radius,
            blurRadius: spec.lowPowerMode ? 0 : 14,
            baseOpacity: 0.92 * gain,
            rotationFrom: 0.4,
            rotationTo: spec.animate ? 0.4 - .pi * 1.25 : 0.4,
            orbitRadius: spec.animate ? min(bounds.width, bounds.height) * 0.055 : 0,
            duration: spec.ribbonDuration,
            repeats: spec.repeats,
            useScreenBlend: !spec.lowPowerMode
        )
        auroraRoot.addSublayer(liquidLayer)

        // Layer 3: Sleek Apple specular hairline gliding swiftly around the bezel.
        let rimLayer = makeFluidRibbonLayer(
            bounds: bounds,
            scale: scale,
            colors: spec.specularCG,
            lineWidth: 4.5,
            inset: 0.5,
            cornerRadius: radius,
            blurRadius: spec.lowPowerMode ? 0 : 2.2,
            baseOpacity: 0.96 * gain,
            rotationFrom: -0.3,
            rotationTo: spec.animate ? -0.3 + .pi * 2.2 : -0.3,
            orbitRadius: 0,
            duration: spec.ribbonDuration,
            repeats: spec.repeats,
            useScreenBlend: !spec.lowPowerMode
        )
        auroraRoot.addSublayer(rimLayer)
    }

    /// Slow breathing scale on the ambient spill, so the spill never sits still.
    private func addSwell(to layer: CALayer, duration: Double, repeats: Bool) {
        let swell = CAKeyframeAnimation(keyPath: "transform.scale")
        swell.values = [1.022, 0.996, 1.007, 0.998, 1.024]
        swell.keyTimes = [0.0, 0.18, 0.52, 0.76, 1.0]
        swell.duration = duration
        swell.repeatCount = repeats ? .infinity : 1
        swell.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        swell.isRemovedOnCompletion = false
        swell.fillMode = .both
        layer.add(swell, forKey: "aurora-swell")
    }

    /// Master Apple-curve opacity envelope: fast silky bloom, breathing hold, soft dissolve.
    private func addOpacityEnvelope(to auroraRoot: CALayer, spec: AuroraSpec) {
        if spec.hold {
            if spec.reduceMotion {
                // Steady glow: no breathing keyframe when motion is reduced.
                auroraRoot.opacity = 0.92 * Float(spec.opacityScale)
            } else {
                let breathe = CAKeyframeAnimation(keyPath: "opacity")
                breathe.values = [0.85, 1.0, 0.85].map { NSNumber(value: $0 * Double(spec.opacityScale)) }
                breathe.keyTimes = [0.0, 0.5, 1.0]
                breathe.duration = 2.4
                breathe.repeatCount = .infinity
                breathe.timingFunctions = [
                    CAMediaTimingFunction(name: .easeInEaseOut),
                    CAMediaTimingFunction(name: .easeInEaseOut),
                ]
                auroraRoot.add(breathe, forKey: "aurora-envelope")
            }
        } else if spec.reduceMotion {
            // Gentle fade only: bloom in, hold still, dissolve out.
            let envelope = CAKeyframeAnimation(keyPath: "opacity")
            envelope.values = [0.0, 1.0, 1.0, 0.0].map { NSNumber(value: $0 * Double(spec.opacityScale)) }
            envelope.keyTimes = [0.0, 0.18, 0.72, 1.0]
            envelope.duration = spec.duration
            envelope.timingFunctions = [
                CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0),
                CAMediaTimingFunction(name: .easeInEaseOut),
                CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0),
            ]
            envelope.fillMode = .both
            envelope.isRemovedOnCompletion = false
            auroraRoot.add(envelope, forKey: "aurora-envelope")
        } else {
            // Same shape the Metal shader plays for this cue: completion blooms
            // once, approval double-beats, error rises fast and settles heavy.
            let shape = ScreenEdgeGlowActuator.envelopeShape(for: spec.motionStyle)
            let envelope = CAKeyframeAnimation(keyPath: "opacity")
            envelope.values = shape.values.map { $0 * Double(spec.opacityScale) }
            envelope.keyTimes = shape.keyTimes.map { NSNumber(value: $0) }
            envelope.duration = spec.duration
            var timing: [CAMediaTimingFunction] = []
            // CAKeyframeAnimation takes exactly one curve per segment, i.e.
            // `values.count - 1`: bloom in, flatten in the middle, dissolve out.
            let segments = ScreenEdgeGlowActuator.envelopeSegmentCount(for: spec.motionStyle)
            if segments > 0 {
                timing.append(CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0))
            }
            for _ in 0..<max(segments - 2, 0) {
                timing.append(CAMediaTimingFunction(name: .easeInEaseOut))
            }
            if segments > 1 {
                timing.append(CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0))
            }
            envelope.timingFunctions = timing
            envelope.fillMode = .both
            envelope.isRemovedOnCompletion = false
            auroraRoot.add(envelope, forKey: "aurora-envelope")
        }
    }

    /// Dissolve rather than snap: the caller picks 140 ms (preemption) or 280 ms (hold).
    private func fadeOut(_ windows: [NSWindow], duration: Double) {
        let fadeStart = Date()
        while true {
            let elapsed = Date().timeIntervalSince(fadeStart)
            let alpha = max(0.0, 1.0 - elapsed / duration)
            for window in windows { window.alphaValue = alpha }
            if elapsed >= duration { break }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.016))
        }
    }

    private func closeWindows(_ windows: [NSWindow]) {
        for window in windows {
            window.alphaValue = 0
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    private func closedCGColors(_ palette: [RGB]) -> [CGColor] {
        var colors = palette.map { NSColor(srgbRed: $0.r, green: $0.g, blue: $0.b, alpha: 1).cgColor }
        if let first = colors.first {
            colors.append(first)
        }
        return colors
    }

    private func makeFluidRibbonLayer(
        bounds: CGRect,
        scale: CGFloat,
        colors: [CGColor],
        lineWidth: CGFloat,
        inset: CGFloat,
        cornerRadius: CGFloat,
        blurRadius: Double,
        baseOpacity: Float,
        rotationFrom: CGFloat,
        rotationTo: CGFloat,
        orbitRadius: CGFloat,
        duration: CFTimeInterval,
        repeats: Bool = false,
        useScreenBlend: Bool
    ) -> CALayer {
        // Parent blur layer blurs the already-masked gradient so the inner edge dissolves smoothly.
        let blurContainer = CALayer()
        blurContainer.frame = bounds
        blurContainer.contentsScale = scale
        blurContainer.masksToBounds = false
        blurContainer.opacity = baseOpacity

        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(blurRadius, forKey: kCIInputRadiusKey)
            blurContainer.filters = [blur]
        }
        if useScreenBlend, let blend = CIFilter(name: "CIScreenBlendMode") {
            blurContainer.compositingFilter = blend
        }

        let maskedHolder = CALayer()
        maskedHolder.frame = bounds
        maskedHolder.contentsScale = scale
        maskedHolder.masksToBounds = false
        maskedHolder.mask = makeRibbonMask(
            bounds: bounds,
            scale: scale,
            lineWidth: lineWidth,
            inset: inset,
            cornerRadius: cornerRadius
        )

        let conic = makeConicGradient(colors: colors, bounds: bounds, scale: scale, orbitRadius: orbitRadius)
        addSpin(to: conic, from: rotationFrom, to: rotationTo, duration: duration, repeats: repeats)
        if orbitRadius > 1 {
            addOrbit(to: conic, radius: orbitRadius, duration: duration, repeats: repeats)
        }

        maskedHolder.addSublayer(conic)
        blurContainer.addSublayer(maskedHolder)
        return blurContainer
    }

    /// Rounded-rect ring that clips the gradient to a bezel-shaped stroke.
    private func makeRibbonMask(
        bounds: CGRect,
        scale: CGFloat,
        lineWidth: CGFloat,
        inset: CGFloat,
        cornerRadius: CGFloat
    ) -> CAShapeLayer {
        let maskShape = CAShapeLayer()
        maskShape.frame = bounds
        maskShape.contentsScale = scale
        let ringRect = bounds.insetBy(dx: inset, dy: inset)
        maskShape.path = CGPath(
            roundedRect: ringRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        maskShape.fillColor = NSColor.clear.cgColor
        maskShape.strokeColor = NSColor.white.cgColor
        maskShape.lineWidth = lineWidth
        maskShape.lineJoin = .round
        return maskShape
    }

    /// Oversized square conic gradient so rotation + orbit never clip the screen corners.
    private func makeConicGradient(
        colors: [CGColor],
        bounds: CGRect,
        scale: CGFloat,
        orbitRadius: CGFloat
    ) -> CAGradientLayer {
        let diagonal = ceil(hypot(bounds.width, bounds.height) * 1.35) + orbitRadius * 2
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        let conic = CAGradientLayer()
        conic.type = .conic
        conic.colors = colors
        conic.startPoint = CGPoint(x: 0.5, y: 0.5)
        conic.endPoint = CGPoint(x: 0.5, y: 0.0)
        conic.bounds = CGRect(x: 0, y: 0, width: diagonal, height: diagonal)
        conic.position = center
        conic.contentsScale = scale
        conic.drawsAsynchronously = true
        return conic
    }

    private func addSpin(
        to conic: CAGradientLayer,
        from: CGFloat,
        to: CGFloat,
        duration: CFTimeInterval,
        repeats: Bool
    ) {
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = from
        spin.toValue = to
        spin.duration = duration
        spin.repeatCount = repeats ? .infinity : 1
        spin.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1.0)
        spin.fillMode = .both
        spin.isRemovedOnCompletion = false
        conic.add(spin, forKey: "aurora-spin")
    }

    private func addOrbit(
        to conic: CAGradientLayer,
        radius: CGFloat,
        duration: CFTimeInterval,
        repeats: Bool
    ) {
        let center = conic.position
        let orbit = CAKeyframeAnimation(keyPath: "position")
        orbit.values = [
            NSValue(point: CGPoint(x: center.x + radius, y: center.y)),
            NSValue(point: CGPoint(x: center.x, y: center.y + radius * 0.75)),
            NSValue(point: CGPoint(x: center.x - radius, y: center.y - radius * 0.35)),
            NSValue(point: CGPoint(x: center.x + radius * 0.5, y: center.y - radius * 0.75)),
            NSValue(point: CGPoint(x: center.x + radius, y: center.y)),
        ]
        orbit.duration = duration
        orbit.repeatCount = repeats ? .infinity : 1
        orbit.calculationMode = .cubicPaced
        orbit.fillMode = .both
        orbit.isRemovedOnCompletion = false
        conic.add(orbit, forKey: "aurora-orbit")
    }
}
