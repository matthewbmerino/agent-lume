/// v1.6.0 composable surfaces: the `AuraSurface` vocabulary, the lenient
/// `PulseConfig.surfaces` / `eventSurfaces` keys, and the resolved sets the
/// Metal and CoreAnimation paths paint.
///
/// Everything here is hermetic: pure parsers, decoders and resolvers. No display,
/// no window server, no Metal device, no files outside the temp directory.

import Foundation
import Darwin
import AppKit
import AgentLumeCore

extension TestSpec {
    static let surfaceCompositionCases: [TestCase] = [

        // MARK: - Vocabulary

        TestCase("auraSurfaceResolution") { t in
            t.equal(AuraSurface.allCases, [.bezel, .notch, .pointer, .window], "four surfaces exist")
            t.equal(AuraSurface.bezel.rawValue, "bezel", "raw value is the config spelling")
            t.equal(AuraSurface.window.rawValue, "window", "window is spelled plainly")

            for raw in ["bezel", "frame", "screen", "full", "edge", " BEZEL "] {
                t.equal(AuraSurface.resolve(raw), .bezel, "'\(raw)' resolves to the bezel")
            }
            for raw in ["notch", "camera", " NOTCH "] {
                t.equal(AuraSurface.resolve(raw), .notch, "'\(raw)' resolves to the notch")
            }
            for raw in ["pointer", "pool", "cursor", " Pointer "] {
                t.equal(AuraSurface.resolve(raw), .pointer, "'\(raw)' resolves to the pointer")
            }
            for raw in ["window", "app", "task", " WINDOW "] {
                t.equal(AuraSurface.resolve(raw), .window, "'\(raw)' resolves to the window")
            }
            for raw in ["bogus", "", "bezel pointer", "notched"] {
                t.isNil(AuraSurface.resolve(raw), "'\(raw)' is not a surface")
            }

            // The v1.5.0 shapes all have an exact surface.
            for shape in AuraShape.allCases {
                t.equal(AuraSurface(shape: shape), AuraSurface.resolve(shape.rawValue), "shape \(shape) maps 1:1")
            }
            t.equal(AuraSurface(shape: .notch), .notch, "notch shape maps to the notch surface")

            // Hashable so a set can never paint one surface twice.
            let unique = Set([AuraSurface.notch, .notch, .pointer])
            t.equal(unique.count, 2, "surfaces are hashable and dedupe in a set")

            // One pure resolver, shared by config, actuator options and the engine.
            t.equal(AuraSurface.resolved(nil, display: .all, shape: .notch), [.notch], "no list: the shape wins")
            t.equal(AuraSurface.resolved(nil, display: .window, shape: .bezel), [.window], "no list: window wins")
            t.equal(AuraSurface.resolved([], display: .main, shape: .pointer), [.pointer], "empty list: the shape wins")
            t.equal(
                AuraSurface.resolved([.window, .pointer, .window], display: .all, shape: .bezel),
                [.window, .pointer],
                "an explicit list wins and dedupes"
            )
            t.equal(
                AuraSurface.resolved([.bezel], display: .window, shape: .pointer),
                [.bezel],
                "an explicit list beats the window target"
            )

            if let data = try? JSONEncoder().encode([AuraSurface.notch, .window]),
               let decoded = try? JSONDecoder().decode([AuraSurface].self, from: data) {
                t.equal(decoded, [.notch, .window], "the surface list round-trips through Codable")
            } else {
                t.expect(false, "an AuraSurface list no longer round-trips")
            }
        },

        TestCase("auraSurfaceParseList") { t in
            t.equal(AuraSurface.parseList("bezel, pointer"), [.bezel, .pointer], "two surfaces parse in order")
            t.equal(AuraSurface.parseList(" notch ,notch,camera "), [.notch], "duplicates collapse, order kept")
            t.equal(AuraSurface.parseList("pointer,bezel,pointer"), [.pointer, .bezel], "first occurrence wins")
            t.equal(AuraSurface.parseList("window"), [.window], "a single window surface parses")
            t.equal(AuraSurface.parseList("notch,"), [.notch], "a trailing comma is tolerated")
            t.isNil(AuraSurface.parseList(""), "an empty list is nil")
            t.isNil(AuraSurface.parseList(" , "), "a list of commas is nil")
            t.isNil(AuraSurface.parseList("bezel,nope"), "one unknown token rejects the whole list")
            t.isNil(AuraSurface.parseList("notch pointer"), "a space-separated pair is not a list")

            let deduped = AuraSurface.deduped([.bezel, .pointer, .bezel, .notch, .pointer])
            t.equal(deduped, [.bezel, .pointer, .notch], "deduped keeps first-seen order")
            t.equal(AuraSurface.deduped([]), [], "deduping nothing is nothing")
        },

        TestCase("auraSurfacePlannedDegradation") { t in
            // A notched screen paints exactly what was asked for.
            t.equal(AuraSurface.planned([.notch], hasNotch: true), [.notch], "notch stays a notch")
            t.equal(AuraSurface.planned([.notch, .pointer], hasNotch: true), [.notch, .pointer], "combo on a notched screen")

            // No housing: the notch degrades to the perimeter bezel.
            t.equal(AuraSurface.planned([.notch], hasNotch: false), [.bezel], "notch degrades to bezel")
            t.equal(
                AuraSurface.planned([.notch, .pointer], hasNotch: false),
                [.bezel, .pointer],
                "the degraded bezel does not swallow the pointer"
            )
            // ... but never as a second bezel on the same screen.
            t.equal(AuraSurface.planned([.notch, .bezel], hasNotch: false), [.bezel], "no double bezel")
            t.equal(AuraSurface.planned([.bezel, .notch], hasNotch: false), [.bezel], "no double bezel, either order")
            t.equal(
                AuraSurface.planned([.notch, .bezel, .pointer], hasNotch: false),
                [.bezel, .pointer],
                "bezel plus pointer stays two surfaces"
            )

            // Sets that never mention the notch are untouched.
            t.equal(AuraSurface.planned([.bezel, .pointer], hasNotch: false), [.bezel, .pointer], "bezel+pointer")
            t.equal(AuraSurface.planned([.window, .pointer], hasNotch: true), [.window, .pointer], "window+pointer")
            t.equal(AuraSurface.planned([], hasNotch: true), [], "an empty plan stays empty")
        },

        // MARK: - Config

        TestCase("pulseConfigSurfacesDecoding") { t in
            // v1.5.0 configs predate the key entirely and must not change.
            let legacyJSON = """
            { "version": 1, "shape": "notch", "presets": { "claude": { "durationMs": 3000 } } }
            """
            guard let legacyData = legacyJSON.data(using: .utf8),
                  let legacy = try? JSONDecoder().decode(PulseConfig.self, from: legacyData) else {
                t.expect(false, "a v1.5.0 config failed to decode")
                return
            }
            t.isNil(legacy.surfaces, "a v1.5.0 config has no surfaces")
            t.isNil(legacy.eventSurfaces, "a v1.5.0 config has no event surfaces")
            t.equal(legacy.resolvedSurfaces(), [.notch], "surfaces fall back to the resolved shape")
            t.equal(legacy.resolvedSurfaces(forEvent: "claude"), [.notch], "an event falls back to the shape too")
            t.equal(legacy.presets["claude"]?.durationMs, 3000, "the preset table still decodes")

            for shape in AuraShape.allCases {
                let config = PulseConfig(shape: shape)
                t.equal(config.resolvedSurfaces(), [AuraSurface(shape: shape)], "shape \(shape) is unchanged")
            }
            t.equal(PulseConfig(display: .window).resolvedSurfaces(), [.window], "the window target still wins")
            t.equal(PulseConfig(display: .window, shape: .notch).resolvedSurfaces(), [.window], "window beats shape")

            // A composited list decodes and resolves in order.
            let composedJSON = """
            {
              "version": 1,
              "surfaces": ["notch", "pointer", "notch"],
              "eventSurfaces": { "claude-code": ["window"], "error": ["bezel", "notch"] }
            }
            """
            guard let composedData = composedJSON.data(using: .utf8),
                  let composed = try? JSONDecoder().decode(PulseConfig.self, from: composedData) else {
                t.expect(false, "a composited-surface config failed to decode")
                return
            }
            t.equal(composed.surfaces, [.notch, .pointer, .notch], "the raw list decodes verbatim")
            t.equal(composed.resolvedSurfaces(), [.notch, .pointer], "resolved surfaces dedupe in order")
            t.equal(composed.resolvedSurfaces(forEvent: "hermes"), [.notch, .pointer], "no override uses the global list")
            t.equal(composed.resolvedSurfaces(forEvent: "claude-code"), [.window], "an alias override wins")
            t.equal(composed.resolvedSurfaces(forEvent: "error"), [.bezel, .notch], "a second override stays scoped")

            // One typo drops only the surface keys; everything else survives.
            let bogusJSON = """
            { "version": 1, "surfaces": ["bezel", "nope"], "eventSurfaces": { "claude": ["bogus"] },
              "presets": { "hermes": { "durationMs": 2600 } } }
            """
            guard let bogusData = bogusJSON.data(using: .utf8),
                  let bogus = try? JSONDecoder().decode(PulseConfig.self, from: bogusData) else {
                t.expect(false, "an invalid surface list broke the whole config")
                return
            }
            t.isNil(bogus.surfaces, "an invalid list drops just that key")
            t.isNil(bogus.eventSurfaces, "an invalid event list drops just that key")
            t.equal(bogus.resolvedSurfaces(), [.bezel], "and falls back to the classic bezel")
            t.equal(bogus.presets["hermes"]?.durationMs, 2600, "the preset survives the bad keys")

            // Empty lists are treated as absent, not as "paint nothing".
            let empty = PulseConfig(shape: .pointer, surfaces: [], eventSurfaces: [:])
            t.equal(empty.resolvedSurfaces(), [.pointer], "an empty list falls back to the shape")
            t.equal(empty.resolvedSurfaces(forEvent: "claude"), [.pointer], "an empty event table falls back too")
        },

        TestCase("pulseConfigSurfacesMergeAndEncoding") { t in
            let defaults = PulseConfig.defaultConfig
            t.isNil(defaults.surfaces, "the defaults carry no surface list")
            t.isNil(defaults.eventSurfaces, "the defaults carry no event surface table")
            let defaultJSON = ConfigLoader.defaultConfigJSON()
            t.expect(!defaultJSON.contains("\"surfaces\""), "the default config omits the nil surfaces key")
            t.expect(!defaultJSON.contains("\"eventSurfaces\""), "the default config omits the nil event key")
            t.equal(defaults.resolvedSurfaces(), [.bezel], "the default config still paints the bezel")

            let user = PulseConfig(
                surfaces: [.bezel, .pointer],
                eventSurfaces: ["claude": [.window]]
            )
            let merged = PulseConfig.merge(base: defaults, user: user)
            t.equal(merged.surfaces, [.bezel, .pointer], "a user surface list lands on the merge")
            t.equal(merged.eventSurfaces?["claude"], [.window], "a user event table lands on the merge")
            t.equal(merged.resolvedSurfaces(forEvent: "claude"), [.window], "the merged override resolves")

            // A legacy config that says nothing about surfaces never erases them.
            let legacyUser = PulseConfig(mode: .lively)
            let preserved = PulseConfig.merge(base: user, user: legacyUser)
            t.equal(preserved.surfaces, [.bezel, .pointer], "a silent user config keeps the base surfaces")
            t.equal(preserved.mode, .lively, "the rest of the merge still works")

            // Round-trip: what the app writes is what the CLI reads.
            if let data = try? JSONEncoder().encode(user),
               let back = try? JSONDecoder().decode(PulseConfig.self, from: data) {
                t.equal(back.surfaces, [.bezel, .pointer], "surfaces survive a round-trip")
                t.equal(back.eventSurfaces?["claude"], [.window], "event surfaces survive a round-trip")
                t.equal(back.resolvedSurfaces(), [.bezel, .pointer], "and still resolve")
            } else {
                t.expect(false, "a surface config no longer round-trips")
            }

            // A v1.5.0 config re-encoded by this build adds no surface keys.
            let legacy = PulseConfig(display: .main, shape: .notch)
            if let data = try? JSONEncoder().encode(legacy),
               let text = String(data: data, encoding: .utf8) {
                t.expect(!text.contains("surfaces"), "re-encoding a legacy config adds no surfaces key")
            } else {
                t.expect(false, "a legacy config failed to encode")
            }
        },

        // MARK: - Actuator options

        TestCase("screenEdgeOptionsSurfaces") { t in
            let defaults = ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF")
            t.isNil(defaults.surfaces, "the default options carry no surface list")
            t.equal(defaults.resolvedSurfaces, [.bezel], "and resolve to the classic bezel")

            t.equal(
                ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF", shape: .notch).resolvedSurfaces,
                [.notch],
                "a notch shape still resolves to the notch"
            )
            t.equal(
                ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF", shape: .pointer).resolvedSurfaces,
                [.pointer],
                "a pointer shape still resolves to the pointer"
            )
            t.equal(
                ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF", display: .window, shape: .notch).resolvedSurfaces,
                [.window],
                "the window target still overrides the shape"
            )

            // The composable combinations the Studio clicks through.
            let notchPointer = ScreenEdgeGlowActuator.Options(
                colorHex: "#FFFFFF",
                surfaces: [.notch, .pointer]
            )
            t.equal(notchPointer.resolvedSurfaces, [.notch, .pointer], "[.notch, .pointer] keeps both")
            t.equal(
                ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF", surfaces: [.bezel, .pointer]).resolvedSurfaces,
                [.bezel, .pointer],
                "[.bezel, .pointer] keeps both"
            )
            t.equal(
                ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF", surfaces: [.window, .pointer]).resolvedSurfaces,
                [.window, .pointer],
                "[.window, .pointer] keeps both"
            )
            t.equal(
                ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF", surfaces: [.notch, .notch, .pointer]).resolvedSurfaces,
                [.notch, .pointer],
                "duplicates collapse"
            )
            t.equal(
                ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF", surfaces: []).resolvedSurfaces,
                [.bezel],
                "an empty list falls back to the shape"
            )
            t.equal(
                ScreenEdgeGlowActuator.Options(colorHex: "#FFFFFF", display: .window, surfaces: [.pointer]).resolvedSurfaces,
                [.pointer],
                "an explicit list wins over the display target"
            )

            // `Options` is a value type the CLI mutates flag by flag.
            var mutated = defaults
            mutated.surfaces = [.bezel, .pointer]
            t.equal(mutated.resolvedSurfaces, [.bezel, .pointer], "mutating surfaces re-resolves")
            mutated.surfaces = nil
            t.equal(mutated.resolvedSurfaces, [.bezel], "clearing surfaces restores the shape")
        },
    ]
}
