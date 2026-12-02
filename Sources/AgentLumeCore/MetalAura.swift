import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import Metal
import simd

/// The screen-edge aura: a Metal fragment shader on a full-screen `CAMetalLayer`.
///
/// Rendering is best-effort. `render` returns `false` on any Metal failure
/// (no device, shader compile error, uncreatable pipeline) so the caller can
/// fall back to the CoreAnimation `aurora` border. Always invoked on the main thread.
enum MetalBorderAura {
    // MARK: - Uniforms

    private struct CausticUniforms {
        var resolution: SIMD2<Float>
        var time: Float
        var duration: Float
        var colorCount: Int32
        var _pad0: Int32 = 0
        var _pad1: Int32 = 0
        var _pad2: Int32 = 0
        var c0: SIMD4<Float>
        var c1: SIMD4<Float>
        var c2: SIMD4<Float>
        var c3: SIMD4<Float>
        var c4: SIMD4<Float>
        var c5: SIMD4<Float>
        var c6: SIMD4<Float>
        var c7: SIMD4<Float>
    }

    // MARK: - Shader

    private static let causticShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 resolution;
        float time;
        float duration;
        int colorCount;
        int _pad0;
        int _pad1;
        int _pad2;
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

    fragment float4 causticFragment(VertexOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
        float2 px = in.uv * u.resolution;
        float2 halfRes = u.resolution * 0.5;
        float2 p = px - halfRes;
        float minDim = min(u.resolution.x, u.resolution.y);

        // Distance inward from the rounded screen bezel (0 at edge, positive going inward).
        float cornerR = minDim * 0.032;
        float edgeDist = max(0.0, -sdRoundedBox(p, halfRes, cornerR));
        float normDist = edgeDist / minDim;

        // Early out for the clear center of the screen.
        if (normDist > 0.16) {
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
        float envelope = envIn * envOut * breathe;

        // Wave along the bezel.
        float wave1 = sin(theta * 2.5 - t * 1.85 + sin(theta * 2.0 + t * 1.05) * 1.0);
        float wave2 = cos(theta * 4.0 + t * 2.35 - normDist * 22.0);
        float wave3 = sin(theta * 6.0 - t * 3.20 + wave1 * 1.4);

        // Ribbon thickness.
        float liquidWidth = (0.033 + 0.014 * (0.5 + 0.5 * wave1) + 0.006 * wave2) * (0.58 + 0.42 * envIn);
        float outerAura = exp(-pow(normDist / max(liquidWidth, 0.0035), 1.4));

        // Caustic filaments and a bright rim.
        float causticPattern = pow(0.5 + 0.5 * sin(theta * 5.5 + t * 2.6 + wave1 * 1.8 - normDist * 44.0), 4.0);
        float caustic2 = pow(0.5 + 0.5 * cos(theta * 8.5 - t * 3.5 + wave2 * 1.5 + normDist * 34.0), 5.0);
        float rim = exp(-pow(normDist / 0.0062, 1.85));

        // Palette sampling with a phase warp.
        float colorPhase = (theta / 6.2831853) + t * 0.22 + wave1 * 0.075 + normDist * 1.25;
        float3 baseCol = samplePalette(u, colorPhase);
        float3 shiftCol = samplePalette(u, colorPhase + 0.16 + wave2 * 0.065);
        float3 col = mix(baseCol, shiftCol, 0.38 + 0.30 * causticPattern);

        // Sheen and sparkle.
        float filament = (causticPattern * 0.55 + caustic2 * 0.45) * exp(-normDist / 0.030);
        col += float3(1.0) * (filament * 0.36 + rim * 0.40);

        float alpha = clamp((outerAura * 0.68 + filament * 0.34 + rim * 0.52) * envelope, 0.0, 0.90);
        // Premultiplied alpha for seamless compositing over desktop.
        return float4(col * alpha, alpha);
    }
    """

    // MARK: - Render

    static func render(palette: [RGB], options: ScreenEdgeGlowActuator.Options) -> Bool {
        guard !palette.isEmpty else { return false }
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              !NSScreen.screens.isEmpty else {
            PulseLog.warn("metal: no Metal device or display; falling back to aurora")
            return false
        }

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: causticShaderSource, options: nil)
        } catch {
            PulseLog.warn("metal: shader compile failed (\(error.localizedDescription)); falling back to aurora")
            return false
        }

        guard let vert = library.makeFunction(name: "causticVertex"),
              let frag = library.makeFunction(name: "causticFragment") else {
            PulseLog.warn("metal: shader functions missing; falling back to aurora")
            return false
        }

        let pipeDesc = MTLRenderPipelineDescriptor()
        pipeDesc.vertexFunction = vert
        pipeDesc.fragmentFunction = frag
        pipeDesc.colorAttachments[0].pixelFormat = .bgra8Unorm

        let pipeline: MTLRenderPipelineState
        do {
            pipeline = try device.makeRenderPipelineState(descriptor: pipeDesc)
        } catch {
            PulseLog.warn("metal: pipeline creation failed (\(error.localizedDescription)); falling back to aurora")
            return false
        }

        let duration = max(1.0, Double(options.durationMs) / 1000.0)
        var surfaces: [(window: NSWindow, layer: CAMetalLayer)] = []

        for screen in DisplayTarget.selectScreens(from: NSScreen.screens, target: options.display) {
            let frame = screen.frame
            guard frame.width > 1, frame.height > 1 else { continue }
            let scale = max(1.0, screen.backingScaleFactor)

            let window = makeOverlayWindow(frame: frame)
            let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
            let metalLayer = CAMetalLayer()
            metalLayer.device = device
            metalLayer.pixelFormat = .bgra8Unorm
            metalLayer.framebufferOnly = true
            metalLayer.isOpaque = false
            metalLayer.backgroundColor = NSColor.clear.cgColor
            metalLayer.contentsScale = scale
            metalLayer.frame = view.bounds
            metalLayer.drawableSize = CGSize(width: frame.width * scale, height: frame.height * scale)

            view.wantsLayer = true
            view.layer = metalLayer
            window.contentView = view
            window.orderFrontRegardless()
            surfaces.append((window, metalLayer))
        }

        guard !surfaces.isEmpty else {
            PulseLog.warn("metal: no drawable screens; falling back to aurora")
            return false
        }

        let padded = (0..<8).map { idx -> SIMD4<Float> in
            let rgb = palette[idx % palette.count]
            return SIMD4<Float>(Float(rgb.r), Float(rgb.g), Float(rgb.b), 1.0)
        }
        // Bright, luminous "greenlight" palette used when a `--hold` aura receives SIGUSR1 (approved).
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
        let approvedPadded = (0..<8).map { idx -> SIMD4<Float> in
            let rgb = RGB(hex: approvedHexes[idx % approvedHexes.count]) ?? RGB(r: 0.13, g: 0.77, b: 0.37)
            return SIMD4<Float>(Float(rgb.r), Float(rgb.g), Float(rgb.b), 1.0)
        }
        let colorCount = Int32(min(palette.count, 8))

        let start = CACurrentMediaTime()
        let shaderDuration: Float = options.hold ? -1.0 : Float(duration)
        let loopDuration: TimeInterval = options.hold ? 180.0 : (duration + 0.04)
        runLoop(duration: loopDuration, fadeOutOnCancel: options.hold, windows: surfaces.map { $0.window }) { approveMix in
            autoreleasepool {
                let mixT = max(Float(0), min(Float(1), approveMix))
                let active: [SIMD4<Float>]
                if mixT > 0 {
                    active = (0..<8).map { idx in
                        padded[idx] + (approvedPadded[idx] - padded[idx]) * mixT
                    }
                } else {
                    active = padded
                }
                for surface in surfaces {
                    guard let drawable = surface.layer.nextDrawable(),
                          let cmdBuf = queue.makeCommandBuffer() else { continue }

                    let size = surface.layer.drawableSize
                    let res = SIMD2<Float>(Float(size.width), Float(size.height))

                    let pass = MTLRenderPassDescriptor()
                    pass.colorAttachments[0].texture = drawable.texture
                    pass.colorAttachments[0].loadAction = .clear
                    pass.colorAttachments[0].storeAction = .store
                    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

                    guard let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else { continue }
                    var uniforms = CausticUniforms(
                        resolution: res,
                        time: Float(CACurrentMediaTime() - start),
                        duration: shaderDuration,
                        colorCount: colorCount,
                        c0: active[0], c1: active[1], c2: active[2], c3: active[3],
                        c4: active[4], c5: active[5], c6: active[6], c7: active[7]
                    )
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CausticUniforms>.stride, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    encoder.endEncoding()

                    cmdBuf.present(drawable)
                    cmdBuf.commit()
                }
            }
        }
        return true
    }

    // MARK: - Overlay plumbing

    private static func makeOverlayWindow(frame: CGRect) -> NSWindow {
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
        window.alphaValue = 1
        return window
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = max(0.0, min(1.0, (x - edge0) / max(edge1 - edge0, 0.0001)))
        return t * t * (3.0 - 2.0 * t)
    }

    /// Spins the main run loop at ~125 Hz (one frame per Metal tick) for `duration`.
    private static func runLoop(
        duration: TimeInterval,
        fadeOutOnCancel: Bool = false,
        windows: [NSWindow],
        onTick: ((Float) -> Void)? = nil
    ) {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline && !CancelFlag.shared.isCancelled {
            onTick?(0)
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.008))
        }
        if fadeOutOnCancel {
            let approved = CancelFlag.shared.isApproved
            let fadeStart = CACurrentMediaTime()
            if approved {
                // Crisp crimson -> bright greenlight morph over 180ms, brief luminous hold,
                // then silky S-curve dissolve out by 860ms.
                let totalDuration = 0.86
                while true {
                    let elapsed = CACurrentMediaTime() - fadeStart
                    let colorMix = Float(smoothstep(0.0, 0.18, elapsed))
                    let fadeOut = 1.0 - smoothstep(0.34, totalDuration, elapsed)
                    for window in windows { window.alphaValue = fadeOut }
                    onTick?(colorMix)
                    if elapsed >= totalDuration { break }
                    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.008))
                }
            } else {
                // Cancelled / denied: keep crimson and smoothly dissolve over 280ms.
                let fadeDuration = 0.28
                while true {
                    let elapsed = CACurrentMediaTime() - fadeStart
                    let alpha = 1.0 - smoothstep(0.0, fadeDuration, elapsed)
                    for window in windows { window.alphaValue = alpha }
                    onTick?(0)
                    if elapsed >= fadeDuration { break }
                    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.008))
                }
            }
        }
        for window in windows {
            window.alphaValue = 0
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
