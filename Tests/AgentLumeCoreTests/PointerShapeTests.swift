/// v1.4.0 minimalist pointer halo (`--shape pointer`): the shape model, the
/// deterministic surface layout, the revisit wake rule, the Metal shader and
/// the CA fallback contract.
///
/// Everything here is hermetic. The one Metal call compiles the shader source
/// on the live default device (no drawable, no window server, no pixels).

import Foundation
import Darwin
import AppKit
import Metal
import AgentLumeCore

extension TestSpec {
    static let pointerShapeCases: [TestCase] = [

        // MARK: - Shape model & CLI

        TestCase("pointerShapeResolution") { t in
            for raw in ["pointer", "pool", "POINTER", " Pool ", "Pointer"] {
                t.equal(AuraShape.resolve(raw), .pointer, "'\(raw)' resolves to the pointer halo")
            }
            // `cursor` belongs to `--display cursor`; it must never alias a shape.
            t.isNil(AuraShape.resolve("cursor"), "'cursor' is reserved for --display cursor")
            t.isNil(AuraShape.resolve(""), "an empty shape is rejected")
            t.equal(AuraShape.pointer.rawValue, "pointer", "the raw value is the CLI spelling")

            // `notify`, `showcase` and `run` all accept the new shape and its alias.
            if case let .notify(notify)? = try? CLIParser.parse(["notify", "--agent", "claude", "--shape", "pointer"]) {
                t.equal(notify.shape, .pointer, "notify --shape pointer")
            } else {
                t.expect(false, "notify --shape pointer did not parse")
            }
            if case let .notify(aliased)? = try? CLIParser.parse(["notify", "--surface", "pool"]) {
                t.equal(aliased.shape, .pointer, "--surface pool is an accepted alias")
            } else {
                t.expect(false, "notify --surface pool did not parse")
            }
            if case let .showcase(showcase)? = try? CLIParser.parse(["showcase", "--shape", "pointer"]) {
                t.equal(showcase.shape, .pointer, "showcase --shape pointer")
            } else {
                t.expect(false, "showcase --shape pointer did not parse")
            }
            if case let .run(run)? = try? CLIParser.parse(["run", "--shape", "pool", "--", "echo", "hi"]) {
                t.equal(run.shape, .pointer, "run --shape pool")
                t.equal(run.command, ["echo", "hi"], "the wrapped command is untouched")
            } else {
                t.expect(false, "run --shape pool did not parse")
            }

            // `cursor` is rejected as a shape with the documented flag name.
            do {
                _ = try CLIParser.parse(["notify", "--shape", "cursor"])
                t.expect(false, "--shape cursor was accepted")
            } catch let error as CLIError {
                t.equal(error, .invalidValue(flag: "--shape", value: "cursor"), "--shape cursor is rejected")
            } catch {
                t.expect(false, "--shape cursor threw the wrong error")
            }

            let usage = CLIParser.usageText
            for needle in [
                "pointer",
                "--shape <bezel|notch|pointer>",
                "agent-lume notify --agent claude --shape pointer",
            ] {
                t.expect(usage.contains(needle), "usage documents \(needle)")
            }
        },

        TestCase("pointerConfigRoundTrip") { t in
            let json = """
            { "version": 1, "shape": "pointer", "presets": { "claude": { "durationMs": 3000 } } }
            """
            guard let data = json.data(using: .utf8),
                  let config = try? JSONDecoder().decode(PulseConfig.self, from: data) else {
                t.expect(false, "a config with shape=pointer failed to decode")
                return
            }
            t.equal(config.shape, .pointer, "shape=pointer decodes")
            t.equal(config.resolvedShape, .pointer, "resolvedShape honours the key")
            t.equal(config.presets["claude"]?.durationMs, 3000, "the preset survives")
            t.expect(!ConfigLoader.defaultConfigJSON().contains("\"shape\""), "the default config still omits shape")
        },

        // MARK: - Deterministic surface layout

        TestCase("pointerSurfaceLayoutResolution") { t in
            // Real 14" M3 Pro: 1512x982 pt @2x, 32 pt safe area, two 663.5 pt strips.
            let screenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
            let profile = DisplayProfile.resolve(
                frame: screenFrame,
                backingScaleFactor: 2,
                safeAreaTop: 32,
                auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32),
                isBuiltin: true,
                maxEDR: 1.6,
                maxFramesPerSecond: 120
            )
            let center = CGPoint(x: screenFrame.midX, y: screenFrame.midY)

            guard let transient = PointerSurfaceLayout.resolve(
                pointerPoint: center,
                screenFrame: screenFrame,
                profile: profile
            ) else {
                t.expect(false, "the transient pointer surface did not resolve")
                return
            }
            t.equal(
                transient.frame,
                CGRect(x: 636, y: 371, width: 240, height: 240),
                "a transient cue uses the 240x240 pt roaming window centred on the pointer"
            )
            t.equal(transient.shaderVector.x, 0, "a centred pointer has zero local X")
            t.equal(transient.shaderVector.y, 0, "a centred pointer has zero local Y")
            t.equal(transient.shaderVector.z, 0, "at onset the fluid trail starts at the pointer X")
            t.equal(transient.shaderVector.w, 0, "at onset the fluid trail starts at the pointer Y")
            t.equal(transient.profile.resolutionPx, CGSize(width: 480, height: 480), "transient drawable is 480x480 px")
            t.equal(transient.profile.backingScaleFactor, 2, "the local scale is the display scale")
            t.equal(transient.profile.cornerRadiusPx, 0, "the pointer window is square-cornered")
            t.equal(transient.profile.notch, NotchGeometry.none, "the pointer window inherits no notch")
            t.equal(transient.profile.edrHeadroom, 1.6, "EDR headroom is inherited")
            t.equal(transient.profile.maxFramesPerSecond, 120, "the refresh ceiling is inherited")

            guard let held = PointerSurfaceLayout.resolve(
                pointerPoint: center,
                screenFrame: screenFrame,
                profile: profile,
                hold: true
            ) else {
                t.expect(false, "the hold pointer surface did not resolve")
                return
            }
            t.equal(
                held.frame,
                CGRect(x: 636, y: 371, width: 240, height: 240),
                "--hold uses the same 240x240 pt roaming window"
            )
            t.equal(held.profile.resolutionPx, CGSize(width: 480, height: 480), "hold drawable is 480x480 px")
            t.equal(held.shaderVector.x, 0, "the hold pointer is still centred")
            t.equal(held.shaderVector.y, 0, "the hold pointer has zero local Y")

            // Corner-clamped pointer: the window must stay strictly inside the
            // screen, and the local offset must be the exact Y-up pixel delta.
            guard let corner = PointerSurfaceLayout.resolve(
                pointerPoint: CGPoint(x: 5, y: 5),
                screenFrame: screenFrame,
                profile: profile
            ) else {
                t.expect(false, "the corner pointer surface did not resolve")
                return
            }
            t.equal(corner.frame, CGRect(x: 0, y: 0, width: 240, height: 240), "the window is clamped to the corner")
            t.expect(corner.frame.minX >= screenFrame.minX, "the window starts inside the screen")
            t.expect(corner.frame.maxX <= screenFrame.maxX, "the window ends inside the screen")
            t.expect(corner.frame.minY >= screenFrame.minY, "the window bottom is inside the screen")
            t.expect(corner.frame.maxY <= screenFrame.maxY, "the window top is inside the screen")
            t.equal(corner.shaderVector.x, -230, "the local X is the exact pixel delta")
            t.equal(corner.shaderVector.y, -230, "the local Y is the exact Y-up pixel delta")
            t.notEqual(corner.shaderVector.y, 0, "a clamped pointer keeps a non-zero Y")

            // The CoreAnimation fallback recovers the same pointer point.
            t.equal(
                PointerSurfaceLayout.localPointerPoint(
                    shaderVector: corner.shaderVector,
                    scale: 2,
                    windowSize: corner.frame.size
                ),
                CGPoint(x: 5, y: 5),
                "the fallback recovers the clamped pointer position"
            )
            t.equal(
                PointerSurfaceLayout.localPointerPoint(
                    shaderVector: transient.shaderVector,
                    scale: 2,
                    windowSize: transient.frame.size
                ),
                CGPoint(x: 120, y: 120),
                "the fallback recovers the centred pointer position"
            )

            // Fluid wake inertia: moves smoothly toward target and clamps max trail length.
            let stepped = PointerSurfaceLayout.stepTrail(
                current: CGPoint(x: 100, y: 100),
                target: CGPoint(x: 120, y: 100),
                dt: 1.0 / 60.0
            )
            t.expect(stepped.x > 100 && stepped.x < 120, "trail glides smoothly toward live cursor")
            t.equal(stepped.y, 100, "orthogonal axis is untouched")
            let flicked = PointerSurfaceLayout.stepTrail(
                current: CGPoint(x: 0, y: 0),
                target: CGPoint(x: 500, y: 0),
                dt: 1.0 / 120.0
            )
            t.expect(
                abs(500 - flicked.x) <= PointerSurfaceLayout.maxTrailPt + 0.01,
                "fast flicks clamp the wake inside maxTrailPt"
            )

            // Half-point-tolerant screen containment, shared by both render paths.
            t.expect(
                PointerSurfaceLayout.screenContains(CGPoint(x: 1512, y: 982), screenFrame: screenFrame),
                "a cursor exactly on the max edge is still on the screen"
            )
            t.expect(
                !PointerSurfaceLayout.screenContains(CGPoint(x: 1513, y: 982), screenFrame: screenFrame),
                "a cursor past the max edge is off the screen"
            )
            t.expect(
                PointerSurfaceLayout.screenContains(CGPoint(x: 0, y: 0), screenFrame: screenFrame),
                "the min edge is on the screen"
            )

            // Degenerate screens and non-finite pointers fall back to the bezel.
            t.isNil(
                PointerSurfaceLayout.resolve(
                    pointerPoint: center,
                    screenFrame: CGRect(x: 0, y: 0, width: 0, height: 0),
                    profile: profile
                ),
                "a degenerate screen is rejected"
            )
            t.isNil(
                PointerSurfaceLayout.resolve(
                    pointerPoint: CGPoint(x: CGFloat.infinity, y: 0),
                    screenFrame: screenFrame,
                    profile: profile
                ),
                "a non-finite pointer is rejected"
            )
        },

        // MARK: - Revisit wake rule

        TestCase("pendingAuraReplayShape") { t in
            t.equal(PendingAura.replayShape(for: .pointer), .bezel, "a parked pointer glow replays on the bezel")
            t.equal(PendingAura.replayShape(for: .notch), .notch, "a notch glow keeps its notch")
            t.equal(PendingAura.replayShape(for: .bezel), .bezel, "a bezel glow stays a bezel")
            t.equal(PendingAura.replayShape(for: nil), .bezel, "a legacy entry replays on the bezel")

            let pointer = PendingAura(
                agent: "claude",
                colorHex: "#D97757",
                colors: ["#D97757"],
                durationMs: 2200,
                createdAt: 100,
                shape: .pointer
            )
            if let data = try? JSONEncoder().encode(pointer),
               let back = try? JSONDecoder().decode(PendingAura.self, from: data) {
                t.equal(back.shape, .pointer, "the queue stores the pointer shape verbatim")
                t.equal(PendingAura.replayShape(for: back.shape), .bezel, "and replay downgrades it to the bezel")
            } else {
                t.expect(false, "a pointer PendingAura did not round-trip")
            }
        },

        // MARK: - Metal shader

        TestCase("metalPointerShader") { t in
            t.equal(MetalAuraLayout.uniformsStride, 192, "the uniform block is still 192 bytes")
            t.equal(MetalAuraLayout.notchScaleOffset, 60, "notchScale still lives at offset 60")

            let source = MetalAuraLayout.causticShaderSource
            t.expect(source.contains("float4 pointerFragment(VertexOut in"), "a dedicated pointer helper exists")
            t.expect(source.contains("u.notchScale < 0.0"), "causticFragment dispatches to the pointer shader on a negative scale")
            t.expect(source.contains("return pointerFragment(in, u, trail);"), "the dispatch actually calls the helper with the trail")
            t.expect(source.contains("0 bezel, <0 pointer halo"), "the MSL struct documents the negative-scale contract")

            guard let start = source.range(of: "float4 pointerFragment(VertexOut in"),
                  let end = source.range(of: "fragment float4 causticFragment"),
                  start.lowerBound < end.lowerBound else {
                t.expect(false, "the shader markers no longer delimit pointerFragment")
                return
            }
            let body = String(source[start.lowerBound..<end.lowerBound])
            t.expect(source.contains("float2 projectQuadBezier("), "the pointer ribbon uses analytic quadratic Bezier projection")
            t.expect(body.contains("projectQuadBezier("), "pointerFragment evaluates the single continuous ribbon")
            t.expect(body.contains("causticWave"), "pointerFragment shares liquid caustic DNA with bezel and notch")
            t.expect(
                !body.contains("backOcclusion") && body.contains("silkArcFade"),
                "pointerFragment cuts no circular donut and gates the ribbon on arc length"
            )
            t.expect(!body.contains("atan2("), "pointerFragment has zero atan2 branch cuts")

            // Every smoothstep must keep edge0 < edge1.
            let edges = smoothstepEdges(in: body)
            t.expect(edges.count >= 8, "pointerFragment keeps its full smoothstep set")
            for (edge0, edge1) in edges {
                if let low = Double(edge0), let high = Double(edge1) {
                    t.expect(low < high, "smoothstep(\(edge0), \(edge1)) is not reversed")
                } else {
                    t.expect(false, "unexpected symbolic smoothstep(\(edge0), \(edge1))")
                }
            }

            // Live compile on the real device: the shader must be valid MSL.
            if let device = MTLCreateSystemDefaultDevice() {
                do {
                    let library = try device.makeLibrary(source: source, options: nil)
                    t.isNotNil(library.makeFunction(name: "causticFragment"), "the pointer shader compiles on live Metal")
                    t.isNotNil(library.makeFunction(name: "causticVertex"), "causticVertex still compiles")
                } catch {
                    t.expect(false, "live Metal compile failed: \(error)")
                }
            } else {
                t.expect(true, "no Metal device on this host; compile check skipped")
            }
        },

        // MARK: - CA fallback & status

        TestCase("edgeAuraPointerOption") { t in
            let pointer = ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF", shape: .pointer)
            t.equal(pointer.shape, .pointer, "the CA fallback carries the pointer shape")
            // Envelope + segment counts are shared, so the fallback times like Metal.
            t.equal(
                ScreenEdgeGlowActuator.envelopeSegmentCount(for: .completion),
                ScreenEdgeGlowActuator.envelopeShape(for: .completion).values.count - 1,
                "the pointer fallback reuses the completion envelope"
            )
            t.equal(ScreenEdgeGlowActuator.playbackSeconds(2200), 2.2, "playback length is shared with the Metal path")
        },

        TestCase("statusFormatterPointerRow") { t in
            var report = StatusReport(version: "1.4.0", binaryPath: "/tmp/agent-lume")
            report.shape = .pointer
            let home = makeHome()
            defer { cleanup(home) }

            let rendered = StatusFormatter.render(report, homeDir: home)
            t.expect(rendered.contains("shape      pointer"), "status renders the padded pointer row")
            t.expect(rendered.contains("shape"), "status keeps its shape row")

            guard let preset = Preset.builtin("claude") else {
                t.expect(false, "the builtin claude preset is missing")
                return
            }
            let request = PulseRequest(preset: preset, detach: false, shape: .pointer)
            t.expect(Runner().describe(request).contains("shape=pointer"), "--dry-run names the pointer shape")
        },
    ]

    // MARK: - Shader text helpers

    /// Extracts `(edge0, edge1)` for every `smoothstep(...)` call in a shader body.
    /// Commas inside nested calls (`max(a, b)`) are skipped by tracking depth.
    static func smoothstepEdges(in body: String) -> [(String, String)] {
        var edges: [(String, String)] = []
        var cursor = body.startIndex
        while let call = body.range(of: "smoothstep(", range: cursor..<body.endIndex) {
            let argsStart = call.upperBound
            var depth = 0
            var firstComma: String.Index?
            var secondComma: String.Index?
            var closing: String.Index?
            var index = argsStart
            while index < body.endIndex {
                let character = body[index]
                if character == "(" {
                    depth += 1
                } else if character == ")" {
                    if depth == 0 {
                        closing = index
                        break
                    }
                    depth -= 1
                } else if character == ",", depth == 0 {
                    if firstComma == nil {
                        firstComma = index
                    } else if secondComma == nil {
                        secondComma = index
                    }
                }
                index = body.index(after: index)
            }
            guard let closing, let firstComma else {
                cursor = call.upperBound
                continue
            }
            let edge0 = String(body[argsStart..<firstComma]).trimmingCharacters(in: .whitespaces)
            let edge1End = secondComma ?? closing
            let edge1 = String(body[body.index(after: firstComma)..<edge1End])
                .trimmingCharacters(in: .whitespaces)
            edges.append((edge0, edge1))
            cursor = body.index(after: closing)
        }
        return edges
    }
}
