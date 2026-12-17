import Foundation
import AppKit
import CoreGraphics
import simd

// MARK: - Display targeting

/// Which display(s) an aura paints on.
public enum DisplayTarget: String, Codable, Equatable, CaseIterable {
    case all
    case cursor
    case main
    /// A tight halo locked to the calling agent's own window instead of the
    /// whole screen. Resolved by `WindowLocator`; when no ancestor window can be
    /// found the actuator quietly falls back to `.cursor`.
    case window

    /// Lenient parser for CLI / config values.
    public static func resolve(_ raw: String) -> DisplayTarget? {
        DisplayTarget(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Pure index selection over display frames (AppKit screen order preserved).
    public static func selectIndices(
        frames: [CGRect],
        target: DisplayTarget,
        mouseLocation: CGPoint?,
        mainIndex: Int?
    ) -> [Int] {
        switch target {
        case .all:
            return Array(frames.indices)
        case .cursor, .window:
            // `.window` only reaches the screen selector after `WindowLocator`
            // failed; painting on the display under the pointer is the calmest
            // possible fallback.
            if let mouseLocation {
                if let hit = frames.firstIndex(where: { $0.contains(mouseLocation) }) {
                    return [hit]
                }
                if let hit = frames.firstIndex(where: {
                    PointerSurfaceLayout.screenContains(mouseLocation, screenFrame: $0)
                }) {
                    return [hit]
                }
            }
            return primaryIndex(frames: frames, mainIndex: mainIndex)
        case .main:
            return primaryIndex(frames: frames, mainIndex: mainIndex)
        }
    }

    /// The screen the user is looking at, or index 0 when nothing else is known.
    private static func primaryIndex(frames: [CGRect], mainIndex: Int?) -> [Int] {
        if let mainIndex, frames.indices.contains(mainIndex) { return [mainIndex] }
        return frames.isEmpty ? [] : [0]
    }

    /// AppKit-backed convenience built directly on `selectIndices`.
    public static func selectScreens(
        from screens: [NSScreen],
        target: DisplayTarget,
        mouseLocation: CGPoint = NSEvent.mouseLocation,
        mainScreen: NSScreen? = NSScreen.main
    ) -> [NSScreen] {
        let frames = screens.map { $0.frame }
        let mainIndex = mainScreen.flatMap { main in screens.firstIndex { $0 === main } }
        return selectIndices(
            frames: frames,
            target: target,
            mouseLocation: mouseLocation,
            mainIndex: mainIndex
        ).compactMap { screens.indices.contains($0) ? screens[$0] : nil }
    }
}

// MARK: - Motion choreography

/// How the bezel light moves for a given cue. The raw values are the exact
/// `motionStyle` integers the Metal shader switches on, so this enum and the
/// MSL `Uniforms` block must stay in lockstep.
public enum AuraMotionStyle: Int32, Equatable {
    /// Liquid bloom pouring outward from the top-center notch.
    case completion = 0
    /// Polite double-heartbeat pulse weighted at the notch and shoulders.
    case approval = 1
    /// Weighted crimson recoil anchored along the lower sides and bottom.
    case error = 2
    /// Radial emerald wave from the top-right Touch ID corner.
    case greenlight = 3

    /// Approval and error keep their own choreography; everything else blooms
    /// from the notch. A live `--hold` is a waiting-state anchor, so it adopts the
    /// polite double-heartbeat unless it is already an error.
    public static func resolve(preset: String, hold: Bool = false) -> AuraMotionStyle {
        switch Preset.canonicalName(preset) {
        case "approval": return .approval
        case "error": return .error
        default: return hold ? .approval : .completion
        }
    }
}

// MARK: - Aura shape

/// The optical surface an aura paints on. Orthogonal to the colour preset and
/// the display target: `bezel` is the classic full-perimeter wash, `notch` is a
/// tight halo hugging the camera housing, `pointer` is a small pool of light
/// anchored to the cursor.
public enum AuraShape: String, Codable, Equatable, CaseIterable {
    /// Full-perimeter screen-edge wash (the default).
    case bezel
    /// Tight camera-cutout halo on a notched built-in display.
    case notch
    /// Minimalist pointer halo: a compact window that follows the cursor.
    case pointer

    public static let defaultShape: AuraShape = .bezel

    /// Lenient parser for CLI / config values. Aliases are accepted so a hook
    /// author can say `--shape camera` without reading the docs.
    ///
    /// `"cursor"` deliberately returns nil: it is reserved for
    /// `--display cursor`, and letting it alias a shape would make the two
    /// flags collide.
    public static func resolve(_ raw: String) -> AuraShape? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "bezel", "frame", "screen", "full": return .bezel
        case "notch", "camera": return .notch
        case "pointer", "pool": return .pointer
        default: return nil
        }
    }
}

// MARK: - Aura surface

/// One composable optical surface a single aura can paint on. A cue may ask for
/// several at once (`[.notch, .pointer]`), which the Metal path composes into one
/// overlay set so the whole signal still reads as a single calm gesture.
///
/// `AuraShape` stays the v1.5.0 single-silhouette vocabulary; `AuraSurface` adds
/// the window-locked halo so configs and hosts can speak in one language.
public enum AuraSurface: String, Codable, Equatable, Hashable, CaseIterable {
    /// Full-perimeter screen-edge wash (the default).
    case bezel
    /// Tight camera-cutout halo on a notched built-in display.
    case notch
    /// Minimalist pointer halo: a compact pool of light on the cursor.
    case pointer
    /// Tight halo locked to the host app's own window.
    case window

    /// Lenient parser for CLI / config values, mirroring `AuraShape.resolve`.
    /// `"cursor"` is accepted here because a surface list has no `--display
    /// cursor` flag to collide with.
    public static func resolve(_ raw: String) -> AuraSurface? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "bezel", "frame", "screen", "full", "edge": return .bezel
        case "notch", "camera": return .notch
        case "pointer", "pool", "cursor": return .pointer
        case "window", "app", "task": return .window
        default: return nil
        }
    }

    /// Parses a comma-separated surface list (`"bezel, pointer"`), de-duplicated
    /// with first-seen order preserved. Nil when empty or when any token is
    /// unknown, so one typo never silently paints a different aura.
    public static func parseList(_ csv: String) -> [AuraSurface]? {
        let tokens = csv
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        var parsed: [AuraSurface] = []
        for token in tokens {
            guard let surface = resolve(token) else { return nil }
            parsed.append(surface)
        }
        return deduped(parsed)
    }

    /// Stable, duplicate-free copy of `surfaces` (first occurrence wins).
    public static func deduped(_ surfaces: [AuraSurface]) -> [AuraSurface] {
        var seen: Set<AuraSurface> = []
        return surfaces.filter { seen.insert($0).inserted }
    }

    /// The v1.5.0 shape this surface paints with. Every `AuraShape` has an exact
    /// surface; `window` is only reachable through a surface list or a
    /// `.window` display target.
    public init(shape: AuraShape) {
        switch shape {
        case .bezel: self = .bezel
        case .notch: self = .notch
        case .pointer: self = .pointer
        }
    }

    /// The surface set for one cue.
    ///
    /// An explicit, non-empty list wins (deduplicated, order preserved).
    /// Otherwise the v1.5.0 `display`/`shape` pair resolves to exactly the one
    /// silhouette it always painted: `.window` paints the window halo, every
    /// other display paints `shape`.
    public static func resolved(
        _ surfaces: [AuraSurface]?,
        display: DisplayTarget,
        shape: AuraShape
    ) -> [AuraSurface] {
        if let surfaces, !surfaces.isEmpty { return deduped(surfaces) }
        if display == .window { return [.window] }
        return [AuraSurface(shape: shape)]
    }

    /// What a set can actually paint on a screen with or without a camera
    /// housing: `.notch` degrades to `.bezel` where there is no housing, but
    /// only when `.bezel` is not already in the set. Two bezels on one screen
    /// would double every specular and blow the perimeter out.
    public static func planned(_ requested: [AuraSurface], hasNotch: Bool) -> [AuraSurface] {
        var plan: [AuraSurface] = []
        var paintsBezel = false
        for surface in deduped(requested) {
            // `.bezel` and a housing-free `.notch` both want the one perimeter
            // wash, so whichever arrives first claims it and the other is dropped.
            if surface == .bezel || (surface == .notch && !hasNotch) {
                guard !paintsBezel else { continue }
                plan.append(.bezel)
                paintsBezel = true
                continue
            }
            plan.append(surface)
        }
        return plan
    }
}

// MARK: - Notch geometry

/// Camera-housing cutout of a MacBook display, expressed in drawable pixels.
///
/// All values are relative to the *display center*, with Y-up meaning the top
/// bezel is `+heightPx * 0.5` (matching the Metal shader's clip-space convention).
public struct NotchGeometry: Equatable {
    public static let none = NotchGeometry(
        centerOffsetXPx: 0,
        widthPx: 0,
        heightPx: 0,
        cornerRadiusPx: 0
    )

    /// Horizontal offset of the notch center relative to the screen center, in
    /// drawable pixels (0 when the notch is horizontally centred).
    public var centerOffsetXPx: Float
    /// Total notch width in drawable pixels (0 when absent).
    public var widthPx: Float
    /// Notch vertical drop from the top bezel, in drawable pixels (0 when absent).
    public var heightPx: Float
    /// Bottom corner radius of the notch, in drawable pixels (0 when absent).
    public var cornerRadiusPx: Float

    public init(centerOffsetXPx: Float, widthPx: Float, heightPx: Float, cornerRadiusPx: Float) {
        self.centerOffsetXPx = centerOffsetXPx
        self.widthPx = widthPx
        self.heightPx = heightPx
        self.cornerRadiusPx = cornerRadiusPx
    }

    public var isPresent: Bool { widthPx > 0 && heightPx > 0 }

    public var uniformVector: SIMD4<Float> {
        SIMD4<Float>(centerOffsetXPx, widthPx, heightPx, cornerRadiusPx)
    }
}

// MARK: - Display profile

/// Everything the renderer needs to know about one display's physical shape and
/// optical range. Produced by a pure resolver so it can be unit tested without
/// touching the window server.
public struct DisplayProfile: Equatable {
    /// Maximum linear EDR luminance multiplier applied to specular highlights.
    public static let maxEDRHeadroom: Float = 1.75
    /// Minimum reported maxEDR above 1.0 required to activate the float16 EDR pipeline.
    public static let edrActivationThreshold: CGFloat = 1.01

    public var resolutionPx: CGSize
    public var backingScaleFactor: CGFloat
    public var cornerRadiusPx: Float
    public var notch: NotchGeometry
    /// 1.0 on SDR displays; in (1.0, maxEDRHeadroom] on EDR-capable displays.
    public var edrHeadroom: Float
    public var maxFramesPerSecond: Int

    public init(
        resolutionPx: CGSize,
        backingScaleFactor: CGFloat,
        cornerRadiusPx: Float,
        notch: NotchGeometry,
        edrHeadroom: Float,
        maxFramesPerSecond: Int
    ) {
        self.resolutionPx = resolutionPx
        self.backingScaleFactor = backingScaleFactor
        self.cornerRadiusPx = cornerRadiusPx
        self.notch = notch
        self.edrHeadroom = edrHeadroom
        self.maxFramesPerSecond = maxFramesPerSecond
    }

    public var usesEDR: Bool { edrHeadroom > 1.0 }

    /// Shortest drawable dimension, used for every relative-radius term.
    public var minDimensionPx: Float {
        Float(min(resolutionPx.width, resolutionPx.height))
    }

    /// Pure deterministic resolver (no AppKit, no display side effects).
    ///
    /// - Parameters:
    ///   - frame: the screen frame in global AppKit coordinates (origin may be negative).
    ///   - safeAreaTop: `NSScreen.safeAreaInsets.top` in points.
    ///   - auxiliaryTopLeft / auxiliaryTopRight: `NSScreen.auxiliaryTopLeftArea` /
    ///     `auxiliaryTopRightArea` in global AppKit screen coordinates (matching `frame`).
    public static func resolve(
        frame: CGRect,
        backingScaleFactor: CGFloat,
        safeAreaTop: CGFloat,
        auxiliaryTopLeft: CGRect?,
        auxiliaryTopRight: CGRect?,
        isBuiltin: Bool,
        maxEDR: CGFloat,
        maxFramesPerSecond: Int,
        forceSDR: Bool = false,
        lowPowerMode: Bool = false
    ) -> DisplayProfile {
        let scale: CGFloat = max(1.0, backingScaleFactor.isFinite ? backingScaleFactor : 1.0)
        let widthPx: CGFloat = max(1.0, frame.width * scale)
        let heightPx: CGFloat = max(1.0, frame.height * scale)
        let minDim = Float(min(widthPx, heightPx))

        let notch = resolveNotch(
            frame: frame,
            scale: scale,
            safeAreaTop: safeAreaTop,
            auxiliaryTopLeft: auxiliaryTopLeft,
            auxiliaryTopRight: auxiliaryTopRight
        )

        let cornerRadiusPx: Float
        if notch.isPresent {
            // Rounded MacBook Pro / Air display glass.
            cornerRadiusPx = min(minDim * 0.024, Float(22.0 * scale))
        } else if isBuiltin {
            // Older square-cornered built-in panel.
            cornerRadiusPx = min(minDim * 0.012, Float(10.0 * scale))
        } else {
            // External monitor with a square bezel.
            cornerRadiusPx = min(minDim * 0.010, Float(10.0 * scale))
        }

        let edrHeadroom: Float
        if forceSDR || lowPowerMode || !maxEDR.isFinite || maxEDR <= edrActivationThreshold {
            edrHeadroom = 1.0
        } else {
            edrHeadroom = min(Float(maxEDR), maxEDRHeadroom)
        }

        let clampedFPS: Int
        if maxFramesPerSecond <= 0 {
            clampedFPS = 60
        } else {
            clampedFPS = max(30, min(maxFramesPerSecond, 240))
        }

        return DisplayProfile(
            resolutionPx: CGSize(width: widthPx, height: heightPx),
            backingScaleFactor: scale,
            cornerRadiusPx: cornerRadiusPx,
            notch: notch,
            edrHeadroom: edrHeadroom,
            maxFramesPerSecond: lowPowerMode ? min(clampedFPS, 60) : clampedFPS
        )
    }

    /// Extracts the camera housing from the two unobstructed top strips.
    /// Rejects degenerate or corrupt rectangles rather than drawing a bogus notch.
    private static func resolveNotch(
        frame: CGRect,
        scale: CGFloat,
        safeAreaTop: CGFloat,
        auxiliaryTopLeft: CGRect?,
        auxiliaryTopRight: CGRect?
    ) -> NotchGeometry {
        guard safeAreaTop.isFinite, safeAreaTop > 4,
              let left = auxiliaryTopLeft,
              let right = auxiliaryTopRight,
              frame.width > 1, frame.height > 1 else {
            return .none
        }

        // `left` is the top-left *unobstructed* strip: its right edge ends where
        // the housing begins. `right` is the top-right strip: its left edge is
        // where the housing ends.
        let notchWidthPt = right.minX - left.maxX
        // "Scale to fit below built-in camera" letterboxes the desktop and can
        // over-report `safeAreaTop`. The auxiliary strips are the ground truth
        // for the housing drop, so never let the safe area exceed them.
        let auxHeight = min(left.height, right.height)
        let notchHeightPt = (auxHeight.isFinite && auxHeight > 4) ? min(safeAreaTop, auxHeight) : safeAreaTop
        let notchCenterXLocalPt = ((left.maxX + right.minX) * 0.5) - frame.minX

        guard notchWidthPt.isFinite, notchHeightPt.isFinite, notchCenterXLocalPt.isFinite else {
            return .none
        }
        guard notchWidthPt > 4, notchWidthPt < frame.width * 0.5 else { return .none }
        guard notchHeightPt > 4, notchHeightPt < frame.height * 0.2 else { return .none }
        guard notchCenterXLocalPt > 0, notchCenterXLocalPt < frame.width else { return .none }

        let widthPx = Float(notchWidthPt * scale)
        let heightPx = Float(notchHeightPt * scale)
        let centerOffsetXPx = Float((notchCenterXLocalPt - frame.width * 0.5) * scale)
        let cornerRadiusPx = min(
            Float(10.0 * scale),
            min(widthPx * 0.25, heightPx * 0.45)
        )

        return NotchGeometry(
            centerOffsetXPx: centerOffsetXPx,
            widthPx: widthPx,
            heightPx: heightPx,
            cornerRadiusPx: cornerRadiusPx
        )
    }

    /// Live `NSScreen` adapter. Honours `AGENT_LUME_FORCE_SDR=1` for QA.
    public static func from(
        screen: NSScreen,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DisplayProfile {
        let scale = max(1.0, screen.backingScaleFactor)

        var isBuiltin = false
        if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            isBuiltin = CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
        }

        let forceSDR = environment["AGENT_LUME_FORCE_SDR"] == "1"

        return resolve(
            frame: screen.frame,
            backingScaleFactor: scale,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea,
            isBuiltin: isBuiltin,
            maxEDR: screen.maximumPotentialExtendedDynamicRangeColorComponentValue,
            maxFramesPerSecond: screen.maximumFramesPerSecond,
            forceSDR: forceSDR,
            lowPowerMode: OverlayEtiquette.liveLowPowerMode(environment: environment)
        )
    }

    // MARK: - Schematic helpers

    /// True when any attached display has a camera housing. Lets a host draw the
    /// notch on its own schematic instead of assuming a MacBook silhouette.
    /// Reads `NSScreen`, so call it on the main thread.
    public static var hasNotchedDisplay: Bool {
        NSScreen.screens.contains { DisplayProfile.from(screen: $0).notch.isPresent }
    }

    /// Width-over-height of the primary display (the menu-bar screen): ~1.54 on a
    /// 14-inch MacBook Pro, 1.78 on a 16:9 external. Falls back to the classic
    /// 16:10 MacBook ratio when no display can be read.
    /// Reads `NSScreen`, so call it on the main thread.
    public static var primaryDisplayAspectRatio: CGFloat {
        let primary = NSScreen.screens.first ?? NSScreen.main
        guard let primary, primary.frame.width > 1, primary.frame.height > 1 else {
            return 16.0 / 10.0
        }
        return primary.frame.width / primary.frame.height
    }
}

// MARK: - Screen topology fingerprint

/// Structural display geometry used to decide whether `didChangeScreenParametersNotification`
/// actually represents a display hot-plug, resolution change, scale change, or
/// notch change — versus a spurious macOS notification from EDR ramping, menu
/// bar / status-bar window ordering, or virtual-display telemetry.
public struct ScreenTopologyFingerprint: Equatable {
    public struct DisplayEntry: Equatable {
        public var displayID: UInt32
        public var frame: CGRect
        public var backingScaleFactor: CGFloat
        public var safeAreaTop: CGFloat
        public var auxiliaryTopLeft: CGRect?
        public var auxiliaryTopRight: CGRect?

        public init(
            displayID: UInt32,
            frame: CGRect,
            backingScaleFactor: CGFloat,
            safeAreaTop: CGFloat,
            auxiliaryTopLeft: CGRect?,
            auxiliaryTopRight: CGRect?
        ) {
            self.displayID = displayID
            self.frame = frame
            self.backingScaleFactor = backingScaleFactor
            self.safeAreaTop = safeAreaTop
            self.auxiliaryTopLeft = auxiliaryTopLeft
            self.auxiliaryTopRight = auxiliaryTopRight
        }
    }

    public var displays: [DisplayEntry]

    public init(displays: [DisplayEntry]) {
        self.displays = displays
    }

    /// Captures the live structural topology on the main thread.
    public static func current(screens: [NSScreen] = NSScreen.screens) -> ScreenTopologyFingerprint {
        ScreenTopologyFingerprint(
            displays: screens.map { screen in
                let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
                return DisplayEntry(
                    displayID: displayID,
                    frame: screen.frame,
                    backingScaleFactor: screen.backingScaleFactor,
                    safeAreaTop: screen.safeAreaInsets.top,
                    auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
                    auxiliaryTopRight: screen.auxiliaryTopRightArea
                )
            }
        )
    }
}

extension DisplayProfile {

    // MARK: - Optics

    /// Exact IEC 61966-2-1 sRGB-to-linear transfer (mirrors the shader's `srgbToLinear`).
    public static func srgbToLinear(_ c: Float) -> Float {
        guard c.isFinite else { return 0 }
        if c <= 0.04045 {
            return c / 12.92
        }
        return pow((c + 0.055) / 1.055, 2.4)
    }

    // MARK: - CPU reference SDF

    /// Signed distance to a rounded box centred at the origin (negative inside).
    /// Mirrors the shader's `sdRoundedBox` term for term — no radius clamping, so
    /// the reference stays exact for hand-built profiles too.
    static func sdRoundedBox(_ p: SIMD2<Float>, _ halfSize: SIMD2<Float>, _ radius: Float) -> Float {
        let r = radius
        let q = SIMD2<Float>(abs(p.x), abs(p.y)) - halfSize + SIMD2<Float>(repeating: r)
        let outside = SIMD2<Float>(max(q.x, 0), max(q.y, 0))
        return min(max(q.x, q.y), 0) + simd_length(outside) - r
    }

    /// Polynomial smooth maximum, identical to the shader's `smax`.
    static func smax(_ a: Float, _ b: Float, _ k: Float) -> Float {
        let h = max(k - abs(a - b), 0) / max(k, 1e-4)
        return max(a, b) + h * h * k * 0.25
    }

    /// Exact CPU reference of the shader's screen + notch signed distance field.
    ///
    /// Coordinate convention: `p` is centred at (0, 0) with Y-up, so
    /// `+resolutionPx.height * 0.5` is the TOP bezel (where the notch lives).
    /// Negative inside the visible screen, 0 on the bezel/notch contour,
    /// positive outside the glass or inside the camera housing cutout.
    public func signedDistance(atCenteredPoint p: SIMD2<Float>) -> Float {
        let halfRes = SIMD2<Float>(
            Float(resolutionPx.width) * 0.5,
            Float(resolutionPx.height) * 0.5
        )
        let minDim = Float(min(resolutionPx.width, resolutionPx.height))
        let cornerR: Float = cornerRadiusPx > 0 ? cornerRadiusPx : (minDim * 0.032)

        let dOuter = DisplayProfile.sdRoundedBox(p, halfRes, cornerR)
        guard notch.isPresent else { return dOuter }

        let notchCenter = SIMD2<Float>(notch.centerOffsetXPx, halfRes.y)
        let notchHalfSize = SIMD2<Float>(notch.widthPx * 0.5, notch.heightPx)
        let dNotch = DisplayProfile.sdRoundedBox(p - notchCenter, notchHalfSize, notch.cornerRadiusPx)
        let shoulderK = max(notch.cornerRadiusPx * 0.85, 1.0)
        return DisplayProfile.smax(dOuter, -dNotch, shoulderK)
    }
}

// MARK: - Notch surface layout

/// A tight overlay window pinned to the camera housing, plus the local display
/// profile the Metal shader needs for that window. Pure and deterministic: no
/// AppKit, no window server, so it unit-tests exactly as it ships.
public struct NotchSurfaceLayout: Equatable {
    public static let defaultPaddingPt: CGFloat = 60.0

    /// Global AppKit frame of the overlay window (pinned flush to the top edge).
    public var frame: CGRect
    /// Local drawable profile for the tight window.
    public var profile: DisplayProfile

    public init(frame: CGRect, profile: DisplayProfile) {
        self.frame = frame
        self.profile = profile
    }

    /// Resolves the smallest window that frames the housing with `paddingPt` of
    /// breathing room on the left, right and bottom (never the top: it stays
    /// flush to the display edge). Nil when the display has no notch or is
    /// degenerate, which is the graceful-fallback trigger for `--shape notch`.
    public static func resolve(
        screenFrame: CGRect,
        profile: DisplayProfile,
        paddingPt: CGFloat = defaultPaddingPt
    ) -> NotchSurfaceLayout? {
        guard profile.notch.isPresent,
              screenFrame.width > 1, screenFrame.height > 1 else { return nil }

        let scale = max(1.0, profile.backingScaleFactor)
        let padding = max(paddingPt, 0)
        let notchWidthPt = CGFloat(profile.notch.widthPx) / scale
        let notchHeightPt = CGFloat(profile.notch.heightPx) / scale
        let notchCenterXScreenPt = screenFrame.midX + CGFloat(profile.notch.centerOffsetXPx) / scale

        let minX = max(screenFrame.minX, notchCenterXScreenPt - notchWidthPt * 0.5 - padding)
        let maxX = min(screenFrame.maxX, notchCenterXScreenPt + notchWidthPt * 0.5 + padding)
        let height = min(screenFrame.height, notchHeightPt + padding)
        let width = maxX - minX

        guard width > notchWidthPt, height > notchHeightPt else { return nil }

        // Clamp near a screen edge, then pin flush to the top bezel.
        let windowFrame = CGRect(x: minX, y: screenFrame.maxY - height, width: width, height: height)
        // Recompute against the *clamped* window so an edge-hugging notch keeps
        // an exact local offset instead of drifting by the clamping amount.
        let localCenterOffsetXPx = Float((notchCenterXScreenPt - windowFrame.midX) * scale)
        let localProfile = DisplayProfile(
            resolutionPx: CGSize(width: windowFrame.width * scale, height: windowFrame.height * scale),
            backingScaleFactor: scale,
            cornerRadiusPx: profile.notch.cornerRadiusPx,
            notch: NotchGeometry(
                centerOffsetXPx: localCenterOffsetXPx,
                widthPx: profile.notch.widthPx,
                heightPx: profile.notch.heightPx,
                cornerRadiusPx: profile.notch.cornerRadiusPx
            ),
            edrHeadroom: profile.edrHeadroom,
            maxFramesPerSecond: profile.maxFramesPerSecond
        )
        return NotchSurfaceLayout(frame: windowFrame, profile: localProfile)
    }
}

// MARK: - Pointer surface layout

/// A compact overlay window centred on the cursor, plus the local display
/// profile and the shader uniforms the pointer halo needs. Pure and
/// deterministic: no AppKit, no window server, so it unit-tests exactly as it
/// ships.
///
/// Every pointer cue moves fluidly with the cursor inside a 240×240 pt roaming
/// window that lazily re-centres only as the cursor approaches an edge.
public struct PointerSurfaceLayout: Equatable {
    public static let transientWindowSizePt: CGFloat = 240.0
    public static let holdWindowSizePt: CGFloat = 240.0
    public static let ringRadiusPt: Float = 22.0
    public static let maxTrailPt: CGFloat = 40.0
    public static let trailResponsiveness: Double = 13.0

    /// Global AppKit frame of the overlay window, clamped inside the screen.
    public var frame: CGRect
    /// Local drawable profile for the tight window.
    public var profile: DisplayProfile
    /// `x/y` = live pointer offset in px (Y-up), `z/w` = trailing fluid offset
    /// in px (Y-up). Written straight into `notchRect`.
    public var shaderVector: SIMD4<Float>

    public init(frame: CGRect, profile: DisplayProfile, shaderVector: SIMD4<Float>) {
        self.frame = frame
        self.profile = profile
        self.shaderVector = shaderVector
    }

    /// Resolves the window for a pointer point on `screenFrame`. Nil only for a
    /// degenerate screen or a non-finite pointer, which is the graceful
    /// fallback trigger to the full bezel.
    public static func resolve(
        pointerPoint: CGPoint,
        screenFrame: CGRect,
        profile: DisplayProfile,
        hold: Bool = false
    ) -> PointerSurfaceLayout? {
        guard screenFrame.width > 1, screenFrame.height > 1,
              pointerPoint.x.isFinite, pointerPoint.y.isFinite else { return nil }

        let scale = max(1.0, profile.backingScaleFactor)
        let side = hold ? holdWindowSizePt : transientWindowSizePt
        let width = min(side, screenFrame.width)
        let height = min(side, screenFrame.height)

        // Clamp strictly inside the screen so the backing store never straddles
        // two displays (and a multi-monitor layout never shows a half-black window).
        let rawX = pointerPoint.x - width * 0.5
        let rawY = pointerPoint.y - height * 0.5
        let x = min(max(rawX, screenFrame.minX), screenFrame.maxX - width)
        let y = min(max(rawY, screenFrame.minY), screenFrame.maxY - height)
        let frame = CGRect(x: x, y: y, width: width, height: height)

        let vector = shaderVector(pointerPoint: pointerPoint, windowFrame: frame, scale: scale)
        let localProfile = DisplayProfile(
            resolutionPx: CGSize(width: width * scale, height: height * scale),
            backingScaleFactor: scale,
            cornerRadiusPx: 0,
            notch: .none,
            edrHeadroom: profile.edrHeadroom,
            maxFramesPerSecond: profile.maxFramesPerSecond
        )
        return PointerSurfaceLayout(frame: frame, profile: localProfile, shaderVector: vector)
    }

    /// Live and trailing pointer offsets from the window centre, in drawable
    /// pixels, Y-up.
    ///
    /// AppKit global Y is up (`maxY` = top), which matches the shader's
    /// `p.y = in.uv.y * res.y - halfRes.y`; no flip is needed.
    public static func shaderVector(
        pointerPoint: CGPoint,
        trailPoint: CGPoint? = nil,
        windowFrame: CGRect,
        scale: CGFloat
    ) -> SIMD4<Float> {
        let s = Float(max(1.0, scale))
        let trail = trailPoint ?? pointerPoint
        let liveX = Float(pointerPoint.x - windowFrame.midX) * s
        let liveY = Float(pointerPoint.y - windowFrame.midY) * s
        let trailX = Float(trail.x - windowFrame.midX) * s
        let trailY = Float(trail.y - windowFrame.midY) * s
        return SIMD4<Float>(liveX, liveY, trailX, trailY)
    }

    /// Critically-damped exponential inertia for the fluid pointer wake.
    /// Clamped to `maxTrailPt` so fast flicks stretch smoothly without escaping
    /// the roaming window's clearance zone.
    public static func stepTrail(
        current: CGPoint,
        target: CGPoint,
        dt: Double,
        maxTrail: CGFloat = maxTrailPt
    ) -> CGPoint {
        guard current.x.isFinite, current.y.isFinite,
              target.x.isFinite, target.y.isFinite else { return target }
        let clampedDt = max(0.0, min(dt, 0.1))
        let factor = CGFloat(1.0 - exp(-clampedDt * trailResponsiveness))
        var next = CGPoint(
            x: current.x + (target.x - current.x) * factor,
            y: current.y + (target.y - current.y) * factor
        )
        let dx = next.x - target.x
        let dy = next.y - target.y
        let dist = hypot(dx, dy)
        if dist > maxTrail, dist > 0.001 {
            let scale = maxTrail / dist
            next = CGPoint(x: target.x + dx * scale, y: target.y + dy * scale)
        }
        return next
    }

    /// Window-local pointer position in points (Y-up), recovered from the shader
    /// vector. The CoreAnimation fallback draws with CoreGraphics, so it needs the
    /// same offset the Metal path consumes instead of assuming the window centre.
    public static func localPointerPoint(
        shaderVector: SIMD4<Float>,
        scale: CGFloat,
        windowSize: CGSize
    ) -> CGPoint {
        let s = Float(max(1.0, scale))
        return CGPoint(
            x: CGFloat(shaderVector.x / s) + windowSize.width * 0.5,
            y: CGFloat(shaderVector.y / s) + windowSize.height * 0.5
        )
    }

    /// Half-point-tolerant screen containment. `CGRect.contains` excludes the max
    /// edges, so a cursor resting on the outermost top/right border would look like
    /// it had left the display — which would rebuild the hold surface every frame.
    public static func screenContains(_ point: CGPoint, screenFrame: CGRect) -> Bool {
        screenFrame.insetBy(dx: -0.5, dy: -0.5).contains(point)
    }
}

// MARK: - Pointer kinematics

/// Pure, frame-rate-independent cursor physics for the v2 fluid-silk ribbon.
///
/// Retained for backward compatibility (its wake/heading/curvature contract is
/// still exercised by the regression suite and by the CoreAnimation fallback
/// geometry); the live Metal pointer trail is now driven by the real-path
/// `PointerPathHistory` below.
///
/// - `trailPoint`  fluid momentum tail: an exponential spring that follows the
///                 live cursor with an 82 ms silk-wake time constant, clamped
///                 to 110 pt so a monitor-to-monitor teleport never flings the
///                 ribbon.
/// - `velocityDir` smoothed unit heading. It is deliberately *held* while the
///                 cursor slows or rests, so stopping never snaps the ribbon's
///                 direction.
/// - `turnWhip`    signed wrist-turn curvature in `-1…1`, computed from the 2D
///                 cross product of consecutive movement directions and
///                 decaying over 140 ms whenever the path straightens or rests.
///
/// No AppKit, no clocks, no globals: deterministic and hermetically tested.
public struct PointerKinematics: Equatable {
    /// Silk-wake time constant: how long the tail takes to catch the cursor.
    public static let wakeTimeConstant: Double = 0.082
    /// Curvature decay time constant when the path straightens or rests.
    public static let whipTimeConstant: Double = 0.14
    /// Heading responsiveness: 35 ms keeps a flick crisp without trembling.
    public static let headingTimeConstant: Double = 0.035
    /// Hard cap on the wake, so a 3000 pt teleport stays graceful.
    public static let maxWakePt: CGFloat = 110.0
    /// Movement below this (points per frame) is hand tremor, not a heading.
    public static let minMovePt: CGFloat = 0.25

    public private(set) var livePoint: CGPoint
    public private(set) var trailPoint: CGPoint
    /// Unit heading of the most recent movement, held through pauses.
    public private(set) var velocityDir: CGVector
    /// Signed turning curvature in `-1…1`. Positive is counter-clockwise in
    /// AppKit's Y-up space (a left turn); negative is a right turn.
    public private(set) var turnWhip: Float

    /// Heading in radians, kept continuous across the ±π wrap.
    private var headingAngle: Double
    /// Direction of the previous movement segment, for the cross product.
    private var lastMoveDir: CGVector
    private var hasMoved: Bool

    public init(point: CGPoint = .zero) {
        let safe = (point.x.isFinite && point.y.isFinite) ? point : .zero
        self.livePoint = safe
        self.trailPoint = safe
        self.velocityDir = CGVector(dx: 1, dy: 0)
        self.turnWhip = 0
        self.headingAngle = 0
        self.lastMoveDir = CGVector(dx: 1, dy: 0)
        self.hasMoved = false
    }

    /// Advances the model to `target` after `dt` seconds. Non-finite samples are
    /// ignored, and `dt` is clamped so a stalled run loop cannot over-integrate.
    public mutating func advance(to target: CGPoint, dt: Double) {
        guard target.x.isFinite, target.y.isFinite else { return }
        let step = max(0.0, min(dt.isFinite ? dt : 0.0, 0.1))

        // 1. Silk wake: exponential spring toward the live cursor, then clamp.
        if trailPoint.x.isFinite, trailPoint.y.isFinite {
            let factor = CGFloat(1.0 - exp(-step / Self.wakeTimeConstant))
            trailPoint.x += (target.x - trailPoint.x) * factor
            trailPoint.y += (target.y - trailPoint.y) * factor
        } else {
            trailPoint = target
        }
        trailPoint = Self.clampWake(trailPoint, toward: target)

        // 2. Heading and curvature from this frame's real movement.
        let dx = target.x - livePoint.x
        let dy = target.y - livePoint.y
        let distance = hypot(dx, dy)
        if step > 0, distance >= Self.minMovePt {
            let direction = CGVector(dx: dx / distance, dy: dy / distance)
            rotateHeading(toward: atan2(direction.dy, direction.dx), direction: direction, dt: step)
            updateWhip(previous: lastMoveDir, current: direction, distance: distance, dt: step)
            lastMoveDir = direction
            hasMoved = true
        } else {
            decayWhip(dt: step)
        }
        livePoint = target
    }

    /// Parks the model on `point` with zero wake and zero curvature. Used while
    /// Reduce Motion is on, where the ribbon must sit perfectly still.
    public mutating func reset(to point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        livePoint = point
        trailPoint = point
        turnWhip = 0
        lastMoveDir = velocityDir
        hasMoved = false
    }

    // MARK: Private integration

    private static func clampWake(_ trail: CGPoint, toward target: CGPoint) -> CGPoint {
        let dx = trail.x - target.x
        let dy = trail.y - target.y
        let distance = hypot(dx, dy)
        guard distance > maxWakePt, distance > 0.001 else { return trail }
        let scale = maxWakePt / distance
        return CGPoint(x: target.x + dx * scale, y: target.y + dy * scale)
    }

    /// Rotates the heading along the shortest arc, so a 180° reversal swings
    /// smoothly through the turn instead of collapsing the unit vector to NaN.
    /// Snapping to `direction` keeps an exactly-straight heading exact.
    private mutating func rotateHeading(toward angle: Double, direction: CGVector, dt: Double) {
        var delta = angle - headingAngle
        delta = atan2(sin(delta), cos(delta))
        if abs(delta) < 1e-4 {
            headingAngle = angle
            velocityDir = direction
            return
        }
        headingAngle += delta * (1.0 - exp(-dt / Self.headingTimeConstant))
        headingAngle = atan2(sin(headingAngle), cos(headingAngle))
        velocityDir = CGVector(dx: cos(headingAngle), dy: sin(headingAngle))
    }

    private mutating func updateWhip(previous: CGVector, current: CGVector, distance: CGFloat, dt: Double) {
        guard hasMoved else {
            turnWhip = 0
            return
        }
        // cross = sin(turn angle); dividing by dt reads it as angular velocity.
        // The distance weight fuses sub-pixel hand tremor out of the signal.
        let cross = Double(previous.dx * current.dy - previous.dy * current.dx)
        let weight = Self.smoothstep(0.25, 2.5, Double(distance))
        let raw = cross / dt * Self.whipTimeConstant * weight
        let target = Float(max(-1.0, min(1.0, raw)))
        let factor = Float(1.0 - exp(-dt / Self.whipTimeConstant))
        turnWhip += (target - turnWhip) * factor
        if abs(turnWhip) < 1e-4 { turnWhip = 0 }
    }

    private mutating func decayWhip(dt: Double) {
        let factor = Float(1.0 - exp(-dt / Self.whipTimeConstant))
        turnWhip -= turnWhip * factor
        if abs(turnWhip) < 1e-4 { turnWhip = 0 }
    }

    /// Hermite ramp with ordered edges, mirroring the shader's `smoothstep`.
    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge0 < edge1 else { return x < edge1 ? 0.0 : 1.0 }
        let t = max(0.0, min((x - edge0) / (edge1 - edge0), 1.0))
        return t * t * (3.0 - 2.0 * t)
    }
}

// MARK: - Pointer path history

/// One recorded position on the real cursor path.
///
/// Global AppKit points (Y-up, the same space `NSEvent.mouseLocation` uses), so
/// a node means the same thing on every display until `buildBuffer` converts it.
public struct PointerPathNode: Equatable {
    /// Recorded cursor position in global AppKit points (Y-up).
    public var point: CGPoint
    /// Seconds since this position was the live cursor tip. Node 0 is always 0.
    public var age: Double
    /// Local speed intensity `0…1` when the node was recorded. Carried to the
    /// GPU as the point's `widthScale`, so a fast sweep thins into a filament.
    public var speed: Float

    public init(point: CGPoint, age: Double = 0, speed: Float = 0) {
        self.point = (point.x.isFinite && point.y.isFinite) ? point : .zero
        self.age = age.isFinite ? max(0, age) : 0
        self.speed = speed.isFinite ? max(0, min(1, speed)) : 0
    }
}

/// Procreate-grade recorder for the real-path liquid-silk trail.
///
/// The struct keeps a fixed-capacity ring of the last 24 REAL cursor positions
/// (index 0 is always the smoothed live tip at `age = 0`) plus the two smoothed
/// scalars the shader needs: `restAmount` and `speedNorm`. Nothing here is
/// window-server dependent, so every rule is hermetically unit tested:
///
/// - **De-jitter:** the incoming cursor is filtered with a `tau = 0.008 s`
///   exponential, so trackpad micro-noise disappears while a fast 120 Hz sweep
///   stays within one frame of the physical cursor.
/// - **Pinned head:** node 0 *is* the smoothed cursor, so the ribbon head can
///   never jump ahead of, or sideways off, the pointer.
/// - **Real sampling:** a new node is recorded behind the head once the head has
///   travelled `minSampleSpacingPt`, and a huge flick is subdivided into evenly
///   spaced intermediate samples so fast sweeps stay facet-free.
/// - **Silk relaxation:** interior nodes are pulled gently toward their
///   neighbours' midpoint (`alpha = min(dt * 4.5, 0.12)`), which melts
///   single-pixel hand tremor without straightening real S-curves.
/// - **Age & prune:** every node past the head ages by `dt` and is dropped past
///   `maxAge`, keeping at least node 0.
/// - **Calm rest:** `restAmount` is exponentially damped (`tau = 0.14 s`) so
///   stopping and starting are butter-smooth with zero twitch.
///
/// Storage is allocated once in `init` and never resized: a frame is pure
/// arithmetic plus fixed-index writes, i.e. zero heap traffic.
public struct PointerPathHistory: Equatable {
    /// Hard capacity of the GPU trail (node 0 is the live tip).
    public static let maxPoints: Int = 24
    /// Trail lifetime. Matches the shader's `maxAge` and the buffer payload.
    public static let maxAge: Double = 0.44
    /// Minimum distance between two recorded nodes.
    public static let minSampleSpacingPt: CGFloat = 4.0
    /// A single-frame jump past this (scaled by the frame time) is a teleport,
    /// not a gesture: the path restarts cleanly at the new point.
    public static let maxSegmentJumpPt: CGFloat = 48.0
    /// De-jitter time constant for the incoming live cursor.
    public static let headTimeConstant: Double = 0.008
    /// `restAmount` damping time constant.
    public static let restTimeConstant: Double = 0.14
    /// `speedNorm` damping time constant.
    public static let speedTimeConstant: Double = 0.09
    /// Speed that reads as "full intensity" for `speedNorm`.
    public static let referenceSpeedPt: CGFloat = 1400.0
    /// Below this the hand counts as still, so the pearl takes over.
    public static let stillSpeedPt: CGFloat = 26.0
    /// Laplacian relaxation rate (per second) and its per-frame ceiling.
    public static let relaxationRate: Double = 4.5
    public static let relaxationCap: Double = 0.12
    /// A per-frame flick longer than this is subdivided into even samples.
    public static let subdivideThresholdPt: CGFloat = 24.0
    /// Padding added to the GPU early-out AABB, in points.
    public static let boundsPaddingPt: Float = 56.0

    private var storage: [PointerPathNode]
    /// Number of active nodes, always `>= 1`.
    public private(set) var count: Int
    /// The de-jittered live cursor tip (node 0).
    public private(set) var smoothedCursor: CGPoint
    /// `0` while moving, `1` when calmly at rest. Smoothly damped, never snapped.
    public private(set) var restAmount: Float
    /// Smoothed speed intensity `0…1`.
    public private(set) var speedNorm: Float
    /// Fast-damped physical speed (pt/s) used for `restAmount`, so discrete
    /// 1-pixel trackpad braking ticks never bounce `targetRest` between 0 and 1.
    private var dampedSpeedPt: CGFloat = 0

    public init(point: CGPoint = .zero) {
        let safe = (point.x.isFinite && point.y.isFinite) ? point : .zero
        storage = Array(repeating: PointerPathNode(point: safe), count: Self.maxPoints)
        count = 1
        smoothedCursor = safe
        restAmount = 1
        speedNorm = 0
        dampedSpeedPt = 0
    }

    // MARK: Reading

    /// The live, de-jittered cursor tip.
    public var head: CGPoint { smoothedCursor }

    /// The oldest recorded node (the dissolving end of the ribbon).
    public var tail: CGPoint { storage[max(0, count - 1)].point }

    /// Active nodes, newest first.
    public var activeNodes: [PointerPathNode] { (0..<count).map { storage[$0] } }

    public func node(at index: Int) -> PointerPathNode? {
        guard index >= 0, index < count else { return nil }
        return storage[index]
    }

    // MARK: Advancing

    /// Parks the recorder on `point` with no history. Used on the first frame
    /// and every frame while Reduce Motion is on, where the pearl must be still.
    public mutating func reset(to point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        storage[0] = PointerPathNode(point: point)
        count = 1
        smoothedCursor = point
        restAmount = 1
        speedNorm = 0
        dampedSpeedPt = 0
    }

    /// Records one display frame of the real cursor motion.
    ///
    /// Non-finite samples are ignored, `dt` is clamped so a stalled run loop
    /// cannot over-integrate, and a single-frame teleport restarts the path.
    public mutating func advance(to cursor: CGPoint, dt: Double) {
        guard cursor.x.isFinite, cursor.y.isFinite else { return }
        let step = dt.isFinite ? max(0.0, min(dt, 0.1)) : 0.0
        let previousHead = storage[0].point
        let rawJump = Self.distance(cursor, previousHead)
        let jumpLimit = Self.maxSegmentJumpPt * CGFloat(max(1.0, step * 120.0))
        guard rawJump <= jumpLimit || step <= 0 else {
            // A monitor crossing or a synthetic warp: no 3000 pt straight ribbon.
            reset(to: cursor)
            return
        }

        smoothHead(toward: cursor, dt: step)
        let moved = Self.distance(smoothedCursor, previousHead)
        let instantSpeed = step > 0 ? moved / CGFloat(step) : 0
        dampIntensity(instantSpeed: instantSpeed, dt: step)
        insertSamples(head: smoothedCursor, previousHead: previousHead, moved: moved)
        ageNodes(by: step)
        relaxInterior(alpha: Float(min(step * Self.relaxationRate, Self.relaxationCap)))
        prune()
        storage[0] = PointerPathNode(point: smoothedCursor, age: 0, speed: speedNorm)
    }

    /// Converts the active path into the fixed GPU payload for one display.
    ///
    /// Every point becomes display-centre-relative, Y-up, in points (the shader
    /// divides its drawable pixels by the backing scale, so points are exact).
    /// `boundsMin`/`boundsMax` are the tight point AABB plus `boundsPaddingPt`,
    /// which is the shader's four-comparison early-out.
    public func buildBuffer(screenFrame: CGRect) -> PointerTrailBuffer {
        var buffer = PointerTrailBuffer()
        let active = max(1, min(count, PointerTrailBuffer.capacity))
        buffer.count = Int32(active)
        buffer.maxAge = Float(Self.maxAge)
        buffer.restAmount = restAmount.isFinite ? max(0, min(1, restAmount)) : 0
        buffer.speedNorm = speedNorm.isFinite ? max(0, min(1, speedNorm)) : 0

        let midX = Float(screenFrame.midX)
        let midY = Float(screenFrame.midY)
        var minimum = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        for index in 0..<active {
            let node = storage[index]
            let x = Float(node.point.x) - midX
            let y = Float(node.point.y) - midY
            let px = x.isFinite ? x : 0
            let py = y.isFinite ? y : 0
            let age = Float(max(0, min(node.age, Self.maxAge)))
            let width = 1.0 + 0.30 * max(0, min(1, node.speed))
            buffer.setPoint(index, SIMD4<Float>(px, py, age, width))
            minimum = SIMD2<Float>(min(minimum.x, px), min(minimum.y, py))
            maximum = SIMD2<Float>(max(maximum.x, px), max(maximum.y, py))
        }
        let pad = SIMD2<Float>(repeating: Self.boundsPaddingPt)
        buffer.boundsMin = minimum - pad
        buffer.boundsMax = maximum + pad
        return buffer
    }

    // MARK: Private integration

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    /// Ultra-tight exponential de-jitter. A 120 Hz frame keeps 65% of the new
    /// sample, which lands a 1000 pt/s sweep ~8 pt (one frame) behind the hand.
    private mutating func smoothHead(toward cursor: CGPoint, dt: Double) {
        let factor = dt > 0 ? CGFloat(1.0 - exp(-dt / Self.headTimeConstant)) : 0
        smoothedCursor = CGPoint(
            x: smoothedCursor.x + (cursor.x - smoothedCursor.x) * factor,
            y: smoothedCursor.y + (cursor.y - smoothedCursor.y) * factor
        )
        if !smoothedCursor.x.isFinite || !smoothedCursor.y.isFinite {
            smoothedCursor = cursor
        }
    }

    /// Damps `restAmount` and `speedNorm` with their own time constants.
    ///
    /// `targetRest` is driven by a continuous ramp on a fast-damped speed
    /// (`tau = 32 ms`) rather than a hard binary cliff on raw `instantSpeed`, so
    /// discrete 1-pixel trackpad ticks while decelerating never cause `restAmount`
    /// to stutter back and forth.
    private mutating func dampIntensity(instantSpeed: CGFloat, dt: Double) {
        let speedFactor = Float(dt > 0 ? 1.0 - exp(-dt / Self.speedTimeConstant) : 0)
        let targetSpeed = Float(max(0, min(1, instantSpeed / Self.referenceSpeedPt)))
        speedNorm += (targetSpeed - speedNorm) * speedFactor

        // Asymmetric speed filter: drops quickly when the hand brakes so rest
        // begins promptly, rises slightly slower so a stray 1-pixel trackpad
        // micro-tick while parked never bounces `restAmount` downward.
        let speedTau = instantSpeed < dampedSpeedPt ? 0.018 : 0.045
        let fastAlpha = dt > 0 ? CGFloat(1.0 - exp(-dt / speedTau)) : 0
        dampedSpeedPt += (instantSpeed - dampedSpeedPt) * fastAlpha
        if !dampedSpeedPt.isFinite { dampedSpeedPt = instantSpeed }

        let low = Self.stillSpeedPt * 0.65   // ~17 pt/s -> fully resting
        let high = Self.stillSpeedPt * 3.0   // ~78 pt/s -> fully moving
        let t = max(0, min(1, (dampedSpeedPt - low) / max(high - low, 1)))
        let smoothT = t * t * (3 - 2 * t)
        let targetRest = Float(1.0 - smoothT)

        let restFactor = Float(dt > 0 ? 1.0 - exp(-dt / Self.restTimeConstant) : 0)
        restAmount += (targetRest - restAmount) * restFactor
        if !speedNorm.isFinite { speedNorm = targetSpeed }
        if !restAmount.isFinite { restAmount = targetRest }
    }

    /// Records the previous head behind the current one once the head has
    /// travelled `minSampleSpacingPt` from the newest sample, subdividing a
    /// large per-frame flick into evenly spaced intermediate samples.
    private mutating func insertSamples(head: CGPoint, previousHead: CGPoint, moved: CGFloat) {
        guard moved > 0.01 else { return }
        let isSpaced = count < 2 || Self.distance(head, storage[1].point) >= Self.minSampleSpacingPt
        guard isSpaced else { return }

        let segments = Self.subdivisionCount(for: moved)
        shiftRight(by: segments)
        let dx = head.x - previousHead.x
        let dy = head.y - previousHead.y
        for index in 1...segments {
            let fraction = CGFloat(index) / CGFloat(segments)
            storage[index] = PointerPathNode(
                point: CGPoint(x: head.x - dx * fraction, y: head.y - dy * fraction),
                age: 0,
                speed: speedNorm
            )
        }
    }

    /// 1 sample for a normal frame, 2…4 for a flick longer than 24 pt.
    private static func subdivisionCount(for moved: CGFloat) -> Int {
        guard moved > subdivideThresholdPt else { return 1 }
        let needed = Int((moved / subdivideThresholdPt).rounded(.up))
        return max(2, min(4, needed))
    }

    /// Drops the oldest nodes to make room, keeping index 0 (the live head).
    private mutating func shiftRight(by slots: Int) {
        guard slots > 0 else { return }
        let newCount = min(count + slots, Self.maxPoints)
        var index = newCount - 1
        while index >= slots {
            storage[index] = storage[index - slots]
            index -= 1
        }
        count = newCount
    }

    private mutating func ageNodes(by step: Double) {
        var index = 1
        while index < count {
            storage[index].age += step
            index += 1
        }
        if !storage[0].age.isFinite { storage[0].age = 0 }
    }

    /// Gentle Laplacian silk relaxation over the interior nodes.
    private mutating func relaxInterior(alpha: Float) {
        guard count > 2, alpha > 0 else { return }
        let amount = CGFloat(alpha)
        var index = 1
        while index < count - 1 {
            let before = storage[index - 1].point
            let after = storage[index + 1].point
            let target = CGPoint(x: (before.x + after.x) * 0.5, y: (before.y + after.y) * 0.5)
            let point = storage[index].point
            storage[index].point = CGPoint(
                x: point.x + (target.x - point.x) * amount,
                y: point.y + (target.y - point.y) * amount
            )
            index += 1
        }
    }

    /// Drops every node past `maxAge`, always keeping node 0.
    private mutating func prune() {
        var kept = count
        while kept > 1, storage[kept - 1].age > Self.maxAge {
            kept -= 1
        }
        count = kept
    }
}

// MARK: - Notch contour geometry

/// Window-local AppKit-point geometry of the camera cutout, used by the
/// CoreAnimation fallback. Pure CoreGraphics: no window, no AppKit view, so the
/// corner math is unit-tested exactly as it draws.
public struct NotchContour {
    /// Open-top outline: down the left side, round the bottom-left corner,
    /// across the chin, round the bottom-right corner, back up the right side.
    public let outline: CGPath
    /// The black housing rectangle the halo must never paint over.
    public let housing: CGRect
}

extension NotchSurfaceLayout {
    /// Resolves the cutout outline and housing box for a tight window of `bounds`
    /// (origin zero, Y-up). Nil when the profile has no notch or `bounds` is degenerate.
    public static func contour(bounds: CGRect, profile: DisplayProfile) -> NotchContour? {
        guard profile.notch.isPresent, bounds.width > 1, bounds.height > 1 else { return nil }

        let scale = max(1.0, profile.backingScaleFactor)
        let notchWidthPt = CGFloat(profile.notch.widthPx) / scale
        let notchHeightPt = CGFloat(profile.notch.heightPx) / scale
        let centerX = bounds.width * 0.5 + CGFloat(profile.notch.centerOffsetXPx) / scale
        let leftX = centerX - notchWidthPt * 0.5
        let rightX = centerX + notchWidthPt * 0.5
        let topY = bounds.height
        let bottomY = topY - notchHeightPt
        let radius = min(
            CGFloat(profile.notch.cornerRadiusPx) / scale,
            min(notchWidthPt * 0.5, notchHeightPt)
        )

        let path = CGMutablePath()
        path.move(to: CGPoint(x: leftX, y: topY))
        path.addLine(to: CGPoint(x: leftX, y: bottomY + radius))
        path.addQuadCurve(
            to: CGPoint(x: leftX + radius, y: bottomY),
            control: CGPoint(x: leftX, y: bottomY)
        )
        path.addLine(to: CGPoint(x: rightX - radius, y: bottomY))
        path.addQuadCurve(
            to: CGPoint(x: rightX, y: bottomY + radius),
            control: CGPoint(x: rightX, y: bottomY)
        )
        path.addLine(to: CGPoint(x: rightX, y: topY))

        return NotchContour(
            outline: path,
            housing: CGRect(x: leftX, y: bottomY, width: notchWidthPt, height: notchHeightPt)
        )
    }
}

// MARK: - Overlay etiquette

/// macOS citizenship defaults: stay out of screen shares and honour Reduce Motion.
public enum OverlayEtiquette {
    /// `.none` by default (invisible in Zoom/Meet/recordings); `.readOnly` when
    /// `AGENT_LUME_SHARE_VISIBLE == "1"`.
    public static func windowSharingType(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> NSWindow.SharingType {
        environment["AGENT_LUME_SHARE_VISIBLE"] == "1" ? .readOnly : .none
    }

    /// Pure Reduce Motion resolver. `AGENT_LUME_REDUCE_MOTION=1` forces true,
    /// `"0"` forces false, otherwise the system value wins.
    public static func shouldReduceMotion(
        systemReduceMotion: Bool,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        switch environment["AGENT_LUME_REDUCE_MOTION"] {
        case "1": return true
        case "0": return false
        default: return systemReduceMotion
        }
    }

    /// Live AppKit adapter reading `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`.
    public static func liveReduceMotion(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        shouldReduceMotion(
            systemReduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            environment: environment
        )
    }

    /// Pure Low Power Mode resolver. `AGENT_LUME_LOW_POWER=1` forces true,
    /// `"0"` forces false, otherwise the system value wins.
    public static func isLowPowerMode(
        systemLowPower: Bool,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        switch environment["AGENT_LUME_LOW_POWER"] {
        case "1": return true
        case "0": return false
        default: return systemLowPower
        }
    }

    /// Live adapter reading `ProcessInfo.processInfo.isLowPowerModeEnabled`.
    public static func liveLowPowerMode(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        isLowPowerMode(
            systemLowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            environment: environment
        )
    }

    // MARK: - Appearance

    /// Pure Light/Dark resolver. `AGENT_LUME_APPEARANCE=light|aqua|dark` wins;
    /// otherwise the injected `live` probe answers, which keeps the decision
    /// hermetic in tests (no `NSApplication` needed).
    public static func isLightMode(environment: [String: String], live: () -> Bool) -> Bool {
        switch environment["AGENT_LUME_APPEARANCE"]?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "light", "aqua": return true
        case "dark": return false
        default: return live()
        }
    }

    /// Live adapter. Uses the running app's effective appearance when there is
    /// one, and the global `AppleInterfaceStyle` default in a bare process.
    public static func liveLightMode(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        isLightMode(environment: environment) {
            if let app = NSApp {
                return app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua
            }
            return UserDefaults.standard.string(forKey: "AppleInterfaceStyle")?.lowercased() != "dark"
        }
    }

    // MARK: - Presentation & cinema

    /// Apps that own the whole screen when they are presenting or playing back.
    public static let presentationBundleIDs: Set<String> = [
        "com.apple.iWork.Keynote",
        "com.microsoft.Powerpoint",
        "com.apple.QuickTimePlayerX",
        "org.videolan.vlc",
        "com.colliderli.iina",
        "com.apple.TV",
    ]

    /// Pure presentation resolver. `AGENT_LUME_PRESENTATION=1|0` wins, otherwise
    /// the injected live probe answers.
    public static func isPresentationActive(environment: [String: String], live: () -> Bool) -> Bool {
        switch environment["AGENT_LUME_PRESENTATION"]?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return live()
        }
    }

    /// True when `frame` covers at least `coverage` of one of `screens`.
    ///
    /// Keynote open in a small editing window must never suppress a glow, so the
    /// test is "this window covers a whole display", not "a presenting app runs".
    public static func frameCoversWholeScreen(
        _ frame: CGRect,
        screens: [CGRect],
        coverage: CGFloat = 0.95
    ) -> Bool {
        guard frame.width > 1, frame.height > 1 else { return false }
        let threshold = min(max(coverage, 0.0), 1.0)
        return screens.contains { screen in
            guard screen.width > 1, screen.height > 1 else { return false }
            let intersection = screen.intersection(frame)
            guard !intersection.isNull, !intersection.isEmpty else { return false }
            let covered = intersection.width * intersection.height
            return covered >= screen.width * screen.height * threshold
        }
    }

    /// Live probe: only a presentation app's own full-display window counts.
    public static func livePresentationActive(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        isPresentationActive(environment: environment) {
            guard let app = NSWorkspace.shared.frontmostApplication,
                  let bundle = app.bundleIdentifier,
                  presentationBundleIDs.contains(bundle) else { return false }
            let screens = NSScreen.screens.map { $0.frame }
            return ownsFullScreenWindow(pid: app.processIdentifier, screens: screens)
        }
    }

    /// True when `pid` owns an on-screen, opaque layer-0 window that covers a
    /// whole display. Split out so the coverage rule is testable without AppKit.
    ///
    /// `screens` are AppKit frames; window bounds come back from CoreGraphics in
    /// top-left space, so both are compared in that space.
    static func ownsFullScreenWindow(pid: pid_t, screens: [CGRect]) -> Bool {
        guard let primary = screens.first, primary.height > 1 else { return false }
        let screensCG = screens.map { WindowLocator.appKitRectToCG($0, primaryScreenHeight: primary.height) }
        let windows = WindowLocator.liveWindowCandidates().filter {
            $0.pid == pid && $0.layer >= 0 && $0.alpha > 0.05
        }
        return windows.contains { frameCoversWholeScreen($0.boundsCG, screens: screensCG) }
    }
}
