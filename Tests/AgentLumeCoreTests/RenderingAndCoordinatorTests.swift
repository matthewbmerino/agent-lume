/// Display geometry, overlay etiquette, shader layout and the aura lease.

import Foundation
import Darwin
import SQLite3
import AppKit
import AgentLumeCore

extension TestSpec {
    static let renderingAndCoordinatorCases: [TestCase] = [

        // MARK: - v1.3.0 display geometry & macOS etiquette (hermetic)

        TestCase("displayGeometryNotchedMacBook") { t in
            // 14" MacBook Pro: 1512x982 pt @2x with the camera housing cut into
            // the top 37 pt, split by two unobstructed auxiliary strips.
            let m14 = DisplayProfile.resolve(
                frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                backingScaleFactor: 2,
                safeAreaTop: 37,
                auxiliaryTopLeft: CGRect(x: 0, y: 945, width: 656, height: 37),
                auxiliaryTopRight: CGRect(x: 856, y: 945, width: 656, height: 37),
                isBuiltin: true,
                maxEDR: 1.6,
                maxFramesPerSecond: 120
            )
            t.equal(m14.resolutionPx, CGSize(width: 3024, height: 1964), "14\" drawable resolution")
            t.expect(m14.notch.isPresent, "14\" notch detected")
            t.equal(m14.notch.widthPx, 400, "14\" notch width in pixels")
            t.equal(m14.notch.heightPx, 74, "14\" notch height in pixels")
            t.expect(abs(m14.notch.centerOffsetXPx) < 0.001, "14\" notch is centred")
            t.equal(m14.notch.cornerRadiusPx, 20, "14\" notch corner radius")
            t.equal(m14.cornerRadiusPx, 44, "14\" glass corner radius capped at 22pt")
            t.expect(abs(m14.edrHeadroom - 1.6) < 1e-5, "14\" EDR headroom passthrough")
            t.expect(m14.usesEDR, "14\" uses the EDR pipeline")
            t.equal(m14.maxFramesPerSecond, 120, "14\" ProMotion refresh rate")

            // 16" MacBook Pro on a secondary display: frame.minX is negative, so
            // only a frame-relative centre calculation lands on 0.
            let m16 = DisplayProfile.resolve(
                frame: CGRect(x: -1728, y: 0, width: 1728, height: 1117),
                backingScaleFactor: 2,
                safeAreaTop: 37,
                auxiliaryTopLeft: CGRect(x: -1728, y: 1080, width: 764, height: 37),
                auxiliaryTopRight: CGRect(x: -764, y: 1080, width: 764, height: 37),
                isBuiltin: true,
                maxEDR: 1.0,
                maxFramesPerSecond: 60
            )
            t.equal(m16.resolutionPx, CGSize(width: 3456, height: 2234), "16\" drawable resolution")
            t.equal(m16.notch.widthPx, 400, "16\" notch width in pixels")
            t.equal(m16.notch.heightPx, 74, "16\" notch height in pixels")
            t.expect(abs(m16.notch.centerOffsetXPx) < 0.001, "16\" notch centred despite negative frame origin")
            t.equal(m16.notch.cornerRadiusPx, 20, "16\" notch corner radius")
            t.equal(m16.cornerRadiusPx, 44, "16\" glass corner radius")
            t.equal(m16.edrHeadroom, 1.0, "SDR 16\" stays linear")
            t.expect(!m16.usesEDR, "SDR 16\" keeps the bgra8 pipeline")

            t.equal(
                m14.notch.uniformVector,
                SIMD4<Float>(m14.notch.centerOffsetXPx, m14.notch.widthPx, m14.notch.heightPx, m14.notch.cornerRadiusPx),
                "notch packs into the shader uniform vector"
            )
        },

        TestCase("displayGeometryExternalAndNonNotched") { t in
            let external4K = DisplayProfile.resolve(
                frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                backingScaleFactor: 2,
                safeAreaTop: 0,
                auxiliaryTopLeft: nil,
                auxiliaryTopRight: nil,
                isBuiltin: false,
                maxEDR: 1.0,
                maxFramesPerSecond: 60
            )
            t.equal(external4K.notch, NotchGeometry.none, "external 4K has no notch")
            t.equal(external4K.cornerRadiusPx, 20, "external 4K square bezel radius")
            t.expect(external4K.cornerRadiusPx > 0, "external radius is positive")
            t.expect(external4K.cornerRadiusPx <= 10 * 2, "external radius stays tight")

            let external5K = DisplayProfile.resolve(
                frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                backingScaleFactor: 2,
                safeAreaTop: 0,
                auxiliaryTopLeft: nil,
                auxiliaryTopRight: nil,
                isBuiltin: false,
                maxEDR: 1.2,
                maxFramesPerSecond: 60
            )
            t.equal(external5K.notch, NotchGeometry.none, "external 5K has no notch")
            t.equal(external5K.cornerRadiusPx, 20, "external 5K square bezel radius")
            t.expect(external5K.cornerRadiusPx <= 10 * 2, "external 5K radius stays tight")

            let olderBuiltin = DisplayProfile.resolve(
                frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                backingScaleFactor: 2,
                safeAreaTop: 0,
                auxiliaryTopLeft: nil,
                auxiliaryTopRight: nil,
                isBuiltin: true,
                maxEDR: 1.0,
                maxFramesPerSecond: 60
            )
            t.equal(olderBuiltin.notch, NotchGeometry.none, "older built-in has no notch")
            t.equal(olderBuiltin.cornerRadiusPx, 20, "older built-in square radius")
            t.expect(olderBuiltin.cornerRadiusPx <= 10 * 2, "older built-in radius stays tight")
        },

        TestCase("displayGeometryDegenerateNotchRejected") { t in
            let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)

            func profile(_ safeAreaTop: CGFloat, _ left: CGRect?, _ right: CGRect?) -> DisplayProfile {
                DisplayProfile.resolve(
                    frame: frame,
                    backingScaleFactor: 2,
                    safeAreaTop: safeAreaTop,
                    auxiliaryTopLeft: left,
                    auxiliaryTopRight: right,
                    isBuiltin: true,
                    maxEDR: 1.0,
                    maxFramesPerSecond: 60
                )
            }

            let cases: [(String, DisplayProfile)] = [
                ("overlapping strips", profile(37, CGRect(x: 0, y: 945, width: 800, height: 37), CGRect(x: 600, y: 945, width: 912, height: 37))),
                ("zero safe area", profile(0, CGRect(x: 0, y: 982, width: 656, height: 37), CGRect(x: 856, y: 982, width: 656, height: 37))),
                ("excessive width", profile(37, CGRect(x: 0, y: 945, width: 100, height: 37), CGRect(x: 1100, y: 945, width: 412, height: 37))),
                ("excessive height", profile(300, CGRect(x: 0, y: 682, width: 656, height: 300), CGRect(x: 856, y: 682, width: 656, height: 300))),
                ("non-finite safe area", profile(.nan, CGRect(x: 0, y: 945, width: 656, height: 37), CGRect(x: 856, y: 945, width: 656, height: 37))),
            ]

            for (label, resolved) in cases {
                t.equal(resolved.notch, NotchGeometry.none, "\(label) rejects the notch")
                t.expect(resolved.cornerRadiusPx > 0, "\(label) keeps a sane glass radius")
                t.equal(resolved.resolutionPx, CGSize(width: 3024, height: 1964), "\(label) keeps its resolution")
            }
        },

        TestCase("displayGeometryEDRHeadroomAndSRGB") { t in
            func profile(maxEDR: CGFloat, forceSDR: Bool = false) -> DisplayProfile {
                DisplayProfile.resolve(
                    frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                    backingScaleFactor: 1,
                    safeAreaTop: 0,
                    auxiliaryTopLeft: nil,
                    auxiliaryTopRight: nil,
                    isBuiltin: false,
                    maxEDR: maxEDR,
                    maxFramesPerSecond: 60,
                    forceSDR: forceSDR
                )
            }

            t.equal(profile(maxEDR: 1.0).edrHeadroom, 1.0, "maxEDR 1.0 stays SDR")
            t.expect(!profile(maxEDR: 1.0).usesEDR, "maxEDR 1.0 does not use EDR")
            t.equal(profile(maxEDR: 1.005).edrHeadroom, 1.0, "headroom under the activation threshold is ignored")
            t.equal(profile(maxEDR: .nan).edrHeadroom, 1.0, "NaN headroom is rejected")
            t.equal(profile(maxEDR: -1.0).edrHeadroom, 1.0, "negative headroom is rejected")
            t.expect(abs(profile(maxEDR: 1.4).edrHeadroom - 1.4) < 1e-5, "1.4 headroom passes through")
            t.equal(profile(maxEDR: 3.2).edrHeadroom, DisplayProfile.maxEDRHeadroom, "3.2 headroom clamps to 1.75")
            t.equal(profile(maxEDR: 16.0).edrHeadroom, DisplayProfile.maxEDRHeadroom, "16.0 headroom clamps to 1.75")
            t.equal(profile(maxEDR: 3.2, forceSDR: true).edrHeadroom, 1.0, "forceSDR overrides EDR")
            t.equal(DisplayProfile.edrActivationThreshold, 1.01, "activation threshold")
            t.equal(DisplayProfile.maxEDRHeadroom, 1.75, "headroom ceiling")

            t.equal(DisplayProfile.srgbToLinear(0), 0, "sRGB 0 -> 0")
            t.expect(abs(DisplayProfile.srgbToLinear(0.04045) - 0.04045 / 12.92) < 1e-7, "sRGB linear segment")
            t.expect(abs(DisplayProfile.srgbToLinear(0.5) - 0.21404114) < 1e-5, "sRGB 0.5 -> 0.21404")
            t.expect(abs(DisplayProfile.srgbToLinear(1.0) - 1.0) < 1e-6, "sRGB 1 -> 1")
            t.expect(
                DisplayProfile.srgbToLinear(0.25) < DisplayProfile.srgbToLinear(0.5)
                    && DisplayProfile.srgbToLinear(0.5) < DisplayProfile.srgbToLinear(0.75),
                "sRGB transfer is monotonic"
            )
        },

        TestCase("displayGeometryNotchSDF") { t in
            let notched = DisplayProfile.resolve(
                frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                backingScaleFactor: 2,
                safeAreaTop: 37,
                auxiliaryTopLeft: CGRect(x: 0, y: 945, width: 656, height: 37),
                auxiliaryTopRight: CGRect(x: 856, y: 945, width: 656, height: 37),
                isBuiltin: true,
                maxEDR: 1.0,
                maxFramesPerSecond: 60
            )
            let halfH: Float = 982          // 1964 px tall drawable
            let notchH: Float = 74

            t.expect(notched.signedDistance(atCenteredPoint: SIMD2<Float>(0, halfH - 37)) > 0, "inside the camera housing is positive")
            t.expect(abs(notched.signedDistance(atCenteredPoint: SIMD2<Float>(0, halfH - notchH))) <= 1.5, "notch bottom edge is the zero contour")
            t.expect(notched.signedDistance(atCenteredPoint: SIMD2<Float>(0, halfH - notchH - 20)) < 0, "glass below the notch is negative")
            t.expect(abs(notched.signedDistance(atCenteredPoint: SIMD2<Float>(0, -halfH))) <= 1.5, "bottom bezel is the zero contour")
            t.expect(notched.signedDistance(atCenteredPoint: SIMD2<Float>(0, 0)) < -500, "screen centre is deep inside")
            t.expect(notched.signedDistance(atCenteredPoint: SIMD2<Float>(1511, halfH - 37)) < 0, "glass beside the notch is negative")

            let plain = DisplayProfile.resolve(
                frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                backingScaleFactor: 1,
                safeAreaTop: 0,
                auxiliaryTopLeft: nil,
                auxiliaryTopRight: nil,
                isBuiltin: false,
                maxEDR: 1.0,
                maxFramesPerSecond: 60
            )
            t.expect(abs(plain.signedDistance(atCenteredPoint: SIMD2<Float>(0, 540))) <= 1.5, "non-notched top bezel is the zero contour")
            t.expect(plain.signedDistance(atCenteredPoint: SIMD2<Float>(0, 0)) < 0, "non-notched centre is inside")
            t.expect(plain.signedDistance(atCenteredPoint: SIMD2<Float>(0, 600)) > 0, "outside the glass is positive")
        },

        TestCase("overlayEtiquette") { t in
            t.equal(OverlayEtiquette.windowSharingType(environment: [:]), NSWindow.SharingType.none, "hidden from screen sharing by default")
            t.equal(OverlayEtiquette.windowSharingType(environment: ["AGENT_LUME_SHARE_VISIBLE": "1"]), NSWindow.SharingType.readOnly, "explicit opt-in shares the overlay")
            t.equal(OverlayEtiquette.windowSharingType(environment: ["AGENT_LUME_SHARE_VISIBLE": "0"]), NSWindow.SharingType.none, "explicit opt-out stays hidden")
            t.equal(OverlayEtiquette.windowSharingType(environment: ["AGENT_LUME_SHARE_VISIBLE": "true"]), NSWindow.SharingType.none, "only the literal 1 opts in")

            t.expect(OverlayEtiquette.shouldReduceMotion(systemReduceMotion: true, environment: [:]), "system Reduce Motion is respected when enabled")
            t.expect(!OverlayEtiquette.shouldReduceMotion(systemReduceMotion: false, environment: [:]), "system Reduce Motion is respected when disabled")
            t.expect(OverlayEtiquette.shouldReduceMotion(systemReduceMotion: false, environment: ["AGENT_LUME_REDUCE_MOTION": "1"]), "env var forces Reduce Motion on")
            t.expect(!OverlayEtiquette.shouldReduceMotion(systemReduceMotion: true, environment: ["AGENT_LUME_REDUCE_MOTION": "0"]), "env var forces Reduce Motion off")
            t.expect(OverlayEtiquette.shouldReduceMotion(systemReduceMotion: true, environment: ["AGENT_LUME_REDUCE_MOTION": "junk"]), "unrecognised env value falls back to the system")
        },

        // MARK: - v1.5: motion choreography & appearance

        TestCase("auraMotionStyleResolution") { t in
            t.equal(AuraMotionStyle.resolve(preset: "approval"), .approval, "approval keeps its heartbeat")
            t.equal(AuraMotionStyle.resolve(preset: "error"), .error, "error keeps its recoil")
            t.equal(AuraMotionStyle.resolve(preset: "claude"), .completion, "routine completions bloom from the notch")
            t.equal(AuraMotionStyle.resolve(preset: "greenlight"), .completion, "only the morph uses the greenlight style")
            t.equal(AuraMotionStyle.resolve(preset: "ATTENTION"), .approval, "aliases resolve first")
            t.equal(AuraMotionStyle.resolve(preset: "custom", hold: true), .approval, "a hold is a polite waiting anchor")
            t.equal(AuraMotionStyle.resolve(preset: "error", hold: true), .error, "a held error keeps its recoil")

            // The raw values are the MSL `motionStyle` integers; they must not drift.
            t.equal(AuraMotionStyle.completion.rawValue, 0, "completion is 0")
            t.equal(AuraMotionStyle.approval.rawValue, 1, "approval is 1")
            t.equal(AuraMotionStyle.error.rawValue, 2, "error is 2")
            t.equal(AuraMotionStyle.greenlight.rawValue, 3, "greenlight is 3")
        },

        TestCase("overlayLightModeDetection") { t in
            t.expect(OverlayEtiquette.isLightMode(environment: ["AGENT_LUME_APPEARANCE": "light"]) { false }, "light forces light")
            t.expect(OverlayEtiquette.isLightMode(environment: ["AGENT_LUME_APPEARANCE": "AQUA"]) { false }, "aqua is light, case-insensitively")
            t.expect(!OverlayEtiquette.isLightMode(environment: ["AGENT_LUME_APPEARANCE": "dark"]) { true }, "dark forces dark")
            t.expect(OverlayEtiquette.isLightMode(environment: [:]) { true }, "the injected probe answers")
            t.expect(!OverlayEtiquette.isLightMode(environment: [:]) { false }, "the injected probe can say dark")
            t.expect(
                OverlayEtiquette.isLightMode(environment: ["AGENT_LUME_APPEARANCE": "sepia"]) { true },
                "an unrecognised value falls through to the probe"
            )
        },

        TestCase("presentationFrameCoverage") { t in
            let screens = [
                CGRect(x: 0, y: 0, width: 1440, height: 900),
                CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            ]
            t.expect(
                OverlayEtiquette.frameCoversWholeScreen(CGRect(x: 1440, y: 0, width: 1920, height: 1080), screens: screens),
                "a full-display window counts"
            )
            t.expect(
                !OverlayEtiquette.frameCoversWholeScreen(CGRect(x: 100, y: 100, width: 800, height: 600), screens: screens),
                "a small editing window does not"
            )
            t.expect(
                !OverlayEtiquette.frameCoversWholeScreen(CGRect(x: 0, y: 0, width: 1400, height: 850), screens: screens),
                "92% coverage is below the 95% bar"
            )
            t.expect(
                OverlayEtiquette.frameCoversWholeScreen(
                    CGRect(x: 0, y: 0, width: 1400, height: 850),
                    screens: screens,
                    coverage: 0.9
                ),
                "the coverage threshold is honoured"
            )
            t.expect(
                !OverlayEtiquette.frameCoversWholeScreen(.zero, screens: screens),
                "a degenerate frame never counts"
            )
            t.expect(
                !OverlayEtiquette.frameCoversWholeScreen(CGRect(x: 5000, y: 5000, width: 100, height: 100), screens: screens),
                "a window on no screen never counts"
            )
            t.expect(
                !OverlayEtiquette.frameCoversWholeScreen(CGRect(x: 0, y: 0, width: 10, height: 10), screens: []),
                "no screens means no presentation"
            )
        },

        TestCase("edgeAuraTimingParity") { t in
            // The Metal and CoreAnimation paths must play the same clip lengths.
            t.equal(ScreenEdgeGlowActuator.playbackSeconds(300), 0.3, "a 300 ms glow stays 300 ms")
            t.equal(ScreenEdgeGlowActuator.playbackSeconds(2200), 2.2, "a 2.2 s glow stays 2.2 s")
            t.equal(ScreenEdgeGlowActuator.playbackSeconds(0), 0.3, "zero duration clamps to the 300 ms floor")
            t.equal(ScreenEdgeGlowActuator.playbackSeconds(-50), 0.3, "negative duration clamps to the 300 ms floor")
            t.equal(ScreenEdgeGlowActuator.fadeSeconds(hold: false), 0.14, "a transient glow dissolves over 140 ms")
            t.equal(ScreenEdgeGlowActuator.fadeSeconds(hold: true), 0.28, "a hold releases over 280 ms")
            t.expect(ScreenEdgeGlowActuator.shouldAnimate(reduceMotion: false, lowPowerMode: false), "normal power animates")
            t.expect(!ScreenEdgeGlowActuator.shouldAnimate(reduceMotion: true, lowPowerMode: false), "Reduce Motion freezes the ribbons")
            t.expect(!ScreenEdgeGlowActuator.shouldAnimate(reduceMotion: false, lowPowerMode: true), "Low Power Mode freezes the ribbons")
            t.expect(!ScreenEdgeGlowActuator.shouldAnimate(reduceMotion: true, lowPowerMode: true), "both fallbacks agree")

            // A keyframe envelope needs exactly one segment curve per interval; an
            // extra or missing curve is undefined behaviour in CoreAnimation.
            for style in [AuraMotionStyle.completion, .approval, .error, .greenlight] {
                let values = ScreenEdgeGlowActuator.envelopeShape(for: style).values
                t.equal(
                    ScreenEdgeGlowActuator.envelopeSegmentCount(for: style),
                    values.count - 1,
                    "\(style) envelope timing curves match its keyframe count"
                )
            }
        },

        TestCase("causticUniformsStride") { t in
            t.equal(MetalAuraLayout.uniformsStride, 192, "CausticUniforms stride matches the MSL layout")
            t.equal(MetalAuraLayout.uniformsStride % 16, 0, "stride is 16-byte aligned")
            t.equal(64 + 8 * 16, 192, "eight float4 colours follow the 64-byte prologue")
            let source = MetalAuraLayout.causticShaderSource
            // wave3 was dead: computed every pixel, never read. Its removal is the
            // one intentional shader change, so guard it explicitly.
            t.expect(!source.contains("float wave3"), "the dead wave3 harmonic stays deleted")
            // Every `theta * <literal>` frequency in the caustic shader must be
            // an integer so the `atan2` branch cut at ±pi (left bezel) stays seamless.
            let regex = try? NSRegularExpression(pattern: #"theta\s*\*\s*([0-9]+(?:\.[0-9]+)?)"#)
            let matches = regex?.matches(in: source, range: NSRange(source.startIndex..., in: source)) ?? []
            t.expect(matches.count >= 5, "shader contains expected theta harmonic terms")
            for match in matches {
                if let range = Range(match.range(at: 1), in: source),
                   let value = Double(source[range]) {
                    t.expect(
                        abs(value - value.rounded()) < 1e-6,
                        "theta harmonic \(source[range]) must be an integer to avoid a left-edge atan2 seam"
                    )
                }
            }

            // The 64-byte prologue's new fields must exist in the MSL struct too,
            // at the offsets the Swift struct documents.
            for declaration in ["int motionStyle", "int lightMode", "float greenlightTime"] {
                t.expect(source.contains(declaration), "MSL declares \(declaration)")
            }
            t.expect(source.contains("float topDist"), "the notch-anchored topDist term exists")
            t.expect(source.contains("u.lightMode"), "the shader branches on light mode")
            t.expect(source.contains("u.greenlightTime"), "the shader branches on the greenlight morph")
        },

        TestCase("auraCoordinatorOverlapHandoff") { t in
            let dir = makeTempDir("aura-overlap")
            defer { removeTempDir(dir) }

            let oldPID: Int32 = 4242
            let deadPID: Int32 = 999_999
            let live: Set<Int32> = [oldPID]
            var signalled: [Int32] = []

            let coordinator = AuraCoordinator(
                directory: dir,
                isAlive: { live.contains($0) },
                signalTerminate: { signalled.append($0) }
            )
            let leaseURL = dir.appendingPathComponent(AuraCoordinator.fileName)

            func seed(_ pid: Int32, priority: Int, hold: Bool, startedAt: Double, uptimeAtStart: Double? = nil) {
                let lease = ActiveAuraLease(
                    pid: pid,
                    priority: priority,
                    isHold: hold,
                    startedAt: startedAt,
                    uptimeAtStart: uptimeAtStart
                )
                guard let data = try? JSONEncoder().encode(lease) else {
                    t.expect(false, "could not encode the seed lease")
                    return
                }
                try? data.write(to: leaseURL, options: .atomic)
            }
            func stored() -> ActiveAuraLease? {
                guard let data = try? Data(contentsOf: leaseURL) else { return nil }
                return try? JSONDecoder().decode(ActiveAuraLease.self, from: data)
            }

            // Idle directory: claimed outright.
            t.equal(
                coordinator.acquire(agent: "claude", hold: false, myPID: 1000, now: 500),
                .claimed(preemptedPID: nil),
                "an idle directory is claimed"
            )
            t.equal(stored()?.pid, 1000, "our lease is written")
            t.equal(stored()?.priority, 1, "a completion is priority 1")
            t.expect(signalled.isEmpty, "nothing was signalled")

            // Equal priority: the newcomer preempts.
            seed(oldPID, priority: 1, hold: false, startedAt: 500)
            t.equal(
                coordinator.acquire(agent: "claude", hold: false, myPID: 1001, now: 510),
                .claimed(preemptedPID: oldPID),
                "equal priority preempts the incumbent"
            )
            t.equal(signalled, [oldPID], "the outgoing completion is asked to dissolve")
            signalled.removeAll()

            // Higher priority preempts.
            seed(oldPID, priority: 1, hold: false, startedAt: 500)
            t.equal(
                coordinator.acquire(agent: "approval", hold: false, myPID: 1002, now: 510),
                .claimed(preemptedPID: oldPID),
                "an approval preempts a completion"
            )
            t.equal(signalled, [oldPID], "the completion is signalled")
            signalled.removeAll()

            // Lower priority yields and never touches the incumbent.
            seed(oldPID, priority: 3, hold: false, startedAt: 500)
            t.equal(
                coordinator.acquire(agent: "claude", hold: false, myPID: 1003, now: 510),
                .yielded,
                "a completion yields to a live approval"
            )
            t.expect(signalled.isEmpty, "yielding never signals")
            t.equal(stored()?.pid, oldPID, "the incumbent lease survives a yield")

            // A live --hold is never interrupted by a transient glow.
            seed(oldPID, priority: 4, hold: true, startedAt: 500)
            t.equal(
                coordinator.acquire(agent: "claude", hold: false, myPID: 1004, now: 510),
                .yielded,
                "a completion yields to a live hold"
            )
            t.equal(
                coordinator.acquire(agent: "approval", hold: false, myPID: 1005, now: 511),
                .yielded,
                "an approval yields to a live hold"
            )
            t.expect(signalled.isEmpty, "a live hold is never signalled")
            t.equal(stored()?.pid, oldPID, "the hold lease survives")

            // A second --hold may take over from the old one.
            t.equal(
                coordinator.acquire(agent: "claude", hold: true, myPID: 1006, now: 512),
                .claimed(preemptedPID: oldPID),
                "an incoming hold preempts an old hold"
            )
            t.equal(signalled, [oldPID], "the old hold is signalled")
            signalled.removeAll()

            // Dead PIDs are overwritten silently.
            seed(deadPID, priority: 4, hold: true, startedAt: 500)
            t.equal(
                coordinator.acquire(agent: "claude", hold: false, myPID: 1007, now: 510),
                .claimed(preemptedPID: nil),
                "a dead pid is not preempted"
            )
            t.expect(signalled.isEmpty, "a dead pid is never signalled")

            // Leases older than maxAgeSeconds are stale even if the pid looks alive.
            seed(oldPID, priority: 4, hold: true, startedAt: 500)
            t.equal(
                coordinator.acquire(
                    agent: "claude", hold: false, myPID: 1008,
                    now: 500 + AuraCoordinator.maxAgeSeconds + 5
                ),
                .claimed(preemptedPID: nil),
                "an expired lease is never preempted"
            )
            t.expect(signalled.isEmpty, "an expired pid is never signalled")

            // A hold that slept through the window still owns the screen: the wall
            // clock advances during sleep, the aura's render clock does not.
            seed(
                oldPID, priority: 4, hold: true, startedAt: 500,
                uptimeAtStart: ProcessInfo.processInfo.systemUptime - 5
            )
            t.equal(
                coordinator.acquire(agent: "approval", hold: false, myPID: 1010, now: 900),
                .yielded,
                "a hold that slept through the window still owns the screen"
            )
            t.expect(signalled.isEmpty, "sleeping never gets a live hold signalled")

            // A pre-reboot lease (uptime went backwards) falls back to the wall clock.
            seed(
                oldPID, priority: 4, hold: true, startedAt: 500,
                uptimeAtStart: ProcessInfo.processInfo.systemUptime + 1000
            )
            t.equal(
                coordinator.acquire(agent: "approval", hold: false, myPID: 1011, now: 900),
                .claimed(preemptedPID: nil),
                "a pre-reboot lease is stale"
            )
            t.expect(signalled.isEmpty, "a pre-reboot pid is never signalled")

            // Ownership-aware release.
            seed(oldPID, priority: 1, hold: false, startedAt: 510)
            coordinator.release(myPID: 1009)
            t.expect(
                FileManager.default.fileExists(atPath: leaseURL.path),
                "release never deletes another process's lease"
            )
            seed(1009, priority: 1, hold: false, startedAt: 510)
            coordinator.release(myPID: 1009)
            t.expect(
                !FileManager.default.fileExists(atPath: leaseURL.path),
                "release removes our own lease"
            )

            // Pre-reboot sweep.
            seed(deadPID, priority: 1, hold: false, startedAt: 500)
            t.expect(coordinator.cleanStale(now: 510), "a dead lease is reported stale")
            t.expect(!FileManager.default.fileExists(atPath: leaseURL.path), "the dead lease is removed")

            seed(oldPID, priority: 1, hold: false, startedAt: 510)
            t.expect(!coordinator.cleanStale(now: 520), "a live lease is preserved")
            t.expect(FileManager.default.fileExists(atPath: leaseURL.path), "the live lease is still there")

            seed(deadPID, priority: 1, hold: false, startedAt: 500)
            t.expect(coordinator.cleanStale(dryRun: true, now: 510), "a dry run reports the stale lease")
            t.expect(FileManager.default.fileExists(atPath: leaseURL.path), "a dry run removes nothing")

            try? FileManager.default.removeItem(at: leaseURL)
            t.expect(!coordinator.cleanStale(now: 520), "an absent lease is not stale")
            t.expect(!FileManager.default.fileExists(atPath: leaseURL.path), "probing writes nothing")
        },

        TestCase("displayGeometryLowPowerMode") { t in
            t.expect(OverlayEtiquette.isLowPowerMode(systemLowPower: true, environment: [:]), "system Low Power Mode is respected")
            t.expect(!OverlayEtiquette.isLowPowerMode(systemLowPower: false, environment: [:]), "normal power is respected")
            t.expect(
                OverlayEtiquette.isLowPowerMode(systemLowPower: false, environment: ["AGENT_LUME_LOW_POWER": "1"]),
                "the env override forces low power on"
            )
            t.expect(
                !OverlayEtiquette.isLowPowerMode(systemLowPower: true, environment: ["AGENT_LUME_LOW_POWER": "0"]),
                "the env override forces low power off"
            )
            t.expect(
                OverlayEtiquette.isLowPowerMode(systemLowPower: true, environment: ["AGENT_LUME_LOW_POWER": "junk"]),
                "an unrecognised env value falls back to the system"
            )

            func profile(_ lowPowerMode: Bool) -> DisplayProfile {
                DisplayProfile.resolve(
                    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                    backingScaleFactor: 2,
                    safeAreaTop: 37,
                    auxiliaryTopLeft: CGRect(x: 0, y: 945, width: 656, height: 37),
                    auxiliaryTopRight: CGRect(x: 856, y: 945, width: 656, height: 37),
                    isBuiltin: true,
                    maxEDR: 16.0,
                    maxFramesPerSecond: 120,
                    lowPowerMode: lowPowerMode
                )
            }

            let low = profile(true)
            t.equal(low.edrHeadroom, 1.0, "low power stays SDR")
            t.expect(!low.usesEDR, "low power never lifts the EDR headroom")
            t.equal(low.maxFramesPerSecond, 60, "low power caps the frame rate at 60")

            let normal = profile(false)
            t.equal(normal.edrHeadroom, DisplayProfile.maxEDRHeadroom, "normal power keeps the EDR headroom")
            t.expect(normal.usesEDR, "normal power uses the EDR pipeline")
            t.equal(normal.maxFramesPerSecond, 120, "normal power keeps ProMotion")
            t.equal(normal.notch, low.notch, "the overlay geometry is unchanged by power state")
        },

        TestCase("runnerYieldsToHigherPriorityActiveAura") { t in
            let dir = makeTempDir("runner-yield")
            defer { removeTempDir(dir) }

            // A real, live child stands in for the other aura's PID. A live --hold
            // is yielded to (never signalled), and the child belongs to this test.
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sleep")
            child.arguments = ["10"]
            do {
                try child.run()
            } catch {
                t.expect(false, "could not start the stand-in process")
                return
            }
            defer { if child.isRunning { child.terminate() } }

            let lease = ActiveAuraLease(
                pid: child.processIdentifier,
                priority: AuraCoordinator.priority(for: "claude", hold: true),
                isHold: true,
                startedAt: Date().timeIntervalSince1970
            )
            let leaseURL = dir.appendingPathComponent(AuraCoordinator.fileName)
            do {
                try JSONEncoder().encode(lease).write(to: leaseURL, options: .atomic)
            } catch {
                t.expect(false, "could not seed the live hold lease")
                return
            }
            t.expect(FileManager.default.fileExists(atPath: leaseURL.path), "the live hold lease is seeded")

            var yieldCount = 0
            var drawCount = 0
            var deferred = false
            let present = MockPresence(snapshotValue: PresenceSnapshot(
                isScreenLocked: false,
                isDisplayAsleep: false,
                isOnConsole: true,
                idleSeconds: 0
            ))
            let runner = Runner(
                config: .defaultConfig,
                presenceProvider: present,
                stateDir: dir,
                onDefer: { _ in deferred = true },
                onYield: { yieldCount += 1 },
                onDraw: { _ in drawCount += 1 }
            )

            guard let preset = Preset.builtin("approval") else { t.expect(false, "approval preset missing"); return }
            let request = PulseRequest(preset: preset, detach: false, display: .main, revisit: false)

            t.equal(runner.execute(request), 0, "a yielded glow still exits 0")
            t.equal(yieldCount, 1, "the runner yields to a live hold")
            t.equal(drawCount, 0, "nothing is drawn when yielding")
            t.expect(!deferred, "yielding is not deferral")
            t.expect(FileManager.default.fileExists(atPath: leaseURL.path), "the hold lease is never deleted")

            // A recycled pid is claimed from but never signalled: the owner name
            // recorded in the lease no longer matches the process holding the pid.
            let recycled = ActiveAuraLease(
                pid: child.processIdentifier,
                priority: AuraCoordinator.priority(for: "claude", hold: true),
                isHold: true,
                startedAt: Date().timeIntervalSince1970,
                uptimeAtStart: ProcessInfo.processInfo.systemUptime,
                ownerCommand: "agent-lume"
            )
            do {
                try JSONEncoder().encode(recycled).write(to: leaseURL, options: .atomic)
            } catch {
                t.expect(false, "could not seed the recycled-pid lease")
            }
            let takeOver = PulseRequest(preset: preset, detach: false, hold: true, display: .main, revisit: false)
            t.equal(runner.execute(takeOver), 0, "a take-over from a recycled pid exits 0")
            t.equal(drawCount, 1, "the incoming hold paints")
            t.equal(yieldCount, 1, "a take-over is not a yield")
            t.expect(child.isRunning, "a recycled pid owned by another program is never signalled")

            // Once the hold is gone the same request draws normally.
            child.terminate()
            child.waitUntilExit()
            t.equal(runner.execute(request), 0, "the same glow exits 0 after the hold ends")
            t.equal(drawCount, 2, "the glow draws once the hold is gone")
            t.equal(yieldCount, 1, "no second yield")
            t.expect(!FileManager.default.fileExists(atPath: leaseURL.path), "the claimed lease is released again")
        },

        TestCase("screenTopologyFingerprintEquality") { t in
            let builtin = ScreenTopologyFingerprint.DisplayEntry(
                displayID: 1,
                frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                backingScaleFactor: 2,
                safeAreaTop: 32,
                auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32)
            )
            let external = ScreenTopologyFingerprint.DisplayEntry(
                displayID: 2,
                frame: CGRect(x: -2304, y: -1440, width: 2304, height: 1440),
                backingScaleFactor: 2,
                safeAreaTop: 0,
                auxiliaryTopLeft: nil,
                auxiliaryTopRight: nil
            )
            let a = ScreenTopologyFingerprint(displays: [builtin, external])
            let same = ScreenTopologyFingerprint(displays: [builtin, external])
            t.equal(a, same, "identical display topology stays equal (spurious notifications ignored)")

            var resized = builtin
            resized.frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
            t.expect(a != ScreenTopologyFingerprint(displays: [resized, external]), "resolution change triggers rebuild")

            var rescaled = builtin
            rescaled.backingScaleFactor = 1
            t.expect(a != ScreenTopologyFingerprint(displays: [rescaled, external]), "scale change triggers rebuild")

            var notchGone = builtin
            notchGone.safeAreaTop = 0
            t.expect(a != ScreenTopologyFingerprint(displays: [notchGone, external]), "notch safe-area change triggers rebuild")

            t.expect(a != ScreenTopologyFingerprint(displays: [builtin]), "display unplug triggers rebuild")
        },
    ]
}
