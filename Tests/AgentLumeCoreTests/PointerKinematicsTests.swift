/// Real-path liquid-silk pointer trail: the pure `PointerPathHistory` recorder,
/// the backward-compatible `PointerKinematics` model, and three offscreen GPU
/// proofs driven by the shipped 24-point `[[buffer(1)]]` payload.
///
/// Everything here is hermetic. The physics is pure arithmetic, and the GPU
/// cases render into a private texture and read it back — no window, no
/// drawable, no screen pixels, no live user state.

import Foundation
import Darwin
import AppKit
import Metal
import AgentLumeCore

/// Byte-for-byte mirror of the 192-byte uniform block, so the probes can drive
/// the shipped shader without exposing engine internals.
private struct PointerProbeUniforms {
    var resolution: SIMD2<Float>
    var time: Float
    var duration: Float
    var colorCount: Int32
    var reduceMotion: Int32
    var edrHeadroom: Float
    var cornerRadius: Float
    var notchRect: SIMD4<Float>
    var motionStyle: Int32
    var lightMode: Int32
    var greenlightTime: Float
    var notchScale: Float
    var c0: SIMD4<Float>
    var c1: SIMD4<Float>
    var c2: SIMD4<Float>
    var c3: SIMD4<Float>
    var c4: SIMD4<Float>
    var c5: SIMD4<Float>
    var c6: SIMD4<Float>
    var c7: SIMD4<Float>
}

/// One rendered offscreen frame, kept as raw BGRA8 so the alpha channel can be
/// measured at exact shader-point coordinates.
private struct PointerProbeFrame {
    var pixels: [UInt8]
    var size: Int

    var bytesPerRow: Int { size * 4 }

    /// Alpha at one shader point (origin: texture centre, +Y up), sampled
    /// bilinearly so a coordinate never snaps to an asymmetric pixel window.
    func alpha(at point: SIMD2<Float>) -> Float {
        let fx = point.x + Float(size) * 0.5 - 0.5
        let fy = Float(size) * 0.5 - point.y - 0.5
        let x0 = Int(fx.rounded(.down))
        let y0 = Int(fy.rounded(.down))
        let tx = fx - Float(x0)
        let ty = fy - Float(y0)
        let topLeft = rawAlpha(column: x0, row: y0)
        let topRight = rawAlpha(column: x0 + 1, row: y0)
        let bottomLeft = rawAlpha(column: x0, row: y0 + 1)
        let bottomRight = rawAlpha(column: x0 + 1, row: y0 + 1)
        let top = topLeft + (topRight - topLeft) * tx
        let bottom = bottomLeft + (bottomRight - bottomLeft) * tx
        return top + (bottom - top) * ty
    }

    private func rawAlpha(column: Int, row: Int) -> Float {
        guard column >= 0, column < size, row >= 0, row < size else { return 0 }
        return Float(pixels[row * bytesPerRow + column * 4 + 3]) / 255.0
    }

    /// Brightest alpha within `radius` pixels of `point` (robust to rounding).
    func peakAlpha(around point: SIMD2<Float>, radius: Int = 2) -> Float {
        var peak: Float = 0
        for dy in -radius...radius {
            for dx in -radius...radius {
                peak = max(
                    peak,
                    alpha(at: point + SIMD2<Float>(Float(dx), Float(dy)))
                )
            }
        }
        return peak
    }

    /// Alpha-weighted luminous centroid in shader points, plus total energy.
    func luminosity() -> (centroid: SIMD2<Float>, energy: Double, peak: Float)? {
        var weightedX = 0.0
        var weightedY = 0.0
        var total = 0.0
        var peak: Float = 0
        for row in 0..<size {
            for column in 0..<size {
                let value = Float(pixels[row * bytesPerRow + column * 4 + 3]) / 255.0
                guard value > 0 else { continue }
                peak = max(peak, value)
                total += Double(value)
                weightedX += Double(value) * (Double(column) + 0.5)
                // Texture row 0 is the top of the drawable; shader +Y is up.
                weightedY += Double(value) * (Double(size - row) - 0.5)
            }
        }
        guard total > 0 else { return nil }
        return (
            SIMD2<Float>(
                Float(weightedX / total - Double(size) * 0.5),
                Float(weightedY / total - Double(size) * 0.5)
            ),
            total,
            peak
        )
    }
}

extension TestSpec {
    static let pointerKinematicsCases: [TestCase] = [

        // MARK: - Heading and wake (PointerKinematics stays backward compatible)

        TestCase("pointerKinematicsHeadingAndWake") { t in
            // Every cardinal direction produces the exact unit heading and a
            // wake that trails genuinely behind the movement.
            let speed: CGFloat = 4.0
            let norm = hypot(speed, speed)
            let directions: [(String, CGVector)] = [
                ("right", CGVector(dx: 1, dy: 0)),
                ("left", CGVector(dx: -1, dy: 0)),
                ("up", CGVector(dx: 0, dy: 1)),
                ("down", CGVector(dx: 0, dy: -1)),
            ]
            for (name, expected) in directions {
                let model = driveStraight(
                    from: CGPoint(x: 400, y: 400),
                    step: CGVector(dx: expected.dx * speed, dy: expected.dy * speed),
                    steps: 90
                )
                t.equal(model.velocityDir, expected, "moving \(name) settles on the exact unit heading")
                t.expect(
                    abs(hypot(model.velocityDir.dx, model.velocityDir.dy) - 1.0) < 1e-12,
                    "the \(name) heading stays a unit vector"
                )
                let gap = CGVector(
                    dx: model.trailPoint.x - model.livePoint.x,
                    dy: model.trailPoint.y - model.livePoint.y
                )
                let behind = gap.dx * expected.dx + gap.dy * expected.dy
                t.expect(behind < -10, "moving \(name) leaves the silk wake behind the cursor (\(behind))")
                t.expect(
                    hypot(gap.dx, gap.dy) <= PointerKinematics.maxWakePt + 0.001,
                    "the \(name) wake never exceeds maxWakePt"
                )
                t.equal(model.turnWhip, 0, "a straight \(name) glide reports zero curvature")
            }

            // Diagonal: the heading is the normalized step, exactly.
            let diagonal = driveStraight(
                from: CGPoint(x: 400, y: 400),
                step: CGVector(dx: speed, dy: speed),
                steps: 90
            )
            let expectedDiagonal = CGVector(dx: speed / norm, dy: speed / norm)
            t.equal(diagonal.velocityDir, expectedDiagonal, "a diagonal glide settles on the exact 45° heading")
            let diagonalGap = CGVector(
                dx: diagonal.trailPoint.x - diagonal.livePoint.x,
                dy: diagonal.trailPoint.y - diagonal.livePoint.y
            )
            t.expect(
                diagonalGap.dx * expectedDiagonal.dx + diagonalGap.dy * expectedDiagonal.dy < -10,
                "the diagonal wake trails behind the hand"
            )

            // The heading is remembered while the cursor rests: no snap to zero.
            var resting = diagonal
            let parked = resting.livePoint
            for _ in 0..<120 {
                resting.advance(to: parked, dt: 1.0 / 120.0)
            }
            t.equal(resting.velocityDir, expectedDiagonal, "stopping never snaps the remembered heading")
            t.expect(
                hypot(resting.trailPoint.x - parked.x, resting.trailPoint.y - parked.y) < 0.5,
                "the silk wake gathers back onto a resting cursor"
            )
            t.equal(resting.turnWhip, 0, "resting curvature decays to exactly zero")
        },

        // MARK: - Reversal

        TestCase("pointerKinematicsReversal") { t in
            var model = driveStraight(
                from: CGPoint(x: 600, y: 400),
                step: CGVector(dx: 4, dy: 0),
                steps: 90
            )
            t.equal(model.velocityDir, CGVector(dx: 1, dy: 0), "the run-up heads right")

            // One frame of the reversal: still finite, still unit length, and no
            // teleport in either the heading or the wake.
            let beforeFlip = model.velocityDir
            var point = model.livePoint
            point.x -= 4
            model.advance(to: point, dt: 1.0 / 120.0)
            t.expect(model.velocityDir.dx.isFinite && model.velocityDir.dy.isFinite, "the reversal heading is finite")
            t.expect(
                abs(hypot(model.velocityDir.dx, model.velocityDir.dy) - 1.0) < 1e-9,
                "the reversal heading stays unit length"
            )
            let swing = model.velocityDir.dx * beforeFlip.dx + model.velocityDir.dy * beforeFlip.dy
            t.expect(swing > 0.5, "a 180° flick never snaps the heading in one frame (dot \(swing))")
            let wakeGap = hypot(model.trailPoint.x - model.livePoint.x, model.trailPoint.y - model.livePoint.y)
            t.expect(wakeGap <= PointerKinematics.maxWakePt + 0.001, "the reversal wake stays inside the clamp")

            // Finish the flip: heading and wake both end up pointing left.
            for _ in 0..<120 {
                point.x -= 4
                model.advance(to: point, dt: 1.0 / 120.0)
            }
            t.expect(model.velocityDir.dx < -0.999999, "the heading swings fully into the new direction")
            t.expect(abs(model.velocityDir.dy) < 1e-6, "the reversed heading has no residual Y")
            t.expect(model.trailPoint.x > model.livePoint.x, "after reversing, the wake streams to the right")
            t.expect(model.turnWhip.isFinite, "the reversal curvature stays finite")
        },

        // MARK: - Signed curvature

        TestCase("pointerKinematicsSignedTurnWhip") { t in
            let rightThenUp = driveArc(
                from: CGPoint(x: 500, y: 500),
                speed: 4,
                steps: 80,
                from: 0,
                to: Double.pi / 2
            )
            let rightThenDown = driveArc(
                from: CGPoint(x: 500, y: 500),
                speed: 4,
                steps: 80,
                from: 0,
                to: -Double.pi / 2
            )

            t.expect(rightThenUp.turnWhip > 0.05, "right→up is a positive (counter-clockwise) whip")
            t.expect(rightThenDown.turnWhip < -0.05, "right→down is a negative (clockwise) whip")
            t.expect(
                rightThenUp.turnWhip * rightThenDown.turnWhip < 0,
                "opposite turns produce opposite-signed curvature"
            )
            t.expect(abs(rightThenUp.turnWhip) <= 1.0, "the whip stays inside -1…1")
            t.expect(abs(rightThenDown.turnWhip) <= 1.0, "the negative whip stays inside -1…1")

            // Straighten out: the curvature must bleed cleanly back to zero.
            var straightened = rightThenUp
            var point = straightened.livePoint
            for _ in 0..<240 {
                point.y += 4
                straightened.advance(to: point, dt: 1.0 / 120.0)
            }
            t.equal(straightened.turnWhip, 0, "moving straight decays the whip to exactly zero")
        },

        // MARK: - Graceful extremes

        TestCase("pointerKinematicsTeleportAndGuards") { t in
            var model = PointerKinematics(point: CGPoint(x: 0, y: 0))
            model.advance(to: CGPoint(x: 3000, y: -2000), dt: 1.0 / 120.0)
            let gap = hypot(model.trailPoint.x - 3000, model.trailPoint.y + 2000)
            t.expect(gap <= PointerKinematics.maxWakePt + 0.001, "a monitor teleport clamps the wake to 110 pt")
            t.expect(gap > 100, "the clamp still keeps a real silk lag")

            // Non-finite input is ignored, never propagated.
            let before = model
            model.advance(to: CGPoint(x: CGFloat.nan, y: 12), dt: 1.0 / 120.0)
            t.equal(model, before, "a non-finite cursor sample leaves the model untouched")

            // A stalled clock cannot over-integrate: dt clamps to 0.1 s, which
            // with the 110 pt wake clamp parks the tail exactly 110 pt behind.
            var stalled = PointerKinematics(point: CGPoint(x: 0, y: 0))
            stalled.advance(to: CGPoint(x: 1000, y: 0), dt: 10.0)
            t.expect(stalled.trailPoint.x.isFinite, "a stalled dt stays finite")
            t.expect(
                stalled.trailPoint.x > 889 && stalled.trailPoint.x < 891,
                "a stalled dt is clamped to 0.1 s and the wake to 110 pt (\(stalled.trailPoint.x))"
            )

            // Reduce Motion parks the model: zero wake, zero curvature.
            var calm = PointerKinematics(point: CGPoint(x: 10, y: 10))
            calm.advance(to: CGPoint(x: 300, y: 200), dt: 1.0 / 120.0)
            calm.reset(to: CGPoint(x: 42, y: 24))
            t.equal(calm.livePoint, CGPoint(x: 42, y: 24), "reset parks the live point")
            t.equal(calm.trailPoint, CGPoint(x: 42, y: 24), "reset parks the wake")
            t.equal(calm.turnWhip, 0, "reset clears the curvature")
        },

        // MARK: - Real-path S-curve fidelity

        TestCase("pointerPathHistorySCurveFidelity") { t in
            var history = PointerPathHistory(point: sCurve(-105))
            var x: CGFloat = -105
            var previousHead = history.head
            var previousTarget = sCurve(x)
            var maxHeadStep: CGFloat = 0
            var maxRawStep: CGFloat = 0
            var maxAheadGap: CGFloat = 0

            for _ in 0..<28 {
                x += 7.5
                let target = sCurve(x)
                history.advance(to: target, dt: 1.0 / 120.0)
                let head = history.head
                maxHeadStep = max(maxHeadStep, hypot(head.x - previousHead.x, head.y - previousHead.y))
                maxRawStep = max(maxRawStep, hypot(target.x - previousTarget.x, target.y - previousTarget.y))
                // The head may lag, but it must never run ahead of the hand.
                maxAheadGap = max(maxAheadGap, head.x - target.x)
                previousHead = head
                previousTarget = target
            }

            t.expect(
                maxHeadStep <= maxRawStep * 1.02,
                "the pinned head never moves further per frame than the hand did (\(maxHeadStep) vs \(maxRawStep) pt)"
            )
            t.expect(maxAheadGap <= 0.01, "the head never runs ahead of the real cursor")
            t.expect(
                hypot(history.head.x - x, history.head.y - sCurve(x).y) < 8.0,
                "the head stays within one 120 Hz frame of the physical cursor"
            )
            t.equal(history.count, PointerPathHistory.maxPoints, "the trail fills all 24 real-path slots")
            t.expect(history.node(at: 0)?.age == 0, "node 0 is always the live tip at age 0")

            // Every recorded node sits on the real analytic S-curve: the path is
            // recorded, not invented, and the relaxation never flattens it away.
            var worst: CGFloat = 0
            for node in history.activeNodes {
                worst = max(worst, distanceToSCurve(node.point))
            }
            t.expect(worst < 2.0, "all 24 nodes stay on the real S-curve (worst \(worst) pt)")

            // Ages increase monotonically from the head to the dissolving tail.
            var monotonic = true
            var lastAge = -1.0
            for node in history.activeNodes {
                if node.age < lastAge { monotonic = false }
                lastAge = node.age
            }
            t.expect(monotonic, "ages increase monotonically from head to tail")
            t.expect(lastAge <= PointerPathHistory.maxAge, "no node outlives maxAge")
        },

        // MARK: - De-jitter, teleport guard, NaN safety

        TestCase("pointerPathHistoryDeJitterAndTeleport") { t in
            // A steady sweep: one frame of lag, never more.
            var sweep = PointerPathHistory(point: .zero)
            var x: CGFloat = 0
            for _ in 0..<60 {
                x += 8
                sweep.advance(to: CGPoint(x: x, y: 0), dt: 1.0 / 120.0)
            }
            let lag = x - sweep.head.x
            t.expect(lag > 0, "the de-jitter filter always lags the raw sample, never leads it")
            t.expect(lag <= 8.6, "a 960 pt/s sweep stays within one 120 Hz frame of the hand (lag \(lag) pt)")

            // Trackpad micro-noise: an alternating ±0.7 pt tremor on a straight
            // line must be attenuated, not amplified, and stay finite.
            var noisy = PointerPathHistory(point: .zero)
            var noiseX: CGFloat = 0
            var firstHalfNoise: CGFloat = 0
            var steadyNoise: CGFloat = 0
            for frame in 0..<160 {
                noiseX += 2
                let jitter: CGFloat = (frame % 2 == 0) ? 0.7 : -0.7
                noisy.advance(to: CGPoint(x: noiseX, y: jitter), dt: 1.0 / 120.0)
                firstHalfNoise = max(firstHalfNoise, abs(noisy.head.y))
                if frame >= 80 {
                    steadyNoise = max(steadyNoise, abs(noisy.head.y))
                }
            }
            t.expect(firstHalfNoise < 0.55, "sub-pixel trackpad tremor is attenuated (\(firstHalfNoise) pt)")
            t.expect(steadyNoise < 0.40, "settled tremor is halved by the 8 ms filter (\(steadyNoise) pt)")
            t.expect(noisy.head.y.isFinite, "the filtered head stays finite")

            // A single-frame teleport restarts the path instead of drawing a
            // 3000 pt straight ribbon.
            var warped = sweep
            warped.advance(to: CGPoint(x: 3000, y: -2000), dt: 1.0 / 120.0)
            t.equal(warped.count, 1, "a monitor teleport restarts the path at the new point")
            t.equal(warped.head, CGPoint(x: 3000, y: -2000), "the restarted head is the new cursor")
            t.equal(warped.tail, warped.head, "a restarted path has no invented history")

            // Non-finite samples are ignored; a stalled dt cannot over-integrate.
            let before = noisy
            noisy.advance(to: CGPoint(x: CGFloat.nan, y: 0), dt: 1.0 / 120.0)
            t.equal(noisy, before, "a non-finite cursor sample leaves the recorder untouched")
            var stalled = PointerPathHistory(point: .zero)
            stalled.advance(to: CGPoint(x: 500, y: 0), dt: 10.0)
            t.expect(stalled.head.x.isFinite && stalled.head.y.isFinite, "a stalled dt stays finite")
            t.expect(abs(stalled.head.x - 500) < 0.01, "a stalled dt snaps the head to the only sample it has")
        },

        // MARK: - Laplacian relaxation and age pruning

        TestCase("pointerPathHistoryRelaxationAndPruning") { t in
            // A straight run with one 3 pt tremor frame, then a calm stop: the
            // tremor must melt into silk while the S-faithful path stays put.
            var history = PointerPathHistory(point: CGPoint(x: 0, y: 0))
            var x: CGFloat = 0
            for _ in 0..<10 {
                x += 6
                history.advance(to: CGPoint(x: x, y: 0), dt: 1.0 / 120.0)
            }
            x += 6
            history.advance(to: CGPoint(x: x, y: 3), dt: 1.0 / 120.0)
            for _ in 0..<4 {
                x += 6
                history.advance(to: CGPoint(x: x, y: 0), dt: 1.0 / 120.0)
            }
            let before = interiorDeviation(history)
            t.expect(before > 1.5, "the tremor is recorded in the interior of the trail (\(before) pt)")

            let parked = CGPoint(x: x, y: 0)
            for _ in 0..<20 {
                history.advance(to: parked, dt: 1.0 / 120.0)
            }
            let after = interiorDeviation(history)
            t.expect(after < before * 0.7, "Laplacian relaxation melts the tremor (\(before) -> \(after) pt)")
            t.expect(
                hypot(history.head.x - parked.x, history.head.y - parked.y) < 0.01,
                "relaxation never moves the pinned head"
            )

            // A long run caps at 24 nodes and never exceeds maxAge...
            var long = PointerPathHistory(point: .zero)
            var position = CGPoint.zero
            for _ in 0..<400 {
                position.x += 5
                long.advance(to: position, dt: 1.0 / 120.0)
            }
            t.equal(long.count, PointerPathHistory.maxPoints, "the ring caps at 24 real nodes")
            for node in long.activeNodes {
                t.expect(node.age <= PointerPathHistory.maxAge + 1e-9, "every node ages out at maxAge")
            }
            t.expect(
                (long.activeNodes.last?.age ?? -1) <= PointerPathHistory.maxAge,
                "the tail is the oldest node and still inside the lifetime"
            )

            // ...and a full second at rest prunes everything but the live tip.
            for _ in 0..<130 {
                long.advance(to: position, dt: 1.0 / 120.0)
            }
            t.equal(long.count, 1, "a resting cursor prunes the trail down to node 0")
            t.expect(
                hypot((long.node(at: 0)?.point.x ?? 0) - position.x, (long.node(at: 0)?.point.y ?? 0) - position.y) < 0.01,
                "the surviving node is the live cursor"
            )
            t.expect(long.restAmount > 0.99, "the resting scalar has fully relaxed (\(long.restAmount))")
        },

        // MARK: - restAmount / speedNorm damping

        TestCase("pointerRestAmountStopStart") { t in
            var history = PointerPathHistory(point: .zero)
            t.equal(history.restAmount, 1, "a fresh history starts calmly at rest")

            var x: CGFloat = 0
            var previous = history.restAmount
            var maxStep: Float = 0
            var monotonicDown = true
            for _ in 0..<70 {
                x += 18
                history.advance(to: CGPoint(x: x, y: 0), dt: 1.0 / 120.0)
                maxStep = max(maxStep, abs(history.restAmount - previous))
                if history.restAmount > previous + 1e-6 { monotonicDown = false }
                previous = history.restAmount
            }
            t.expect(history.restAmount < 0.05, "moving damps restAmount to ~0 (\(history.restAmount))")
            t.expect(monotonicDown, "restAmount decays monotonically while moving")
            t.expect(history.speedNorm > 0.9, "a fast sweep saturates speedNorm (\(history.speedNorm))")

            let parked = CGPoint(x: x, y: 0)
            // The filtered head keeps gliding for ~4 frames after the hand stops,
            // so `restAmount` only starts rising once the silk has caught up.
            // From then on it must climb monotonically, frame after frame.
            var monotonicUp = true
            for frame in 0..<70 {
                history.advance(to: parked, dt: 1.0 / 120.0)
                maxStep = max(maxStep, abs(history.restAmount - previous))
                if frame >= 8, history.restAmount < previous - 1e-6 { monotonicUp = false }
                previous = history.restAmount
            }
            t.expect(history.restAmount > 0.95, "stopping damps restAmount back to ~1 (\(history.restAmount))")
            t.expect(monotonicUp, "restAmount rises monotonically once the silk settles")
            t.expect(history.speedNorm < 0.05, "speedNorm bleeds to zero at rest")
            t.expect(maxStep < 0.07, "no frame ever snaps restAmount (max step \(maxStep))")

            // Starting again is just as smooth, and nothing ever goes NaN.
            for _ in 0..<70 {
                x += 18
                history.advance(to: CGPoint(x: x, y: 0), dt: 1.0 / 120.0)
                t.expect(history.restAmount.isFinite, "restAmount stays finite through a restart")
            }
            t.expect(history.restAmount < 0.05, "restarting pulls restAmount back to ~0")
        },

        // MARK: - GPU buffer layout

        TestCase("pointerTrailBufferLayout") { t in
            t.equal(MetalAuraLayout.uniformsStride, 192, "CausticUniforms is untouched at exactly 192 bytes")
            t.equal(MetalAuraLayout.pointerTrailStride, 416, "the 24-point trail is exactly 416 bytes")
            t.equal(MetalAuraLayout.pointerTrailPointsOffset, 32, "points start right after the 32-byte prologue")
            t.equal(MemoryLayout<PointerTrailBuffer>.alignment, 16, "the trail block is 16-byte aligned")
            t.equal(MetalAuraLayout.pointerTrailStride % 16, 0, "the trail stride is 16-byte aligned")
            t.equal(PointerTrailBuffer.capacity, 24, "the trail carries 24 real-path points")
            t.equal(PointerTrailBuffer.capacity * MemoryLayout<SIMD4<Float>>.stride + 32, 416, "24 float4 + 32 = 416")

            var buffer = PointerTrailBuffer()
            buffer.setPoint(0, SIMD4<Float>(1, 2, 0, 1))
            buffer.setPoint(23, SIMD4<Float>(-5, -6, 0.4, 1.2))
            t.equal(buffer.point(at: 0), SIMD4<Float>(1, 2, 0, 1), "node 0 round-trips")
            t.equal(buffer.point(at: 23), SIMD4<Float>(-5, -6, 0.4, 1.2), "node 23 round-trips")
            t.equal(buffer.point(at: 25), SIMD4<Float>.zero, "out-of-range reads are zero, never a trap")
            buffer.setPoint(24, SIMD4<Float>(9, 9, 9, 9))
            buffer.setPoint(-1, SIMD4<Float>(9, 9, 9, 9))
            t.equal(buffer.point(at: 24), SIMD4<Float>.zero, "out-of-range writes are ignored")

            let source = MetalAuraLayout.causticShaderSource
            t.expect(source.contains("struct PointerTrail {"), "the MSL mirrors the fixed trail struct")
            t.expect(source.contains("float4 points[24];"), "the MSL carries exactly 24 float4 points")
            t.expect(
                source.contains("constant PointerTrail& trail [[buffer(1)]]"),
                "the trail is bound at [[buffer(1)]]"
            )
        },

        // MARK: - Per-display conversion

        TestCase("pointerTrailBuildBufferCoordinates") { t in
            var history = PointerPathHistory(point: CGPoint(x: 1000, y: 500))
            for step in 1...8 {
                history.advance(
                    to: CGPoint(x: 1000 + CGFloat(step) * 6, y: 500 + CGFloat(step) * 3),
                    dt: 1.0 / 120.0
                )
            }

            // Primary display: AppKit Y-up global points, centre-relative.
            let primary = CGRect(x: 0, y: 0, width: 1512, height: 982)
            let buffer = history.buildBuffer(screenFrame: primary)
            t.equal(Int(buffer.count), history.count, "every active node reaches the GPU")
            t.equal(buffer.maxAge, Float(PointerPathHistory.maxAge), "the lifetime rides in the payload")
            t.equal(buffer.restAmount, history.restAmount, "restAmount rides in the payload")
            t.equal(buffer.speedNorm, history.speedNorm, "speedNorm rides in the payload")

            let head = buffer.point(at: 0)
            t.equal(head.z, 0, "node 0 reaches the GPU with ageSec 0")
            t.expect(abs(head.x - Float(history.head.x - primary.midX)) < 0.001, "node 0 is centre-relative in X")
            t.expect(abs(head.y - Float(history.head.y - primary.midY)) < 0.001, "node 0 is Y-up centre-relative in Y")
            t.expect(
                abs(buffer.point(at: 1).z - Float(history.node(at: 1)?.age ?? -1)) < 1e-5,
                "node 1 carries its real age in seconds"
            )

            // Bounds: tight AABB plus the documented 56 pt pad, and every point
            // inside it (that is the shader's four-comparison early-out).
            var minX = Float.greatestFiniteMagnitude
            var minY = Float.greatestFiniteMagnitude
            var maxX = -Float.greatestFiniteMagnitude
            var maxY = -Float.greatestFiniteMagnitude
            for index in 0..<Int(buffer.count) {
                let point = buffer.point(at: index)
                minX = min(minX, point.x)
                minY = min(minY, point.y)
                maxX = max(maxX, point.x)
                maxY = max(maxY, point.y)
                t.expect(
                    point.x >= buffer.boundsMin.x && point.x <= buffer.boundsMax.x
                        && point.y >= buffer.boundsMin.y && point.y <= buffer.boundsMax.y,
                    "node \(index) lies inside the early-out AABB"
                )
            }
            t.expect(abs(buffer.boundsMin.x - (minX - 56)) < 0.001, "boundsMin.x is the tight min minus 56 pt")
            t.expect(abs(buffer.boundsMin.y - (minY - 56)) < 0.001, "boundsMin.y is the tight min minus 56 pt")
            t.expect(abs(buffer.boundsMax.x - (maxX + 56)) < 0.001, "boundsMax.x is the tight max plus 56 pt")
            t.expect(abs(buffer.boundsMax.y - (maxY + 56)) < 0.001, "boundsMax.y is the tight max plus 56 pt")

            // A display to the right of the primary: the same global path lands
            // in that display's own space, so each screen gets its own buffer.
            let secondary = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
            let shifted = history.buildBuffer(screenFrame: secondary)
            let shiftedHead = shifted.point(at: 0)
            t.expect(abs(shiftedHead.x - Float(history.head.x - secondary.midX)) < 0.001, "the second display gets its own X origin")
            t.expect(abs(shiftedHead.x - head.x) > 500, "the two displays do not share a coordinate space")
        },

        // MARK: - Shader contracts

        TestCase("pointerSilkShaderContracts") { t in
            let source = MetalAuraLayout.causticShaderSource
            t.expect(source.contains("float4 pointerFragment(VertexOut in"), "the real-path pointer helper exists")
            t.expect(source.contains("return pointerFragment(in, u, trail);"), "the dispatch passes the trail buffer")
            t.expect(source.contains("trail.boundsMin.x"), "the shader early-outs on the trail AABB")
            t.expect(!source.contains("organicDrift"), "the old synthetic idle orbit is gone")

            guard let start = source.range(of: "float4 pointerFragment(VertexOut in"),
                  let end = source.range(of: "fragment float4 causticFragment"),
                  start.lowerBound < end.lowerBound else {
                t.expect(false, "the shader markers no longer delimit pointerFragment")
                return
            }
            let body = String(source[start.lowerBound..<end.lowerBound])
            t.expect(body.contains("if (count < 1)"), "an empty trail draws nothing")
            t.expect(body.contains("for (int k = 0; k < count; k++)"), "every real path segment is evaluated")
            t.expect(body.contains("projectQuadBezier("), "segments are projected, not approximated by a polyline")
            t.expect(body.contains("chordDistance("), "far segments are pruned by a conservative bound")
            t.expect(body.contains("trail.points[k]"), "the nodes are the control points of the spline")
            t.expect(body.contains("causticWave"), "pointerFragment shares liquid caustic DNA with bezel and notch")
            t.expect(!body.contains("backOcclusion"), "no circular donut is punched out around the cursor tip")
            t.expect(body.contains("silkArcFade"), "the ribbon is gated on continuous arc length, not node count")
            t.expect(!body.contains("float(count)"), "the ribbon never divides by the discrete node count")
            t.expect(!body.contains("bestS"), "no discrete index parameter is left in the ribbon shading")
            t.expect(body.contains("liveArcPt"), "the visible arc length is measured from the real path")
            t.expect(body.contains("bestArc * 0.085"), "the caustic phase is a spatial coordinate in points")
            t.expect(!body.contains("atan2("), "pointerFragment has zero atan2 branch cuts")
            t.expect(!body.contains("moveWeight"), "no cross-fade between oscillating regimes is left")

            // Every smoothstep must keep edge0 < edge1, with literal edges.
            let edges = smoothstepEdges(in: body)
            t.expect(edges.count >= 8, "pointerFragment keeps its full smoothstep set")
            for (edge0, edge1) in edges {
                if let low = Double(edge0), let high = Double(edge1) {
                    t.expect(low < high, "smoothstep(\(edge0), \(edge1)) is not reversed")
                } else {
                    t.expect(false, "unexpected symbolic smoothstep(\(edge0), \(edge1))")
                }
            }
        },

        // MARK: - Offscreen GPU: real S-curve

        TestCase("pointerSilkGPUSCurveProof") { t in
            t.equal(MemoryLayout<PointerProbeUniforms>.stride, 192, "the probe mirror keeps the 192-byte stride")
            guard let device = MTLCreateSystemDefaultDevice() else {
                t.expect(true, "no Metal device on this host; offscreen GPU proof skipped")
                return
            }
            let source = MetalAuraLayout.causticShaderSource
            guard let library = try? device.makeLibrary(source: source, options: nil),
                  let vertexFunction = library.makeFunction(name: "causticVertex"),
                  let fragmentFunction = library.makeFunction(name: "causticFragment") else {
                t.expect(false, "the real-path shader no longer compiles on the live Metal device")
                return
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
                  let queue = device.makeCommandQueue() else {
                t.expect(false, "the offscreen trail pipeline could not be created")
                return
            }

            let size = 400
            let scale: Float = 1
            guard let frame = renderTrailProbe(
                device: device,
                queue: queue,
                pipeline: pipeline,
                trail: sCurveTrail(scale: scale),
                size: size
            ) else {
                t.expect(false, "the S-curve probe render produced no pixels")
                return
            }

            // Both lobes of a real S must be lit. A naive head->tail ribbon could
            // never light two lobes at once; only the recorded path can.
            let amplitude: Float = 62
            for x in stride(from: Float(30), through: Float(90), by: 30) {
                let y = amplitude * sin(Float.pi * x / 120)
                let alpha = frame.peakAlpha(around: SIMD2<Float>(x, y))
                t.expect(alpha > 0.15, "the upper S lobe is luminous at (\(x), \(y)) (alpha \(alpha))")
            }
            for x in stride(from: Float(-90), through: Float(-30), by: 30) {
                let y = amplitude * sin(Float.pi * x / 120)
                let alpha = frame.peakAlpha(around: SIMD2<Float>(x, y))
                t.expect(alpha > 0.15, "the lower S lobe is luminous at (\(x), \(y)) (alpha \(alpha))")
            }

            // The curve crosses the axis at x = 0, so the crossing is lit...
            t.expect(frame.peakAlpha(around: SIMD2<Float>(0, 0)) > 0.15, "the S crossing is luminous")
            // ...while the straight head->tail CHORD is not: (±60, 0) sits on the
            // chord but ~48 pt away from the real S, and reads at most one LSB.
            t.expect(frame.alpha(at: SIMD2<Float>(60, 0)) <= 1.0 / 255.0, "the straight chord stays dark on the right")
            t.expect(frame.alpha(at: SIMD2<Float>(-60, 0)) <= 1.0 / 255.0, "the straight chord stays dark on the left")
            // Far off the curve but inside the AABB: nothing leaks.
            t.expect(frame.alpha(at: SIMD2<Float>(0, 110)) <= 1.0 / 255.0, "110 pt above the S stays dark")
            t.expect(frame.alpha(at: SIMD2<Float>(0, -110)) <= 1.0 / 255.0, "110 pt below the S stays dark")
            // Outside the AABB: instant zero, no optics evaluated at all.
            t.expect(frame.alpha(at: SIMD2<Float>(190, 190)) == 0, "outside the AABB the shader returns 0")
            t.expect(frame.alpha(at: SIMD2<Float>(-195, 0)) == 0, "the ribbon never paints the far left edge")

            let luminosity = frame.luminosity()
            t.expect(luminosity != nil, "the S-curve probe carries luminous energy")
            t.expect((luminosity?.peak ?? 0) > 0.25, "the S-curve silk has a bright core (peak \(luminosity?.peak ?? 0))")
        },

        // MARK: - Offscreen GPU: resting pearl

        TestCase("pointerRestingPearlGPUProof") { t in
            guard let device = MTLCreateSystemDefaultDevice() else {
                t.expect(true, "no Metal device on this host; offscreen GPU proof skipped")
                return
            }
            let source = MetalAuraLayout.causticShaderSource
            guard let library = try? device.makeLibrary(source: source, options: nil),
                  let vertexFunction = library.makeFunction(name: "causticVertex"),
                  let fragmentFunction = library.makeFunction(name: "causticFragment") else {
                t.expect(false, "the resting-pearl shader no longer compiles on the live Metal device")
                return
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
                  let queue = device.makeCommandQueue() else {
                t.expect(false, "the offscreen pearl pipeline could not be created")
                return
            }

            var trail = PointerTrailBuffer()
            trail.count = 1
            trail.maxAge = Float(PointerPathHistory.maxAge)
            trail.restAmount = 1
            trail.speedNorm = 0
            trail.setPoint(0, SIMD4<Float>(0, 0, 0, 1))
            trail.boundsMin = SIMD2<Float>(repeating: -56)
            trail.boundsMax = SIMD2<Float>(repeating: 56)

            guard let frame = renderTrailProbe(
                device: device,
                queue: queue,
                pipeline: pipeline,
                trail: trail,
                size: 400
            ) else {
                t.expect(false, "the resting-pearl probe render produced no pixels")
                return
            }
            guard let luminosity = frame.luminosity() else {
                t.expect(false, "the resting pearl rendered no luminosity")
                return
            }

            // Zero jitter, zero offset: the calm halo is centred on the cursor.
            t.expect(luminosity.peak > 0.3, "the resting pearl is bright (peak \(luminosity.peak))")
            t.expect(
                abs(luminosity.centroid.x) < 1.0 && abs(luminosity.centroid.y) < 1.0,
                "the resting halo centroid is pinned to the cursor (\(luminosity.centroid))"
            )
            // The rotating caustic glint is antipodal, so the ring is exactly
            // mirror-symmetric through the centre even while it turns.
            for radius in [Float(8), 11.5, 16] {
                let right = frame.peakAlpha(around: SIMD2<Float>(radius, 0), radius: 1)
                let left = frame.peakAlpha(around: SIMD2<Float>(-radius, 0), radius: 1)
                let up = frame.peakAlpha(around: SIMD2<Float>(0, radius), radius: 1)
                let down = frame.peakAlpha(around: SIMD2<Float>(0, -radius), radius: 1)
                t.expect(abs(right - left) < 0.03, "the r=\(radius) ring is mirror-symmetric in X")
                t.expect(abs(up - down) < 0.03, "the r=\(radius) ring is mirror-symmetric in Y")
            }
            // No orbit and no drifting tail: everything dies out well inside the pad.
            t.expect(frame.alpha(at: SIMD2<Float>(0, 40)) == 0, "the resting pearl never paints 40 pt away")
            t.expect(frame.alpha(at: SIMD2<Float>(40, 0)) == 0, "the resting pearl never paints 40 pt sideways")

            // Moving again with a lone node draws NOTHING: the degenerate
            // 1-node path must never pop an 11 pt halo at the cursor.
            var lone = trail
            lone.restAmount = 0
            if let loneFrame = renderTrailProbe(
                device: device, queue: queue, pipeline: pipeline, trail: lone, size: 400
            ) {
                t.isNil(loneFrame.luminosity(), "a lone node while moving paints zero pixels (zero pop)")
            } else {
                t.expect(false, "the lone-node probe render produced no pixels")
            }

            // A real moving trail keeps its hot silk core exactly on the cursor.
            var moving = trail
            moving.restAmount = 0
            moving.count = 4
            for index in 1..<4 {
                moving.setPoint(index, SIMD4<Float>(-Float(index) * 6, 0, 0, 1))
            }
            if let movingFrame = renderTrailProbe(
                device: device, queue: queue, pipeline: pipeline, trail: moving, size: 400
            ), let movingLuminosity = movingFrame.luminosity() {
                t.expect(
                    movingFrame.peakAlpha(around: SIMD2<Float>(0, 0)) > 0.3,
                    "the moving silk core is bright on the cursor itself"
                )
                t.expect(
                    movingLuminosity.centroid.x < -1.0 && movingLuminosity.centroid.x > -20.0,
                    "the moving ribbon trails behind the tip (\(movingLuminosity.centroid))"
                )
            } else {
                t.expect(false, "the moving-head probe rendered no luminosity")
            }
        },

        // MARK: - Offscreen GPU: stop-transition continuity

        TestCase("pointerSilkGPUStopTransitionContinuity") { t in
            guard let device = MTLCreateSystemDefaultDevice() else {
                t.expect(true, "no Metal device on this host; offscreen GPU proof skipped")
                return
            }
            let source = MetalAuraLayout.causticShaderSource
            guard let library = try? device.makeLibrary(source: source, options: nil),
                  let vertexFunction = library.makeFunction(name: "causticVertex"),
                  let fragmentFunction = library.makeFunction(name: "causticFragment") else {
                t.expect(false, "the stop-transition shader no longer compiles on the live Metal device")
                return
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
                  let queue = device.makeCommandQueue() else {
                t.expect(false, "the offscreen stop-transition pipeline could not be created")
                return
            }

            // A real 120 Hz sweep: 30 frames x 6 pt = 180 pt of travel, then a
            // dead stop held for 65 frames (0.54 s > maxAge) so `count` falls all
            // the way to 1 while restAmount climbs from 0 to 1.
            let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
            var cursor = CGPoint(x: screen.midX - 90, y: screen.midY)
            var history = PointerPathHistory(point: cursor)
            for _ in 0..<30 {
                cursor.x += 6
                history.advance(to: cursor, dt: 1.0 / 120.0)
            }
            let parked = cursor

            struct StopSample {
                let frame: Int
                let count: Int
                let rest: Float
                let peak: Float
                let energy: Double
                let head: SIMD2<Float>
            }

            var samples: [StopSample] = []
            var buffers: [Int: PointerTrailBuffer] = [:]
            var resting: PointerProbeFrame?
            for frame in 0...64 {
                if frame > 0 {
                    history.advance(to: parked, dt: 1.0 / 120.0)
                }
                let trail = history.buildBuffer(screenFrame: screen)
                buffers[frame] = trail
                guard let probe = renderTrailProbe(
                    device: device, queue: queue, pipeline: pipeline, trail: trail, size: 400
                ) else {
                    t.expect(false, "the stop-transition probe produced no pixels at frame \(frame)")
                    return
                }
                guard let luminosity = probe.luminosity() else {
                    t.expect(false, "frame \(frame) of the stop transition rendered nothing")
                    return
                }
                let head = trail.point(at: 0)
                samples.append(StopSample(
                    frame: frame,
                    count: history.count,
                    rest: history.restAmount,
                    peak: luminosity.peak,
                    energy: luminosity.energy,
                    head: SIMD2<Float>(head.x, head.y)
                ))
                if frame == 64 { resting = probe }
            }

            t.equal(samples.count, 65, "the whole stop transition was rendered")
            guard let first = samples.first, let last = samples.last, let restingFrame = resting else {
                t.expect(false, "the stop transition produced no samples")
                return
            }
            t.expect(first.count >= 20, "the sweep fills the trail (\(first.count) nodes)")
            t.equal(last.count, 1, "the trail collapses to the single live node")
            t.expect(last.rest > 0.95, "restAmount reaches the resting state (\(last.rest))")

            // 1. No frame may out-shine the moving ribbon, and the peak may never
            //    step UP: a flash of any kind is exactly what we are eliminating.
            let peakCeiling = first.peak + 1.5 / 255.0
            var worstPeakRise: Float = 0
            var worstPeakDetail = ""
            var worstEnergyStep = 0.0
            for index in 1..<samples.count {
                let previous = samples[index - 1]
                let current = samples[index]
                if current.peak - previous.peak > worstPeakRise {
                    worstPeakRise = current.peak - previous.peak
                    worstPeakDetail = "frame \(current.frame): peak \(previous.peak)->\(current.peak)"
                        + ", nodes \(current.count), rest \(current.rest)"
                }
                let scale = max(max(previous.energy, current.energy), 1.0)
                worstEnergyStep = max(worstEnergyStep, abs(current.energy - previous.energy) / scale)
                t.expect(
                    current.peak <= peakCeiling,
                    "frame \(current.frame) never flashes brighter than the moving ribbon"
                )
            }
            t.expect(worstPeakRise < 1.5 / 255.0, "peak alpha never steps up (\(worstPeakDetail))")
            t.expect(worstEnergyStep < 0.20, "total energy moves smoothly frame to frame (\(worstEnergyStep))")

            // 2. The prune invariant, isolated from normal ageing: take a real
            //    mid-collapse trail and render it twice — once as recorded, once
            //    with `count` decremented exactly as `prune()` would. The dropped
            //    node is at the very end of its life (within one frame of maxAge,
            //    already rendering fade 0.000000), so the two frames must agree
            //    to the last LSB.
            var worstPrunePixel: Float = 0
            var worstPruneEnergy = 0.0
            var prunedFrames = 0
            for frame in 30...52 {
                guard let snapshot = buffers[frame], snapshot.count > 1 else { continue }
                let dropped = snapshot.point(at: Int(snapshot.count) - 1)
                guard dropped.z >= Float(PointerPathHistory.maxAge) - Float(3.0 / 120.0) else { continue }
                var pruned = snapshot
                pruned.count -= 1
                guard let full = renderTrailProbe(
                    device: device, queue: queue, pipeline: pipeline, trail: snapshot, size: 400
                ), let less = renderTrailProbe(
                    device: device, queue: queue, pipeline: pipeline, trail: pruned, size: 400
                ), let fullLuminosity = full.luminosity(), let lessLuminosity = less.luminosity() else {
                    t.expect(false, "the prune A/B probe at frame \(frame) produced no pixels")
                    continue
                }
                var delta: Float = 0
                for index in stride(from: 3, to: full.pixels.count, by: 4) {
                    let fullAlpha = Float(full.pixels[index]) / 255.0
                    let lessAlpha = Float(less.pixels[index]) / 255.0
                    delta = max(delta, abs(fullAlpha - lessAlpha))
                }
                worstPrunePixel = max(worstPrunePixel, delta)
                worstPruneEnergy = max(
                    worstPruneEnergy,
                    abs(fullLuminosity.energy - lessLuminosity.energy) / max(fullLuminosity.energy, 1.0)
                )
                prunedFrames += 1
            }
            t.expect(prunedFrames >= 8, "the collapse A/B checks \(prunedFrames) real prune instants")
            t.expect(worstPrunePixel <= 1.5 / 255.0, "pruning a dead node moves no pixel (max \(worstPrunePixel))")
            t.expect(worstPruneEnergy < 0.005, "pruning a dead node changes no energy (\(worstPruneEnergy))")

            // 3. The ribbon dissolves into the ember instead of popping into it.
            t.expect(last.energy < first.energy, "the resting ember is quieter than the moving ribbon")

            // 4. Zero circular donut: the resting lume falls strictly
            //    monotonically outward — no ring, no dark hole, no hard rim.
            let head = last.head
            var previousAlpha = Float.greatestFiniteMagnitude
            for radius in [Float(0), 4, 8, 12, 18, 38] {
                let value = restingFrame.alpha(at: head + SIMD2<Float>(radius, 0))
                let turned = restingFrame.alpha(at: head + SIMD2<Float>(0, radius))
                t.expect(
                    value < previousAlpha,
                    "resting alpha falls strictly at r=\(radius) pt (\(value) < \(previousAlpha))"
                )
                t.expect(
                    abs(turned - value) <= 1.0 / 255.0,
                    "resting lume is radially symmetric at r=\(radius) pt (\(turned) vs \(value))"
                )
                previousAlpha = value
            }
            // 5. Noisy trackpad deceleration: discrete 1-pixel braking ticks must
            //    never bounce restAmount back down once the hand has slowed to rest.
            var trackpad = PointerPathHistory(point: .zero)
            var tx: CGFloat = 0
            for _ in 0..<40 {
                tx += 10
                trackpad.advance(to: CGPoint(x: tx, y: 0), dt: 1.0 / 120.0)
            }
            var prevRest = trackpad.restAmount
            var worstDrop: Float = 0
            for frame in 0..<80 {
                // Simulate occasional 1-pixel trackpad quantisation ticks as finger lifts.
                if frame == 14 || frame == 24 { tx += 0.5 }
                trackpad.advance(to: CGPoint(x: tx, y: 0), dt: 1.0 / 120.0)
                if frame >= 12 {
                    worstDrop = max(worstDrop, prevRest - trackpad.restAmount)
                }
                prevRest = trackpad.restAmount
            }
            t.expect(
                worstDrop < 0.015,
                "trackpad micro-ticks during braking never bounce restAmount (worst drop \(worstDrop))"
            )

            // 6. Zero front-vs-back half-moon snap at the cursor tip during late
            //    stop frames (frames 30..50): the front of the head must not linger
            //    brightly after the back has faded.
            var worstHeadFrontJump: Float = 0
            var previousFrontAlpha: Float?
            for frame in 25...55 {
                guard let snapshot = buffers[frame],
                      let probe = renderTrailProbe(
                          device: device, queue: queue, pipeline: pipeline, trail: snapshot, size: 400
                      ) else { continue }
                let h = snapshot.point(at: 0)
                let front = probe.alpha(at: SIMD2<Float>(h.x + 4, h.y))
                if let prev = previousFrontAlpha {
                    worstHeadFrontJump = max(worstHeadFrontJump, abs(front - prev))
                }
                previousFrontAlpha = front
            }
            t.expect(
                worstHeadFrontJump < 0.06,
                "cursor head front alpha glides cleanly with no half-moon snap (max step \(worstHeadFrontJump))"
            )
            t.expect(previousAlpha == 0, "the resting ember is exactly zero at r=38 pt")
        },
    ]

    // MARK: - Pure driving helpers

    private static let pointerFrameDt: Double = 1.0 / 120.0

    private static func driveStraight(
        from start: CGPoint,
        step: CGVector,
        steps: Int,
        dt: Double = pointerFrameDt
    ) -> PointerKinematics {
        var model = PointerKinematics(point: start)
        var point = start
        for _ in 0..<steps {
            point.x += step.dx
            point.y += step.dy
            model.advance(to: point, dt: dt)
        }
        return model
    }

    /// Drives a constant-speed arc from `from` to `to` radians, one 4 pt step
    /// per frame, so the per-frame cross product is a real sustained curvature.
    private static func driveArc(
        from start: CGPoint,
        speed: CGFloat,
        steps: Int,
        from startAngle: Double,
        to endAngle: Double,
        dt: Double = pointerFrameDt
    ) -> PointerKinematics {
        var model = PointerKinematics(point: start)
        var point = start
        for step in 0..<steps {
            let progress = Double(step + 1) / Double(steps)
            let angle = startAngle + (endAngle - startAngle) * progress
            point.x += CGFloat(cos(angle) * Double(speed))
            point.y += CGFloat(sin(angle) * Double(speed))
            model.advance(to: point, dt: dt)
        }
        return model
    }

    // MARK: - Analytic S-curve helpers

    /// The analytic S the recorder is driven along: `y = 55 * sin(pi * x / 110)`.
    private static func sCurve(_ x: CGFloat) -> CGPoint {
        CGPoint(x: x, y: 55 * sin(.pi * x / 110))
    }

    /// Closest distance from `point` to that analytic S over x in -110…110.
    private static func distanceToSCurve(_ point: CGPoint, samples: Int = 880) -> CGFloat {
        var best = CGFloat.greatestFiniteMagnitude
        for step in 0...samples {
            let x = -110 + 220 * CGFloat(step) / CGFloat(samples)
            let candidate = sCurve(x)
            best = min(best, hypot(point.x - candidate.x, point.y - candidate.y))
        }
        return best
    }

    /// Largest sideways deviation of the interior nodes from the y = 0 line.
    private static func interiorDeviation(_ history: PointerPathHistory) -> CGFloat {
        guard history.count > 2 else { return 0 }
        var worst: CGFloat = 0
        for index in 1..<(history.count - 1) {
            if let node = history.node(at: index) {
                worst = max(worst, abs(node.point.y))
            }
        }
        return worst
    }

    // MARK: - Offscreen GPU probe

    /// 24 real samples of `y = 62 * sin(pi * x / 120)`, x from 120 down to -120
    /// (node 0 = the head), 8.33 ms apart — exactly what the live recorder emits.
    private static func sCurveTrail(scale: Float) -> PointerTrailBuffer {
        var trail = PointerTrailBuffer()
        let count = PointerTrailBuffer.capacity
        var minimum = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        for index in 0..<count {
            let xPx = 120 - Float(index) * (240 / Float(count - 1))
            let yPx = 62 * sin(Float.pi * xPx / 120)
            let point = SIMD2<Float>(xPx / scale, yPx / scale)
            minimum = SIMD2<Float>(min(minimum.x, point.x), min(minimum.y, point.y))
            maximum = SIMD2<Float>(max(maximum.x, point.x), max(maximum.y, point.y))
            trail.setPoint(
                index,
                SIMD4<Float>(point.x, point.y, Float(index) / 120.0, 1)
            )
        }
        trail.count = Int32(count)
        trail.maxAge = Float(PointerPathHistory.maxAge)
        trail.restAmount = 0
        trail.speedNorm = 0.4
        trail.boundsMin = minimum - SIMD2<Float>(repeating: 56)
        trail.boundsMax = maximum + SIMD2<Float>(repeating: 56)
        return trail
    }

    /// Renders one pointer-mode frame into a private texture and reads it back.
    /// Hermetic: no window, no drawable, no screen pixels.
    private static func renderTrailProbe(
        device: MTLDevice,
        queue: MTLCommandQueue,
        pipeline: MTLRenderPipelineState,
        trail: PointerTrailBuffer,
        size: Int
    ) -> PointerProbeFrame? {
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: size,
            height: size,
            mipmapped: false
        )
        textureDescriptor.usage = [.renderTarget, .shaderRead]
        textureDescriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: textureDescriptor) else { return nil }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return nil
        }

        let white = SIMD4<Float>(1, 1, 1, 1)
        let head = trail.point(at: 0)
        var uniforms = PointerProbeUniforms(
            resolution: SIMD2<Float>(Float(size), Float(size)),
            // t = 1.0: the untimed envelope is fully open and the glint is off-axis.
            time: 1.0,
            duration: -1.0,
            colorCount: 1,
            reduceMotion: 0,
            edrHeadroom: 1.0,
            cornerRadius: 0,
            notchRect: SIMD4<Float>(head.x, head.y, head.x, head.y),
            motionStyle: 0,
            lightMode: 0,
            greenlightTime: -1.0,
            notchScale: -1.0,
            c0: white, c1: white, c2: white, c3: white,
            c4: white, c5: white, c6: white, c7: white
        )
        var payload = trail
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PointerProbeUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&payload, length: MetalAuraLayout.pointerTrailStride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let bytesPerRow = size * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * size)
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.getBytes(
                base,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, size, size),
                mipmapLevel: 0
            )
        }
        return PointerProbeFrame(pixels: pixels, size: size)
    }
}
