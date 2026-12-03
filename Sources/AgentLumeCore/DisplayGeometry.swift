import Foundation
import AppKit
import CoreGraphics
import simd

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
        let notchHeightPt = safeAreaTop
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
}
