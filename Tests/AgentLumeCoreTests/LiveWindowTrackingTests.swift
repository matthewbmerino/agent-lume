/// Live window tracking (`window` aura): window identity, the single-window
/// window-server probe contract, the pure frame smoother, the display-local
/// uniform geometry and the Metal window shader.
///
/// Everything here is hermetic. The only window-server calls are read-only
/// identity probes on a null id (which short-circuit before querying), and the
/// only Metal call compiles the shader source on the live default device
/// without a drawable, a window, or a pixel.

import Foundation
import Darwin
import AppKit
import Metal
import AgentLumeCore

extension TestSpec {
    static let liveWindowTrackingCases: [TestCase] = [

        // MARK: - Identity

        TestCase("windowCandidateLiveIdentity") { t in
            // The 4-argument initializer stays source-compatible and defaults to
            // "on screen, but untrackable".
            let legacy = WindowCandidate(
                pid: 42,
                layer: 0,
                boundsCG: CGRect(x: 0, y: 0, width: 800, height: 600)
            )
            t.equal(legacy.alpha, 1.0, "alpha still defaults to opaque")
            t.equal(legacy.windowID, kCGNullWindowID, "a candidate without an id is untrackable")
            t.expect(legacy.isOnScreen, "a candidate without an on-screen flag is assumed visible")
            t.expect(legacy.isQualifying, "the legacy candidate still qualifies")

            let live = WindowCandidate(
                pid: 42,
                layer: 0,
                boundsCG: CGRect(x: 0, y: 0, width: 800, height: 600),
                alpha: 1.0,
                windowID: 918_273,
                isOnScreen: false
            )
            t.equal(live.windowID, 918_273, "kCGWindowNumber is carried verbatim")
            t.expect(!live.isOnScreen, "kCGWindowIsOnscreen is carried verbatim")
            // Qualification stays a pure optics rule; on-screen is a separate gate
            // applied by the tracking APIs.
            t.expect(live.isQualifying, "a minimized window is still a qualifying shape")

            var mutated = live
            mutated.isOnScreen = true
            mutated.windowID = 7
            t.equal(mutated.windowID, 7, "identity is mutable so a rebuild can re-target")
            t.expect(mutated.isOnScreen, "the on-screen flag is mutable too")

            // A null id can never be polled again: the probe must not touch the
            // window server at all for it.
            t.isNil(WindowLocator.liveWindowFrame(for: kCGNullWindowID), "the null window id resolves no frame")

            let tracked = WindowLocator.TrackedWindow(
                windowID: 918_273,
                pid: 42,
                frameAppKit: CGRect(x: 10, y: 20, width: 800, height: 600)
            )
            t.expect(tracked.isTrackable, "a real window id is trackable")
            t.equal(tracked.pid, 42, "the owner pid survives")
            t.equal(tracked.frameAppKit, CGRect(x: 10, y: 20, width: 800, height: 600), "the frame survives")
            t.expect(
                !WindowLocator.TrackedWindow(windowID: kCGNullWindowID, pid: 1, frameAppKit: .zero).isTrackable,
                "a null-id snapshot is not trackable"
            )
        },

        // MARK: - Display-local geometry

        TestCase("windowSurfaceLayoutCoordinates") { t in
            // Real 14" M3 Pro: 1512x982 pt @2x, origin at the AppKit zero point.
            let primary = CGRect(x: 0, y: 0, width: 1512, height: 982)
            // A window in the upper-left quadrant: AppKit Y is up, so its centre
            // is 209 pt ABOVE the display centre.
            let window = CGRect(x: 300, y: 400, width: 800, height: 600)
            let vector = WindowSurfaceLayout.shaderVector(
                windowFrameAppKit: window,
                screenFrameAppKit: primary,
                scale: 2
            )
            t.equal(vector.x, -112, "local X is the exact pixel delta from the display centre")
            t.equal(vector.y, 418, "local Y is the exact Y-up pixel delta (AppKit +y is up)")
            t.equal(vector.z, 800, "half width is in drawable pixels")
            t.equal(vector.w, 600, "half height is in drawable pixels")

            // Y-up, end to end: a window pinned to the top edge maps above the
            // centre, a window on the bottom edge maps below it.
            let top = WindowSurfaceLayout.shaderVector(
                windowFrameAppKit: CGRect(x: 0, y: 882, width: 100, height: 100),
                screenFrameAppKit: primary,
                scale: 2
            )
            let bottom = WindowSurfaceLayout.shaderVector(
                windowFrameAppKit: CGRect(x: 0, y: 0, width: 100, height: 100),
                screenFrameAppKit: primary,
                scale: 2
            )
            t.equal(top.y, 882, "a top-edge window has a positive (upward) offset")
            t.equal(bottom.y, -882, "a bottom-edge window has a negative (downward) offset")
            t.expect(top.y > 0 && bottom.y < 0, "no upside-down Y flip anywhere")

            // A secondary display with negative AppKit origins: scale 1, 1920x1080
            // placed below-left of the primary.
            let secondary = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
            let secondaryVector = WindowSurfaceLayout.shaderVector(
                windowFrameAppKit: CGRect(x: -1000, y: 100, width: 400, height: 300),
                screenFrameAppKit: secondary,
                scale: 1
            )
            t.equal(secondaryVector.x, 160, "negative screen origin: local X is still window-minus-screen")
            t.equal(secondaryVector.y, -90, "negative screen origin: local Y keeps its sign")
            t.equal(secondaryVector.z, 200, "scale 1 keeps half width in points")
            t.equal(secondaryVector.w, 150, "scale 1 keeps half height in points")

            // A window straddling two displays lights both surfaces at once.
            let rightScreen = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
            let straddling = CGRect(x: 1400, y: 400, width: 400, height: 300)
            t.expect(
                WindowSurfaceLayout.intersectsScreen(windowFrameAppKit: straddling, screenFrameAppKit: primary),
                "the window overlaps the primary display"
            )
            t.expect(
                WindowSurfaceLayout.intersectsScreen(windowFrameAppKit: straddling, screenFrameAppKit: rightScreen),
                "the same window overlaps the right-hand display"
            )
            let leftVector = WindowSurfaceLayout.shaderVector(
                windowFrameAppKit: straddling,
                screenFrameAppKit: primary,
                scale: 2
            )
            let rightVector = WindowSurfaceLayout.shaderVector(
                windowFrameAppKit: straddling,
                screenFrameAppKit: rightScreen,
                scale: 1
            )
            t.equal(leftVector.x, 1688, "on the primary the window sits right of centre")
            t.equal(rightVector.x, -872, "on the right-hand display it sits left of centre")
            t.expect(leftVector.z > 0 && rightVector.z > 0, "both displays receive live geometry")

            // Visibility gates the payload: zero means the shader's two-instruction
            // early-out; a partial fade keeps the geometry and fades in the shader.
            let hidden = WindowSurfaceLayout.shaderVector(
                windowFrameAppKit: window,
                screenFrameAppKit: primary,
                scale: 2,
                visibility: 0
            )
            t.equal(hidden, SIMD4<Float>(0, 0, 0, 0), "an invisible window zeroes notchRect")
            let fading = WindowSurfaceLayout.shaderVector(
                windowFrameAppKit: window,
                screenFrameAppKit: primary,
                scale: 2,
                visibility: 0.5
            )
            t.equal(fading, vector, "a fading window keeps its exact geometry")

            // Degenerate frames never reach a uniform buffer.
            t.equal(
                WindowSurfaceLayout.shaderVector(
                    windowFrameAppKit: CGRect(x: 0, y: 0, width: 0, height: 0),
                    screenFrameAppKit: primary,
                    scale: 2
                ),
                SIMD4<Float>(0, 0, 0, 0),
                "a zero-sized window resolves nothing"
            )

            // Bleed rule: a window within 48 pt of a display still counts, one
            // further away does not.
            t.expect(
                WindowSurfaceLayout.intersectsScreen(
                    windowFrameAppKit: CGRect(x: 1512, y: 400, width: 100, height: 300),
                    screenFrameAppKit: primary
                ),
                "a window just past the right edge still bleeds onto the display"
            )
            t.expect(
                !WindowSurfaceLayout.intersectsScreen(
                    windowFrameAppKit: CGRect(x: 1560, y: 400, width: 100, height: 300),
                    screenFrameAppKit: primary
                ),
                "a window further than the bleed never touches the display"
            )
            t.expect(
                !WindowSurfaceLayout.intersectsScreen(
                    windowFrameAppKit: CGRect(x: -100, y: 400, width: 50, height: 300),
                    screenFrameAppKit: primary
                ),
                "a window fully off the left edge never touches the display"
            )
            t.expect(
                WindowSurfaceLayout.intersectsScreen(
                    windowFrameAppKit: window,
                    screenFrameAppKit: primary,
                    bleedPt: 0
                ),
                "zero bleed still accepts a fully contained window"
            )
        },

        // MARK: - Smoothing

        TestCase("windowFrameSmootherTracking") { t in
            t.equal(WindowFrameSmoother.tau, 0.014, "the chase constant is a tight 14 ms")
            t.equal(WindowFrameSmoother.snapDistancePt, 0.25, "the snap threshold is a quarter point")
            t.equal(WindowFrameSmoother.smoothingFactor(dt: 0), 0, "a zero-length frame moves nothing")
            let factor = WindowFrameSmoother.smoothingFactor(dt: 1.0 / 120.0)
            t.expect(factor > 0.44 && factor < 0.46, "at 120 Hz one frame covers ~45% of the remaining gap")

            var smoother = WindowFrameSmoother()
            let origin = CGRect(x: 100, y: 200, width: 800, height: 600)
            t.isNil(smoother.frame, "nothing is tracked before the first sample")
            let first = smoother.advance(target: origin, dt: 1.0 / 120.0)
            t.equal(first, origin, "the first sample snaps exactly")
            t.equal(smoother.visibility, 1, "the first sample is fully visible")
            t.expect(smoother.hasSampled, "the smoother remembers it has sampled")

            // A 100 pt drag: one 120 Hz step lands ~45 pt in, on both axes.
            let dragged = origin.offsetBy(dx: 100, dy: 60)
            let stepped = smoother.advance(target: dragged, dt: 1.0 / 120.0)
            guard let stepped else {
                t.expect(false, "a moved window must keep a frame")
                return
            }
            t.expect(stepped.minX > origin.minX && stepped.minX < dragged.minX, "X glides toward the drag")
            t.expect(stepped.minY > origin.minY && stepped.minY < dragged.minY, "Y glides toward the drag")
            t.equal(stepped.width, origin.width, "a pure drag never changes size")
            let expectedX = origin.minX + (dragged.minX - origin.minX) * factor
            t.expect(abs(stepped.minX - expectedX) < 0.001, "the step is exactly 1 - exp(-dt/tau)")

            // Convergence: the residual snaps inside a quarter point.
            for _ in 0..<40 {
                smoother.advance(target: dragged, dt: 1.0 / 120.0)
            }
            t.equal(smoother.frame, dragged, "after ~0.33 s the frame is exactly the target")

            // Simultaneous drag + resize: both dimensions chase, then snap.
            let resized = CGRect(x: 260, y: 300, width: 1000, height: 700)
            let resizing = smoother.advance(target: resized, dt: 1.0 / 120.0)
            guard let resizing else {
                t.expect(false, "a resizing window must keep a frame")
                return
            }
            t.expect(resizing.width > dragged.width && resizing.width < resized.width, "width glides")
            t.expect(resizing.height > dragged.height && resizing.height < resized.height, "height glides")
            t.expect(resizing.minX > dragged.minX && resizing.minX < resized.minX, "the origin glides too")
            for _ in 0..<40 {
                smoother.advance(target: resized, dt: 1.0 / 120.0)
            }
            t.equal(smoother.frame, resized, "drag + resize converges to the exact window")

            // Sub-quarter-point jitter snaps instead of shimmering.
            let jittered = resized.offsetBy(dx: 0.2, dy: 0)
            let snapped = smoother.advance(target: jittered, dt: 1.0 / 120.0)
            t.equal(snapped, jittered, "a 0.2 pt move snaps flush to the window")
            let largeJump = jittered.offsetBy(dx: 10, dy: 0)
            let jumping = smoother.advance(target: largeJump, dt: 1.0 / 120.0)
            t.expect(
                jumping != largeJump && jumping != jittered,
                "a real move is smoothed, never teleported"
            )

            smoother.reset()
            t.isNil(smoother.frame, "reset forgets the frame")
            t.equal(smoother.visibility, 0, "reset forgets the visibility")
            t.expect(!smoother.hasSampled, "reset forgets the sample")
        },

        TestCase("windowFrameSmootherDisappearFade") { t in
            t.expect(
                WindowFrameSmoother.fadeDuration <= 0.160,
                "the 140 ms dissolve completes inside the 160 ms hidden-window grace"
            )
            t.equal(WindowFrameSmoother.visibilityStep(dt: 0), 0, "a zero-length frame changes nothing")

            var smoother = WindowFrameSmoother()
            let frame = CGRect(x: 200, y: 300, width: 700, height: 500)
            smoother.advance(target: frame, dt: 1.0 / 120.0)
            t.equal(smoother.visibility, 1, "the tracked window starts fully visible")
            t.equal(smoother.visibilityFade, 1, "the fade contract exposes the same weight")

            // Minimized / closed / other Space: the target goes nil and the halo
            // dissolves over 140 ms instead of freezing as a ghost rectangle.
            var previous: Float = 1
            var hidAt = -1
            for step in 0..<10 {
                let result = smoother.advance(target: nil, dt: 1.0 / 60.0)
                t.expect(smoother.visibility <= previous, "visibility never rises while hidden (step \(step))")
                if smoother.visibility > 0 {
                    t.equal(result, frame, "the halo holds its last position while dissolving")
                }
                previous = smoother.visibility
                if smoother.visibility == 0 { hidAt = step }
            }
            t.equal(hidAt, 9, "nine 60 Hz frames (150 ms) is enough to reach zero")
            t.isNil(smoother.frame, "the frame is forgotten once invisible")
            t.isNil(smoother.advance(target: nil, dt: 1.0 / 60.0), "a hidden window stays nil")

            // Restored window: snaps to its new position, then blooms back in.
            let restored = CGRect(x: 40, y: 60, width: 900, height: 640)
            let recovered = smoother.advance(target: restored, dt: 1.0 / 60.0)
            t.equal(recovered, restored, "a restored window snaps, never flies in from its old spot")
            t.expect(
                smoother.visibility > 0 && smoother.visibility < 1,
                "the halo fades back in rather than popping"
            )
            for _ in 0..<12 {
                smoother.advance(target: restored, dt: 1.0 / 60.0)
            }
            t.equal(smoother.visibility, 1, "the recovery ramp reaches full visibility")
            t.equal(smoother.frame, restored, "and the frame stays exactly on the window")

            // Half-point-tolerant: a paused loop must not teleport the frame.
            let paused = smoother.advance(target: restored.offsetBy(dx: 400, dy: 0), dt: 0)
            t.equal(paused, restored, "a zero-dt frame cannot move or fade anything")
            t.equal(smoother.visibility, 1, "a zero-dt frame leaves visibility untouched")
        },

        // MARK: - Selection

        TestCase("frontmostQualifyingWindowSelection") { t in
            // Front-to-back order exactly as CGWindowListCopyWindowInfo returns it.
            let windows = [
                WindowCandidate(pid: 500, layer: 0, boundsCG: CGRect(x: 0, y: 0, width: 1400, height: 900),
                                windowID: 11),
                WindowCandidate(pid: 600, layer: 3, boundsCG: CGRect(x: 0, y: 0, width: 1400, height: 900),
                                windowID: 22),
                WindowCandidate(pid: 700, layer: 0, boundsCG: CGRect(x: 0, y: 0, width: 60, height: 60),
                                windowID: 33),
                WindowCandidate(pid: 800, layer: 0, boundsCG: CGRect(x: 0, y: 0, width: 800, height: 600),
                                alpha: 0.01, windowID: 44),
                WindowCandidate(pid: 900, layer: 0, boundsCG: CGRect(x: 0, y: 0, width: 800, height: 600),
                                windowID: 55, isOnScreen: false),
                WindowCandidate(pid: 1000, layer: 0, boundsCG: CGRect(x: 100, y: 50, width: 800, height: 600),
                                windowID: 66),
                WindowCandidate(pid: 1100, layer: 0, boundsCG: CGRect(x: 0, y: 0, width: 1000, height: 700),
                                windowID: 77),
                WindowCandidate(pid: 1200, layer: 0, boundsCG: CGRect(x: 0, y: 0, width: 1000, height: 700)),
            ]

            let frontmost = WindowLocator.frontmostQualifyingWindow(
                windows: windows,
                primaryScreenHeight: 1080
            )
            t.isNotNil(frontmost, "a frontmost window resolves")
            t.equal(frontmost?.windowID, 11, "the very first qualifying window wins, front-to-back")
            t.equal(frontmost?.pid, 500, "with its owner")
            t.equal(
                frontmost?.frameAppKit,
                CGRect(x: 0, y: 180, width: 1400, height: 900),
                "and its AppKit frame"
            )

            // The host must never frame itself.
            let excluding = WindowLocator.frontmostQualifyingWindow(
                excludingPID: 500,
                windows: windows,
                primaryScreenHeight: 1080
            )
            t.equal(excluding?.windowID, 66, "the excluded pid is skipped, along with layer != 0, tiny, translucent and offscreen windows")
            t.equal(excluding?.pid, 1000, "the first real app window behind it wins")
            t.equal(
                excluding?.frameAppKit,
                CGRect(x: 100, y: 430, width: 800, height: 600),
                "CG top-left converts to AppKit bottom-left"
            )

            // A candidate without a server id cannot be tracked, so it is skipped.
            let untrackable = WindowLocator.frontmostQualifyingWindow(
                excludingPID: 500,
                windows: [windows[7], windows[5]],
                primaryScreenHeight: 1080
            )
            t.equal(untrackable?.windowID, 66, "the untrackable candidate yields to the next one")

            // A degenerate primary height (headless SSH, no display) resolves
            // nothing: `nil` means "read the live screen", which tests must not.
            t.isNil(
                WindowLocator.frontmostQualifyingWindow(windows: windows, primaryScreenHeight: 0),
                "a headless machine resolves no frontmost window"
            )
            t.isNil(
                WindowLocator.frontmostQualifyingWindow(
                    windows: [windows[1], windows[2], windows[3], windows[4]],
                    primaryScreenHeight: 1080
                ),
                "no qualifying on-screen window means nil"
            )
            t.isNil(
                WindowLocator.frontmostQualifyingWindow(windows: [], primaryScreenHeight: 1080),
                "an empty window list is nil"
            )
        },

        TestCase("windowLocatorResolvesTrackedWindow") { t in
            let windows = [
                WindowCandidate(pid: 100, layer: 0, boundsCG: CGRect(x: 0, y: 0, width: 1200, height: 800),
                                windowID: 10),
                WindowCandidate(pid: 100, layer: 0, boundsCG: CGRect(x: 10, y: 10, width: 300, height: 200),
                                windowID: 12),
                WindowCandidate(pid: 300, layer: 0, boundsCG: CGRect(x: 1400, y: 40, width: 400, height: 300),
                                windowID: 30),
            ]

            // A host-pinned identity beats the ancestor walk.
            let pinned = WindowLocator.resolveTargetWindow(
                environment: [:],
                windows: windows,
                primaryScreenHeight: 1080,
                ancestors: [100],
                explicitWindowID: 30
            )
            t.equal(pinned?.windowID, 30, "an explicit window id wins")
            t.equal(pinned?.pid, 300, "with its real owner")
            t.equal(pinned?.frameAppKit, CGRect(x: 1400, y: 740, width: 400, height: 300), "and its AppKit frame")

            // A pinned window that is gone falls back to the frontmost window.
            let stale = WindowLocator.resolveTargetWindow(
                environment: [:],
                windows: windows,
                primaryScreenHeight: 1080,
                ancestors: [100],
                explicitWindowID: 999,
                fallbackToFrontmost: true
            )
            t.equal(stale?.windowID, 10, "a stale pin falls back to the frontmost qualifying window")

            // `kCGNullWindowID` is the host's "whatever is in front" request.
            let frontmost = WindowLocator.resolveTargetWindow(
                environment: [:],
                windows: windows,
                primaryScreenHeight: 1080,
                ancestors: [100],
                explicitWindowID: kCGNullWindowID,
                fallbackToFrontmost: true
            )
            t.equal(frontmost?.windowID, 10, "a null id resolves the frontmost window")

            // Without fallback, a pinned miss stays a miss instead of guessing.
            t.isNil(
                WindowLocator.resolveTargetWindow(
                    environment: [:],
                    windows: windows,
                    primaryScreenHeight: 1080,
                    explicitWindowID: 999
                ),
                "a pinned miss without fallback resolves nothing"
            )

            // No pin: the historical ancestor / AGENT_LUME_WINDOW_PID behaviour.
            let ancestor = WindowLocator.resolveTargetWindow(
                environment: [:],
                windows: windows,
                primaryScreenHeight: 1080,
                ancestors: [100]
            )
            t.equal(ancestor?.windowID, 10, "the largest ancestor window still wins")
            t.equal(ancestor?.frameAppKit, CGRect(x: 0, y: 280, width: 1200, height: 800), "with today's frame")

            let fromEnvironment = WindowLocator.resolveTargetWindow(
                environment: ["AGENT_LUME_WINDOW_PID": "300"],
                windows: windows,
                primaryScreenHeight: 1080,
                ancestors: [100]
            )
            t.equal(fromEnvironment?.windowID, 30, "AGENT_LUME_WINDOW_PID still short-circuits ancestry")

            // The v1.5.0 frame API stays a thin projection of the new resolver.
            t.equal(
                WindowLocator.resolveTargetWindowFrame(
                    environment: [:],
                    windows: windows,
                    primaryScreenHeight: 1080,
                    ancestors: [100]
                ),
                CGRect(x: 0, y: 280, width: 1200, height: 800),
                "resolveTargetWindowFrame is unchanged for existing callers"
            )
            t.isNil(
                WindowLocator.resolveTargetWindow(
                    environment: [:],
                    windows: windows,
                    primaryScreenHeight: 0,
                    ancestors: [100]
                ),
                "a headless machine resolves no tracked window"
            )
        },

        // MARK: - Metal contract

        TestCase("metalWindowShader") { t in
            t.equal(MetalAuraLayout.uniformsStride, 192, "CausticUniforms is still exactly 192 bytes")
            t.equal(MetalAuraLayout.notchScaleOffset, 60, "notchScale still lives at offset 60")

            // The signed-scale contract, mirrored by the shader dispatch.
            t.equal(MetalAuraLayout.windowTrackingScale(backingScale: 2), -102, "2x Retina encodes as -102")
            t.equal(MetalAuraLayout.windowTrackingScale(backingScale: 1), -101, "1x encodes as -101")
            t.equal(MetalAuraLayout.windowTrackingScale(backingScale: 3), -103, "3x encodes as -103")
            t.equal(MetalAuraLayout.windowBackingScale(fromNotchScale: -102), 2, "2x decodes from -102")
            t.equal(MetalAuraLayout.windowBackingScale(fromNotchScale: -101), 1, "1x decodes from -101")
            t.equal(MetalAuraLayout.mode(forNotchScale: -102), .window, "-102 is a live window surface")
            t.equal(MetalAuraLayout.mode(forNotchScale: -100), .window, "-100 is the inclusive boundary")
            t.equal(MetalAuraLayout.mode(forNotchScale: -99.5), .pointer, "just above the boundary is a pointer")
            t.equal(MetalAuraLayout.mode(forNotchScale: -2), .pointer, "a Retina pointer stays a pointer")
            t.equal(MetalAuraLayout.mode(forNotchScale: 0), .bezel, "zero is the bezel")
            t.equal(MetalAuraLayout.mode(forNotchScale: 2), .notch, "a positive scale is the notch")

            let source = MetalAuraLayout.causticShaderSource
            t.expect(source.contains("float4 windowFragment(VertexOut in"), "a dedicated live-window helper exists")
            t.expect(source.contains("u.notchScale <= -100.0"), "causticFragment dispatches on the window sentinel")
            t.expect(source.contains("return windowFragment(in, u);"), "the dispatch actually calls the helper")
            t.expect(
                source.contains("u.notchRect.z <= 1.0 || u.notchRect.w <= 1.0"),
                "the window shader early-outs on a zeroed rect"
            )
            t.expect(source.contains("sdRoundedBox(pt - winCenterPt"), "the halo uses the shared rounded-box SDF")
            t.expect(source.contains("visibility"), "the shader decodes the dissolve weight")

            guard let start = source.range(of: "float4 windowFragment(VertexOut in"),
                  let end = source.range(of: "float4 pointerFragment(VertexOut in"),
                  start.lowerBound < end.lowerBound else {
                t.expect(false, "the shader markers no longer delimit windowFragment")
                return
            }
            let body = String(source[start.lowerBound..<end.lowerBound])
            t.expect(body.contains("samplePalette("), "the window halo shares the brand palette")
            t.expect(body.contains("rim"), "the window halo keeps the specular rim")
            t.expect(!body.contains("atan2("), "windowFragment has zero atan2 branch cuts")

            // Every numeric smoothstep edge pair must keep edge0 < edge1.
            let edges = TestSpec.smoothstepEdges(in: body)
            t.expect(edges.count >= 6, "windowFragment keeps its full smoothstep set")
            for (edge0, edge1) in edges {
                guard let low = Double(edge0), let high = Double(edge1) else { continue }
                t.expect(low < high, "smoothstep(\(edge0), \(edge1)) is not reversed")
            }

            // Live compile on the real device: the shader must be valid MSL.
            if let device = MTLCreateSystemDefaultDevice() {
                do {
                    let library = try device.makeLibrary(source: source, options: nil)
                    t.isNotNil(library.makeFunction(name: "causticFragment"), "the window shader compiles on live Metal")
                    t.isNotNil(library.makeFunction(name: "causticVertex"), "causticVertex still compiles")
                } catch {
                    t.expect(false, "live Metal compile failed: \(error)")
                }
            } else {
                t.expect(true, "no Metal device on this host; compile check skipped")
            }
        },

        // MARK: - Composition

        TestCase("composableWindowAndPointerTracking") { t in
            // Pointer and window surfaces coexist in one cue and are updated by
            // disjoint predicates, so neither tracker can clobber the other.
            let scales: [Float] = [-103, -102, -100, -3, -2, -1, 0, 1, 2, 3]
            let windowScales = scales.filter { MetalAuraLayout.mode(forNotchScale: $0) == .window }
            let pointerScales = scales.filter { MetalAuraLayout.mode(forNotchScale: $0) == .pointer }
            t.equal(windowScales, [-103, -102, -100], "only the <= -100 sentinel marks window items")
            t.equal(pointerScales, [-3, -2, -1], "only the small negatives mark pointer items")
            t.expect(
                Set(windowScales).isDisjoint(with: Set(pointerScales)),
                "the two trackers can never share a surface"
            )

            let composed = ScreenEdgeGlowActuator.Options(
                colorHex: "#D97757",
                surfaces: [.window, .pointer]
            )
            t.equal(composed.resolvedSurfaces, [.window, .pointer], "[.window, .pointer] paints both")
            t.isNil(composed.targetWindowID, "targetWindowID defaults to the ancestor walk")

            var pinned = composed
            pinned.targetWindowID = 918_273
            t.equal(pinned.targetWindowID, 918_273, "a host can pin an exact CGWindowID")
            pinned.targetWindowID = kCGNullWindowID
            t.equal(pinned.targetWindowID, kCGNullWindowID, "a null pin asks for the frontmost window")
            t.equal(
                ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF").targetWindowID,
                nil,
                "the CLI options stay untouched"
            )

            // Two displays, one window: the far display is skipped entirely, so a
            // second monitor costs one early-out instead of a halo.
            let primary = CGRect(x: 0, y: 0, width: 1512, height: 982)
            let farScreen = CGRect(x: 4000, y: 0, width: 1920, height: 1080)
            let frame = CGRect(x: 200, y: 300, width: 800, height: 600)
            t.expect(
                WindowSurfaceLayout.intersectsScreen(windowFrameAppKit: frame, screenFrameAppKit: primary),
                "the window's display carries the halo"
            )
            t.expect(
                !WindowSurfaceLayout.intersectsScreen(windowFrameAppKit: frame, screenFrameAppKit: farScreen),
                "the far display early-outs with a zeroed rect"
            )
            t.equal(
                WindowSurfaceLayout.shaderVector(
                    windowFrameAppKit: frame,
                    screenFrameAppKit: farScreen,
                    scale: 2,
                    visibility: 0
                ),
                SIMD4<Float>(0, 0, 0, 0),
                "and never receives geometry"
            )
        },
    ]
}
