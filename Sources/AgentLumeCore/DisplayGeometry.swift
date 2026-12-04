import Foundation
import AppKit
import CoreGraphics
import simd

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
            $0.pid == pid && $0.layer == 0 && $0.alpha > 0.05
        }
        return windows.contains { frameCoversWholeScreen($0.boundsCG, screens: screensCG) }
    }
}
