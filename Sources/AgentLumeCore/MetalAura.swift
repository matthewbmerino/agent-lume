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
    /// 176 bytes: a 48-byte prologue followed by eight `float4` palette slots.
    public static let uniformsStride: Int = MemoryLayout<CausticUniforms>.stride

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
    var cornerRadius: Float        // offset 28, size 4
    var notchRect: SIMD4<Float>    // offset 32, size 16 (x=offset, y=width, z=height, w=radius)
    var c0: SIMD4<Float>           // offset 48
    var c1: SIMD4<Float>           // offset 64
    var c2: SIMD4<Float>           // offset 80
    var c3: SIMD4<Float>           // offset 96
    var c4: SIMD4<Float>           // offset 112
    var c5: SIMD4<Float>           // offset 128
    var c6: SIMD4<Float>           // offset 144
    var c7: SIMD4<Float>           // offset 160 → stride 176
}

/// The screen-edge aura: a Metal fragment shader on a full-screen `CAMetalLayer`.
///
/// Rendering is best-effort. `render` returns `false` on any Metal failure
/// (no device, shader compile error, uncreatable pipeline) so the caller can
/// fall back to the CoreAnimation `aurora` border. Always invoked on the main thread.
enum MetalBorderAura {
    // MARK: - Per-surface state

    private struct RenderItem {
        let window: NSWindow
        let layer: CAMetalLayer
        let pipeline: MTLRenderPipelineState
        let cornerRadiusPx: Float
        let notchVector: SIMD4<Float>
        let edrHeadroom: Float
        let colorCount: Int32
        let maxFramesPerSecond: Int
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
        float cornerRadius;
        float4 notchRect;   // x=centerOffsetX, y=width, z=height, w=cornerRadius (pixels)
        float4 colors[8];
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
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

    fragment float4 causticFragment(VertexOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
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

        // Smooth Apple-style bloom in and dissolve out (or gentle continuous breath when duration < 0).
        float envIn;
        float envOut;
        float breathe;
        if (u.duration < 0.0) {
            envIn = smoothstep(0.0, 0.35, t);
            envOut = 1.0;
            breathe = 0.86 + 0.14 * sin(t * 2.4);
        } else {
            float progress = clamp(t / max(u.duration, 0.01), 0.0, 1.0);
            envIn = smoothstep(0.0, 0.19, progress);
            envOut = 1.0 - smoothstep(0.69, 1.0, progress);
            breathe = 0.89 + 0.11 * sin(progress * 6.2831853 * 1.25);
        }

        // Wave along the bezel. Every `theta` multiplier MUST be an integer so
        // the `atan2` branch cut at ±pi (middle of the left edge) is C∞ seamless.
        float wave1 = sin(theta * 3.0 - t * 1.85 + sin(theta * 2.0 + t * 1.05) * 1.0);
        float wave2 = cos(theta * 4.0 + t * 2.35 - normDist * 22.0);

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
            causticPattern = pow(0.5 + 0.5 * sin(theta * 5.0 + t * 2.6 + wave1 * 1.8 - normDist * 44.0), 4.0);
            caustic2 = pow(0.5 + 0.5 * cos(theta * 8.0 - t * 3.5 + wave2 * 1.5 + normDist * 34.0), 5.0);
            colorPhase = (theta / 6.28318530718) + t * 0.22 + wave1 * 0.075 + normDist * 1.25;
        }

        float envelope = envIn * envOut * breathe;
        float outerAura = exp(-pow(normDist / max(liquidWidth, 0.0035), 1.4));

        // Palette sampling with a phase warp.
        float3 baseCol = samplePalette(u, colorPhase);
        float3 shiftCol = samplePalette(u, colorPhase + 0.16 + wave2 * 0.065);
        float3 col = mix(baseCol, shiftCol, 0.38 + 0.30 * causticPattern);

        // Sheen and sparkle.
        float filament = (causticPattern * 0.55 + caustic2 * 0.45) * exp(-normDist / 0.030);
        col += float3(1.0) * (filament * 0.36 + rim * 0.40);

        float alpha = clamp((outerAura * 0.68 + filament * 0.34 + rim * 0.52) * envelope, 0.0, 0.90);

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
    private final class RenderEnvironment {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let vertexFunction: MTLFunction
        let fragmentFunction: MTLFunction
        let sdrPipeline: MTLRenderPipelineState
        let sharingType: NSWindow.SharingType
        let reduceMotion: Bool
        let lowPowerMode: Bool
        let colorCount: Int32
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
            colorCount: Int32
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
        }
    }

    static func render(palette: [RGB], options: ScreenEdgeGlowActuator.Options) -> Bool {
        guard !palette.isEmpty else { return false }
        guard let environment = makeEnvironment(palette: palette, options: options) else { return false }

        let selected = DisplayTarget.selectScreens(from: NSScreen.screens, target: options.display)
            .filter { $0.frame.width > 1 && $0.frame.height > 1 }

        guard !selected.isEmpty else {
            PulseLog.warn("metal: no drawable screens; falling back to aurora")
            return false
        }

        let buildItems: () -> [RenderItem] = {
            buildSurfaces(environment, display: options.display)
        }

        let items = buildItems()

        guard !items.isEmpty else {
            PulseLog.warn("metal: no drawable screens; falling back to aurora")
            return false
        }

        let duration = ScreenEdgeGlowActuator.playbackSeconds(options.durationMs)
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
            palette: blendedPalette(paddedPalette(palette), approvedPalette()),
            rebuildItems: options.hold ? buildItems : nil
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
        return true
    }

    /// Device, shader library and SDR pipeline, resolved once. Any failure logs and
    /// returns nil so the caller falls back to the CoreAnimation aurora border.
    private static func makeEnvironment(
        palette: [RGB],
        options: ScreenEdgeGlowActuator.Options
    ) -> RenderEnvironment? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              !NSScreen.screens.isEmpty else {
            PulseLog.warn("metal: no Metal device or display; falling back to aurora")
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

        return RenderEnvironment(
            device: device,
            queue: queue,
            vertexFunction: vert,
            fragmentFunction: frag,
            sdrPipeline: sdrPipeline,
            sharingType: OverlayEtiquette.windowSharingType(),
            reduceMotion: OverlayEtiquette.liveReduceMotion(),
            lowPowerMode: OverlayEtiquette.liveLowPowerMode(),
            colorCount: Int32(min(palette.count, 8))
        )
    }

    /// Resolves the screens and builds one overlay surface per display. Called once
    /// up front and again after a mid-`--hold` display change.
    private static func buildSurfaces(
        _ environment: RenderEnvironment,
        display: DisplayTarget
    ) -> [RenderItem] {
        let screens = DisplayTarget.selectScreens(from: NSScreen.screens, target: display)
            .filter { $0.frame.width > 1 && $0.frame.height > 1 }
        let profiles = screens.map { ($0, DisplayProfile.from(screen: $0)) }

        ensureEDRPipeline(environment, needsEDR: profiles.contains { $0.1.usesEDR })

        return profiles.map { makeRenderItem(environment, screen: $0.0, profile: $0.1) }
    }

    private static func ensureEDRPipeline(_ environment: RenderEnvironment, needsEDR: Bool) {
        guard environment.edrPipeline == nil, needsEDR else { return }
        do {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = environment.vertexFunction
            desc.fragmentFunction = environment.fragmentFunction
            desc.colorAttachments[0].pixelFormat = .rgba16Float
            environment.edrPipeline = try environment.device.makeRenderPipelineState(descriptor: desc)
        } catch {
            PulseLog.warn("metal: EDR pipeline unavailable (\(error.localizedDescription)); staying SDR")
            environment.edrPipeline = nil
        }
    }

    /// One full-screen click-through `CAMetalLayer` pinned to this display's pixel
    /// grid, corner radius and refresh ceiling.
    private static func makeRenderItem(
        _ environment: RenderEnvironment,
        screen: NSScreen,
        profile: DisplayProfile
    ) -> RenderItem {
        let frame = screen.frame
        let useEDR = profile.usesEDR && environment.edrPipeline != nil
        let pipeline = useEDR ? (environment.edrPipeline ?? environment.sdrPipeline) : environment.sdrPipeline

        let window = makeOverlayWindow(frame: frame, sharingType: environment.sharingType)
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

        view.wantsLayer = true
        view.layer = metalLayer
        window.contentView = view
        window.orderFrontRegardless()

        return RenderItem(
            window: window,
            layer: metalLayer,
            pipeline: pipeline,
            cornerRadiusPx: profile.cornerRadiusPx,
            notchVector: profile.notch.uniformVector,
            edrHeadroom: useEDR ? profile.edrHeadroom : 1.0,
            colorCount: environment.colorCount,
            maxFramesPerSecond: environment.lowPowerMode
                ? min(profile.maxFramesPerSecond, 60)
                : profile.maxFramesPerSecond
        )
    }

    /// The palette repeated to fill the shader's eight `float4` slots.
    private static func paddedPalette(_ palette: [RGB]) -> [SIMD4<Float>] {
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

    // MARK: - Frame pacing

    /// Main-thread render clock. Drives every surface from per-surface display
    /// links (macOS 14+) or a capped run loop (macOS 13), with a 50 ms watchdog
    /// that guarantees termination even if a display stops delivering callbacks.
    private final class RenderLoop {
        private struct Phase {
            var mix: Float
            var alpha: CGFloat
            var done: Bool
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
        let palette: (Float) -> [SIMD4<Float>]
        /// Rebuilds the surfaces after a display hot-plug (`--hold` only).
        let rebuildItems: (() -> [RenderItem])?

        private var fadeStart: CFTimeInterval?
        private var approved = false
        private(set) var isFinished = false
        /// Set by the main-thread screen-parameters observer, consumed by the ticks.
        private var needsRebuild = false

        private var watchdog: Timer?
        /// Keeps display-link targets alive for the loop's lifetime (macOS 14+).
        private var linkTargets: [NSObject] = []
        /// Invalidates every display link on teardown (macOS 14+).
        private var teardownLinks: (() -> Void)?
        /// Timestamp of the last frame any surface rendered; drives the watchdog's
        /// stall detection so it never duplicates live display-link work.
        private var lastFrameTime: CFTimeInterval = 0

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
            palette: @escaping (Float) -> [SIMD4<Float>],
            rebuildItems: (() -> [RenderItem])? = nil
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
            self.palette = palette
            self.rebuildItems = rebuildItems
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
            for item in items {
                item.window.alphaValue = 0
                item.window.orderOut(nil)
                item.window.contentView = nil
                item.window.close()
            }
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
            guard let rebuildItems else { return }

            teardownLinks?()
            teardownLinks = nil
            linkTargets.removeAll()

            for item in items {
                item.window.alphaValue = 0
                item.window.orderOut(nil)
                item.window.contentView = nil
                item.window.close()
            }

            items = rebuildItems()
            if #available(macOS 14.0, *) {
                attachLinks()
            }
            // Force the watchdog to re-arm: with no surfaces there are no
            // display-link frames to prove the loop is alive.
            lastFrameTime = 0
        }

        /// Safety net: always enforces the hard deadline, and only renders when the
        /// display links have gone quiet (asleep/disconnected panel, or no link at
        /// all). A healthy display never sees duplicated frames from this path.
        @discardableResult
        func watchdogTick(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
            rebuildIfNeeded()
            guard !isFinished else { return true }
            if now - startTime >= loopDuration + 1.5 {
                isFinished = true
                return true
            }
            if lastFrameTime > 0, now - lastFrameTime < 0.2, fadeStart == nil {
                // Display links are delivering frames; they own cancellation too.
                // While a fade is in flight the watchdog keeps ticking at 50 ms, so
                // a stalled link can never collapse the 140 ms dissolve into one frame.
                return false
            }
            return tickAll(now: now)
        }

        @discardableResult
        func tick(surfaceIndex: Int, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
            rebuildIfNeeded()
            guard !isFinished else { return true }
            lastFrameTime = now
            let phase = phase(at: now)
            if items.indices.contains(surfaceIndex) {
                draw(items[surfaceIndex], now: now, mix: phase.mix, alpha: phase.alpha)
            }
            if phase.done { isFinished = true }
            return isFinished
        }

        @discardableResult
        func tickAll(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
            rebuildIfNeeded()
            guard !isFinished else { return true }
            lastFrameTime = now
            let phase = phase(at: now)
            for item in items {
                draw(item, now: now, mix: phase.mix, alpha: phase.alpha)
            }
            if phase.done { isFinished = true }
            return isFinished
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
                // hold, then a silky S-curve dissolve out by 860ms.
                let total: TimeInterval = 0.86
                let mix = Float(MetalBorderAura.smoothstep(0.0, 0.18, elapsed))
                let fade = 1.0 - MetalBorderAura.smoothstep(0.34, total, elapsed)
                return Phase(mix: mix, alpha: CGFloat(max(0, fade)), done: elapsed >= total)
            }
            // Cancelled / denied: keep crimson and dissolve over 280ms.
            let total: TimeInterval = 0.28
            let fade = 1.0 - MetalBorderAura.smoothstep(0.0, total, elapsed)
            return Phase(mix: 0, alpha: CGFloat(max(0, fade)), done: elapsed >= total)
        }

        // MARK: Drawing

        private func draw(_ item: RenderItem, now: CFTimeInterval, mix: Float, alpha: CGFloat) {
            item.window.alphaValue = alpha
            guard let drawable = item.layer.nextDrawable(),
                  let cmdBuf = queue.makeCommandBuffer() else { return }

            let size = item.layer.drawableSize
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

            guard let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else { return }

            let colors = palette(mix)
            var uniforms = CausticUniforms(
                resolution: SIMD2<Float>(Float(size.width), Float(size.height)),
                time: Float(now - startTime),
                duration: shaderDuration,
                colorCount: item.colorCount,
                reduceMotion: reduceMotion ? 1 : 0,
                edrHeadroom: item.edrHeadroom,
                cornerRadius: item.cornerRadiusPx,
                notchRect: item.notchVector,
                c0: colors[0], c1: colors[1], c2: colors[2], c3: colors[3],
                c4: colors[4], c5: colors[5], c6: colors[6], c7: colors[7]
            )
            encoder.setRenderPipelineState(item.pipeline)
            encoder.setFragmentBytes(&uniforms, length: MetalAuraLayout.uniformsStride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()

            cmdBuf.present(drawable)
            cmdBuf.commit()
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

    private static func makeOverlayWindow(frame: CGRect, sharingType: NSWindow.SharingType) -> NSWindow {
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        // Start invisible: the first tick raises alpha, so a hold that is
        // cancelled during setup never flashes at full intensity for one frame.
        window.alphaValue = 0
        // Invisible in Zoom/Meet/recordings unless explicitly opted in.
        window.sharingType = sharingType
        return window
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = max(0.0, min(1.0, (x - edge0) / max(edge1 - edge0, 0.0001)))
        return t * t * (3.0 - 2.0 * t)
    }
}
