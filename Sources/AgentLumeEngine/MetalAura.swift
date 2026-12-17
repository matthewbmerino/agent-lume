import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import Metal
import simd

// MARK: - Uniform layout

/// Byte layout shared by the Swift writer, the MSL `Uniforms` struct and
/// `Tools/DemoFrames/main.swift`. The three must stay in lockstep.
public enum MetalAuraLayout {
    /// 192 bytes: a 64-byte prologue followed by eight `float4` palette slots.
    public static let uniformsStride: Int = MemoryLayout<CausticUniforms>.stride

    /// 416 bytes: the fixed 24-point real-path trail bound at `[[buffer(1)]]`.
    /// Mirrored exactly by the MSL `PointerTrail` struct and by
    /// `Tools/DemoFrames/main.swift`.
    public static let pointerTrailStride: Int = MemoryLayout<PointerTrailBuffer>.stride

    /// Byte offset of the trail's first `float4` point (32).
    public static let pointerTrailPointsOffset: Int =
        MemoryLayout<PointerTrailBuffer>.offset(of: \PointerTrailBuffer.points) ?? -1

    /// Byte offset of the `notchScale` slot (60). Three-way contract, mirrored by
    /// the MSL `Uniforms.notchScale`:
    ///   `> 0`     local camera-notch halo, the value is the backing scale
    ///   `0`       full-screen bezel
    ///   `-100…0`  local pointer halo: scale = `-notchScale`, and
    ///             `notchRect = (localPtrXPx, localPtrYPx, rRingPx, rInPx)`
    ///   `<= -100` live window halo: scale = `-notchScale - 100`, and
    ///             `notchRect = (windowCenterXPx, windowCenterYPx,
    ///             halfWidthPx, halfHeightPx)`
    public static let notchScaleOffset: Int = MemoryLayout<CausticUniforms>.offset(of: \CausticUniforms.notchScale) ?? -1

    /// Everything at or below this `notchScale` is a live window surface. Far
    /// outside any real backing scale (max 3), which keeps the pointer mode
    /// `-1…-3` unambiguous.
    public static let windowTrackingThreshold: Float = -100.0

    /// Which optical mode one uniform payload selects.
    public enum UniformMode: Equatable {
        case notch
        case bezel
        case pointer
        case window
    }

    /// Pure dispatch mirror of `causticFragment`, so the Swift tracker and the
    /// shader can never disagree about what a signed scale means.
    public static func mode(forNotchScale notchScale: Float) -> UniformMode {
        if notchScale <= windowTrackingThreshold { return .window }
        if notchScale > 0 { return .notch }
        if notchScale < 0 { return .pointer }
        return .bezel
    }

    /// `-(100 + backingScale)`: the window-tracking sentinel for one display.
    public static func windowTrackingScale(backingScale: CGFloat) -> Float {
        let scale = max(1.0, backingScale.isFinite ? backingScale : 1.0)
        return -(100.0 + Float(scale))
    }

    /// Backing scale recovered from a window-tracking `notchScale`.
    public static func windowBackingScale(fromNotchScale notchScale: Float) -> CGFloat {
        CGFloat(max(1.0, -notchScale - 100.0))
    }

    /// The Metal Shading Language source for the caustic bezel shader (exposed
    /// for regression tests verifying perimeter continuity and uniform layout).
    public static var causticShaderSource: String { MetalBorderAura.causticShaderSource }
}

struct CausticUniforms {
    var resolution: SIMD2<Float>    // offset 0,  size 8
    var time: Float                // offset 8,  size 4
    var duration: Float            // offset 12, size 4
    var colorCount: Int32          // offset 16, size 4
    var reduceMotion: Int32        // offset 20, size 4
    var edrHeadroom: Float         // offset 24, size 4
    var cornerRadius: Float        // offset 28, size 4 (bezel glass radius; pointer items: parked at 0)
    var notchRect: SIMD4<Float>    // offset 32, size 16 (x=offset, y=width, z=height, w=radius)
    var motionStyle: Int32         // offset 48, size 4 (0 completion, 1 approval, 2 error, 3 greenlight)
    var lightMode: Int32           // offset 52, size 4
    var greenlightTime: Float      // offset 56, size 4 (-1 when inactive, >=0 during the SIGUSR1 morph)
    var notchScale: Float          // offset 60, size 4 (>0 notch scale, 0 bezel, <0 pointer)
    var c0: SIMD4<Float>           // offset 64
    var c1: SIMD4<Float>           // offset 80
    var c2: SIMD4<Float>           // offset 96
    var c3: SIMD4<Float>           // offset 112
    var c4: SIMD4<Float>           // offset 128
    var c5: SIMD4<Float>           // offset 144
    var c6: SIMD4<Float>           // offset 160
    var c7: SIMD4<Float>           // offset 176 → stride 192
}

/// Fixed-size, C-compatible payload for the real-path liquid-silk trail,
/// bound at `[[buffer(1)]]` beside the 192-byte `CausticUniforms`.
///
/// 416 bytes, 16-byte aligned: a 32-byte prologue plus 24 `float4` points at
/// offset 32. `points[i]` is `(xPt, yPt, ageSec, widthScale)` in
/// display-centre-relative, Y-up **points** (the shader divides its drawable
/// pixels by the backing scale, so points are exact on 1x and 2x alike).
///
/// Node `0` is always the smoothed live cursor tip at `ageSec = 0.0`. The tuple
/// (rather than an array) is what makes the whole buffer live on the stack: no
/// heap allocation per frame, and `setFragmentBytes` copies it in one go.
public struct PointerTrailBuffer {
    /// Number of active points, `0...24`.
    public var count: Int32
    /// Trail lifetime in seconds (the shader fades by `ageSec / maxAge`).
    public var maxAge: Float
    /// `0` = moving, `1` = calmly at rest. Pre-damped on the CPU, never snapped.
    public var restAmount: Float
    /// Smoothed speed intensity `0...1`.
    public var speedNorm: Float
    /// Tight screen-local Y-up point AABB minimum (early-out).
    public var boundsMin: SIMD2<Float>
    /// Tight screen-local Y-up point AABB maximum (early-out).
    public var boundsMax: SIMD2<Float>
    /// 24 `(xPt, yPt, ageSec, widthScale)` points, newest first.
    public var points: (
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>
    )

    /// Fixed capacity of `points`.
    public static let capacity: Int = 24

    public init() {
        count = 0
        maxAge = 0.44
        restAmount = 0
        speedNorm = 0
        boundsMin = .zero
        boundsMax = .zero
        points = (
            .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero,
            .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero,
            .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero
        )
    }

    /// The point at `index`, or `.zero` when out of range.
    public func point(at index: Int) -> SIMD4<Float> {
        guard index >= 0, index < Self.capacity else { return .zero }
        return withUnsafePointer(to: points) { raw in
            raw.withMemoryRebound(to: SIMD4<Float>.self, capacity: Self.capacity) { $0[index] }
        }
    }

    /// Writes the point at `index`, ignoring out-of-range indices.
    public mutating func setPoint(_ index: Int, _ value: SIMD4<Float>) {
        guard index >= 0, index < Self.capacity else { return }
        withUnsafeMutablePointer(to: &points) { raw in
            raw.withMemoryRebound(to: SIMD4<Float>.self, capacity: Self.capacity) { $0[index] = value }
        }
    }
}

/// The screen-edge aura: a Metal fragment shader on a full-screen `CAMetalLayer`.
///
/// Rendering is best-effort. `render` returns `false` on any Metal failure
/// (no device, shader compile error, uncreatable pipeline) so the caller can
/// fall back to the CoreAnimation `aurora` border. Always invoked on the main thread.
enum MetalBorderAura {
    // MARK: - Per-surface state

    /// Main-thread-owned reveal state for one overlay window so an in-flight
    /// `cmdBuf.addScheduledHandler` can never pop a dissolving, paused, or
    /// closed window back to alpha 1.0, and rapid 120 Hz frames never stack
    /// duplicate reveal closures before the first frame schedules.
    final class RevealState {
        var isCancelled = false
        var revealed = false
        var revealScheduled = false
        var desiredAlpha: CGFloat = 0
        var onRevealed: (() -> Void)?
    }

    struct RenderItem {
        let window: NSWindow
        let layer: CAMetalLayer
        let pipeline: MTLRenderPipelineState
        let revealState = RevealState()
        /// Bezel glass corner radius, or 0 for a pointer surface (the pointer
        /// trail now carries its own geometry in `pointerTrail`).
        var cornerRadiusPx: Float
        /// Surface-local uniform payload: notch geometry, or the live pointer
        /// offset for a `--hold` pointer halo. Rewritten every frame by
        /// `updatePointerTracking`.
        var notchVector: SIMD4<Float>
        /// > 0 for a notch surface; 0 for a bezel surface; `-100…0` for a
        /// pointer halo; `<= -100` for a live window surface (the magnitude
        /// carries the backing scale, offset by 100).
        let notchScale: Float
        let edrHeadroom: Float
        let colorCount: Int32
        let maxFramesPerSecond: Int
        /// Global frame of the display this surface lives on, used by the hold
        /// tracker to detect a cursor crossing onto another monitor.
        let screenFrame: CGRect
        /// Window-tracking surfaces only: the tracked window's dissolve weight
        /// (0…1). Encoded into the uniform's `edrHeadroom` sign at draw time, so
        /// the 192-byte layout never changes.
        var visibility: Float = 1.0
        /// Pointer surfaces only: the fixed 24-point real-path trail, rebuilt
        /// once per frame by `PointerTracker` for this display. Written to
        /// `[[buffer(1)]]`; other surfaces simply carry an empty buffer.
        var pointerTrail = PointerTrailBuffer()
    }

    // MARK: - Shader

    static let causticShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 resolution;
        float time;
        float duration;
        int colorCount;
        int reduceMotion;
        float edrHeadroom;
        float cornerRadius;     // bezel glass radius; pointer items: parked at 0
        float4 notchRect;   // x=centerOffsetX, y=width, z=height, w=cornerRadius (pixels)
        int motionStyle;    // 0 completion, 1 approval, 2 error, 3 greenlight
        int lightMode;
        float greenlightTime;   // -1 when idle, >= 0 during the SIGUSR1 approval morph
        float notchScale;       // >0 notch window backing scale, 0 bezel, <0 pointer halo
                                // (<= -100: live window halo, scale = -notchScale - 100)
        float4 colors[8];
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    // Fixed-size real-path trail, byte-identical to Swift `PointerTrailBuffer`:
    // 32-byte prologue + 24 float4 points = 416 bytes. `points[i]` is
    // (xPt, yPt, ageSec, widthScale) in display-centre-relative Y-up points;
    // node 0 is always the smoothed live cursor tip at age 0.
    struct PointerTrail {
        int count;              // 0...24 active real-path nodes (0 = live tip)
        float maxAge;           // trail lifetime in seconds
        float restAmount;       // 0 = moving, 1 = calmly at rest (CPU-damped)
        float speedNorm;        // 0...1 smoothed speed intensity
        float2 boundsMin;       // tight screen-local Y-up point AABB
        float2 boundsMax;
        float4 points[24];      // (xPt, yPt, ageSec, widthScale), newest first
    };

    vertex VertexOut causticVertex(uint vid [[vertex_id]]) {
        float2 pos[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        VertexOut out;
        out.position = float4(pos[vid], 0.0, 1.0);
        out.uv = pos[vid] * 0.5 + 0.5;
        return out;
    }

    float3 samplePalette(constant Uniforms& u, float t) {
        int n = max(u.colorCount, 1);
        float wrapped = fract(t) * float(n);
        int i0 = int(floor(wrapped)) % n;
        int i1 = (i0 + 1) % n;
        float f = smoothstep(0.0, 1.0, fract(wrapped));
        return mix(u.colors[i0].rgb, u.colors[i1].rgb, f);
    }

    // Signed distance to a rounded box centered at origin.
    float sdRoundedBox(float2 p, float2 b, float r) {
        float2 q = abs(p) - b + r;
        return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
    }

    // Exact analytic projection onto a straight segment a -> b. Used for the
    // two end segments of the midpoint spline (`a0 == c` or `c == a1`), where a
    // quadratic reparameterisation has zero endpoint derivative (`dB = 0`) and
    // Newton-Raphson converges slowly right at the cursor tip.
    float2 projectSegment(float2 p, float2 a, float2 b) {
        float2 ab = b - a;
        float len2 = dot(ab, ab);
        if (len2 < 1e-6) {
            return float2(length(p - a), 0.0);
        }
        float s = clamp(dot(p - a, ab) / len2, 0.0, 1.0);
        return float2(length(p - (a + ab * s)), s);
    }

    // Distance from `p` to the chord a->b. Used only as a conservative pruning
    // bound: a quadratic Bezier never strays further than `0.5 * |control - mid|`
    // from its chord, so `chordDistance - deviation` is a true lower bound.
    float chordDistance(float2 p, float2 a, float2 b) {
        return projectSegment(p, a, b).x;
    }

    // Analytic projection of `pt` onto a quadratic Bezier curve B(s) interpolating
    // A0 (s=0), C (control) and A1 (s=1). Three coarse seeds avoid concavity
    // traps, followed by three damped Newton-Raphson steps.
    // Returns float2(distancePt, arcParamS in [0, 1]).
    float2 projectQuadBezier(float2 pt, float2 a0, float2 c, float2 a1) {
        float2 B = 2.0 * (c - a0);
        float2 C = a0 - 2.0 * c + a1;
        if (dot(B, B) + dot(C, C) < 1e-4) {
            return float2(length(pt - a0), 0.0);
        }

        float bestS = 0.0;
        float bestD2 = 1e20;
        float seeds[3] = { 0.16, 0.5, 0.84 };
        for (int i = 0; i < 3; i++) {
            float si = seeds[i];
            float2 diff = (a0 + si * (B + si * C)) - pt;
            float d2 = dot(diff, diff);
            if (d2 < bestD2) {
                bestD2 = d2;
                bestS = si;
            }
        }

        float s = bestS;
        for (int iter = 0; iter < 3; iter++) {
            float2 pos = a0 + s * (B + s * C);
            float2 dB = B + 2.0 * s * C;
            float2 diff = pos - pt;
            float num = dot(diff, dB);
            float baseDen = dot(dB, dB);
            float den = max(baseDen + dot(diff, 2.0 * C), baseDen * 0.25 + 1e-3);
            s = clamp(s - num / den, 0.0, 1.0);
        }

        float2 finalPos = a0 + s * (B + s * C);
        return float2(length(finalPos - pt), s);
    }

    // Polynomial smooth maximum: keeps the notch shoulder continuous with the bezel.
    float smax(float a, float b, float k) {
        float h = max(k - abs(a - b), 0.0) / max(k, 1e-4);
        return max(a, b) + h * h * k * 0.25;
    }

    // IEC 61966-2-1 sRGB -> linear, mirrored by DisplayProfile.srgbToLinear.
    float3 srgbToLinear(float3 c) {
        float3 low = c / 12.92;
        float3 high = pow(max((c + 0.055) / 1.055, float3(0.0)), float3(2.4));
        return select(high, low, c <= 0.04045);
    }

    // Tight camera-notch halo. Only reached when `u.notchScale > 0`, i.e. the
    // drawable is a small window pinned flush to the top of a notched display.
    // All distances are in points, Y-up: +halfPt.y is the physical top bezel.
    // Deliberately zero atan2: no angular branch cut anywhere.
    //
    // A plain helper, not a [[fragment]] entry point: MSL forbids one fragment
    // function calling another, so causticFragment dispatches here. The 90-line
    // clean-code guardrail applies to Swift functions, not to this shader string
    // (the shipped bezel fragment is longer still): the linear SDF -> envelope ->
    // optics flow reads top-to-bottom and is split only by its section banners.
    float4 notchFragment(VertexOut in, constant Uniforms& u) {
        float2 px = in.uv * u.resolution;
        float2 halfRes = u.resolution * 0.5;
        float scale = max(u.notchScale, 1.0);
        float2 pt = (px - halfRes) / scale;
        float2 halfPt = halfRes / scale;
        float2 notchCenterPt = float2(u.notchRect.x / scale, halfPt.y);
        float2 notchHalfPt = float2(u.notchRect.y * 0.5, u.notchRect.z) / scale;
        float notchRPt = u.notchRect.w / scale;
        float shoulderK = max(notchRPt * 0.85, 1.0);

        // Top bezel: negative inside the glass, 0 on the top edge, positive above.
        // Camera cutout: negative inside the housing, positive in visible glass.
        float dBezel = pt.y - halfPt.y;
        float dNotch = sdRoundedBox(pt - notchCenterPt, notchHalfPt, notchRPt);
        // Union of the two reproduces Apple's concave top ears.
        float dScreen = smax(dBezel, -dNotch, shoulderK);

        // Discard pixels strictly inside the camera housing cutout.
        if (-dNotch > dBezel && dScreen > (1.5 / scale)) {
            return float4(0.0);
        }

        float dPt = max(0.0, -dScreen);

        // Light appears to come from behind the glass: dimmer at the top bezel,
        // brighter along and below the chin. Ordered low -> high for MSL smoothstep.
        float notchBottomY = halfPt.y - notchHalfPt.y;
        float chinFactor = 1.0 - smoothstep(notchBottomY - 4.0, halfPt.y - 4.0, pt.y);
        float behindGlass = mix(0.34, 1.0, chinFactor);

        // Horizontal menu-bar clamp: flanking menu items are never blown out.
        float pastShoulder = max(0.0, abs(pt.x - notchCenterPt.x) - notchHalfPt.x);
        float earClamp = 1.0 - smoothstep(26.0, 46.0, pastShoulder);

        // Smooth fade 8 pt inside the left/right/bottom window edges; the top
        // edge stays flush with the display bezel.
        float edgeDistPt = min(halfPt.x - abs(pt.x), pt.y + halfPt.y);
        float windowFade = smoothstep(0.0, 8.0, edgeDistPt);

        // --- Choreographies (points, C-infinity) --------------------------------
        float t = u.time;
        bool timed = (u.duration >= 0.0);
        float progress = timed ? clamp(t / max(u.duration, 0.01), 0.0, 1.0) : clamp(t / 2.4, 0.0, 1.0);
        int style = u.motionStyle;
        bool greenlight = (style == 3) || (u.greenlightTime >= 0.0);
        float waveTime = (style == 2) ? t * 0.62 : t;
        float styleEnvelope = 1.0;
        float pourCrest = 0.0;
        float greenCrest = 0.0;
        float holdBreathPt = 0.0;
        float errorChinPt = 0.0;

        float envIn;
        float envOut;
        float breathe;
        if (!timed) {
            envIn = smoothstep(0.0, 0.35, t);
            envOut = 1.0;
            breathe = 0.86 + 0.14 * sin(t * 2.4);
        } else {
            envIn = smoothstep(0.0, 0.19, progress);
            envOut = 1.0 - smoothstep(0.69, 1.0, progress);
            breathe = 0.89 + 0.11 * sin(progress * 6.2831853 * 1.25);
        }

        if (style == 0) {
            // Completion: twin tendrils pour from the concave ears and race down
            // to kiss under the camera.
            if (timed && u.reduceMotion == 0) {
                float2 earL = float2(notchCenterPt.x - notchHalfPt.x, halfPt.y);
                float2 earR = float2(notchCenterPt.x + notchHalfPt.x, halfPt.y);
                float earDist = min(length(pt - earL), length(pt - earR));
                float front = t * 180.0;
                float pour = smoothstep(earDist - 18.0, earDist + 10.0, front);
                float df = (earDist - front) / 14.0;
                pourCrest = exp(-(df * df)) * smoothstep(0.0, 0.08, t) * (1.0 - smoothstep(0.55, 0.95, t)) * envOut;
                envIn = smoothstep(0.0, 0.14, t);
                styleEnvelope *= pour;
            }
        } else if (style == 1) {
            // Approval: polite lub-dub while timed; a living geometry breath when held.
            if (timed && u.reduceMotion == 0) {
                float d1 = (progress - 0.24) / 0.055;
                float d2 = (progress - 0.58) / 0.065;
                styleEnvelope *= 1.0 + 0.45 * exp(-(d1 * d1)) + 0.28 * exp(-(d2 * d2));
            }
            if (!timed && u.reduceMotion == 0) {
                holdBreathPt = 1.5 * sin(t * 2.4);
            }
        } else if (style == 2) {
            // Error: fast recoil with a heavy crimson weight beneath the camera.
            if (timed) {
                envIn = smoothstep(0.0, 0.11, progress);
                envOut = 1.0 - smoothstep(0.55, 1.0, progress);
            }
            errorChinPt = 3.5 * chinFactor
                * (1.0 - smoothstep(0.0, notchHalfPt.x * 0.85, abs(pt.x - notchCenterPt.x)));
        }

        if (greenlight) {
            // Touch ID greenlight: a crest sweeps right-to-left across the notch.
            float gT = (u.greenlightTime >= 0.0) ? u.greenlightTime : (progress * 0.6);
            float startX = notchCenterPt.x + notchHalfPt.x + 36.0;
            float spanX = (notchHalfPt.x + 36.0) * 2.2;
            float frontX = startX - clamp(gT / 0.42, 0.0, 1.35) * spanX;
            float dg = (pt.x - frontX) / 26.0;
            greenCrest = exp(-(dg * dg));
        }

        // --- Absolute-point optics ---------------------------------------------
        float wave1 = (u.reduceMotion != 0)
            ? 0.0
            : sin(pt.x * 0.055 - waveTime * 2.2 + sin(pt.x * 0.032 + waveTime * 1.2));
        float wave2 = (u.reduceMotion != 0)
            ? 0.0
            : cos(pt.x * 0.085 + waveTime * 2.8 - dPt * 0.18);
        float ribbonPt = (7.0 + 2.2 * (0.5 + 0.5 * wave1) + 0.9 * wave2) * (0.68 + 0.32 * envIn);
        ribbonPt += holdBreathPt + errorChinPt;
        float rim = exp(-pow(dPt / 1.25, 1.85));
        float outerAura = exp(-pow(dPt / max(ribbonPt, 1.8), 1.35));
        float caustic1 = (u.reduceMotion != 0)
            ? 0.20
            : pow(0.5 + 0.5 * sin(pt.x * 0.11 + waveTime * 2.8 + wave1 * 1.4 - dPt * 0.35), 4.0);
        float caustic2 = (u.reduceMotion != 0)
            ? 0.12
            : pow(0.5 + 0.5 * cos(pt.x * 0.17 - waveTime * 3.6 + wave2 * 1.2 + dPt * 0.25), 5.0);
        float filament = (caustic1 * 0.55 + caustic2 * 0.45) * exp(-dPt / 7.5);
        float colorPhase = (pt.x / max(notchHalfPt.x * 2.4, 80.0))
            + ((u.reduceMotion != 0) ? 0.0 : waveTime * 0.22 + wave1 * 0.06)
            + dPt * 0.018;

        float filamentGain = (u.lightMode != 0) ? 0.18 : 0.36;
        float rimGain = (u.lightMode != 0) ? 0.22 : 0.40;
        float auraGain = (u.lightMode != 0) ? 0.82 : 1.0;

        float3 baseCol = samplePalette(u, colorPhase);
        float3 shiftCol = samplePalette(u, colorPhase + 0.16 + wave2 * 0.065);
        float3 col = mix(baseCol, shiftCol, 0.38 + 0.30 * caustic1);

        float haloMask = clamp(outerAura + rim * 0.85, 0.0, 1.0);
        col += float3(1.0) * (filament * filamentGain + rim * rimGain + pourCrest * 0.32 * haloMask);
        col += float3(0.16, 0.95, 0.52) * (greenCrest * 0.45 * haloMask);

        if (u.lightMode != 0) {
            float luma = dot(col, float3(0.2126, 0.7152, 0.0722));
            col = clamp(mix(float3(luma), col, 1.24) * 0.92, 0.0, 1.0);
        }

        float maxAlpha = mix((u.lightMode != 0) ? 0.46 : 0.58, (u.lightMode != 0) ? 0.76 : 0.90, chinFactor);
        float envelope = envIn * envOut * breathe * styleEnvelope * behindGlass * earClamp * windowFade;
        float alpha = clamp((outerAura * auraGain * 0.72 + filament * 0.36 + rim * 0.56) * envelope, 0.0, maxAlpha);
        alpha = clamp(alpha + (pourCrest * 0.16 + greenCrest * 0.24) * haloMask * behindGlass * earClamp * windowFade, 0.0, maxAlpha);

        if (-dNotch > dBezel && dScreen > 0.0) {
            alpha *= 1.0 - smoothstep(0.0, 1.5 / scale, dScreen);
        }

        if (u.edrHeadroom > 1.0) {
            float3 outCol = srgbToLinear(clamp(col, 0.0, 1.0));
            float headroom = clamp(u.edrHeadroom, 1.0, 1.75);
            float specularMask = clamp(rim * 0.78 + filament * 0.55, 0.0, 1.0);
            outCol *= 1.0 + (headroom - 1.0) * specularMask;
            return float4(outCol * alpha, alpha);
        }
        return float4(col * alpha, alpha);
    }

    // Live window halo. Only reached when `u.notchScale <= -100`, i.e. a
    // stationary full-screen Metal layer per display. The uniform carries the
    // tracked window's geometry in Y-up drawable pixels relative to the display
    // centre:
    //   notchScale   = -(100 + backingScale)
    //   notchRect    = (centerXPx, centerYPx, halfWidthPx, halfHeightPx)
    //   cornerRadius = the window's glass radius in px
    //   edrHeadroom  < 0 -> the window is dissolving; -edrHeadroom is visibility
    //
    // The same liquid caustic material as the bezel and notch hugs the moving
    // window's rounded contour, so a drag across two displays lights both
    // surfaces at once. A zero `notchRect` (off this display, hidden, or fully
    // faded) exits in two instructions, which is what keeps the idle second
    // monitor free.
    float4 windowFragment(VertexOut in, constant Uniforms& u) {
        if (u.notchRect.z <= 1.0 || u.notchRect.w <= 1.0) {
            return float4(0.0);
        }

        // A dissolving window rides in on the sign of `edrHeadroom` so the
        // 192-byte layout stays untouched:
        //   [-1, 0)  -> SDR fade, visibility = -edrHeadroom
        //   < -1     -> EDR fade (linear extendedDisplayP3 layer!), visibility = -(edrHeadroom + 1.0)
        float visibility = 1.0;
        float headroom = u.edrHeadroom;
        bool linearOutput = (headroom > 1.0);
        if (headroom < -1.0) {
            visibility = clamp(-(headroom + 1.0), 0.0, 1.0);
            headroom = 1.0;
            linearOutput = true;
        } else if (headroom < 0.0) {
            visibility = clamp(-headroom, 0.0, 1.0);
            headroom = 1.0;
            linearOutput = false;
        }

        float scale = max(-u.notchScale - 100.0, 1.0);
        float2 px = in.uv * u.resolution;
        float2 halfRes = u.resolution * 0.5;
        float2 pt = (px - halfRes) / scale;          // Y-up points from screen centre
        float2 winCenterPt = u.notchRect.xy / scale;
        float2 winHalfPt = max(u.notchRect.zw / scale, float2(1.0));
        float winRPt = max(u.cornerRadius / scale, 1.0);

        // Signed distance to the window: negative inside, positive outside.
        // Matches Screen Edge (`causticFragment`) 1-to-1: lush inward glass
        // wash normalized to the window's smaller dimension, with crisp 1.5 pt
        // outer anti-aliasing right on the window border.
        float2 local = pt - winCenterPt;
        float dWin = sdRoundedBox(pt - winCenterPt, winHalfPt, winRPt);
        float winMinDim = max(min(winHalfPt.x, winHalfPt.y) * 2.0, 120.0);
        float edgeDist = max(0.0, -dWin);
        float normDist = edgeDist / winMinDim;
        if (dWin > 2.0 || normDist > 0.22) {
            return float4(0.0);
        }

        // --- Choreographies (C-infinity) ---------------------------------------
        // Matches the Screen Edge (`causticFragment`) choreography 1-to-1: the
        // liquid light blooms in everywhere around the full window perimeter at
        // once and flows continuously — never creeping out of the corners.
        float t = u.time;
        bool timed = (u.duration >= 0.0);
        float progress = timed ? clamp(t / max(u.duration, 0.01), 0.0, 1.0) : clamp(t / 2.4, 0.0, 1.0);
        int style = u.motionStyle;
        bool greenlight = (style == 3) || (u.greenlightTime >= 0.0);
        float waveTime = (style == 2) ? t * 0.62 : t;
        float styleEnvelope = 1.0;
        float styleWeight = 1.0;
        float greenCrest = 0.0;
        float holdBreathPt = 0.0;
        float errorBasePt = 0.0;

        float envIn;
        float envOut;
        float breathe;
        if (!timed) {
            envIn = smoothstep(0.0, 0.35, t);
            envOut = 1.0;
            breathe = (u.reduceMotion != 0) ? 1.0 : (0.86 + 0.14 * sin(t * 2.4));
        } else {
            envIn = smoothstep(0.0, 0.19, progress);
            envOut = 1.0 - smoothstep(0.69, 1.0, progress);
            breathe = (u.reduceMotion != 0) ? 1.0 : (0.89 + 0.11 * sin(progress * 6.2831853 * 1.25));
        }

        if (style == 1) {
            // Approval: polite lub-dub while timed; a living breath when held.
            if (timed && u.reduceMotion == 0) {
                float d1 = (progress - 0.24) / 0.055;
                float d2 = (progress - 0.58) / 0.065;
                styleEnvelope *= 1.0 + 0.42 * exp(-(d1 * d1)) + 0.26 * exp(-(d2 * d2));
            }
            if (!timed && u.reduceMotion == 0) {
                holdBreathPt = 1.8 * sin(t * 2.4);
            }
            float topWeight = smoothstep(-winHalfPt.y, winHalfPt.y, local.y);
            styleWeight = mix(0.72, 1.22, topWeight);
        } else if (style == 2) {
            // Error: fast recoil, heavy along the window's bottom edge.
            if (timed) {
                envIn = smoothstep(0.0, 0.11, progress);
                envOut = 1.0 - smoothstep(0.55, 1.0, progress);
            }
            float bottomWeight = 1.0 - smoothstep(-winHalfPt.y, winHalfPt.y, local.y);
            errorBasePt = 3.5 * bottomWeight;
            styleWeight = mix(0.78, 1.18, bottomWeight);
        }

        if (greenlight) {
            // Touch ID greenlight: a crest sweeps diagonally out of the top-right corner.
            float2 origin = winCenterPt + winHalfPt;
            float diag = length(pt - origin) / max(length(winHalfPt * 2.0), 1.0);
            float front = (u.greenlightTime >= 0.0) ? (u.greenlightTime * 1.55) : (progress * 1.55);
            float dg = (diag - front) / 0.09;
            greenCrest = exp(-(dg * dg));
        }

        // --- Orbital perimeter harmonics (exact Screen Edge match, zero atan2) --
        // Unit direction `(c1, s1) = (cos theta, sin theta)` around the window
        // centre produces the exact integer harmonics (2x, 3x, 4x, 5x, 8x) and
        // seamless 0...1 palette phase of `causticFragment` with zero branch cuts.
        float2 aspectNorm = local / max(winHalfPt, float2(1.0));
        float2 uDir = normalize(aspectNorm + float2(1e-5, 0.0));
        float c1 = uDir.x;
        float s1 = uDir.y;
        float c2 = c1 * c1 - s1 * s1;
        float s2 = 2.0 * s1 * c1;
        float c3 = c2 * c1 - s2 * s1;
        float s3 = s2 * c1 + c2 * s1;
        float c4 = c2 * c2 - s2 * s2;
        float s4 = 2.0 * s2 * c2;
        float c5 = c4 * c1 - s4 * s1;
        float s5 = s4 * c1 + c4 * s1;
        float c8 = c4 * c4 - s4 * s4;
        float s8 = 2.0 * s4 * c4;

        float halfAngle = acos(clamp(c1, -1.0, 1.0)) / 6.28318530718;
        float angle01 = (s1 >= 0.0) ? halfAngle : (1.0 - halfAngle);

        float rim = exp(-pow(normDist / 0.0062, 1.85));
        float wave1;
        float wave2;
        float liquidWidth;
        float caustic1;
        float caustic2;
        float colorPhase;

        if (u.reduceMotion != 0) {
            breathe = 1.0;
            wave1 = 0.0;
            wave2 = 0.0;
            liquidWidth = 0.036 * (0.72 + 0.28 * envIn);
            colorPhase = angle01 + normDist * 0.45;
            caustic1 = 0.22;
            caustic2 = 0.14;
        } else {
            float inner2 = s2 * cos(waveTime * 1.05) + c2 * sin(waveTime * 1.05);
            float w1Phase = -waveTime * 1.85 + inner2;
            wave1 = s3 * cos(w1Phase) + c3 * sin(w1Phase);

            float w2Phase = waveTime * 2.35 - normDist * 22.0;
            wave2 = c4 * cos(w2Phase) - s4 * sin(w2Phase);

            liquidWidth = (0.033 + 0.014 * (0.5 + 0.5 * wave1) + 0.006 * wave2) * (0.58 + 0.42 * envIn);

            float c1Phase = waveTime * 2.6 + wave1 * 1.8 - normDist * 44.0;
            caustic1 = pow(0.5 + 0.5 * (s5 * cos(c1Phase) + c5 * sin(c1Phase)), 4.0);

            float c2Phase = -waveTime * 3.5 + wave2 * 1.5 + normDist * 34.0;
            caustic2 = pow(0.5 + 0.5 * (c8 * cos(c2Phase) - s8 * sin(c2Phase)), 5.0);

            colorPhase = angle01 + waveTime * 0.22 + wave1 * 0.075 + normDist * 1.25;
        }

        liquidWidth += (holdBreathPt + errorBasePt) / winMinDim;
        float outerAura = exp(-pow(normDist / max(liquidWidth, 0.0035), 1.4));
        float filament = (caustic1 * 0.55 + caustic2 * 0.45) * exp(-normDist / 0.030);

        float filamentGain = (u.lightMode != 0) ? 0.18 : 0.36;
        float rimGain = (u.lightMode != 0) ? 0.22 : 0.40;
        float auraGain = (u.lightMode != 0) ? 0.82 : 1.0;

        float3 baseCol = samplePalette(u, colorPhase);
        float3 shiftCol = samplePalette(u, colorPhase + 0.16 + wave2 * 0.065);
        float3 col = mix(baseCol, shiftCol, 0.38 + 0.30 * caustic1);

        col += float3(1.0) * (filament * filamentGain + rim * rimGain);
        col += float3(0.16, 0.95, 0.52) * (greenCrest * 0.45);

        if (u.lightMode != 0) {
            float luma = dot(col, float3(0.2126, 0.7152, 0.0722));
            col = clamp(mix(float3(luma), col, 1.24) * 0.92, 0.0, 1.0);
        }

        float envelope = envIn * envOut * breathe * styleEnvelope * styleWeight * visibility;
        float alpha = clamp((outerAura * auraGain * 0.68 + filament * 0.34 + rim * 0.52) * envelope, 0.0, 0.90);
        alpha = clamp(alpha + greenCrest * 0.22 * clamp(outerAura + rim, 0.0, 1.0) * visibility, 0.0, 0.90);

        if (dWin > 0.0) {
            alpha *= 1.0 - smoothstep(0.0, 1.5, dWin);
        }

        if (linearOutput) {
            float3 outCol = srgbToLinear(clamp(col, 0.0, 1.0));
            float lift = clamp(headroom, 1.0, 1.75);
            float specularMask = clamp(rim * 0.78 + filament * 0.55, 0.0, 1.0);
            outCol *= 1.0 + (lift - 1.0) * specularMask;
            return float4(outCol * alpha, alpha);
        }
        return float4(col * alpha, alpha);
    }

    // Real-path liquid-silk pointer aura (v3). Only reached when
    // `u.notchScale < 0`, i.e. a stationary full-screen Metal layer per display
    // (zero `setFrameOrigin` tear at 120 Hz, instant GPU early-out outside the
    // trail's reach). `trail` carries the last 24 REAL cursor samples: node 0 is
    // the smoothed live tip at age 0, the rest are the hand's actual path.
    //
    // Geometry: the nodes are walked as a chain of quadratic Beziers whose
    // anchors are the midpoints between consecutive nodes and whose control
    // point is the node itself. That is the classic quadratic midpoint spline:
    // C_k + C_{k-1} == 2 * A_k holds identically, so the parametric derivative
    // matches at EVERY joint. A real S-curve, arc, loop or hairpin therefore
    // renders with zero polygonal corners and zero sideways whip. The two end
    // segments (P0 -> mid(P0,P1) and mid(Pn-2,Pn-1) -> Pn-1) fall out of the same
    // formula and read as rounded head/tail caps.
    //
    // Material: while moving, a razor filament (coreR 2.6 -> 0.45 pt) rides the
    // path inside a feathered chromatic halo, with a liquid-caustic shimmer
    // flowing along the arc. Every optical term is parameterised by CONTINUOUS
    // quantities only — node age in seconds and real arc length in points — so
    // the frame where the dead tail node is pruned is pixel-identical to the
    // frame before it. When the hand stops, `restAmount` (damped at
    // tau = 0.14 s on the CPU) dissolves the tail into a borderless,
    // radially symmetric ember centred exactly on node 0: no ring, no donut,
    // no hard cap, zero atan2, so a resting cursor can never drift or jitter.
    // Moving again pulls the silk ribbon smoothly back out of the same ember.
    //
    // Deliberately zero atan2, and every smoothstep keeps literal edges with
    // edge0 < edge1.
    float4 pointerFragment(VertexOut in, constant Uniforms& u, constant PointerTrail& trail) {
        float2 halfRes = u.resolution * 0.5;
        float2 pt = (in.uv * u.resolution - halfRes) / max(-u.notchScale, 1.0);

        // Instant GPU AABB early-out: four comparisons for every pixel that can
        // never see the trail, which is nearly the whole screen every frame.
        if (pt.x < trail.boundsMin.x || pt.x > trail.boundsMax.x ||
            pt.y < trail.boundsMin.y || pt.y > trail.boundsMax.y) {
            return float4(0.0);
        }

        int count = clamp(trail.count, 0, 24);
        if (count < 1) {
            return float4(0.0);
        }

        float maxAge = max(trail.maxAge, 0.02);
        float rest = clamp(trail.restAmount, 0.0, 1.0);
        bool calm = (u.reduceMotion != 0);
        float t = u.time;

        // --- Semantic choreography (serene Apple pacing) ----------------------
        bool timed = (u.duration >= 0.0);
        float progress = timed ? clamp(t / max(u.duration, 0.3), 0.0, 1.0) : clamp(t / 2.4, 0.0, 1.0);
        int style = u.motionStyle;
        bool greenlight = (style == 3) || (u.greenlightTime >= 0.0);
        float waveTime = (style == 2) ? t * 0.62 : t;

        float envIn;
        float envOut;
        float breathe;
        if (!timed) {
            envIn = smoothstep(0.0, 0.32, t);
            envOut = 1.0;
            breathe = 0.90 + 0.10 * sin(waveTime * 2.1);
        } else {
            envIn = smoothstep(0.0, 0.15, progress);
            envOut = 1.0 - smoothstep(0.70, 1.0, progress);
            breathe = 1.0;
        }

        float styleGain = 1.0;
        float widthGain = 1.0;
        float pearlR = 11.5;
        float exhalePt = 0.0;
        float emeraldS = -1.0;
        float tension = 0.0;

        if (style == 0) {
            // Completion: one calm brushstroke, then the tail catches the head
            // and the ribbon exhales into the pearl.
            if (timed && !calm) {
                float settle = smoothstep(0.62, 1.0, progress);
                widthGain = mix(1.10, 0.92, settle);
                exhalePt = settle * 3.0;
                pearlR += settle * 1.5;
            }
        } else if (style == 1) {
            // Approval: a polite lub-dub on the pearl; a living breath when held.
            if (timed) {
                if (!calm) {
                    float d1 = (progress - 0.24) / 0.055;
                    float d2 = (progress - 0.58) / 0.065;
                    float lub = exp(-(d1 * d1));
                    float dub = exp(-(d2 * d2));
                    styleGain = 1.0 + 0.34 * lub + 0.20 * dub;
                    pearlR += 2.6 * lub + 1.6 * dub;
                    widthGain = 1.0 + 0.22 * lub + 0.12 * dub;
                }
            } else if (!calm) {
                float holdBreath = 0.5 + 0.5 * sin(waveTime * 0.9);
                pearlR += 1.4 * holdBreath;
                styleGain = 0.92 + 0.10 * holdBreath;
            }
        } else if (style == 2) {
            // Error: tension through tightness, never frantic speed.
            tension = 1.0;
            widthGain = 0.82;
            if (timed) {
                envIn = smoothstep(0.0, 0.10, progress);
                envOut = 1.0 - smoothstep(0.55, 1.0, progress);
            }
            float dRec = (waveTime - 0.12) / 0.07;
            float recoil = calm ? 0.0 : exp(-(dRec * dRec));
            pearlR -= 2.4 * recoil;
            styleGain += 0.18 * recoil;
        }

        if (greenlight) {
            // Touch ID greenlight: an emerald crest sweeps head -> tail along s
            // as the ribbon opens out.
            float gT = (u.greenlightTime >= 0.0) ? u.greenlightTime : (progress * 0.7);
            emeraldS = clamp(gT / 0.35, 0.0, 1.3);
            float closed = clamp(gT / 0.62, 0.0, 1.0);
            float openEase = 1.0 - (1.0 - closed) * (1.0 - closed) * (1.0 - closed);
            widthGain *= mix(1.0, 1.35, openEase);
            pearlR += openEase * 3.0;
        }

        // --- Closest point on the real path (C1 quadratic midpoint spline) ----
        // While moving (`rest == 0`), node 0 is fresh (`headAge == 0`). As the
        // hand comes to a stop, `headAge` smoothly tracks `node[1].age` so the
        // front and back of the cursor tip fade out in exact lockstep — zero
        // bright half-moon lingering ahead of a dying tail, and zero sudden
        // wink-out when `liveArcPt` finishes collapsing.
        float headAge = (count > 1)
            ? min(trail.points[1].z, maxAge) * smoothstep(0.05, 0.72, rest)
            : maxAge;
        float2 head = trail.points[0].xy;
        float dHead = length(pt - head);
        float bestD = dHead;
        float bestAge = headAge;
        float bestWidth = trail.points[0].w;

        // Arc length along the very path being splined, in points, accumulated
        // from the live tip. These are prefix sums of node-to-node distances, so
        // every surviving node keeps a byte-identical arc coordinate when the
        // dead tail is pruned: nothing below can jump as `count` ticks down.
        // `liveArcPt` additionally weights each chord by how alive its endpoints
        // are, so a segment is already worth 0 pt of ribbon before it is dropped.
        float arcNode = 0.0;      // arc length from the head to node k
        float chordPrev = 0.0;    // |node[k] - node[k-1]|
        float bestArc = 0.0;
        float liveArcPt = 0.0;

        for (int k = 0; k < count; k++) {
            int prev = max(k - 1, 0);
            int next = min(k + 1, count - 1);
            float2 node = trail.points[k].xy;
            float2 nextNode = trail.points[next].xy;
            float2 anchorA = (k == 0) ? node : 0.5 * (trail.points[prev].xy + node);
            float2 anchorB = (k == count - 1) ? node : 0.5 * (node + nextNode);
            float chordNext = (next > k) ? length(nextNode - node) : 0.0;
            // A chord only counts as visible ribbon when BOTH of its ends are
            // alive. Using the far end alone would keep re-counting the always
            // fresh head, so the last 6 pt would linger as a lone halo after the
            // node behind the cursor has already died.
            float agePrev = (prev == 0) ? headAge : trail.points[prev].z;
            float ageCurr = (k == 0) ? headAge : trail.points[k].z;
            float ageNext = (next == 0) ? headAge : trail.points[next].z;
            float aliveK = 1.0 - smoothstep(0.55, 1.0, ageCurr / maxAge);
            float aliveNext = 1.0 - smoothstep(0.55, 1.0, ageNext / maxAge);
            liveArcPt += chordNext * min(aliveK, aliveNext);
            // The node itself is the control point, so the tangent is shared by
            // construction. A quadratic never strays further than this from its
            // chord, which gives a cheap conservative reject.
            float deviation = 0.5 * length(node - 0.5 * (anchorA + anchorB));
            if (chordDistance(pt, anchorA, anchorB) - deviation <= bestD) {
                // End segments (`k == 0` and `k == count - 1`) are exact straight
                // segments (`anchorA == node` or `node == anchorB`); projecting
                // them analytically avoids the degenerate `dB = 0` endpoint root.
                float2 proj = (k == 0 || k == count - 1)
                    ? projectSegment(pt, anchorA, anchorB)
                    : projectQuadBezier(pt, anchorA, node, anchorB);
                if (proj.x < bestD) {
                    bestD = proj.x;
                    // Neighbouring segments share their anchor joints, so both
                    // arc and age are C0-continuous from segment to segment,
                    // stable under pruning, and independent of `count`.
                    bestArc = mix(
                        arcNode - 0.5 * chordPrev,
                        arcNode + 0.5 * chordNext,
                        proj.y
                    );
                    float ageA = (k == 0) ? headAge : 0.5 * (agePrev + ageCurr);
                    float ageB = (k == count - 1) ? ageCurr : 0.5 * (ageCurr + ageNext);
                    bestAge = mix(ageA, ageB, proj.y);
                    float wA = (k == 0) ? trail.points[0].w : 0.5 * (trail.points[prev].w + trail.points[k].w);
                    float wB = (k == count - 1) ? trail.points[k].w : 0.5 * (trail.points[k].w + trail.points[next].w);
                    bestWidth = mix(wA, wB, proj.y);
                }
            }
            chordPrev = chordNext;
            arcNode += chordNext;
        }

        // --- Silk ribbon ------------------------------------------------------
        float widthScale = clamp(bestWidth, 0.7, 1.4) * widthGain;
        float ageNorm = clamp(bestAge / maxAge, 0.0, 1.0);
        // Purely continuous dissolve: while moving the head is fresh; as the
        // hand stops, `headAge` ages smoothly in lockstep with the tail so the
        // entire stroke dissolves evenly to 0.000000 before pruning.
        float fade = pow(clamp(1.0 - ageNorm, 0.0, 1.0), 1.45)
            * (1.0 - smoothstep(0.82, 1.0, ageNorm));
        // The ribbon only exists where a real arc exists. `liveArcPt` is the
        // still-visible length of the recorded path in points, so a collapsed
        // single-node path draws no ribbon at all: zero degenerate pop.
        float silkArcFade = smoothstep(2.0, 16.0, liveArcPt);
        float coreR = mix(2.6, 0.45, ageNorm) * widthScale;
        float haloR = (mix(11.5, 3.0, ageNorm) * (1.0 + 0.18 * trail.speedNorm) + exhalePt) * widthScale;
        coreR *= mix(1.0, 0.80, tension);
        haloR *= mix(1.0, 0.78, tension);

        float rim = exp(-pow(bestD / max(coreR, 0.35), 1.85));
        float aura = exp(-pow(bestD / max(haloR, 1.0), 1.35));
        // As the hand rests, the ribbon dissolves gracefully into the quiet ember.
        float silkPresence = mix(1.0, 0.35, rest);
        // A borderless bloom: the ribbon is never punched out around the tip, so
        // it dissolves into the ember with no ring and no dark hole.

        // Liquid caustic shimmer flowing continuously along the real path. The
        // phase is a spatial coordinate in points, never `k / count`, so pruning
        // the dead tail never shifts a single wave or colour stop.
        float causticPhase = bestArc * 0.085 - waveTime * 2.2;
        float causticWave = calm ? 0.20 : pow(0.5 + 0.5 * sin(causticPhase - bestD * 0.22), 3.0);
        float filament = causticWave * exp(-bestD / 5.0);

        // Borderless moving tip highlight: fades out smoothly with `rest` so no
        // bright white crescent lingers in front of the cursor as you brake.
        float headCap = exp(-pow(dHead / 7.5, 1.6)) * silkArcFade * (1.0 - smoothstep(0.08, 0.68, rest));
        float tipMist = smoothstep(0.60, 0.98, ageNorm);

        // Continuous brand palette flowing head -> tail.
        float arcNorm = clamp(bestArc / 190.0, 0.0, 1.0);
        float colorPhase = (calm ? 0.0 : waveTime * 0.16) + arcNorm * 0.46
            + (calm ? 0.0 : 0.05 * sin(bestArc * 0.047 - waveTime * 2.0));
        float3 baseCol = samplePalette(u, colorPhase);
        float3 shiftCol = samplePalette(u, colorPhase + 0.14);
        float3 col = mix(baseCol, shiftCol, 0.35 + 0.25 * causticWave);

        float headWhite = headCap * ((u.lightMode != 0) ? 0.42 : 0.62);
        col = mix(col, float3(1.0), headWhite);
        float colLuma = dot(col, float3(0.2126, 0.7152, 0.0722));
        col = mix(col, float3(colLuma), tipMist * 0.20);

        float filamentGain = ((u.lightMode != 0) ? 0.16 : 0.30) + 0.25 * trail.speedNorm;
        float rimGain = (u.lightMode != 0) ? 0.22 : 0.38;
        float auraGain = (u.lightMode != 0) ? 0.78 : 1.0;
        col += float3(1.0) * (filament * filamentGain + rim * rimGain);

        if (emeraldS >= 0.0) {
            float dg = (arcNorm - emeraldS) / 0.18;
            float emeraldCrest = exp(-(dg * dg));
            col += float3(0.16, 0.95, 0.52) * (emeraldCrest * 0.55 * (rim + 0.40 * aura));
        }

        float silkAlpha = (aura * auraGain * 0.62 + filament * 0.30 + rim * 0.80)
            * fade * silkPresence * silkArcFade;

        // --- Resting cursor ember (borderless soft lume glow, zero ring) -----
        // Fades completely to 0 while moving so ONLY the razor-sharp silk line
        // renders during motion. When the mouse rests (hands on keyboard), a
        // quiet, borderless radial lume glow breathes softly beneath the cursor
        // tip — radially symmetric, zero hard ring, zero transition seam.
        // The ember rises with `restAmount`, which is the same continuous curve
        // that quiets the ribbon, so stopping is a cross-fade between two smooth
        // lights rather than a swap. It deliberately does NOT also gate on
        // `silkArcFade`: suppressing it until the arc collapses put a dip in the
        // hand-off, and the ribbon's own age fade already dissolves it.
        float idleT = calm ? 0.0 : t;
        float breath = calm ? 0.0 : sin(idleT * 6.2831853 * 0.45);
        float emberR = max(pearlR * 0.72 + 0.8 * breath, 2.0);
        float softEmber = exp(-pow(dHead / emberR, 1.65)) * 0.64;
        float emberCore = exp(-pow(dHead / max(emberR * 0.38, 1.0), 1.85)) * 0.44;
        float emberGlow = (softEmber + emberCore) * (1.0 - smoothstep(24.0, 34.0, dHead));
        float emberPresence = smoothstep(0.22, 0.96, rest);
        float pearlAlpha = emberGlow * emberPresence * ((u.lightMode != 0) ? 0.50 : 0.62);

        float3 pearlCol = mix(samplePalette(u, colorPhase + 0.08), float3(1.0), 0.48 * emberCore);
        float totalWeight = max(silkAlpha + pearlAlpha, 1e-4);
        float3 mixedCol = (col * silkAlpha + pearlCol * pearlAlpha) / totalWeight;

        if (u.lightMode != 0) {
            float luma = dot(mixedCol, float3(0.2126, 0.7152, 0.0722));
            mixedCol = clamp(mix(float3(luma), mixedCol, 1.24) * 0.92, 0.0, 1.0);
        }

        float maxAlpha = (!timed) ? ((u.lightMode != 0) ? 0.56 : 0.70) : ((u.lightMode != 0) ? 0.68 : 0.82);
        float envelope = envIn * envOut * breathe * styleGain;
        float alpha = clamp((silkAlpha + pearlAlpha) * envelope, 0.0, maxAlpha);

        if (u.edrHeadroom > 1.0) {
            float3 outCol = srgbToLinear(clamp(mixedCol, 0.0, 1.0));
            float headroom = clamp(u.edrHeadroom, 1.0, 1.65);
            float specularMask = clamp(rim * headCap * 0.95 + filament * 0.35 + emberCore * emberPresence * 0.45, 0.0, 1.0);
            outCol *= 1.0 + (headroom - 1.0) * specularMask;
            return float4(outCol * alpha, alpha);
        }
        return float4(mixedCol * alpha, alpha);
    }

    fragment float4 causticFragment(
        VertexOut in [[stage_in]],
        constant Uniforms& u [[buffer(0)]],
        constant PointerTrail& trail [[buffer(1)]]
    ) {
        // Four-way dispatch on the signed `notchScale` slot:
        //   <= -100 live window halo (value = -(100 + backing scale))
        //   > 0     tight camera-notch halo (value = backing scale)
        //   < 0     pointer halo (value = -backing scale)
        //   == 0    full-perimeter bezel wash
        if (u.notchScale <= -100.0) {
            return windowFragment(in, u);
        }
        if (u.notchScale > 0.0) {
            return notchFragment(in, u);
        }
        if (u.notchScale < 0.0) {
            return pointerFragment(in, u, trail);
        }

        float2 px = in.uv * u.resolution;
        float2 halfRes = u.resolution * 0.5;
        // Clip-space +Y is the top of the screen, so +halfRes.y is the top bezel:
        // that is where the MacBook camera housing lives.
        float2 p = px - halfRes;
        float minDim = min(u.resolution.x, u.resolution.y);

        // Screen + notch signed distance. Negative inside the glass, 0 on the
        // bezel/notch contour, positive outside the glass or inside the housing.
        float cornerR = u.cornerRadius > 0.0 ? u.cornerRadius : (minDim * 0.032);
        float dOuter = sdRoundedBox(p, halfRes, cornerR);
        float dScreen = dOuter;
        float dNotch = 1e6;
        float notchProximity = 0.0;
        bool notched = (u.notchRect.y > 0.0 && u.notchRect.z > 0.0);

        if (notched) {
            float2 notchCenter = float2(u.notchRect.x, halfRes.y);
            float2 notchHalfSize = float2(u.notchRect.y * 0.5, u.notchRect.z);
            float notchR = u.notchRect.w;
            dNotch = sdRoundedBox(p - notchCenter, notchHalfSize, notchR);
            float shoulderK = max(notchR * 0.85, 1.0);
            dScreen = smax(dOuter, -dNotch, shoulderK);

            // Discard pixels strictly inside the camera housing cutout.
            if (-dNotch > dOuter && dScreen > 1.5) {
                return float4(0.0);
            }

            // Refine ribbon spill around the notch so it stays jewel-like above
            // top-center app chrome.
            notchProximity = 1.0 - smoothstep(0.0, u.notchRect.z * 2.2, max(dNotch, 0.0));
        }

        // Distance inward from the bezel (0 at edge, positive going inward).
        float edgeDist = max(0.0, -dScreen);
        float normDist = edgeDist / minDim;

        // Early out for the clear center of the screen (well past visible falloff even on XDR).
        if (normDist > 0.22) {
            return float4(0.0);
        }

        // Seamless angle around the screen perimeter.
        float theta = atan2(p.y, p.x);
        float t = u.time;

        // --- Semantic choreography -------------------------------------------
        // atan2(p.x, p.y) reads 0 at top-center (the camera housing), 0.5 at the
        // left/right midpoints and 1 at bottom-center. abs() folds its branch cut
        // onto the bottom-center, so the field is continuous all the way round
        // and left/right symmetric: no left-bezel seam.
        float topDist = clamp(abs(atan2(p.x, p.y)) / 3.14159265, 0.0, 1.0);
        bool timed = (u.duration >= 0.0);
        float progress = timed ? clamp(t / max(u.duration, 0.01), 0.0, 1.0) : clamp(t / 2.4, 0.0, 1.0);
        int style = u.motionStyle;
        bool greenlight = (style == 3) || (u.greenlightTime >= 0.0);
        // Error recoils on a slower, deeper wave cadence than the other cues.
        float waveTime = (style == 2) ? t * 0.62 : t;
        float styleWeight = 1.0;
        float styleEnvelope = 1.0;
        float crest = 0.0;

        // Smooth Apple-style bloom in and dissolve out (or gentle continuous breath when duration < 0).
        float envIn;
        float envOut;
        float breathe;
        if (!timed) {
            envIn = smoothstep(0.0, 0.35, t);
            envOut = 1.0;
            breathe = 0.86 + 0.14 * sin(t * 2.4);
        } else {
            envIn = smoothstep(0.0, 0.19, progress);
            envOut = 1.0 - smoothstep(0.69, 1.0, progress);
            breathe = 0.89 + 0.11 * sin(progress * 6.2831853 * 1.25);
        }

        if (style == 1) {
            // Approval: a polite lub-dub at the notch and shoulders, while the
            // whole screen still glows.
            if (timed && u.reduceMotion == 0) {
                float d1 = (progress - 0.24) / 0.055;
                float d2 = (progress - 0.58) / 0.065;
                float lub = exp(-(d1 * d1));
                float dub = exp(-(d2 * d2));
                styleEnvelope *= 1.0 + 0.42 * lub + 0.26 * dub;
            }
            styleWeight = mix(0.72, 1.22, 1.0 - smoothstep(0.0, 0.75, topDist));
        } else if (style == 2) {
            // Error: a fast recoil that settles heavily into the lower bezel.
            if (timed) {
                envIn = smoothstep(0.0, 0.11, progress);
                envOut = 1.0 - smoothstep(0.55, 1.0, progress);
            }
            styleWeight = mix(0.78, 1.18, smoothstep(0.25, 1.0, topDist));
        }

        if (greenlight) {
            // Touch ID greenlight: a crest sweeps diagonally out of the top-right
            // corner, boosting the rim and luminance as it passes.
            float2 origin = float2(halfRes.x, halfRes.y);
            float diag = length(p - origin) / max(length(u.resolution), 1.0);
            float front = (u.greenlightTime >= 0.0) ? (u.greenlightTime * 1.55) : (progress * 1.55);
            float df = (diag - front) / 0.09;
            crest = exp(-(df * df));
        }

        // Wave along the bezel. Every `theta` multiplier MUST be an integer so
        // the `atan2` branch cut at ±pi (middle of the left edge) is C∞ seamless.
        float wave1 = sin(theta * 3.0 - waveTime * 1.85 + sin(theta * 2.0 + waveTime * 1.05) * 1.0);
        float wave2 = cos(theta * 4.0 + waveTime * 2.35 - normDist * 22.0);

        // Ribbon thickness, caustic filaments, bright rim and palette phase.
        float liquidWidth;
        float causticPattern;
        float caustic2;
        float rim = exp(-pow(normDist / 0.0062, 1.85));
        float colorPhase;

        if (u.reduceMotion != 0) {
            // Still life: no breathing, no travelling waves, no spin. The inner
            // bloom and dissolve envelopes are preserved so cues stay legible.
            breathe = 1.0;
            wave1 = 0.0;
            wave2 = 0.0;
            liquidWidth = 0.036 * mix(1.0, 0.65, notchProximity) * (0.72 + 0.28 * envIn);
            colorPhase = (theta / 6.2831853) + normDist * 0.45;
            causticPattern = 0.22;
            caustic2 = 0.14;
        } else {
            liquidWidth = (0.033 + 0.014 * (0.5 + 0.5 * wave1) + 0.006 * wave2) * (0.58 + 0.42 * envIn);
            liquidWidth *= mix(1.0, 0.65, notchProximity);
            causticPattern = pow(0.5 + 0.5 * sin(theta * 5.0 + waveTime * 2.6 + wave1 * 1.8 - normDist * 44.0), 4.0);
            caustic2 = pow(0.5 + 0.5 * cos(theta * 8.0 - waveTime * 3.5 + wave2 * 1.5 + normDist * 34.0), 5.0);
            colorPhase = (theta / 6.28318530718) + waveTime * 0.22 + wave1 * 0.075 + normDist * 1.25;
        }

        float envelope = envIn * envOut * breathe * styleEnvelope * styleWeight;
        float outerAura = exp(-pow(normDist / max(liquidWidth, 0.0035), 1.4));

        // Light Mode keeps pale palettes legible on bright white windows: the
        // additive white blowout is dialled back and the chromatic body deepened.
        float filamentGain = (u.lightMode != 0) ? 0.18 : 0.36;
        float rimGain = (u.lightMode != 0) ? 0.22 : 0.40;
        float auraGain = (u.lightMode != 0) ? 0.82 : 1.0;

        // Palette sampling with a phase warp.
        float3 baseCol = samplePalette(u, colorPhase);
        float3 shiftCol = samplePalette(u, colorPhase + 0.16 + wave2 * 0.065);
        float3 col = mix(baseCol, shiftCol, 0.38 + 0.30 * causticPattern);

        // Sheen, sparkle and the greenlight crest.
        float filament = (causticPattern * 0.55 + caustic2 * 0.45) * exp(-normDist / 0.030);
        col += float3(1.0) * (filament * filamentGain + rim * rimGain);
        col += float3(0.16, 0.95, 0.52) * (crest * 0.45);

        if (u.lightMode != 0) {
            // Lift saturation and contrast so pale palettes never wash out.
            float luma = dot(col, float3(0.2126, 0.7152, 0.0722));
            col = clamp(mix(float3(luma), col, 1.24) * 0.92, 0.0, 1.0);
        }

        float alpha = clamp((outerAura * auraGain * 0.68 + filament * 0.34 + rim * 0.52) * envelope, 0.0, 0.90);
        alpha = clamp(alpha + crest * 0.22 * clamp(outerAura + rim, 0.0, 1.0), 0.0, 0.90);

        // Crisp anti-aliasing on the notch border only; the outer display corner
        // stays flush to the glass.
        if (notched && dScreen > 0.0 && -dNotch > dOuter) {
            alpha *= 1.0 - smoothstep(0.0, 1.5, dScreen);
        }

        if (u.edrHeadroom > 1.0) {
            // Perceptual sRGB first, then linearise and lift only the highlights.
            float3 outCol = srgbToLinear(clamp(col, 0.0, 1.0));
            float headroom = clamp(u.edrHeadroom, 1.0, 1.75);
            float specularMask = clamp(rim * 0.78 + filament * 0.55, 0.0, 1.0);
            outCol *= 1.0 + (headroom - 1.0) * specularMask;
            return float4(outCol * alpha, alpha);
        }
        // SDR: premultiplied alpha for seamless compositing over the desktop.
        return float4(col * alpha, alpha);
    }
    """

    // MARK: - Render

    /// Everything a pass resolves once and the surface factory, the loop and the
    /// hot-plug rebuild all share, plus the lazily compiled EDR pipeline.
    final class RenderEnvironment {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let vertexFunction: MTLFunction
        let fragmentFunction: MTLFunction
        let sdrPipeline: MTLRenderPipelineState
        let sharingType: NSWindow.SharingType
        let reduceMotion: Bool
        let lowPowerMode: Bool
        let colorCount: Int32
        /// Semantic choreography for this aura (completion / approval / error).
        let motionStyle: AuraMotionStyle
        /// Light Mode optical tuning: dial back additive white, deepen the body.
        let lightMode: Bool
        /// Resolved Force Touch feedback for this aura.
        let hapticsEnabled: Bool
        /// Agent label for window diagnostics (`kCGWindowName` / `PulseLog.debug`).
        let agent: String
        /// Compiled only for EDR-capable hardware, and only when needed, so a
        /// display hot-plugged mid-`--hold` can pull it in. Reused on every rebuild.
        var edrPipeline: MTLRenderPipelineState?

        init(
            device: MTLDevice,
            queue: MTLCommandQueue,
            vertexFunction: MTLFunction,
            fragmentFunction: MTLFunction,
            sdrPipeline: MTLRenderPipelineState,
            sharingType: NSWindow.SharingType,
            reduceMotion: Bool,
            lowPowerMode: Bool,
            colorCount: Int32,
            motionStyle: AuraMotionStyle,
            lightMode: Bool,
            hapticsEnabled: Bool,
            agent: String
        ) {
            self.device = device
            self.queue = queue
            self.vertexFunction = vertexFunction
            self.fragmentFunction = fragmentFunction
            self.sdrPipeline = sdrPipeline
            self.sharingType = sharingType
            self.reduceMotion = reduceMotion
            self.lowPowerMode = lowPowerMode
            self.colorCount = colorCount
            self.motionStyle = motionStyle
            self.lightMode = lightMode
            self.hapticsEnabled = hapticsEnabled
            self.agent = agent
        }
    }

    static func render(palette: [RGB], options: ScreenEdgeGlowActuator.Options) -> Bool {
        guard !palette.isEmpty else { return false }
        guard let environment = prepareEnvironment(palette: palette, options: options) else { return false }
        let surfaces = options.resolvedSurfaces

        // A window-locked halo is the one mode that does not need a full display:
        // it frames the agent's own window wherever it happens to be.
        let selected = DisplayTarget.selectScreens(from: NSScreen.screens, target: options.display)
            .filter { $0.frame.width > 1 && $0.frame.height > 1 }

        guard options.display == .window || surfaces.contains(.window) || !selected.isEmpty else {
            PulseLog.warn("metal: no drawable screens; falling back to aurora")
            return false
        }

        // Resolve the tracked window once per cue. A host-pinned identity (Agent
        // Lume.app) may fall back to the frontmost qualifying window; a hook keeps
        // the ancestor / AGENT_LUME_WINDOW_PID walk it has always used.
        let windowTarget = surfaces.contains(.window) ? resolveTrackedWindow(options) : nil

        let buildItems: () -> [RenderItem] = {
            buildSurfaces(
                environment,
                display: options.display,
                shape: options.shape,
                hold: options.hold,
                surfaces: options.surfaces,
                windowTarget: windowTarget
            )
        }

        let items = buildItems()

        guard !items.isEmpty else {
            PulseLog.warn("metal: no drawable screens; falling back to aurora")
            return false
        }

        // One tracker for the whole cue: the window identity resolved here is the
        // one every rebuilt surface keeps following.
        let windowTracker = windowTarget.flatMap { target in
            target.isTrackable ? WindowTracker(windowID: target.windowID) : nil
        }

        let duration = ScreenEdgeGlowActuator.playbackSeconds(options.durationMs)
        // Every pointer surface flows fluidly with and around the live cursor,
        // however many other surfaces share the cue.
        let tracksPointer = surfaces.contains(.pointer)
        let loop = RenderLoop(
            items: items,
            queue: environment.queue,
            startTime: CACurrentMediaTime(),
            loopDuration: options.hold ? 180.0 : (duration + 0.04),
            shaderDuration: options.hold ? -1.0 : Float(duration),
            fadeOutOnCancel: options.hold,
            reduceMotion: environment.reduceMotion,
            lowPowerMode: environment.lowPowerMode,
            colorCount: environment.colorCount,
            motionStyle: environment.motionStyle,
            lightMode: environment.lightMode,
            hapticsEnabled: environment.hapticsEnabled,
            palette: blendedPalette(paddedPalette(palette), approvedPalette()),
            rebuildItems: (options.hold || tracksPointer) ? buildItems : nil,
            trackPointer: tracksPointer,
            windowTracker: windowTracker
        )

        // A display hot-plug during a long `--hold` must rebuild surfaces without
        // touching hold state. The observer is removed on the way out, always.
        let screenObserver = observeScreenChanges(loop: loop, enabled: options.hold)
        defer {
            if let screenObserver {
                NotificationCenter.default.removeObserver(screenObserver)
            }
        }

        drive(loop, maxFramesPerSecond: items.map { $0.maxFramesPerSecond }.max() ?? 60)
        return loop.presentedFrames > 0
    }

    /// Process-wide cache of the compiled Metal shader library, command queue,
    /// and pipelines, keyed by GPU registry ID. Eliminates per-cue 1,035-line
    /// MSL compilation stalls on the main thread when cues start or supersede.
    private final class CompiledPipelineCache {
        let registryID: UInt64
        let device: MTLDevice
        let queue: MTLCommandQueue
        let vertexFunction: MTLFunction
        let fragmentFunction: MTLFunction
        let sdrPipeline: MTLRenderPipelineState
        var edrPipeline: MTLRenderPipelineState?

        init(
            device: MTLDevice,
            queue: MTLCommandQueue,
            vertexFunction: MTLFunction,
            fragmentFunction: MTLFunction,
            sdrPipeline: MTLRenderPipelineState
        ) {
            self.registryID = device.registryID
            self.device = device
            self.queue = queue
            self.vertexFunction = vertexFunction
            self.fragmentFunction = fragmentFunction
            self.sdrPipeline = sdrPipeline
        }
    }

    private static var cachedPipeline: CompiledPipelineCache?

    /// Device, shader library and SDR pipeline, resolved once and cached per
    /// GPU. Any failure logs and returns nil so the caller falls back to the
    /// CoreAnimation aurora border.
    ///
    /// Internal so the asynchronous `LumePlaybackController` can prepare exactly
    /// the same environment without going through the blocking render loop.
    static func prepareEnvironment(
        palette: [RGB],
        options: ScreenEdgeGlowActuator.Options
    ) -> RenderEnvironment? {
        guard let device = MTLCreateSystemDefaultDevice(),
              !NSScreen.screens.isEmpty else {
            PulseLog.warn("metal: no Metal device or display; falling back to aurora")
            return nil
        }

        let pipeline: CompiledPipelineCache
        if let existing = cachedPipeline, existing.registryID == device.registryID {
            pipeline = existing
        } else {
            guard let queue = device.makeCommandQueue() else {
                PulseLog.warn("metal: could not create command queue; falling back to aurora")
                return nil
            }
            let library: MTLLibrary
            do {
                library = try device.makeLibrary(source: causticShaderSource, options: nil)
            } catch {
                PulseLog.warn("metal: shader compile failed (\(error.localizedDescription)); falling back to aurora")
                return nil
            }
            guard let vert = library.makeFunction(name: "causticVertex"),
                  let frag = library.makeFunction(name: "causticFragment") else {
                PulseLog.warn("metal: shader functions missing; falling back to aurora")
                return nil
            }
            let sdrPipeline: MTLRenderPipelineState
            do {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vert
                desc.fragmentFunction = frag
                desc.colorAttachments[0].pixelFormat = .bgra8Unorm
                sdrPipeline = try device.makeRenderPipelineState(descriptor: desc)
            } catch {
                PulseLog.warn("metal: pipeline creation failed (\(error.localizedDescription)); falling back to aurora")
                return nil
            }
            let built = CompiledPipelineCache(
                device: device,
                queue: queue,
                vertexFunction: vert,
                fragmentFunction: frag,
                sdrPipeline: sdrPipeline
            )
            cachedPipeline = built
            pipeline = built
        }

        let env = RenderEnvironment(
            device: pipeline.device,
            queue: pipeline.queue,
            vertexFunction: pipeline.vertexFunction,
            fragmentFunction: pipeline.fragmentFunction,
            sdrPipeline: pipeline.sdrPipeline,
            sharingType: OverlayEtiquette.windowSharingType(),
            reduceMotion: OverlayEtiquette.liveReduceMotion(),
            lowPowerMode: OverlayEtiquette.liveLowPowerMode(),
            colorCount: Int32(min(palette.count, 8)),
            motionStyle: options.motionStyle,
            lightMode: OverlayEtiquette.liveLightMode(),
            hapticsEnabled: TrackpadHaptics.isEnabled(configEnabled: options.hapticsEnabled),
            agent: options.agent
        )
        env.edrPipeline = pipeline.edrPipeline
        return env
    }

    /// Composes one overlay surface set for a cue.
    ///
    /// A `nil` or empty `surfaces` list reproduces the v1.5.0 single-surface
    /// mapping exactly (`.window` paints the window halo, otherwise `shape` paints
    /// every selected screen). A non-empty list composes every requested surface
    /// into the same `[RenderItem]` array, so `[.notch, .pointer]` paints the
    /// camera halo and the cursor ribbon as one gesture. Called once up front and
    /// again after a mid-`--hold` display change.
    static func buildSurfaces(
        _ environment: RenderEnvironment,
        display: DisplayTarget,
        shape: AuraShape,
        hold: Bool,
        surfaces: [AuraSurface]? = nil,
        windowTarget: WindowLocator.TrackedWindow? = nil
    ) -> [RenderItem] {
        var requested = AuraSurface.resolved(surfaces, display: display, shape: shape)
        var items: [RenderItem] = []

        if requested == [.window] {
            let windowItems = buildWindowSurface(environment, target: windowTarget)
            if !windowItems.isEmpty {
                logOverlayWindows(windowItems, agent: environment.agent)
                return windowItems
            }
            // No ancestor window to lock onto: the perimeter bezel is the same
            // graceful degradation the single-surface `.window` target uses.
            requested = [.bezel]
        } else if requested.contains(.window) {
            items += buildWindowSurface(environment, target: windowTarget)
        }
        if requested.contains(.pointer) {
            items += buildPointerSurface(environment, hold: hold, display: display)
        }

        let profiles = selectedProfiles(display: display)
        let paintsPerimeter = requested.contains(.bezel) || requested.contains(.notch)
        if paintsPerimeter {
            ensureEDRPipeline(environment, needsEDR: profiles.contains { $0.profile.usesEDR })
        }
        for entry in profiles {
            let plan = AuraSurface.planned(requested, hasNotch: entry.profile.notch.isPresent)
            for surface in plan {
                if let item = makePerScreenItem(
                    environment,
                    surface: surface,
                    screen: entry.screen,
                    profile: entry.profile
                ) {
                    items.append(item)
                }
            }
        }
        logOverlayWindows(items, agent: environment.agent)
        return items
    }

    private static func logOverlayWindows(_ items: [RenderItem], agent: String) {
        guard PulseLog.verbose, !items.isEmpty else { return }
        let summary = items.map { item in
            let f = item.window.frame
            let mode = MetalAuraLayout.mode(forNotchScale: item.notchScale)
            return "\(mode)#\(item.window.windowNumber)@(\(Int(f.origin.x)),\(Int(f.origin.y)),\(Int(f.width))x\(Int(f.height)))"
        }.joined(separator: ", ")
        PulseLog.debug("overlay[\(agent)]: \(summary)")
    }

    /// Every drawable screen the display target selects, with its profile resolved
    /// once per build (a rebuild resolves it again, so hot-plug changes are seen).
    private static func selectedProfiles(
        display: DisplayTarget
    ) -> [(screen: NSScreen, profile: DisplayProfile)] {
        DisplayTarget.selectScreens(from: NSScreen.screens, target: display)
            .filter { $0.frame.width > 1 && $0.frame.height > 1 }
            .map { (screen: $0, profile: DisplayProfile.from(screen: $0)) }
    }

    /// One surface on one screen. `.bezel` covers the whole display; `.notch` is
    /// the tight camera-housing window. `.pointer` and `.window` are resolved once
    /// for the whole set, so they return nil here.
    private static func makePerScreenItem(
        _ environment: RenderEnvironment,
        surface: AuraSurface,
        screen: NSScreen,
        profile: DisplayProfile
    ) -> RenderItem? {
        switch surface {
        case .notch:
            guard let layout = NotchSurfaceLayout.resolve(screenFrame: screen.frame, profile: profile) else {
                return nil
            }
            return makeRenderItem(
                environment,
                surface: .notch,
                frame: layout.frame,
                profile: layout.profile,
                level: .statusBar,
                notchScale: Float(layout.profile.backingScaleFactor),
                screenFrame: screen.frame
            )
        case .bezel:
            return makeRenderItem(
                environment,
                surface: .bezel,
                frame: screen.frame,
                profile: profile,
                notchScale: 0,
                screenFrame: screen.frame
            )
        case .pointer, .window:
            return nil
        }
    }

    /// Stationary full-screen Metal surfaces for the `.pointer` surface (one per
    /// active display). Because the windows NEVER call `setFrameOrigin`, there
    /// is zero AppKit-vs-Metal swapchain tear at 120 Hz, and the cursor glides
    /// smoothly across monitors without rebuilding; pixels outside the cursor's
    /// reach early-out in 3 instructions.
    /// Builds one stationary full-screen Metal `.pointer` surface for `screen`.
    /// Used both at cue start and when a `.cursor`-targeted hold migrates the
    /// Pointer Ribbon cleanly onto another display as the cursor crosses over.
    static func makePointerRenderItem(
        _ environment: RenderEnvironment,
        screen: NSScreen,
        pointer: CGPoint = NSEvent.mouseLocation
    ) -> RenderItem {
        let profile = DisplayProfile.from(screen: screen)
        ensureEDRPipeline(environment, needsEDR: profile.usesEDR)
        let vector = PointerSurfaceLayout.shaderVector(
            pointerPoint: pointer,
            trailPoint: pointer,
            windowFrame: screen.frame,
            scale: profile.backingScaleFactor
        )
        // Seed the trail with the cursor's own calm pearl, so even a surface
        // that is never re-tracked this frame draws one honest point (the
        // tracker overwrites this on the first real frame).
        var item = makeRenderItem(
            environment,
            surface: .pointer,
            frame: screen.frame,
            profile: profile,
            level: .statusBar,
            notchVector: vector,
            notchScale: -Float(profile.backingScaleFactor),
            cornerRadiusOverride: 0,
            screenFrame: screen.frame
        )
        item.pointerTrail = PointerPathHistory(point: pointer).buildBuffer(screenFrame: screen.frame)
        return item
    }

    private static func buildPointerSurface(_ environment: RenderEnvironment, hold: Bool, display: DisplayTarget = .all) -> [RenderItem] {
        _ = hold
        let pointer = NSEvent.mouseLocation
        let allScreens = NSScreen.screens.filter { $0.frame.width > 1 && $0.frame.height > 1 }
        // A stationary cue only needs the display the pointer is actually on. Building
        // a full-screen Metal surface for EVERY attached display to paint a 22 pt ring
        // cost ~300 MB of IOSurfaces per cue and drove a 4608×2880 virtual display at
        // 60 Hz for the duration — the display target is meant to mean something.
        let screens = DisplayTarget.selectScreens(
            from: allScreens,
            target: display == .window ? .cursor : display
        )
        guard !screens.isEmpty else {
            PulseLog.warn("metal: no screens for the pointer halo; falling back to aurora")
            return []
        }
        return screens.map { screen in
            makePointerRenderItem(environment, screen: screen, pointer: pointer)
        }
    }

    /// Stationary full-screen Metal surfaces for the `.window` surface, one per
    /// active display. The tracked window's geometry rides in the uniform every
    /// frame, so the halo follows drags, resizes and display crossings at 120 Hz
    /// with zero `setFrameOrigin` and therefore zero AppKit/Metal swapchain tear.
    ///
    /// Empty when no window resolves, which lets the single-surface `.window`
    /// target fall back to the bezel exactly as it always has.
    private static func buildWindowSurface(
        _ environment: RenderEnvironment,
        target: WindowLocator.TrackedWindow? = nil
    ) -> [RenderItem] {
        guard let tracked = target ?? WindowLocator.resolveTargetWindow(),
              tracked.frameAppKit.width > 1, tracked.frameAppKit.height > 1 else {
            PulseLog.debug("metal: no ancestor window to lock onto")
            return []
        }
        let screens = NSScreen.screens.filter { $0.frame.width > 1 && $0.frame.height > 1 }
        guard !screens.isEmpty else {
            PulseLog.warn("metal: no screens for the window halo; falling back to aurora")
            return []
        }
        let profiles = screens.map { (screen: $0, profile: DisplayProfile.from(screen: $0)) }
        ensureEDRPipeline(environment, needsEDR: profiles.contains { $0.profile.usesEDR })
        return profiles.map { entry in
            let scale = entry.profile.backingScaleFactor
            // A live window is 12 pt of macOS glass, not the display's own corner.
            let vector = WindowSurfaceLayout.shaderVector(
                windowFrameAppKit: tracked.frameAppKit,
                screenFrameAppKit: entry.screen.frame,
                scale: scale
            )
            return makeRenderItem(
                environment,
                surface: .window,
                frame: entry.screen.frame,
                profile: entry.profile,
                level: .floating,
                notchVector: vector,
                notchScale: MetalAuraLayout.windowTrackingScale(backingScale: scale),
                cornerRadiusOverride: Float(12.0 * scale),
                screenFrame: entry.screen.frame
            )
        }
    }

    private static func ensureEDRPipeline(_ environment: RenderEnvironment, needsEDR: Bool) {
        guard environment.edrPipeline == nil, needsEDR else { return }
        if let cached = cachedPipeline,
           cached.registryID == environment.device.registryID,
           let edr = cached.edrPipeline {
            environment.edrPipeline = edr
            return
        }
        do {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = environment.vertexFunction
            desc.fragmentFunction = environment.fragmentFunction
            desc.colorAttachments[0].pixelFormat = .rgba16Float
            let built = try environment.device.makeRenderPipelineState(descriptor: desc)
            environment.edrPipeline = built
            if let cached = cachedPipeline, cached.registryID == environment.device.registryID {
                cached.edrPipeline = built
            }
        } catch {
            PulseLog.warn("metal: EDR pipeline unavailable (\(error.localizedDescription)); staying SDR")
            environment.edrPipeline = nil
        }
    }

    /// One click-through `CAMetalLayer` pinned to this display's pixel grid,
    /// corner radius and refresh ceiling. `frame` is the full display for a
    /// screen aura, or the agent's window for a window-locked halo.
    private static func makeRenderItem(
        _ environment: RenderEnvironment,
        surface: AuraSurface,
        frame: CGRect,
        profile: DisplayProfile,
        level: NSWindow.Level = .statusBar,
        notchVector: SIMD4<Float>? = nil,
        notchScale: Float = 0,
        cornerRadiusOverride: Float? = nil,
        screenFrame: CGRect? = nil
    ) -> RenderItem {
        let useEDR = profile.usesEDR && environment.edrPipeline != nil
        let pipeline = useEDR ? (environment.edrPipeline ?? environment.sdrPipeline) : environment.sdrPipeline

        let window = makeOverlayWindow(
            frame: frame,
            sharingType: environment.sharingType,
            level: level,
            surface: surface,
            agent: environment.agent
        )
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let metalLayer = CAMetalLayer()
        metalLayer.device = environment.device
        metalLayer.pixelFormat = useEDR ? .rgba16Float : .bgra8Unorm
        metalLayer.wantsExtendedDynamicRangeContent = useEDR
        if useEDR {
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        }
        metalLayer.displaySyncEnabled = true
        metalLayer.presentsWithTransaction = false
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = NSColor.clear.cgColor
        metalLayer.contentsScale = profile.backingScaleFactor
        metalLayer.frame = view.bounds
        metalLayer.drawableSize = profile.resolutionPx

        // AppKit layer-hosting contract: assign `layer` before `wantsLayer = true`
        // so AppKit does not treat the view as layer-backed and override scale.
        view.layer = metalLayer
        view.wantsLayer = true
        window.contentView = view
        // Sync layer bounds & drawableSize to the actual integer-snapped window
        // content bounds (e.g. a fractional 305 pt notch window that AppKit
        // snaps to 306 pt) so Metal never stretches the texture across pixels.
        let actualBounds = view.bounds
        metalLayer.frame = actualBounds
        metalLayer.drawableSize = CGSize(
            width: actualBounds.width * profile.backingScaleFactor,
            height: actualBounds.height * profile.backingScaleFactor
        )
        // If AppKit snapped a fractional notch window asymmetrically, adjust
        // the shader's local notch center offset so the halo stays pixel-locked
        // to the physical camera housing.
        var resolvedNotchVector = notchVector ?? profile.notch.uniformVector
        if surface == .notch {
            let midXDeltaPt = frame.midX - window.frame.midX
            if abs(midXDeltaPt) > 0.001 {
                resolvedNotchVector.x += Float(midXDeltaPt * profile.backingScaleFactor)
            }
        }
        window.orderFrontRegardless()

        return RenderItem(
            window: window,
            layer: metalLayer,
            pipeline: pipeline,
            cornerRadiusPx: cornerRadiusOverride ?? profile.cornerRadiusPx,
            notchVector: resolvedNotchVector,
            notchScale: notchScale,
            edrHeadroom: useEDR ? profile.edrHeadroom : 1.0,
            colorCount: environment.colorCount,
            maxFramesPerSecond: environment.lowPowerMode
                ? min(profile.maxFramesPerSecond, 60)
                : profile.maxFramesPerSecond,
            screenFrame: screenFrame ?? frame
        )
    }

    /// The palette repeated to fill the shader's eight `float4` slots.
    static func paddedPalette(_ palette: [RGB]) -> [SIMD4<Float>] {
        (0..<8).map { idx -> SIMD4<Float> in
            let rgb = palette[idx % palette.count]
            return SIMD4<Float>(Float(rgb.r), Float(rgb.g), Float(rgb.b), 1.0)
        }
    }

    /// Bright, luminous "greenlight" palette used when a `--hold` aura receives SIGUSR1 (approved).
    private static func approvedPalette() -> [SIMD4<Float>] {
        let approvedHexes = [
            "#30D158", // Apple vibrant greenlight
            "#86EFAC", // bright sunlit mint
            "#4ADE80", // electric light green
            "#BBF7D0", // luminous pale greenlight crest
            "#5AF57A", // vivid greenlight
            "#A7F3B8", // airy pastel green
            "#34E865", // bright go-green
            "#DCFCE7", // soft white-green highlight
        ]
        return (0..<8).map { idx -> SIMD4<Float> in
            let rgb = RGB(hex: approvedHexes[idx % approvedHexes.count]) ?? RGB(r: 0.13, g: 0.77, b: 0.37)
            return SIMD4<Float>(Float(rgb.r), Float(rgb.g), Float(rgb.b), 1.0)
        }
    }

    /// Palette sampler handed to the loop: crimson at `mix == 0`, greenlight at 1.
    private static func blendedPalette(
        _ padded: [SIMD4<Float>],
        _ approved: [SIMD4<Float>]
    ) -> (Float) -> [SIMD4<Float>] {
        { mix in
            let mixT = max(Float(0), min(Float(1), mix))
            guard mixT > 0 else { return padded }
            return (0..<8).map { idx in
                padded[idx] + (approved[idx] - padded[idx]) * mixT
            }
        }
    }

    /// Rebuilds surfaces when the display set changes, `--hold` only.
    private static func observeScreenChanges(loop: RenderLoop, enabled: Bool) -> NSObjectProtocol? {
        guard enabled else { return nil }
        return NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak loop] _ in
            loop?.markNeedsRebuild()
        }
    }

    /// Runs the loop to completion on the current thread, then tears down whatever
    /// surfaces are live at that moment.
    private static func drive(_ loop: RenderLoop, maxFramesPerSecond: Int) {
        if #available(macOS 14.0, *) {
            loop.begin()
            while !loop.isFinished {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
        } else {
            // macOS 13: paced run loop at the fastest attached display's ceiling.
            loop.runLegacy(maxFramesPerSecond: maxFramesPerSecond)
        }
        loop.stop()
        // Always tear down the *current* surfaces: a hot-plug rebuild replaced
        // `loop.items`, so an initial local array would close stale windows.
        loop.closeAllWindows()
    }

    // MARK: - Frame rendering

    /// Everything one frame needs that stays constant for a whole pass. Shared by
    /// the blocking render loop and the asynchronous playback controller, so the
    /// `CausticUniforms` payload is written in exactly one place.
    struct FrameContext {
        let queue: MTLCommandQueue
        /// Shifted forward on wake so sleep time never counts against a hold.
        var startTime: CFTimeInterval
        let shaderDuration: Float
        /// Re-read from `OverlayEtiquette.liveReduceMotion()` every frame, so
        /// toggling Reduce Motion calms a live ribbon immediately.
        var reduceMotion: Bool
        let lightMode: Bool
        let motionStyle: AuraMotionStyle
        let palette: (Float) -> [SIMD4<Float>]
    }

    /// Real-path cursor recorder for every pointer surface. Shared by both
    /// drivers so a pointer halo feels identical however the cue was started.
    ///
    /// One `PointerPathHistory` instance carries the de-jittered head, the last
    /// 24 real samples, the silk relaxation and the two damped scalars; this
    /// class only samples the cursor at the display cadence, converts the path
    /// into each display's own point space and writes the fixed 416-byte payload.
    final class PointerTracker {
        private var history = PointerPathHistory()
        private var lastTrailTime: CFTimeInterval = 0
        private var started = false

        /// Samples the cursor once per frame and rewrites every pointer item's
        /// trail payload in place. Only pointer-mode surfaces are touched, so
        /// notch, bezel and live-window items are never disturbed.
        func update(items: inout [RenderItem], now: CFTimeInterval, reduceMotion: Bool) {
            let pointer = NSEvent.mouseLocation
            let dt = (lastTrailTime > 0) ? max(0.0, min(now - lastTrailTime, 0.1)) : (1.0 / 120.0)
            lastTrailTime = now
            if !started {
                history.reset(to: pointer)
                started = true
            }
            if reduceMotion {
                history.reset(to: pointer)
            } else {
                history.advance(to: pointer, dt: dt)
            }

            for index in items.indices where MetalAuraLayout.mode(forNotchScale: items[index].notchScale) == .pointer {
                let scale = CGFloat(max(1.0, -items[index].notchScale))
                // Legacy slot kept in lockstep for the CA fallback and for
                // surface-composition tests: live tip plus the oldest sample.
                items[index].notchVector = PointerSurfaceLayout.shaderVector(
                    pointerPoint: history.head,
                    trailPoint: history.tail,
                    windowFrame: items[index].screenFrame,
                    scale: scale
                )
                items[index].cornerRadiusPx = 0
                items[index].pointerTrail = history.buildBuffer(screenFrame: items[index].screenFrame)
            }
        }
    }

    /// Follows one tracked window for the life of a cue.
    ///
    /// One `CGWindowListCopyWindowInfo(.optionIncludingWindow)` query per frame
    /// (~0.08 ms) feeds the pure `WindowFrameSmoother`, whose 14 ms time constant
    /// erases one-frame window-server quantisation while staying inside one 120 Hz
    /// refresh of the real window. The geometry lands in each display's
    /// `notchRect`; a minimized, closed, hidden or Space-switched window ramps
    /// `visibility` to 0 over 140 ms so the halo dissolves instead of freezing as
    /// a ghost rectangle.
    final class WindowTracker {
        let windowID: CGWindowID
        private var smoother = WindowFrameSmoother()
        private var lastSampleTime: CFTimeInterval = 0

        init(windowID: CGWindowID) {
            self.windowID = windowID
        }

        /// True for a surface in live-window mode (`notchScale <= -100`).
        static func isWindowItem(_ item: RenderItem) -> Bool {
            MetalAuraLayout.mode(forNotchScale: item.notchScale) == .window
        }

        /// Samples the window once per frame and rewrites every window item's
        /// payload in place. Pointer, notch and bezel items are never touched.
        func update(items: inout [RenderItem], now: CFTimeInterval) {
            guard items.contains(where: WindowTracker.isWindowItem) else { return }
            let dt: TimeInterval
            if lastSampleTime > 0 {
                dt = max(0.0, min(now - lastSampleTime, 0.1))
            } else {
                dt = 1.0 / 120.0
            }
            lastSampleTime = now

            let frame = smoother.advance(target: WindowLocator.liveWindowFrame(for: windowID), dt: dt)
            let visibility = smoother.visibility
            for index in items.indices where WindowTracker.isWindowItem(items[index]) {
                let screenFrame = items[index].screenFrame
                let overlaps = frame.map {
                    WindowSurfaceLayout.intersectsScreen(windowFrameAppKit: $0, screenFrameAppKit: screenFrame)
                } ?? false
                let scale = MetalAuraLayout.windowBackingScale(fromNotchScale: items[index].notchScale)
                if let frame, overlaps {
                    items[index].notchVector = WindowSurfaceLayout.shaderVector(
                        windowFrameAppKit: frame,
                        screenFrameAppKit: screenFrame,
                        scale: scale,
                        visibility: visibility
                    )
                } else {
                    items[index].notchVector = SIMD4<Float>(0, 0, 0, 0)
                }
                items[index].visibility = visibility
            }
        }
    }

    /// Resolves the window a `.window` surface frames, honouring `targetWindowID`.
    ///
    /// `nil` keeps the CLI's ancestor / `AGENT_LUME_WINDOW_PID` resolution. A host
    /// (Agent Lume.app) can pin an exact `CGWindowID`; passing `kCGNullWindowID`
    /// asks for the frontmost qualifying window instead — that is how an agent URL
    /// frames the user's active editor without needing Accessibility permission.
    static func resolveTrackedWindow(
        _ options: ScreenEdgeGlowActuator.Options
    ) -> WindowLocator.TrackedWindow? {
        ScreenEdgeGlowActuator.resolvedWindowTarget(options)
    }

    /// Draws one surface's frame. `alpha` is the window-level dissolve (1 while
    /// playing), `mix` blends crimson to greenlight, and `greenlightTime` stays
    /// negative until an approval morph starts. Returns `true` only when a
    /// drawable was acquired and the command buffer was committed.
    @discardableResult
    static func drawFrame(
        _ item: RenderItem,
        context: FrameContext,
        now: CFTimeInterval,
        mix: Float = 0,
        alpha: CGFloat = 1,
        greenlightTime: Float = -1
    ) -> Bool {
        // Raise the window only once there is something to show. Setting alpha first
        // meant a nil or stalled drawable still put a fully-opaque, empty window on
        // screen — which is the CoreAnimation fence timeout seen at aura onset. A
        // fade-out must always land, even when no drawable arrives.
        guard let drawable = item.layer.nextDrawable(),
              let cmdBuf = context.queue.makeCommandBuffer() else {
            if alpha <= 0 {
                item.revealState.desiredAlpha = 0
                item.revealState.revealed = false
                item.revealState.revealScheduled = false
                item.window.alphaValue = 0
            }
            return false
        }

        let size = item.layer.drawableSize
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else {
            if alpha <= 0 {
                item.revealState.desiredAlpha = 0
                item.revealState.revealed = false
                item.revealState.revealScheduled = false
                item.window.alphaValue = 0
            }
            return false
        }

        let colors = context.palette(mix)
        // During the approval morph the shader takes over the choreography:
        // style 3 plus a live greenlight clock drives the emerald crest.
        let style: Int32 = greenlightTime >= 0 ? AuraMotionStyle.greenlight.rawValue : context.motionStyle.rawValue
        // A dissolving window rides in on the sign of `edrHeadroom` so the
        // 192-byte layout stays untouched:
        //   SDR fade -> -visibility in [-1, 0)
        //   EDR fade -> -(1 + visibility) < -1, preserving linear sRGB->linear output
        let edrHeadroom: Float
        if WindowTracker.isWindowItem(item), item.visibility < 0.999 {
            let v = max(item.visibility, 0.001)
            edrHeadroom = (item.edrHeadroom > 1.0) ? -(1.0 + v) : -v
        } else {
            edrHeadroom = item.edrHeadroom
        }
        var uniforms = CausticUniforms(
            resolution: SIMD2<Float>(Float(size.width), Float(size.height)),
            time: Float(now - context.startTime),
            duration: context.shaderDuration,
            colorCount: item.colorCount,
            reduceMotion: context.reduceMotion ? 1 : 0,
            edrHeadroom: edrHeadroom,
            cornerRadius: item.cornerRadiusPx,
            notchRect: item.notchVector,
            motionStyle: style,
            lightMode: context.lightMode ? 1 : 0,
            greenlightTime: greenlightTime,
            notchScale: item.notchScale,
            c0: colors[0], c1: colors[1], c2: colors[2], c3: colors[3],
            c4: colors[4], c5: colors[5], c6: colors[6], c7: colors[7]
        )
        encoder.setRenderPipelineState(item.pipeline)
        encoder.setFragmentBytes(&uniforms, length: MetalAuraLayout.uniformsStride, index: 0)
        // The real-path trail rides beside the 192-byte uniform block. Non-pointer
        // surfaces carry an empty buffer, which the shader never reads.
        var trail = item.pointerTrail
        encoder.setFragmentBytes(&trail, length: MetalAuraLayout.pointerTrailStride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        let reveal = item.revealState
        reveal.desiredAlpha = alpha
        if alpha <= 0 {
            reveal.revealed = false
            reveal.revealScheduled = false
            cmdBuf.present(drawable)
            cmdBuf.commit()
            item.window.alphaValue = 0
            return true
        }

        if !reveal.revealed && !reveal.revealScheduled {
            reveal.isCancelled = false
            reveal.revealScheduled = true
            let window = item.window
            cmdBuf.addScheduledHandler { _ in
                DispatchQueue.main.async {
                    reveal.revealScheduled = false
                    let onRevealed = reveal.onRevealed
                    reveal.onRevealed = nil
                    guard !reveal.isCancelled, window.isVisible, reveal.desiredAlpha > 0 else {
                        onRevealed?()
                        return
                    }
                    reveal.revealed = true
                    window.alphaValue = reveal.desiredAlpha
                    onRevealed?()
                }
            }
        }
        cmdBuf.present(drawable)
        cmdBuf.commit()
        if reveal.revealed {
            item.window.alphaValue = alpha
        }
        return true
    }

    // MARK: - Frame pacing

    /// Main-thread render clock. Drives every surface from per-surface display
    /// links (macOS 14+) or a capped run loop (macOS 13), with a 50 ms watchdog
    /// that guarantees termination even if a display stops delivering callbacks.
    private final class RenderLoop {
        private struct Phase {
            var mix: Float
            var alpha: CGFloat
            var done: Bool
            /// Seconds into the greenlight morph, or -1 when it has not started.
            var greenlightTime: Float = -1
        }

        var items: [RenderItem]
        let queue: MTLCommandQueue
        let startTime: CFTimeInterval
        let loopDuration: TimeInterval
        let shaderDuration: Float
        let fadeOutOnCancel: Bool
        let reduceMotion: Bool
        let lowPowerMode: Bool
        let colorCount: Int32
        let motionStyle: AuraMotionStyle
        let lightMode: Bool
        let hapticsEnabled: Bool
        let palette: (Float) -> [SIMD4<Float>]
        /// Rebuilds the surfaces after a display hot-plug (`--hold` only).
        let rebuildItems: (() -> [RenderItem])?
        /// Whether every frame re-reads `NSEvent.mouseLocation` to drive the
        /// pointer halo (`--shape pointer --hold` only).
        let trackPointer: Bool
        /// Follows the `.window` surface's tracked `CGWindowID` every frame.
        let windowTracker: WindowTracker?

        private var fadeStart: CFTimeInterval?
        private var approved = false
        /// The greenlight tick fires exactly once per aura, on the frame the hold
        /// first learns it was approved.
        private var greenlightHapticFired = false
        private(set) var isFinished = false
        /// Number of frames whose drawable was acquired and command buffer committed.
        private(set) var presentedFrames = 0
        /// Set by the main-thread screen-parameters observer, consumed by the ticks.
        private var needsRebuild = false
        private var screenTopology = ScreenTopologyFingerprint.current()

        private var watchdog: Timer?
        /// Keeps display-link targets alive for the loop's lifetime (macOS 14+).
        private var linkTargets: [NSObject] = []
        /// Invalidates every display link on teardown (macOS 14+).
        private var teardownLinks: (() -> Void)?
        /// Timestamp of the last display-link frame per surface index; drives
        /// per-surface stall detection so a healthy panel never hides a dead link
        /// and live links are never double-driven during a dissolve.
        private var lastFrameTimes: [CFTimeInterval]
        /// Smoothed trailing cursor position (global AppKit pt) for the liquid wake.
        private let pointerTracker = PointerTracker()

        init(
            items: [RenderItem],
            queue: MTLCommandQueue,
            startTime: CFTimeInterval,
            loopDuration: TimeInterval,
            shaderDuration: Float,
            fadeOutOnCancel: Bool,
            reduceMotion: Bool,
            lowPowerMode: Bool,
            colorCount: Int32,
            motionStyle: AuraMotionStyle,
            lightMode: Bool,
            hapticsEnabled: Bool,
            palette: @escaping (Float) -> [SIMD4<Float>],
            rebuildItems: (() -> [RenderItem])? = nil,
            trackPointer: Bool = false,
            windowTracker: WindowTracker? = nil
        ) {
            self.items = items
            self.queue = queue
            self.startTime = startTime
            self.loopDuration = loopDuration
            self.shaderDuration = shaderDuration
            self.fadeOutOnCancel = fadeOutOnCancel
            self.reduceMotion = reduceMotion
            self.lowPowerMode = lowPowerMode
            self.colorCount = colorCount
            self.motionStyle = motionStyle
            self.lightMode = lightMode
            self.hapticsEnabled = hapticsEnabled
            self.palette = palette
            self.rebuildItems = rebuildItems
            self.trackPointer = trackPointer
            self.windowTracker = windowTracker
            self.lastFrameTimes = Array(repeating: 0, count: items.count)
        }

        deinit {
            stop()
        }

        func begin() {
            if #available(macOS 14.0, *) {
                attachLinks()
            }

            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
                guard let self else {
                    timer.invalidate()
                    return
                }
                if self.watchdogTick() {
                    timer.invalidate()
                }
            }
            watchdog = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        func stop() {
            watchdog?.invalidate()
            watchdog = nil
            teardownLinks?()
            teardownLinks = nil
            linkTargets.removeAll()
        }

        /// Asked (on the main thread) to rebuild every surface after a display change.
        func markNeedsRebuild() {
            needsRebuild = true
        }

        /// Closes every live surface, using the current (possibly rebuilt) set.
        func closeAllWindows() {
            MetalBorderAura.closeWindows(items)
            items = []
        }

        @available(macOS 14.0, *)
        private func attachLinks() {
            var links: [CADisplayLink] = []
            for index in items.indices {
                let target = DisplayLinkTarget(loop: self, index: index)
                let link = items[index].window.displayLink(
                    target: target,
                    selector: #selector(DisplayLinkTarget.onFrame(_:))
                )
                if lowPowerMode {
                    link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                }
                link.add(to: .main, forMode: .common)
                links.append(link)
                linkTargets.append(target)
            }
            teardownLinks = {
                for link in links { link.invalidate() }
            }
        }

        /// Swaps in freshly built surfaces. Hold state (`startTime`, `CancelFlag`,
        /// fade timing) is untouched; on a fully disconnected display set the new
        /// surface list is simply empty and the watchdog still ends the loop.
        private func rebuildIfNeeded() {
            guard needsRebuild else { return }
            needsRebuild = false
            let currentTopology = ScreenTopologyFingerprint.current()
            guard currentTopology != screenTopology else { return }
            screenTopology = currentTopology
            guard let rebuildItems else { return }

            teardownLinks?()
            teardownLinks = nil
            linkTargets.removeAll()

            MetalBorderAura.closeWindows(items)

            items = rebuildItems()
            // Re-apply live window geometry immediately: a rebuilt surface starts
            // from a snapshot and must not flash at the window's old position.
            updateWindowTracking(now: CACurrentMediaTime())
            if #available(macOS 14.0, *) {
                attachLinks()
            }
            // Force the watchdog to re-arm: with no surfaces there are no
            // display-link frames to prove the loop is alive.
            lastFrameTimes = Array(repeating: 0, count: items.count)
        }

        /// Samples the cursor once per frame, advances the smoothed liquid wake,
        /// and updates every stationary pointer surface's uniform payload in place.
        /// Zero `setFrameOrigin`, zero swapchain desync at 120 Hz.
        private func updatePointerTracking(now: CFTimeInterval) {
            guard trackPointer else { return }
            pointerTracker.update(items: &items, now: now, reduceMotion: reduceMotion)
        }

        /// Samples the tracked window once per frame and rewrites every window
        /// surface with its smoothed, display-local geometry. Also the only place
        /// the 140 ms disappear-fade is advanced, so a minimized or closed window
        /// dissolves instead of freezing as a ghost rectangle.
        private func updateWindowTracking(now: CFTimeInterval) {
            windowTracker?.update(items: &items, now: now)
        }

        /// Safety net: always enforces the hard deadline, and only renders surfaces
        /// whose display link has gone quiet (asleep/disconnected panel, or no link
        /// at all). A healthy display never sees duplicated frames from this path,
        /// even during a dissolve.
        @discardableResult
        func watchdogTick(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
            rebuildIfNeeded()
            guard !isFinished else { return true }
            if now - startTime >= loopDuration + 1.5 {
                isFinished = true
                return true
            }
            if items.isEmpty {
                if phase(at: now).done { isFinished = true }
                return isFinished
            }
            let staleLimit: CFTimeInterval = (fadeStart == nil) ? 0.2 : 0.08
            let stalled = items.indices.filter { index in
                let last = index < lastFrameTimes.count ? lastFrameTimes[index] : 0
                return last == 0 || (now - last) >= staleLimit
            }
            guard !stalled.isEmpty else {
                // Every surface's display link is delivering frames; they own
                // cancellation and dissolve too.
                return false
            }
            return tickSurfaces(stalled, now: now)
        }

        @discardableResult
        func tick(surfaceIndex: Int, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
            updatePointerTracking(now: now)
            updateWindowTracking(now: now)
            rebuildIfNeeded()
            guard !isFinished else { return true }
            if lastFrameTimes.indices.contains(surfaceIndex) {
                lastFrameTimes[surfaceIndex] = now
            }
            let phase = phase(at: now)
            fireGreenlightHapticIfNeeded(phase)
            if items.indices.contains(surfaceIndex) {
                draw(items[surfaceIndex], now: now, mix: phase.mix, alpha: phase.alpha, greenlightTime: phase.greenlightTime)
            }
            if phase.done { isFinished = true }
            return isFinished
        }

        @discardableResult
        func tickAll(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
            tickSurfaces(Array(items.indices), now: now)
        }

        @discardableResult
        private func tickSurfaces(_ indices: [Int], now: CFTimeInterval) -> Bool {
            updatePointerTracking(now: now)
            updateWindowTracking(now: now)
            rebuildIfNeeded()
            guard !isFinished else { return true }
            let phase = phase(at: now)
            fireGreenlightHapticIfNeeded(phase)
            for index in indices where items.indices.contains(index) {
                draw(items[index], now: now, mix: phase.mix, alpha: phase.alpha, greenlightTime: phase.greenlightTime)
            }
            if phase.done { isFinished = true }
            return isFinished
        }

        /// The `--hold` aura learned it was approved: one crisp alignment tap,
        /// exactly when the crimson starts morphing to greenlight.
        private func fireGreenlightHapticIfNeeded(_ phase: Phase) {
            guard phase.greenlightTime >= 0, !greenlightHapticFired else { return }
            greenlightHapticFired = true
            TrackpadHaptics.perform(.greenlight, enabled: hapticsEnabled)
        }

        /// Runs the macOS 13 run-loop fallback at the display's native ceiling.
        func runLegacy(maxFramesPerSecond: Int) {
            let ceiling = lowPowerMode ? min(maxFramesPerSecond, 60) : maxFramesPerSecond
            let interval = 1.0 / Double(max(60, ceiling))
            while !isFinished {
                tickAll()
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(interval))
            }
        }

        // MARK: State machine

        private func phase(at now: CFTimeInterval) -> Phase {
            // Hard watchdog deadline: never allow a hung overlay.
            if now - startTime >= loopDuration + 1.5 {
                return Phase(mix: 0, alpha: 0, done: true)
            }

            guard fadeOutOnCancel else {
                // Transient glow. A preemption (SIGTERM from a higher-priority aura)
                // dissolves crisply over 140 ms instead of snapping off.
                if let fadeStart {
                    let elapsed = max(0, now - fadeStart)
                    let fade = 1.0 - MetalBorderAura.smoothstep(0.0, 0.14, elapsed)
                    return Phase(mix: 0, alpha: CGFloat(max(0, fade)), done: elapsed >= 0.14)
                }
                if CancelFlag.shared.isCancelled {
                    self.fadeStart = now
                    return Phase(mix: 0, alpha: 1, done: false)
                }
                let expired = (now - startTime) >= loopDuration
                return Phase(mix: 0, alpha: 1, done: expired)
            }

            if fadeStart == nil {
                if CancelFlag.shared.isCancelled || (now - startTime) >= loopDuration {
                    fadeStart = now
                    approved = CancelFlag.shared.isApproved
                } else {
                    return Phase(mix: 0, alpha: 1, done: false)
                }
            }

            let elapsed = max(0, now - (fadeStart ?? now))
            if approved {
                // Crisp crimson -> bright greenlight morph over 180ms, brief luminous
                // hold, then a silky S-curve dissolve out by 860ms. `greenlightTime`
                // tells the shader where the emerald crest is.
                let total: TimeInterval = 0.86
                let mix = Float(MetalBorderAura.smoothstep(0.0, 0.18, elapsed))
                let fade = 1.0 - MetalBorderAura.smoothstep(0.34, total, elapsed)
                return Phase(
                    mix: mix,
                    alpha: CGFloat(max(0, fade)),
                    done: elapsed >= total,
                    greenlightTime: Float(elapsed)
                )
            }
            // Cancelled / denied: keep crimson and dissolve over 280ms.
            let total: TimeInterval = 0.28
            let fade = 1.0 - MetalBorderAura.smoothstep(0.0, total, elapsed)
            return Phase(mix: 0, alpha: CGFloat(max(0, fade)), done: elapsed >= total)
        }

        // MARK: Drawing

        private var frameContext: FrameContext {
            FrameContext(
                queue: queue,
                startTime: startTime,
                shaderDuration: shaderDuration,
                reduceMotion: reduceMotion,
                lightMode: lightMode,
                motionStyle: motionStyle,
                palette: palette
            )
        }

        private func draw(
            _ item: RenderItem,
            now: CFTimeInterval,
            mix: Float,
            alpha: CGFloat,
            greenlightTime: Float
        ) {
            if MetalBorderAura.drawFrame(
                item,
                context: frameContext,
                now: now,
                mix: mix,
                alpha: alpha,
                greenlightTime: greenlightTime
            ) {
                presentedFrames += 1
            }
        }
    }

    /// One display link per surface, so a 120 Hz built-in panel and a 60 Hz
    /// external display each render at their own native cadence.
    @available(macOS 14.0, *)
    private final class DisplayLinkTarget: NSObject {
        private weak var loop: RenderLoop?
        private let index: Int

        init(loop: RenderLoop, index: Int) {
            self.loop = loop
            self.index = index
        }

        @objc func onFrame(_ link: CADisplayLink) {
            _ = loop?.tick(surfaceIndex: index)
        }
    }

    // MARK: - Overlay plumbing

    /// Tears a surface set down without leaving a visible frame behind. Shared by
    /// the blocking loop, its hot-plug rebuild and the playback controller.
    static func closeWindows(_ items: [RenderItem]) {
        for item in items {
            item.revealState.isCancelled = true
            item.revealState.desiredAlpha = 0
            item.revealState.revealed = false
            item.revealState.revealScheduled = false
            let pending = item.revealState.onRevealed
            item.revealState.onRevealed = nil
            pending?()
            item.window.alphaValue = 0
            item.window.orderOut(nil)
            item.window.contentView = nil
            item.window.close()
        }
    }

    private static func makeOverlayWindow(
        frame: CGRect,
        sharingType: NSWindow.SharingType,
        level: NSWindow.Level,
        surface: AuraSurface,
        agent: String
    ) -> NSWindow {
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let cleanAgent = agent.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = "agent-lume:\(surface.rawValue):\(cleanAgent.isEmpty ? "default" : cleanAgent)"
        window.title = tag
        window.identifier = NSUserInterfaceItemIdentifier(tag)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.animationBehavior = .none
        window.ignoresMouseEvents = true
        window.level = level
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        // Start invisible: the first tick raises alpha, so a hold that is
        // cancelled during setup never flashes at full intensity for one frame.
        window.alphaValue = 0
        // Invisible in Zoom/Meet/recordings unless explicitly opted in.
        window.sharingType = sharingType
        return window
    }

    /// Apple-style smoothstep, shared with the playback controller's dissolve.
    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = max(0.0, min(1.0, (x - edge0) / max(edge1 - edge0, 0.0001)))
        return t * t * (3.0 - 2.0 * t)
    }
}
