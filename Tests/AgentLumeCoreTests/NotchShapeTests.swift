/// v1.4.0 camera-notch halo: shape model, config/CLI plumbing, the tight
/// surface resolver, the dedicated Metal shader and the CA fallback contract.
///
/// Everything here is hermetic. The one Metal call compiles the shader source
/// on the live default device (no drawable, no window server, no pixels).

import Foundation
import Darwin
import AppKit
import Metal
import AgentLumeCore

extension TestSpec {
    static let notchShapeCases: [TestCase] = [

        // MARK: - Shape model

        TestCase("auraShapeResolution") { t in
            for raw in ["bezel", "frame", "screen", "full", "BEZEL", " Frame "] {
                t.equal(AuraShape.resolve(raw), .bezel, "'\(raw)' resolves to the bezel")
            }
            for raw in ["notch", "camera", "NOTCH", " Camera "] {
                t.equal(AuraShape.resolve(raw), .notch, "'\(raw)' resolves to the notch")
            }
            for raw in ["bogus", "", "bezel notch", "fullscreen", "notched"] {
                t.isNil(AuraShape.resolve(raw), "'\(raw)' is not a shape")
            }
            t.equal(AuraShape.defaultShape, .bezel, "the default shape is the full bezel")
            t.equal(AuraShape.allCases, [.bezel, .notch, .pointer], "exactly three shapes exist")
            t.equal(AuraShape.notch.rawValue, "notch", "the raw value is the CLI spelling")
        },

        // MARK: - Config

        TestCase("configShapeLenientDecoding") { t in
            let notched = """
            { "version": 1, "shape": "notch", "presets": { "claude": { "color": "#AA0000" } } }
            """
            guard let notchedData = notched.data(using: .utf8),
                  let notchedConfig = try? JSONDecoder().decode(PulseConfig.self, from: notchedData) else {
                t.expect(false, "a config with shape=notch failed to decode")
                return
            }
            t.equal(notchedConfig.shape, .notch, "shape=notch decodes")
            t.equal(notchedConfig.resolvedShape, .notch, "resolvedShape honours the key")

            // A typo drops only `shape`; the user preset table survives.
            let bogus = """
            { "version": 1, "shape": "bogus", "presets": { "claude": { "durationMs": 3000 } } }
            """
            guard let bogusData = bogus.data(using: .utf8),
                  let bogusConfig = try? JSONDecoder().decode(PulseConfig.self, from: bogusData) else {
                t.expect(false, "an invalid shape now fails the whole config")
                return
            }
            t.isNil(bogusConfig.shape, "an invalid shape is dropped, not fatal")
            t.equal(bogusConfig.resolvedShape, .bezel, "resolvedShape falls back to bezel")
            t.equal(bogusConfig.presets["claude"]?.durationMs, 3000, "the preset survives the bad key")

            // Older configs have no key at all.
            let legacy = """
            { "version": 1, "presets": {} }
            """
            if let legacyData = legacy.data(using: .utf8),
               let legacyConfig = try? JSONDecoder().decode(PulseConfig.self, from: legacyData) {
                t.isNil(legacyConfig.shape, "a config without shape decodes")
                t.equal(legacyConfig.resolvedShape, .bezel, "and resolves to bezel")
            } else {
                t.expect(false, "a shape-less config no longer decodes")
            }

            // The default JSON stays byte-identical for existing users: the nil
            // shape key is omitted entirely.
            let defaultJSON = ConfigLoader.defaultConfigJSON()
            t.expect(!defaultJSON.contains("\"shape\""), "the default config omits the nil shape key")
            if let data = defaultJSON.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(PulseConfig.self, from: data) {
                t.equal(decoded.resolvedShape, .bezel, "the default config round-trips to bezel")
            } else {
                t.expect(false, "the default config no longer decodes")
            }

            // merge: the user wins, an absent user key keeps the base.
            let base = PulseConfig(version: 1, presets: [:], shape: .bezel)
            let user = PulseConfig(version: 1, presets: [:], shape: .notch)
            t.equal(PulseConfig.merge(base: base, user: user).shape, .notch, "merge honours a user shape")
            let silent = PulseConfig(version: 1, presets: [:], shape: nil)
            t.equal(PulseConfig.merge(base: base, user: silent).shape, .bezel, "merge keeps the base shape")
            t.equal(
                PulseConfig.merge(base: .defaultConfig, user: user).resolvedShape,
                .notch,
                "a merged config resolves the user shape"
            )
        },

        // MARK: - CLI

        TestCase("cliParsingShape") { t in
            if case let .notify(notch)? = try? CLIParser.parse(["notify", "--agent", "claude", "--shape", "notch"]) {
                t.equal(notch.shape, .notch, "notify --shape notch")
            } else {
                t.expect(false, "notify --shape notch did not parse")
            }
            if case let .notify(bezel)? = try? CLIParser.parse(["notify", "--shape", "bezel"]) {
                t.equal(bezel.shape, .bezel, "notify --shape bezel")
            } else {
                t.expect(false, "notify --shape bezel did not parse")
            }
            if case let .notify(alias)? = try? CLIParser.parse(["notify", "--surface", "camera"]) {
                t.equal(alias.shape, .notch, "--surface is an accepted alias")
            } else {
                t.expect(false, "--surface camera did not parse")
            }
            if case let .showcase(show)? = try? CLIParser.parse(["showcase", "--shape", "notch"]) {
                t.equal(show.shape, .notch, "showcase --shape notch")
            } else {
                t.expect(false, "showcase --shape notch did not parse")
            }
            if case let .run(run)? = try? CLIParser.parse(["run", "--shape", "notch", "--", "echo", "hi"]) {
                t.equal(run.shape, .notch, "run --shape notch")
                t.equal(run.command, ["echo", "hi"], "the wrapped command is untouched")
            } else {
                t.expect(false, "run --shape notch did not parse")
            }
            if case let .notify(bare)? = try? CLIParser.parse(["notify", "--agent", "claude"]) {
                t.isNil(bare.shape, "no shape override by default")
            } else {
                t.expect(false, "plain notify did not parse")
            }

            // Invalid and missing values are rejected with the documented flag name.
            for args in [
                ["notify", "--shape", "bogus"],
                ["showcase", "--shape", "bogus"],
                ["run", "--shape", "bogus", "--", "echo"],
            ] {
                do {
                    _ = try CLIParser.parse(args)
                    t.expect(false, "\(args.joined(separator: " ")) was accepted")
                } catch let error as CLIError {
                    t.equal(error, .invalidValue(flag: "--shape", value: "bogus"), "invalid shape rejected")
                } catch {
                    t.expect(false, "unexpected error for \(args.joined(separator: " "))")
                }
            }
            t.throwsError({ _ = try CLIParser.parse(["notify", "--shape"]) }, "a missing shape value is rejected")

            // The alias reports the spelling the user typed, not `--shape`.
            do {
                _ = try CLIParser.parse(["notify", "--surface", "bogus"])
                t.expect(false, "--surface bogus was accepted")
            } catch let error as CLIError {
                t.equal(
                    error,
                    .invalidValue(flag: "--surface", value: "bogus"),
                    "--surface reports its own spelling"
                )
            } catch {
                t.expect(false, "--surface bogus threw the wrong error")
            }

            let usage = CLIParser.usageText
            for needle in [
                "--shape <bezel|notch|pointer>",
                "agent-lume notify --agent claude --shape notch",
                "agent-lume notify --agent claude --shape pointer",
            ] {
                t.expect(usage.contains(needle), "usage documents \(needle)")
            }
        },

        // MARK: - Display geometry

        TestCase("displayGeometryNotchHeightClamp") { t in
            // "Scale to fit below built-in camera" letterboxes the desktop and
            // over-reports safeAreaTop; the auxiliary strip height is the truth.
            let clamped = DisplayProfile.resolve(
                frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                backingScaleFactor: 2,
                safeAreaTop: 60,
                auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32),
                isBuiltin: true,
                maxEDR: 1.6,
                maxFramesPerSecond: 120
            )
            t.expect(clamped.notch.isPresent, "the housing is still detected")
            t.equal(clamped.notch.heightPx, 64, "the notch drop is clamped to the auxiliary strip")
            t.equal(clamped.notch.widthPx, 370, "the clamped profile keeps the true notch width")

            // A sane safe area passes through untouched.
            let exact = DisplayProfile.resolve(
                frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                backingScaleFactor: 2,
                safeAreaTop: 32,
                auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32),
                isBuiltin: true,
                maxEDR: 1.6,
                maxFramesPerSecond: 120
            )
            t.equal(exact.notch.heightPx, 64, "an accurate safe area is not changed")
        },

        // MARK: - Tight surface resolver

        TestCase("notchSurfaceLayoutResolution") { t in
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
            guard let layout = NotchSurfaceLayout.resolve(screenFrame: screenFrame, profile: profile) else {
                t.expect(false, "the 14\" notch surface did not resolve")
                return
            }
            t.equal(layout.frame, CGRect(x: 603.5, y: 890, width: 305, height: 92), "tight window geometry")
            t.equal(layout.frame.maxY, 982, "pinned flush to the top edge")
            t.equal(layout.frame.midX, 756, "centred on the display")
            t.equal(layout.profile.resolutionPx, CGSize(width: 610, height: 184), "local drawable resolution")
            t.equal(layout.profile.backingScaleFactor, 2, "local scale is the display scale")
            t.equal(layout.profile.notch.widthPx, 370, "local notch width is preserved")
            t.equal(layout.profile.notch.heightPx, 64, "local notch height is preserved")
            t.expect(abs(layout.profile.notch.centerOffsetXPx) < 0.001, "a centred notch has zero local offset")
            t.equal(layout.profile.edrHeadroom, 1.6, "EDR headroom is inherited")
            t.equal(layout.profile.maxFramesPerSecond, 120, "refresh ceiling is inherited")

            // Off-centre housing clamped at the right screen edge: the local
            // offset must stay exact rather than drift by the clamp.
            let edgeProfile = DisplayProfile(
                resolutionPx: CGSize(width: 3024, height: 1964),
                backingScaleFactor: 2,
                cornerRadiusPx: 44,
                notch: NotchGeometry(centerOffsetXPx: 1400, widthPx: 370, heightPx: 64, cornerRadiusPx: 20),
                edrHeadroom: 1.0,
                maxFramesPerSecond: 60
            )
            guard let edge = NotchSurfaceLayout.resolve(screenFrame: screenFrame, profile: edgeProfile) else {
                t.expect(false, "the edge-clamped notch surface did not resolve")
                return
            }
            t.equal(edge.frame.maxX, 1512, "the window is clamped to the screen edge")
            t.expect(edge.frame.width > 185, "the clamped window is still wider than the notch")
            let expectedOffset = Float((1456 - edge.frame.midX) * 2)
            t.equal(edge.profile.notch.centerOffsetXPx, expectedOffset, "the local offset is exact after clamping")
            t.expect(edge.profile.notch.centerOffsetXPx > 0, "the housing stays right of the window centre")

            // A notchless display returns nil, which is the graceful bezel fallback.
            let external = DisplayProfile.resolve(
                frame: screenFrame,
                backingScaleFactor: 2,
                safeAreaTop: 0,
                auxiliaryTopLeft: nil,
                auxiliaryTopRight: nil,
                isBuiltin: false,
                maxEDR: 1.0,
                maxFramesPerSecond: 60
            )
            t.isNil(
                NotchSurfaceLayout.resolve(screenFrame: screenFrame, profile: external),
                "a notchless display yields no tight surface"
            )

            // Zero padding cannot frame the housing and must be rejected.
            t.isNil(
                NotchSurfaceLayout.resolve(screenFrame: screenFrame, profile: profile, paddingPt: 0),
                "zero padding leaves no glass to paint"
            )
            // Degenerate screen frames are rejected too.
            t.isNil(
                NotchSurfaceLayout.resolve(screenFrame: CGRect(x: 0, y: 0, width: 0, height: 0), profile: profile),
                "a degenerate screen frame is rejected"
            )
        },

        // MARK: - CoreAnimation contour geometry

        TestCase("notchContourGeometry") { t in
            // The CA fallback's corner math, asserted without a window.
            let layoutProfile = DisplayProfile(
                resolutionPx: CGSize(width: 610, height: 184),
                backingScaleFactor: 2,
                cornerRadiusPx: 20,
                notch: NotchGeometry(centerOffsetXPx: 0, widthPx: 370, heightPx: 64, cornerRadiusPx: 20),
                edrHeadroom: 1.6,
                maxFramesPerSecond: 120
            )
            let bounds = CGRect(x: 0, y: 0, width: 305, height: 92)
            guard let contour = NotchSurfaceLayout.contour(bounds: bounds, profile: layoutProfile) else {
                t.expect(false, "the notch contour did not resolve")
                return
            }
            let expected = CGRect(x: 60, y: 60, width: 185, height: 32)
            t.equal(contour.housing, expected, "the housing box sits 60 pt in and 32 pt down")
            t.equal(contour.outline.boundingBox, expected, "the open outline spans exactly the cutout")

            var elements = 0
            contour.outline.applyWithBlock { _ in elements += 1 }
            t.equal(elements, 6, "move + three lines + two quad corners")
            t.expect(!contour.outline.isEmpty, "the outline is not empty")

            let notchless = DisplayProfile(
                resolutionPx: CGSize(width: 610, height: 184),
                backingScaleFactor: 2,
                cornerRadiusPx: 20,
                notch: .none,
                edrHeadroom: 1.0,
                maxFramesPerSecond: 60
            )
            t.isNil(NotchSurfaceLayout.contour(bounds: bounds, profile: notchless), "no notch, no contour")
            t.isNil(
                NotchSurfaceLayout.contour(bounds: CGRect(x: 0, y: 0, width: 0, height: 92), profile: layoutProfile),
                "a degenerate window is rejected"
            )
        },

        // MARK: - Metal shader

        TestCase("metalNotchShader") { t in
            t.equal(MetalAuraLayout.uniformsStride, 192, "the uniform block is still 192 bytes")
            t.equal(MetalAuraLayout.notchScaleOffset, 60, "notchScale reuses the old pad slot at offset 60")

            let source = MetalAuraLayout.causticShaderSource
            t.expect(source.contains("float notchScale;"), "the MSL struct declares notchScale")
            t.expect(source.contains("float4 notchFragment(VertexOut in"), "a dedicated notch helper exists")
            t.expect(source.contains("u.notchScale > 0.0"), "causticFragment dispatches to the notch shader")
            t.expect(!source.contains("float pad;"), "the dead pad slot is gone")

            // The notch halo is angle-free: no atan2 anywhere inside it. The body
            // now ends at the pointer helper's banner, which legitimately uses atan2.
            if let start = source.range(of: "float4 notchFragment(VertexOut in"),
               let end = source.range(of: "float4 pointerFragment(VertexOut in"),
               start.lowerBound < end.lowerBound {
                let body = String(source[start.lowerBound..<end.lowerBound])
                t.expect(!body.contains("atan2("), "notchFragment has zero atan2 branch cuts")
                t.expect(body.contains("dBezel"), "notchFragment computes the top-bezel SDF")
                t.expect(body.contains("dNotch"), "notchFragment computes the camera-cutout SDF")
                t.expect(body.contains("smax"), "notchFragment unions them with smax")
                t.expect(body.contains("chinFactor"), "notchFragment weights light below the camera")
            } else {
                t.expect(false, "the shader markers no longer delimit notchFragment")
            }

            // Full-screen completion is a clean perimeter wash again.
            t.expect(!source.contains("topDist * 0.34"), "the dead completion sweep is removed")
            t.expect(source.contains("float topDist"), "topDist still drives approval and error")

            // Live compile on the real device: the shader must be valid MSL.
            if let device = MTLCreateSystemDefaultDevice() {
                do {
                    let library = try device.makeLibrary(source: source, options: nil)
                    t.isNotNil(library.makeFunction(name: "causticFragment"), "causticFragment compiles on Metal")
                    t.isNotNil(library.makeFunction(name: "causticVertex"), "causticVertex still compiles")
                } catch {
                    t.expect(false, "live Metal shader compile failed: \(error)")
                }
            } else {
                t.expect(true, "no Metal device on this host; compile check skipped")
            }
        },

        // MARK: - CA fallback contract

        TestCase("edgeAuraShapeOption") { t in
            let defaults = ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF")
            t.equal(defaults.shape, .bezel, "the CA fallback defaults to the bezel")
            let notched = ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF", shape: .notch)
            t.equal(notched.shape, .notch, "the CA fallback carries the notch shape")
        },

        // MARK: - Pending queue

        TestCase("pendingAuraShapeRoundTrip") { t in
            let item = PendingAura(
                agent: "claude",
                colorHex: "#D97757",
                colors: ["#D97757"],
                durationMs: 2200,
                createdAt: 100,
                shape: .notch
            )
            if let data = try? JSONEncoder().encode(item),
               let back = try? JSONDecoder().decode(PendingAura.self, from: data) {
                t.equal(back.shape, .notch, "shape survives the queue round-trip")
                t.equal(back.agent, "claude", "the agent survives too")
                t.equal(back.colorHex, "#D97757", "and the colour")
            } else {
                t.expect(false, "a notched PendingAura did not round-trip")
            }

            // A queue written by an older build has no `shape` key at all.
            let legacy = """
            { "agent": "claude", "colorHex": "#D97757", "colors": ["#D97757"],
              "durationMs": 2200, "display": "all", "priority": 1, "createdAt": 100 }
            """
            if let data = legacy.data(using: .utf8),
               let back = try? JSONDecoder().decode(PendingAura.self, from: data) {
                t.isNil(back.shape, "a legacy entry decodes with no shape")
                t.equal(back.durationMs, 2200, "the legacy entry keeps its payload")
            } else {
                t.expect(false, "a legacy pending entry no longer decodes")
            }

            // An unknown shape value is dropped, not fatal.
            let corrupt = """
            { "agent": "claude", "colorHex": "#D97757", "colors": ["#D97757"],
              "durationMs": 2200, "display": "all", "priority": 1, "createdAt": 100, "shape": "hologram" }
            """
            if let data = corrupt.data(using: .utf8),
               let back = try? JSONDecoder().decode(PendingAura.self, from: data) {
                t.isNil(back.shape, "an unknown shape is dropped")
            } else {
                t.expect(false, "an unknown shape value broke the queue entry")
            }
        },

        // MARK: - Status report

        TestCase("statusFormatterShapeRow") { t in
            var report = StatusReport(version: "1.4.0", binaryPath: "/tmp/agent-lume")
            report.shape = .notch
            let home = makeHome()
            defer { cleanup(home) }

            let rendered = StatusFormatter.render(report, homeDir: home)
            let lines = rendered.split(separator: "\n").map(String.init)
            guard let modeIndex = lines.firstIndex(where: { $0.contains("mode") }),
                  let shapeIndex = lines.firstIndex(where: { $0.contains("shape") }) else {
                t.expect(false, "status has no shape row")
                return
            }
            t.equal(shapeIndex, modeIndex + 1, "the shape row sits directly after mode")
            t.expect(lines[shapeIndex].contains("notch"), "the shape row names the resolved shape")

            report.shape = .bezel
            t.expect(
                StatusFormatter.render(report, homeDir: home).contains("bezel"),
                "the shape row follows the report"
            )

            // `--dry-run` names the shape so a hook author can prove it resolved.
            let preset = Preset.builtin("claude")!
            let request = PulseRequest(preset: preset, detach: false, shape: .notch)
            t.expect(Runner().describe(request).contains("shape=notch"), "describe names the shape")
            t.expect(
                Runner().describe(PulseRequest(preset: preset, detach: false)).contains("shape=bezel"),
                "describe defaults to bezel"
            )
        },
    ]
}
