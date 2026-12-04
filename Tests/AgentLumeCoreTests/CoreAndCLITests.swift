/// Colours, presets, config loading/merging and CLI argument parsing.

import Foundation
import Darwin
import SQLite3
import AppKit
import AgentLumeCore

extension TestSpec {
    static let coreAndCLICases: [TestCase] = [
        TestCase("hexColorParsing") { t in
            guard let rgb = RGB(hex: "#30D158") else { t.expect(false, "failed to parse #30D158"); return }
            t.expect(abs(rgb.r - 48.0 / 255.0) < 0.0001, "red channel")
            t.expect(abs(rgb.g - 209.0 / 255.0) < 0.0001, "green channel")
            t.expect(abs(rgb.b - 88.0 / 255.0) < 0.0001, "blue channel")
            t.equal(rgb.hex, "#30D158", "round trip hex")

            t.equal(RGB(hex: "30d158")?.hex, "#30D158", "unprefixed lowercase")
            t.equal(RGB(hex: "0A84FF")?.hex, "#0A84FF", "unprefixed uppercase")
            t.equal(RGB(hex: "#0AF")?.hex, "#00AAFF", "short form expansion")
            t.equal(RGB(hex: "#FFF")?.hex, "#FFFFFF", "short white")
            t.equal(RGB(hex: "#FF453AFF")?.hex, "#FF453A", "8-digit ignores alpha")

            t.isNil(RGB(hex: "#12345"), "5-digit rejected")
            t.isNil(RGB(hex: "zzzzzz"), "non-hex rejected")
            t.isNil(RGB(hex: ""), "empty rejected")
            t.isNil(RGB(hex: "#GGGGGG"), "invalid chars rejected")

            let clamped = RGB(r: 2.0, g: -1.0, b: 0.5)
            t.equal(clamped.r, 1.0, "clamp high")
            t.equal(clamped.g, 0.0, "clamp low")
            t.equal(clamped.hex, "#FF0080", "clamped hex")
        },

        TestCase("paletteParsing") { t in
            t.equal(
                RGB.parsePalette("#4285F4, #34A853, #FBBC05"),
                ["#4285F4", "#34A853", "#FBBC05"],
                "multi-colour palette csv"
            )
            t.equal(RGB.parsePalette("0a84ff"), ["#0A84FF"], "single entry normalised")
            t.isNil(RGB.parsePalette("#4285F4,bogus"), "invalid palette entry rejected")
            t.isNil(RGB.parsePalette("  "), "blank palette rejected")

            t.expect(
                ScreenEdgeGlowActuator.resolvedPalette(from: .init(colorHex: "#0A84FF")).count == 6,
                "single colour expands to fluid stops"
            )
            t.equal(
                ScreenEdgeGlowActuator.resolvedPalette(from: .init(colorHex: "#4285F4", colors: Preset.antigravityPalette)).count,
                Preset.antigravityPalette.count,
                "multi-colour palette preserved"
            )
            t.expect(
                ScreenEdgeGlowActuator.resolvedPalette(from: .init(colorHex: "not-a-colour", colors: ["nope"])).isEmpty,
                "invalid colours produce no palette"
            )
        },

        TestCase("builtinPresets") { t in
            guard let ag = Preset.builtin("antigravity") else { t.expect(false, "missing antigravity preset"); return }
            t.equal(ag.colorHex, "#4285F4", "antigravity primary colour")
            t.equal(ag.colors, Preset.antigravityPalette, "antigravity multi-colour palette")
            t.equal(ag.durationMs, 2200, "antigravity duration")

            guard let hermes = Preset.builtin("hermes") else { t.expect(false, "missing hermes preset"); return }
            t.equal(hermes.colorHex, "#0A84FF", "hermes colour")
            t.equal(hermes.colors, Preset.hermesPalette, "hermes white/blue palette")
            t.expect(hermes.colors.contains("#FFFFFF"), "hermes includes white")

            guard let claude = Preset.builtin("claude") else { t.expect(false, "missing claude preset"); return }
            t.equal(claude.colorHex, "#D97757", "claude terracotta primary")
            t.equal(claude.colors, Preset.claudePalette, "claude palette")

            guard let codex = Preset.builtin("codex") else { t.expect(false, "missing codex preset"); return }
            t.equal(codex.colorHex, "#6366F1", "codex indigo primary")
            t.equal(codex.colors, Preset.codexPalette, "codex palette")

            guard let grok = Preset.builtin("grok") else { t.expect(false, "missing grok preset"); return }
            t.equal(grok.colorHex, "#D4D4D8", "grok chrome silver primary")
            t.equal(grok.colors, Preset.grokPalette, "grok build palette")

            guard let gemini = Preset.builtin("gemini") else { t.expect(false, "missing gemini preset"); return }
            t.equal(gemini.colorHex, "#4285F4", "gemini google blue primary")
            t.equal(gemini.colors, Preset.googlePalette, "gemini shares google palette with antigravity")
            t.equal(gemini.colors, ag.colors, "all google products share identical palette")

            guard let approval = Preset.builtin("approval") else { t.expect(false, "missing approval preset"); return }
            t.equal(approval.colorHex, "#FFD60A", "approval yellow primary")
            t.equal(approval.colors, Preset.approvalPalette, "approval palette")
            t.expect(!approval.colors.contains("#FF6D3B"), "approval palette has no orange")
            t.equal(approval.durationMs, 2400, "approval holds slightly longer")

            guard let err = Preset.builtin("error") else { t.expect(false, "missing error preset"); return }
            t.equal(err.colorHex, "#C1121F", "error colour")
            t.equal(err.durationMs, 2400, "error aura runs slightly longer")

            guard let custom = Preset.builtin("custom") else { t.expect(false, "missing custom preset"); return }
            t.equal(custom.colorHex, "#FFFFFF", "custom primary colour")
            t.equal(custom.colors, ["#FFFFFF", "#BAE6FD", "#60A5FA"], "custom palette")

            t.equal(Preset.builtinNames.count, 9, "nine built-in presets")
            for name in Preset.builtinNames {
                t.isNotNil(Preset.builtin(name), "\(name) resolves")
                t.expect(!(Preset.builtin(name)?.colors.isEmpty ?? true), "\(name) has a palette")
            }
            t.isNil(Preset.builtin("nope"), "unknown preset is nil")
        },

        TestCase("presetAliases") { t in
            t.equal(Preset.canonicalName("agy"), "antigravity", "agy -> antigravity")
            t.equal(Preset.canonicalName("AGY"), "antigravity", "alias is case-insensitive")
            t.equal(Preset.canonicalName("claude-code"), "claude", "claude-code -> claude")
            t.equal(Preset.canonicalName("anthropic"), "claude", "anthropic -> claude")
            t.equal(Preset.canonicalName("chatgpt"), "codex", "chatgpt -> codex")
            t.equal(Preset.canonicalName("openai"), "codex", "openai -> codex")
            t.equal(Preset.canonicalName("gemini-cli"), "gemini", "gemini-cli -> gemini")
            t.equal(Preset.canonicalName("google"), "gemini", "google -> gemini")
            t.equal(Preset.canonicalName("  Claude-Code  "), "claude", "alias trimmed and lowercased")
            t.equal(Preset.canonicalName("grok-build"), "grok", "grok-build -> grok")
            t.equal(Preset.canonicalName("xai"), "grok", "xai -> grok")
            t.equal(Preset.canonicalName("cursor"), "grok", "legacy cursor -> grok")
            t.equal(Preset.canonicalName("attention"), "approval", "attention -> approval")
            t.equal(Preset.canonicalName("waiting"), "approval", "waiting -> approval")
            t.equal(Preset.canonicalName("input"), "approval", "input -> approval")
            t.equal(Preset.canonicalName("  Input  "), "approval", "approval alias trimmed and lowercased")
            t.equal(Preset.canonicalName("Deploy"), "deploy", "custom names are only lowercased")

            for alias in ["claude-code", "anthropic"] {
                guard let preset = Preset.builtin(alias) else { t.expect(false, "\(alias) does not resolve"); continue }
                t.equal(preset.name, "claude", "\(alias) preset carries the canonical name")
                t.equal(preset.colorHex, "#D97757", "\(alias) uses the claude palette")
            }
            for alias in ["chatgpt", "openai"] {
                t.equal(Preset.builtin(alias)?.name, "codex", "\(alias) preset carries the canonical name")
                t.equal(Preset.builtin(alias)?.colorHex, "#6366F1", "\(alias) uses the codex palette")
            }
            t.equal(Preset.builtin("gemini-cli")?.name, "gemini", "gemini-cli preset name")
            t.equal(Preset.builtin("agy")?.name, "antigravity", "agy preset name")
            t.equal(Preset.builtin("agy")?.colors, Preset.googlePalette, "agy palette")

            for alias in ["attention", "waiting", "input"] {
                t.equal(Preset.builtin(alias)?.name, "approval", "\(alias) preset carries the canonical name")
                t.equal(Preset.builtin(alias)?.colorHex, "#FFD60A", "\(alias) uses the approval palette")
            }
            t.equal(Preset.builtin("input")?.durationMs, 2400, "input inherits the approval duration")
        },

        TestCase("configDefaultsSerialize") { t in
            let json = ConfigLoader.defaultConfigJSON()
            t.expect(json.contains("\"presets\""), "default JSON has presets")
            guard let data = json.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(PulseConfig.self, from: data) else {
                t.expect(false, "default JSON does not decode")
                return
            }
            t.equal(decoded.version, 1, "version")
            for name in Preset.builtinNames {
                t.isNotNil(decoded.presets[name], "\(name) present")
            }
            t.equal(decoded.presets.count, Preset.builtinNames.count, "every built-in preset serialised")
            t.equal(decoded.presets["approval"]?.color, "#FFD60A", "approval colour serialised")
            t.equal(decoded.presets["approval"]?.colors, Preset.approvalPalette, "approval palette serialised")
            t.equal(decoded.presets["approval"]?.durationMs, 2400, "approval duration serialised")
            t.equal(decoded.presets["error"]?.durationMs, 2400, "error duration serialised")

            for legacy in ["\"channels\"", "\"blinks\"", "\"style\"", "\"soundName\"", "\"hapticTaps\""] {
                t.expect(!json.contains(legacy), "config is free of the \(legacy) key")
            }
        },

        TestCase("configMissingFileUsesDefaults") { t in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("agent-lume-missing-\(UUID().uuidString).json")
            let result = ConfigLoader.load(from: url)
            t.isNil(result.warning, "no warning for a missing file")
            t.expect(!result.loadedFromDisk, "not loaded from disk")
            t.equal(result.config.version, 1, "default version")
        },

        TestCase("configMalformedFileWarnsAndFallsBack") { t in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("agent-lume-bad-\(UUID().uuidString).json")
            try? "{ not json".write(to: url, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: url) }
            let result = ConfigLoader.load(from: url)
            t.isNotNil(result.warning, "warning emitted")
            t.expect(!result.loadedFromDisk, "falls back to defaults")
            t.equal(result.config.preset(for: "hermes").colorHex, "#0A84FF", "defaults survive")
        },

        TestCase("configMergeOverridesPreset") { t in
            let override = PresetOverride(color: "#FF0000", colors: nil, durationMs: 3000)
            let user = PulseConfig(version: 1, presets: ["antigravity": override])
            let merged = PulseConfig.merge(base: .defaultConfig, user: user)
            let preset = merged.preset(for: "antigravity")
            t.equal(preset.colorHex, "#FF0000", "colour override")
            t.equal(preset.colors, ["#FF0000"], "colour override replaces palette")
            t.equal(preset.durationMs, 3000, "duration override")
            t.equal(merged.preset(for: "hermes").colorHex, "#0A84FF", "other presets untouched")
            t.equal(merged.preset(for: "hermes").durationMs, 2200, "other durations untouched")
        },

        TestCase("configPartialMergeKeepsPalette") { t in
            let override = PresetOverride(color: nil, colors: ["#111111", "#222222"], durationMs: nil)
            let merged = PulseConfig.merge(base: .defaultConfig, user: PulseConfig(version: 1, presets: ["grok": override]))
            let preset = merged.preset(for: "grok")
            t.equal(preset.colors, ["#111111", "#222222"], "palette replaced")
            t.equal(preset.colorHex, "#111111", "primary follows the new palette")
            t.equal(preset.durationMs, 2200, "duration inherited")
        },

        TestCase("configRejectsInvalidOverrideValues") { t in
            let override = PresetOverride(color: "not-a-colour", colors: ["zzz"], durationMs: 0)
            let merged = PulseConfig.merge(base: .defaultConfig, user: PulseConfig(version: 1, presets: ["hermes": override]))
            let preset = merged.preset(for: "hermes")
            t.equal(preset.colorHex, "#0A84FF", "invalid colour ignored")
            t.equal(preset.colors, Preset.hermesPalette, "invalid palette ignored")
            t.equal(preset.durationMs, 2200, "non-positive duration ignored")
        },

        TestCase("configLegacyKeysSilentlyIgnored") { t in
            // A config written by an older agent-lume version: hardware keys, no duration.
            let legacy = """
            {
              "version": 1,
              "presets": {
                "claude": {
                  "channels": ["edge", "haptic"],
                  "color": "#D97757",
                  "blinks": 3,
                  "kbPeakBrightness": 1.0,
                  "hapticTaps": 4,
                  "soundName": "Basso",
                  "displayDipAmount": 0.2
                }
              }
            }
            """
            guard let data = legacy.data(using: .utf8),
                  let user = try? JSONDecoder().decode(PulseConfig.self, from: data) else {
                t.expect(false, "legacy config no longer decodes")
                return
            }
            let merged = PulseConfig.merge(base: .defaultConfig, user: user)
            let preset = merged.preset(for: "claude")
            t.equal(preset.colorHex, "#D97757", "legacy colour still applied")
            t.equal(preset.durationMs, 2200, "missing duration falls back to the default")
            t.equal(preset.colors, ["#D97757"], "a bare legacy colour narrows the palette to itself")

            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("agent-lume-legacy-\(UUID().uuidString).json")
            try? legacy.write(to: url, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: url) }
            let loaded = ConfigLoader.load(from: url)
            t.isNil(loaded.warning, "legacy config loads without a warning")
            t.expect(loaded.loadedFromDisk, "legacy config read from disk")
        },

        TestCase("configLenientVersionDecode") { t in
            // A single bad value must drop just that key, never the whole file.
            let typo = ##"{"version":"two","mode":"lively","presets":{"claude":{"color":"#112233"}}}"##
            guard let typoData = typo.data(using: .utf8),
                  let typoConfig = try? JSONDecoder().decode(PulseConfig.self, from: typoData) else {
                t.expect(false, "a typo'd version key must not poison the config")
                return
            }
            t.equal(typoConfig.version, 1, "a bad version falls back to 1")
            t.equal(typoConfig.resolvedMode, .lively, "the valid mode still applies")
            t.equal(typoConfig.preset(for: "claude").colorHex, "#112233", "the valid preset still applies")

            let nullVersion = #"{"version":null}"#
            let decodedNull = nullVersion.data(using: .utf8).flatMap { try? JSONDecoder().decode(PulseConfig.self, from: $0) }
            t.equal(decodedNull?.version, 1, "a null version falls back to 1")

            let validVersion = #"{"version":2}"#
            let decodedValid = validVersion.data(using: .utf8).flatMap { try? JSONDecoder().decode(PulseConfig.self, from: $0) }
            t.equal(decodedValid?.version, 2, "a valid version is preserved")
        },

        TestCase("presetResolutionAndCustomFallback") { t in
            let config = PulseConfig.defaultConfig
            t.equal(config.preset(for: "HERMES").colorHex, "#0A84FF", "case-insensitive lookup")
            t.equal(config.preset(for: "Agy").name, "antigravity", "alias resolves to canonical name")
            t.equal(config.preset(for: "claude-code").name, "claude", "claude-code resolves")
            t.equal(config.preset(for: "openai").colorHex, "#6366F1", "openai resolves to codex")
            t.equal(config.preset(for: "gemini-cli").colors, Preset.geminiPalette, "gemini-cli palette")
            t.equal(config.preset(for: "waiting").name, "approval", "waiting resolves to approval")
            t.equal(config.preset(for: "input").colorHex, "#FFD60A", "input resolves to the approval colour")
            t.equal(config.preset(for: "attention").durationMs, 2400, "attention inherits the approval duration")

            let unknown = config.preset(for: "whatever")
            t.equal(unknown.name, "whatever", "name preserved")
            t.equal(unknown.colors, Preset.customPalette, "unknown falls back to the custom palette")
            t.equal(unknown.durationMs, 2200, "unknown falls back to the default duration")

            let recoloured = config.preset(for: "hermes", colorsOverride: "#FF9F0A,#FFD60A")
            t.equal(recoloured.colorHex, "#FF9F0A", "palette override applied")
            t.equal(recoloured.colors, ["#FF9F0A", "#FFD60A"], "full palette override applied")

            t.expect(config.isKnown("antigravity"), "builtin is known")
            t.expect(config.isKnown("agy"), "alias is known")
            t.expect(config.isKnown("claude-code"), "claude-code is known")
            t.expect(config.isKnown("attention"), "approval alias is known")
            t.expect(!config.isKnown("not-a-preset"), "unknown name is rejected")

            let custom = PulseConfig(version: 1, presets: ["deploy": PresetOverride(color: "#00FF00")])
            t.expect(custom.isKnown("deploy"), "config-defined preset is known")
            t.equal(custom.preset(for: "deploy").colorHex, "#00FF00", "config-defined preset resolves")
        },

        TestCase("configKeyedByAliasAppliesToCanonicalPreset") { t in
            let override = PresetOverride(color: "#00FF00")
            let merged = PulseConfig.merge(base: .defaultConfig, user: PulseConfig(version: 1, presets: ["claude-code": override]))
            t.equal(merged.preset(for: "claude").colorHex, "#00FF00", "claude-code key still overrides claude")
            t.isNil(merged.presets["claude-code"], "alias key canonicalised away")
        },

        TestCase("durationClamping") { t in
            t.equal(Preset.clampDuration(2200), 2200, "in range untouched")
            t.equal(Preset.clampDuration(10), Preset.minDurationMs, "too short clamped up")
            t.equal(Preset.clampDuration(999_999), Preset.maxDurationMs, "too long clamped down")
            t.equal(Preset(name: "x", colorHex: "#FFFFFF", durationMs: 1).durationMs, 300, "preset init clamps")
            t.equal(Preset(name: "x", colorHex: "#FFFFFF", durationMs: 4000).durationMs, 4000, "preset init keeps valid value")
        },

        TestCase("requestResolution") { t in
            let preset = Preset.builtin("hermes")!
            guard let request = PulseRequest.resolve(
                preset: preset,
                colorsCSV: "#112233,#445566",
                durationMs: 3200,
                detach: true
            ) else {
                t.expect(false, "valid request rejected")
                return
            }
            t.equal(request.agent, "hermes", "agent carried")
            t.equal(request.colorHex, "#112233", "primary follows the palette")
            t.equal(request.colors, ["#112233", "#445566"], "palette override")
            t.equal(request.durationMs, 3200, "duration override")
            t.expect(request.detach, "detach flag carried")

            let defaults = PulseRequest.resolve(preset: preset, colorsCSV: nil, durationMs: nil, detach: false)
            t.equal(defaults?.durationMs, 2200, "preset duration used when unspecified")
            t.equal(defaults?.colors, preset.colors, "preset palette used when unspecified")

            t.isNil(PulseRequest.resolve(preset: preset, colorsCSV: "nope", durationMs: nil, detach: false), "bad colours rejected")
            t.isNil(PulseRequest.resolve(preset: preset, colorsCSV: nil, durationMs: 0, detach: false), "zero duration rejected")

            let clamped = PulseRequest.resolve(preset: preset, colorsCSV: nil, durationMs: 999_999, detach: false)
            t.equal(clamped?.durationMs, Preset.maxDurationMs, "duration clamped to the maximum")

            let aliasPreset = PulseConfig.defaultConfig.preset(for: "agy")
            let aliasRequest = PulseRequest.resolve(preset: aliasPreset, colorsCSV: nil, durationMs: nil, detach: false)
            t.equal(aliasRequest?.agent, "antigravity", "request carries the canonical agent name")
        },

        TestCase("cliParsingNotify") { t in
            guard case let .notify(options)? = try? CLIParser.parse([
                "notify", "--agent", "Hermes", "--colors", "#123456,#654321", "--duration", "3100", "--detach",
            ]) else {
                t.expect(false, "notify did not parse")
                return
            }
            t.equal(options.agent, "hermes", "agent lowercased")
            t.equal(options.colors, "#123456,#654321", "palette captured")
            t.equal(options.durationMs, 3100, "duration captured")
            t.expect(options.detach, "detach flag")
            t.expect(!options.dryRun, "dry-run default off")

            if case let .notify(dry)? = try? CLIParser.parse(["notify", "--agent", "hermes", "--dry-run"]) {
                t.expect(dry.dryRun, "dry-run flag")
                t.isNil(dry.colors, "no palette override")
                t.isNil(dry.durationMs, "no duration override")
            } else {
                t.expect(false, "dry run did not parse")
            }

            if case let .notify(singular)? = try? CLIParser.parse(["notify", "--agent", "claude", "--color", "#FF9F0A"]) {
                t.equal(singular.colors, "#FF9F0A", "--color accepted as an alias")
            } else {
                t.expect(false, "--color alias did not parse")
            }
        },

        TestCase("cliParsingOtherCommands") { t in
            t.equal(try? CLIParser.parse(["--help"]), .help, "--help")
            t.equal(try? CLIParser.parse([]), .help, "no args shows help")
            t.equal(try? CLIParser.parse(["version"]), .version, "version")
            t.equal(try? CLIParser.parse(["--version"]), .version, "--version")

            t.equal(try? CLIParser.parse(["hook-agy"]), .hook(.agy, dryRun: false), "hook-agy")
            t.equal(try? CLIParser.parse(["hook-agy", "--dry-run"]), .hook(.agy, dryRun: true), "hook-agy dry")
            t.equal(try? CLIParser.parse(["hook-hermes"]), .hook(.hermes, dryRun: false), "hook-hermes")
            t.equal(try? CLIParser.parse(["hook-hermes", "--dry-run"]), .hook(.hermes, dryRun: true), "hook-hermes dry")

            guard case let .configInit(path, overwrite)? = try? CLIParser.parse(["config", "init", "--path", "/tmp/x.json", "--force"]) else {
                t.expect(false, "config init did not parse")
                return
            }
            t.equal(path, "/tmp/x.json", "config path")
            t.expect(overwrite, "force flag")

            t.equal(try? CLIParser.parse(["config", "show"]), .configShow(path: nil), "config show")
            t.equal(try? CLIParser.parse(["config", "show", "--path", "/tmp/x.json"]), .configShow(path: "/tmp/x.json"), "config show with path")
        },

        TestCase("cliParsingRejectsGarbage") { t in
            t.throwsError({ _ = try CLIParser.parse(["frobnicate"]) }, "unknown command")
            t.throwsError({ _ = try CLIParser.parse(["notify", "--bogus"]) }, "unknown flag")
            t.throwsError({ _ = try CLIParser.parse(["notify", "--agent"]) }, "missing value")
            t.throwsError({ _ = try CLIParser.parse(["notify", "--duration", "abc"]) }, "non-numeric duration")
            t.throwsError({ _ = try CLIParser.parse(["notify", "--duration", "0"]) }, "zero duration")
            t.throwsError({ _ = try CLIParser.parse(["notify", "--duration", "-5"]) }, "negative duration")
            t.throwsError({ _ = try CLIParser.parse(["hook-agy", "--wat"]) }, "hook unknown flag")
            t.throwsError({ _ = try CLIParser.parse(["config"]) }, "config without subcommand")
            t.throwsError({ _ = try CLIParser.parse(["config", "reset"]) }, "unknown config subcommand")
        },

        TestCase("retiredFlagsStayRetired") { t in
            for flag in ["--channels", "--channel", "--blinks", "--style", "-s"] {
                t.throwsError(
                    { _ = try CLIParser.parse(["notify", "--agent", "claude", flag, "edge"]) },
                    "notify \(flag) rejected"
                )
            }
            t.throwsError({ _ = try CLIParser.parse(["test", "--channel", "all"]) }, "test subcommand removed")

            let usage = CLIParser.usageText.lowercased()
            for word in ["caps", "haptic", "sidepulse", "backlight", "channels", "--blinks", "--style"] {
                t.expect(!usage.contains(word), "usage is free of '\(word)'")
            }
            for style in ["horizon", "deck", "orb", "glass"] {
                t.expect(!usage.contains(style), "usage is free of the '\(style)' style")
            }
            // v1.4.0 brings `notch` back, but as an orthogonal *shape* (`--shape
            // <bezel|notch|pointer>`), not the retired `--style` value it used to be.
            t.expect(usage.contains("--shape <bezel|notch|pointer>"), "usage documents the --shape surface")
            t.expect(!usage.contains("--style notch"), "notch is never a retired --style value")
            t.expect(usage.contains("glow"), "usage still describes the glow")
            t.expect(usage.contains("--colors"), "usage documents --colors")
            t.expect(usage.contains("--duration"), "usage documents --duration")
        },

        TestCase("detacherArguments") { t in
            t.equal(
                Detacher.argumentsWithoutDetach(["notify", "--agent", "hermes", "--detach"]),
                ["notify", "--agent", "hermes"],
                "--detach stripped"
            )
            t.equal(
                Detacher.argumentsWithoutDetach(["notify", "--agent", "hermes"]),
                ["notify", "--agent", "hermes"],
                "unchanged without flag"
            )
            t.expect(Detacher.isAlreadyDetached(environment: ["AGENT_LUME_DETACHED": "1"]), "env guard detected")
            t.expect(!Detacher.isAlreadyDetached(environment: [:]), "env guard absent")
        },

        TestCase("detacherSpawnIsolatesStdio") { t in
            let dir = makeTempDir("detacher-stdio")
            defer { removeTempDir(dir) }
            let target = dir.appendingPathComponent("stdout.txt")

            // A detached child must never inherit our stdout: a `--hold` notifier can
            // live for minutes, and Antigravity/Claude/Hermes would block on the pipe.
            let probe = "exec 3>&1; if [ \"$(stat -f '%d:%i' /dev/fd/3)\" = \"$(stat -f '%d:%i' /dev/null)\" ]; "
                + "then echo null > \(target.path); else echo other > \(target.path); fi"
            let spawned = Detacher.spawnProcess(
                executable: "/bin/sh",
                arguments: ["-c", probe]
            )
            t.expect(spawned, "the child spawns")

            let deadline = Date().addingTimeInterval(3)
            while !FileManager.default.fileExists(atPath: target.path), Date() < deadline {
                usleep(10_000)
            }
            let observed = (try? String(contentsOf: target, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            t.equal(observed, "null", "stdout is redirected to /dev/null")

            t.expect(
                !Detacher.spawnProcess(executable: "/nonexistent/agent-lume", arguments: []),
                "a missing executable fails safely"
            )

            // Fire-and-forget: spawn returns without waiting for the child.
            let started = Date()
            t.expect(
                Detacher.spawnProcess(executable: "/bin/sh", arguments: ["-c", "sleep 0.4"]),
                "a long child still spawns"
            )
            t.expect(Date().timeIntervalSince(started) < 0.3, "spawn does not wait for the child")
        },

        TestCase("stdInReaderEdgeCases") { t in
            let dir = makeTempDir("stdin-reader")
            defer { removeTempDir(dir) }

            func openRead(_ name: String, _ bytes: [UInt8]) -> Int32? {
                let url = dir.appendingPathComponent(name)
                guard (try? Data(bytes).write(to: url)) != nil else { return nil }
                return open(url.path, O_RDONLY)
            }

            // EOF with no data.
            if let fd = openRead("empty", []) {
                let data = StdInReader.readAll(timeoutMs: 200, descriptor: fd)
                t.equal(data.count, 0, "an immediately closed stdin reads as empty")
                close(fd)
            } else {
                t.expect(false, "empty stdin fixture")
            }

            // A complete payload arrives whole.
            if let fd = openRead("full", Array("{\"hook_event_name\":\"on_session_end\"}".utf8)) {
                let data = StdInReader.readAll(timeoutMs: 200, descriptor: fd)
                t.equal(String(decoding: data, as: UTF8.self), "{\"hook_event_name\":\"on_session_end\"}", "the whole payload is read")
                close(fd)
            } else {
                t.expect(false, "full stdin fixture")
            }

            // Runaway producers are capped, so a hook cannot OOM on stdin.
            if let fd = openRead("huge", Array(repeating: UInt8(ascii: "x"), count: 4096)) {
                let data = StdInReader.readAll(timeoutMs: 200, descriptor: fd, payloadLimit: 1024)
                t.equal(data.count, 1024, "the payload is capped at the limit")
                close(fd)
            } else {
                t.expect(false, "huge stdin fixture")
            }

            // A writer that never closes must not block past the timeout.
            var pipeFDs: [Int32] = [0, 0]
            guard pipe(&pipeFDs) == 0 else { t.expect(false, "pipe created"); return }
            let readEnd = pipeFDs[0]
            let writeEnd = pipeFDs[1]
            let started = Date()
            let timedOut = StdInReader.readAll(timeoutMs: 60, descriptor: readEnd)
            let elapsed = Date().timeIntervalSince(started)
            t.equal(timedOut.count, 0, "no bytes before the timeout")
            t.expect(elapsed >= 0.04, "the reader waits for the timeout instead of hanging")
            t.expect(elapsed < 2.0, "the reader gives up promptly")
            close(readEnd)
            close(writeEnd)
        },

        TestCase("cliParsingAwakePassthrough") { t in
            // `-h` after `--` belongs to the wrapped command, not to us.
            if case let .awake(options)? = try? CLIParser.parse(["awake", "--", "make", "-h"]) {
                t.equal(options.action, .run, "the command runs under the awake hold")
                t.equal(options.command, ["make", "-h"], "the wrapped -h is passed through")
            } else {
                t.expect(false, "awake -- make -h did not parse")
            }
            if case let .awake(help)? = try? CLIParser.parse(["awake", "--ttl", "60", "--", "make", "--help"]) {
                t.equal(help.command, ["make", "--help"], "the wrapped --help is passed through")
                t.equal(help.ttlSeconds, 60, "our own flags still parse")
            } else {
                t.expect(false, "awake --ttl 60 -- make --help did not parse")
            }
            t.equal(try? CLIParser.parse(["--help"]), .help, "a bare --help still shows usage")
            t.equal(try? CLIParser.parse(["awake", "-h"]), .help, "awake -h shows usage")
        },

        TestCase("cancelFlagLifecycle") { t in
            let flag = CancelFlag()
            t.expect(!flag.isCancelled, "starts clear")
            flag.request()
            t.expect(flag.isCancelled, "request cancels")
            flag.reset()
            t.expect(!flag.isCancelled, "reset clears")
            t.expect(CancelFlag.shared === CancelFlag.shared, "shared instance is stable")
        },

        TestCase("runnerDescribe") { t in
            let preset = Preset.builtin("antigravity")!
            let request = PulseRequest(preset: preset, detach: false)
            let description = Runner().describe(request)
            t.expect(description.contains("agent=antigravity"), "agent in description")
            t.expect(description.contains("color=#4285F4"), "colour in description")
            t.expect(description.contains("colors=7"), "palette size in description")
            t.expect(description.contains("durationMs=2200"), "duration in description")
            t.expect(description.contains("detach=false"), "detach in description")

            let detach = Runner().describe(PulseRequest(preset: preset, detach: true))
            t.expect(detach.contains("detach=true"), "detach true rendered")

            let custom = Preset(name: "custom", colorHex: "#FF9F0A", colors: ["#FF9F0A"], durationMs: 2600)
            let single = Runner().describe(PulseRequest(preset: custom, detach: false))
            t.expect(single.contains("colors=1"), "single-colour palette counted")
            t.expect(single.contains("durationMs=2600"), "custom duration rendered")
            t.expect(!single.contains("channels="), "description no longer mentions channels")
        },

        TestCase("showcaseCyclesBrandPalettes") { t in
            t.equal(
                Preset.showcaseNames,
                ["antigravity", "hermes", "claude", "codex", "grok", "gemini"],
                "showcase cycles the six brand auras in order"
            )
            t.equal(Preset.showcaseNames.count, 6, "exactly six brand auras")
            t.expect(!Preset.showcaseNames.contains("error"), "error is not part of the showcase")
            t.expect(!Preset.showcaseNames.contains("approval"), "approval is not part of the showcase")
            t.expect(!Preset.showcaseNames.contains("custom"), "custom is not part of the showcase")
            for name in Preset.showcaseNames {
                guard let preset = Preset.builtin(name) else { t.expect(false, "\(name) missing"); continue }
                t.expect(preset.colors.count >= 4, "\(name) has a multi-stop palette")
                t.expect(preset.colors.contains(preset.colorHex), "\(name) palette carries its primary colour")
                t.expect(preset.durationMs >= Preset.minDurationMs, "\(name) has a drawable duration")
            }

            if case let .showcase(bare)? = try? CLIParser.parse(["showcase"]) {
                t.isNil(bare.agent, "bare showcase cycles everything")
                t.isNil(bare.colors, "no palette override")
            } else {
                t.expect(false, "bare showcase parse failed")
            }
            if case let .showcase(named)? = try? CLIParser.parse(["showcase", "--agent", "HERMES"]) {
                t.equal(named.agent, "hermes", "showcase --agent parsed and lowercased")
            } else {
                t.expect(false, "showcase --agent parse failed")
            }
            if case let .showcase(tinted)? = try? CLIParser.parse(["showcase", "--colors", "#FF0000,#00FF00"]) {
                t.equal(tinted.colors, "#FF0000,#00FF00", "showcase --colors parsed")
            } else {
                t.expect(false, "showcase --colors parse failed")
            }
        },

        // MARK: - v1.2: config compatibility

        TestCase("configV12Compat") { t in
            let legacy = """
            {
              "version": 1,
              "presets": { "claude": { "color": "#D97757", "colors": ["#D97757"], "durationMs": 2200 } }
            }
            """
            guard let legacyData = legacy.data(using: .utf8),
                  let legacyUser = try? JSONDecoder().decode(PulseConfig.self, from: legacyData) else {
                t.expect(false, "a v1.1.0 config no longer decodes")
                return
            }
            t.isNil(legacyUser.display, "legacy config has no display")
            t.isNil(legacyUser.revisit, "legacy config has no revisit")
            t.isNil(legacyUser.awake, "legacy config has no awake")

            let merged = PulseConfig.merge(base: .defaultConfig, user: legacyUser)
            t.equal(merged.resolvedDisplay, .all, "display defaults to all")
            t.expect(merged.resolvedRevisitEnabled, "revisit defaults on")
            t.equal(merged.resolvedRevisitIdleSeconds, RevisitConfig.defaultIdleSeconds, "default idle threshold")
            t.equal(merged.resolvedRevisitMaxWaitSeconds, RevisitConfig.defaultMaxWaitSeconds, "default max wait")
            t.equal(merged.resolvedAwakeTTLSeconds, AwakeConfig.defaultTTLSeconds, "default awake ttl")
            t.equal(merged.resolvedAwakeMinBatteryPercent, AwakeConfig.defaultMinBatteryPercent, "default battery floor")
            t.equal(merged.preset(for: "claude").durationMs, 2200, "the legacy preset still applies")
            t.equal(merged.preset(for: "hermes").colorHex, "#0A84FF", "built-in presets survive the merge")

            let partial = """
            { "version": 2, "presets": {}, "display": "cursor", "revisit": { "enabled": false }, "awake": { "minBatteryPercent": 35 } }
            """
            guard let partialData = partial.data(using: .utf8),
                  let partialUser = try? JSONDecoder().decode(PulseConfig.self, from: partialData) else {
                t.expect(false, "a partial v1.2 config does not decode")
                return
            }
            let partialMerged = PulseConfig.merge(base: .defaultConfig, user: partialUser)
            t.equal(partialMerged.version, 2, "version is raised")
            t.equal(partialMerged.resolvedDisplay, .cursor, "display override honoured")
            t.expect(!partialMerged.resolvedRevisitEnabled, "revisit can be disabled")
            t.equal(partialMerged.resolvedRevisitIdleSeconds, RevisitConfig.defaultIdleSeconds, "idle falls back to the base")
            t.equal(partialMerged.resolvedRevisitMaxWaitSeconds, RevisitConfig.defaultMaxWaitSeconds, "max wait falls back to the base")
            t.equal(partialMerged.resolvedAwakeTTLSeconds, AwakeConfig.defaultTTLSeconds, "ttl falls back to the base")
            t.equal(partialMerged.resolvedAwakeMinBatteryPercent, 35, "battery floor override honoured")

            // A single bad v1.2 value must not discard the user's preset table.
            let lenientJSON = """
            { "version": 1, "display": "secondary", "presets": { "claude": { "color": "#AA0000", "durationMs": 3000 } } }
            """
            guard let lenientData = lenientJSON.data(using: .utf8),
                  let lenientUser = try? JSONDecoder().decode(PulseConfig.self, from: lenientData) else {
                t.expect(false, "a bad display value now fails the whole config")
                return
            }
            t.isNil(lenientUser.display, "an invalid display value is dropped, not fatal")
            let lenientMerged = PulseConfig.merge(base: .defaultConfig, user: lenientUser)
            t.equal(lenientMerged.resolvedDisplay, .all, "display falls back to the default")
            t.equal(lenientMerged.preset(for: "claude").colorHex, "#AA0000", "the user preset survives the bad key")
            t.equal(lenientMerged.preset(for: "claude").durationMs, 3000, "the preset duration survives too")

            let wild = PulseConfig(
                version: 1,
                presets: [:],
                display: .main,
                revisit: RevisitConfig(enabled: true, idleSeconds: -20, maxWaitSeconds: 0),
                awake: AwakeConfig(ttlSeconds: 0, minBatteryPercent: 900)
            )
            t.equal(wild.resolvedRevisitIdleSeconds, 0, "a negative idle threshold is clamped")
            t.equal(wild.resolvedRevisitMaxWaitSeconds, 1, "a zero max wait is clamped")
            t.equal(wild.resolvedAwakeTTLSeconds, 1, "a zero ttl is clamped")
            t.equal(wild.resolvedAwakeMinBatteryPercent, 100, "the battery floor is clamped")
            t.equal(wild.resolvedDisplay, .main, "display is preserved")

            let json = ConfigLoader.defaultConfigJSON()
            for key in ["\"display\"", "\"revisit\"", "\"awake\"", "\"minBatteryPercent\""] {
                t.expect(json.contains(key), "default config documents \(key)")
            }
            guard let defaultData = json.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(PulseConfig.self, from: defaultData) else {
                t.expect(false, "default config no longer decodes")
                return
            }
            t.equal(decoded.resolvedRevisitIdleSeconds, RevisitConfig.defaultIdleSeconds, "default config round-trips revisit")
            t.equal(decoded.resolvedAwakeMinBatteryPercent, AwakeConfig.defaultMinBatteryPercent, "default config round-trips awake")
            t.equal(decoded.display, .all, "default display is written out")
        },

        // MARK: - v1.2: CLI

        TestCase("cliParsingV12Flags") { t in
            guard case let .notify(options)? = try? CLIParser.parse([
                "notify", "--agent", "claude", "--display", "CURSOR", "--revisit", "--revisit-idle", "0",
            ]) else {
                t.expect(false, "v1.2 notify flags did not parse")
                return
            }
            t.equal(options.display, .cursor, "--display parsed and lowercased")
            t.equal(options.revisit, true, "--revisit forces deferral")
            t.equal(options.revisitIdleSeconds, 0, "--revisit-idle accepts zero")

            if case let .notify(immediate)? = try? CLIParser.parse(["notify", "--agent", "error", "--no-revisit"]) {
                t.equal(immediate.revisit, false, "--no-revisit forces an immediate glow")
                t.isNil(immediate.revisitIdleSeconds, "no idle override")
            } else {
                t.expect(false, "--no-revisit did not parse")
            }

            if case let .notify(forced)? = try? CLIParser.parse(["notify", "--agent", "claude", "--revisit", "--revisit-idle", "45"]) {
                t.equal(forced.revisit, true, "--revisit forces deferral")
                t.equal(forced.revisitIdleSeconds, 45, "--revisit-idle value")
                t.isNil(forced.display, "display left to the config")
                t.isNil(forced.colors, "no palette override")
            } else {
                t.expect(false, "--revisit did not parse")
            }

            if case let .notify(held)? = try? CLIParser.parse(["notify", "--agent", "error", "--hold", "--no-revisit"]) {
                t.expect(held.hold, "--hold parsed")
                t.equal(held.revisit, false, "--hold combines with --no-revisit")
            } else {
                t.expect(false, "--hold did not parse")
            }

            let flag = CancelFlag()
            t.expect(!flag.isCancelled && !flag.isApproved, "fresh flag is neither cancelled nor approved")
            flag.requestApprove()
            t.expect(flag.isCancelled && flag.isApproved, "requestApprove marks both cancelled and approved")
            flag.reset()
            t.expect(!flag.isCancelled && !flag.isApproved, "reset clears approval state")

            if case let .notify(bare)? = try? CLIParser.parse(["notify", "--agent", "hermes"]) {
                t.isNil(bare.display, "display unset by default")
                t.isNil(bare.revisit, "revisit unset by default")
                t.isNil(bare.revisitIdleSeconds, "idle unset by default")
            } else {
                t.expect(false, "plain notify did not parse")
            }

            if case let .showcase(show)? = try? CLIParser.parse(["showcase", "--display", "main"]) {
                t.equal(show.display, .main, "showcase --display")
            } else {
                t.expect(false, "showcase --display did not parse")
            }

            t.throwsError({ _ = try CLIParser.parse(["notify", "--display", "both"]) }, "an unknown display is rejected")
            t.throwsError({ _ = try CLIParser.parse(["notify", "--revisit-idle", "-1"]) }, "a negative idle threshold is rejected")
            t.throwsError({ _ = try CLIParser.parse(["notify", "--no-revisit", "--revisit-idle", "30"]) }, "a contradictory idle flag is rejected")
            t.throwsError({ _ = try CLIParser.parse(["notify", "--display"]) }, "a missing display value is rejected")
            t.throwsError({ _ = try CLIParser.parse(["showcase", "--display", "none"]) }, "showcase rejects an unknown display")
        },

        TestCase("cliParsingRevisitCommand") { t in
            t.equal(try? CLIParser.parse(["revisit", "status"]), .revisit(.status), "revisit status")
            t.equal(try? CLIParser.parse(["revisit", "replay"]), .revisit(.replay), "revisit replay")
            t.equal(try? CLIParser.parse(["revisit", "clear"]), .revisit(.clear), "revisit clear")
            t.equal(try? CLIParser.parse(["revisit", "watch"]), .revisit(.watch(idleSeconds: nil, maxWaitSeconds: nil)), "bare watch")

            if case let .revisit(.watch(idle, maxWait))? = try? CLIParser.parse(["revisit", "watch", "--idle", "30", "--max-wait", "600"]) {
                t.equal(idle, 30, "watch --idle")
                t.equal(maxWait, 600, "watch --max-wait")
            } else {
                t.expect(false, "revisit watch flags did not parse")
            }

            t.throwsError({ _ = try CLIParser.parse(["revisit"]) }, "revisit needs a subcommand")
            t.throwsError({ _ = try CLIParser.parse(["revisit", "nope"]) }, "unknown revisit subcommand")
            t.throwsError({ _ = try CLIParser.parse(["revisit", "status", "--wat"]) }, "revisit status takes no flags")
            t.throwsError({ _ = try CLIParser.parse(["revisit", "watch", "--max-wait", "0"]) }, "zero max wait is rejected")
            t.throwsError({ _ = try CLIParser.parse(["revisit", "watch", "--idle", "-2"]) }, "negative idle is rejected")
        },

        TestCase("cliParsingAwakeCommand") { t in
            if case let .awake(start)? = try? CLIParser.parse([
                "awake", "start", "--session", "deploy", "--ttl", "120", "--min-battery", "35",
            ]) {
                t.equal(start.action, .start, "awake start")
                t.equal(start.session, "deploy", "--session")
                t.equal(start.ttlSeconds, 120, "--ttl")
                t.equal(start.minBatteryPercent, 35, "--min-battery")
                t.equal(start.command, [], "no child command")
            } else {
                t.expect(false, "awake start did not parse")
            }

            t.equal(try? CLIParser.parse(["awake"]), .awake(AwakeOptions(action: .status)), "bare awake is status")
            t.equal(try? CLIParser.parse(["awake", "status"]), .awake(AwakeOptions(action: .status)), "awake status")
            t.equal(try? CLIParser.parse(["awake", "stop"]), .awake(AwakeOptions(action: .stop)), "awake stop")
            t.equal(try? CLIParser.parse(["awake", "clear"]), .awake(AwakeOptions(action: .clear)), "awake clear")
            t.equal(try? CLIParser.parse(["awake", "hold"]), .awake(AwakeOptions(action: .hold)), "awake hold")

            if case let .awake(stop)? = try? CLIParser.parse(["awake", "stop", "--session", "ci"]) {
                t.equal(stop.session, "ci", "awake stop --session")
            } else {
                t.expect(false, "awake stop --session did not parse")
            }

            if case let .awake(run)? = try? CLIParser.parse(["awake", "--ttl", "60", "--min-battery", "10", "--", "make", "-j4"]) {
                t.equal(run.action, .run, "awake -- command runs a child")
                t.equal(run.command, ["make", "-j4"], "the command is captured verbatim")
                t.equal(run.ttlSeconds, 60, "flags before -- are honoured")
                t.equal(run.minBatteryPercent, 10, "battery floor before -- is honoured")
            } else {
                t.expect(false, "awake run did not parse")
            }

            t.throwsError({ _ = try CLIParser.parse(["awake", "nope"]) }, "unknown awake subcommand")
            t.throwsError({ _ = try CLIParser.parse(["awake", "--ttl", "0", "--", "true"]) }, "zero ttl is rejected")
            t.throwsError({ _ = try CLIParser.parse(["awake", "--min-battery", "101", "--", "true"]) }, "a floor above 100 is rejected")
            t.throwsError({ _ = try CLIParser.parse(["awake", "--"]) }, "an empty child command is rejected")
            t.throwsError({ _ = try CLIParser.parse(["awake", "--ttl", "60"]) }, "flags without a subcommand or -- are rejected")
            t.throwsError({ _ = try CLIParser.parse(["awake", "status", "--bogus"]) }, "awake status rejects unknown flags")
            t.throwsError({ _ = try CLIParser.parse(["awake", "status", "--"]) }, "awake status is not misread as a run command")

            let usage = CLIParser.usageText
            for fragment in ["--display", "--no-revisit", "--revisit-idle", "agent-lume revisit", "agent-lume awake", "--min-battery"] {
                t.expect(usage.contains(fragment), "usage documents \(fragment)")
            }
        },

        TestCase("cliParsingBootAndSetupNoLogin") { t in
            t.equal(try? CLIParser.parse(["boot"]), .boot(BootOptions()), "bare boot auto-heals everything")

            if case let .boot(dry)? = try? CLIParser.parse(["boot", "--dry-run", "--verbose"]) {
                t.expect(dry.dryRun, "boot --dry-run")
                t.expect(dry.verbose, "boot --verbose")
                t.equal(dry.agents, [], "no agent subset")
                t.isNil(dry.binary, "no binary override")
            } else {
                t.expect(false, "boot --dry-run --verbose did not parse")
            }

            if case let .boot(scoped)? = try? CLIParser.parse(["boot", "claude", "agy", "--binary", "/opt/bin/agent-lume"]) {
                t.equal(scoped.agents, [.claude, .antigravity], "positional agents resolve through aliases")
                t.equal(scoped.binary, "/opt/bin/agent-lume", "boot --binary")
                t.expect(!scoped.dryRun && !scoped.verbose, "flags default off")
            } else {
                t.expect(false, "scoped boot did not parse")
            }

            if case let .boot(deduped)? = try? CLIParser.parse(["boot", "codex", "chatgpt", "codex"]) {
                t.equal(deduped.agents, [.codex], "duplicate agents collapse")
            } else {
                t.expect(false, "deduplicating boot did not parse")
            }

            if case let .boot(short)? = try? CLIParser.parse(["boot", "-v"]) {
                t.expect(short.verbose, "boot -v")
            } else {
                t.expect(false, "boot -v did not parse")
            }

            if case let .setup(noLogin)? = try? CLIParser.parse(["setup", "--no-login", "--yes"]) {
                t.expect(noLogin.noLogin, "setup --no-login")
                t.expect(noLogin.assumeYes, "setup --no-login --yes")
            } else {
                t.expect(false, "setup --no-login did not parse")
            }
            if case let .setup(plain)? = try? CLIParser.parse(["setup", "--yes"]) {
                t.expect(!plain.noLogin, "the login agent is installed by default")
            } else {
                t.expect(false, "plain setup --yes did not parse")
            }

            t.throwsError({ _ = try CLIParser.parse(["boot", "--wat"]) }, "boot rejects unknown flags")
            t.throwsError({ _ = try CLIParser.parse(["boot", "frobnicate"]) }, "boot rejects unknown agents")
            t.throwsError({ _ = try CLIParser.parse(["boot", "--binary"]) }, "boot rejects a missing binary value")
            t.throwsError({ _ = try CLIParser.parse(["setup", "--no-login", "frobnicate"]) }, "setup still rejects unknown agents")

            t.expect(CLIParser.usageText.contains("agent-lume boot"), "usage documents boot")
            t.expect(CLIParser.usageText.contains("--no-login"), "usage documents --no-login")
        },

        // MARK: - v1.5: window display, run, status

        TestCase("cliParsingWindowDisplay") { t in
            if case let .notify(options)? = try? CLIParser.parse(["notify", "--agent", "claude", "--display", "window"]) {
                t.equal(options.display, .window, "notify accepts --display window")
            } else {
                t.expect(false, "notify --display window did not parse")
            }
            if case let .showcase(show)? = try? CLIParser.parse(["showcase", "--display", "WINDOW"]) {
                t.equal(show.display, .window, "showcase accepts --display window")
            } else {
                t.expect(false, "showcase --display window did not parse")
            }
            t.expect(CLIParser.usageText.contains("window"), "usage documents the window target")
        },

        TestCase("cliParsingRunCommand") { t in
            if case let .run(options)? = try? CLIParser.parse([
                "run", "--min-duration", "20", "--awake", "--agent", "CLAUDE",
                "--display", "window", "--", "/bin/echo", "hi", "--not-our-flag",
            ]) {
                t.equal(options.minDurationSeconds, 20, "--min-duration parsed")
                t.expect(options.keepAwake, "--awake parsed")
                t.equal(options.agent, "claude", "--agent lowercased")
                t.equal(options.display, .window, "--display parsed")
                t.equal(options.command, ["/bin/echo", "hi", "--not-our-flag"], "everything after -- is passed through")
            } else {
                t.expect(false, "run did not parse")
            }

            if case let .run(defaults)? = try? CLIParser.parse(["run", "--", "make", "test"]) {
                t.equal(defaults.minDurationSeconds, 0, "min duration defaults to 0")
                t.equal(defaults.keepAwake, false, "awake defaults to off")
                t.equal(defaults.agent, "custom", "agent defaults to the neutral custom preset")
                t.isNil(defaults.display, "display defaults to the config")
                t.equal(defaults.command, ["make", "test"], "command kept verbatim")
            } else {
                t.expect(false, "plain run did not parse")
            }

            // A wrapped command keeps its own flags, even ones we also own.
            if case let .run(inner)? = try? CLIParser.parse(["run", "--", "tool", "--display", "window", "--help"]) {
                t.equal(inner.command, ["tool", "--display", "window", "--help"], "wrapper flags inside the command are not consumed")
                t.isNil(inner.display, "the wrapped --display is not ours")
            } else {
                t.expect(false, "run passthrough did not parse")
            }

            t.throwsError({ _ = try CLIParser.parse(["run"]) }, "run requires a command")
            t.throwsError({ _ = try CLIParser.parse(["run", "--min-duration", "-3", "--", "true"]) }, "a negative min duration is rejected")
            t.throwsError({ _ = try CLIParser.parse(["run", "--min-duration", "abc", "--", "true"]) }, "a non-numeric min duration is rejected")
            t.throwsError({ _ = try CLIParser.parse(["run", "--wat", "--", "true"]) }, "run rejects unknown flags")
            t.throwsError({ _ = try CLIParser.parse(["run", "--min-duration"]) }, "run rejects a missing min duration value")
            t.expect(CLIParser.usageText.contains("agent-lume run"), "usage documents run")
        },

        TestCase("cliParsingStatusCommand") { t in
            t.equal(try? CLIParser.parse(["status"]), .status, "status parses")
            t.equal(try? CLIParser.parse(["doctor"]), .status, "doctor is an alias for status")
            t.throwsError({ _ = try CLIParser.parse(["status", "--verbose"]) }, "status rejects extra arguments")
            t.throwsError({ _ = try CLIParser.parse(["doctor", "extra"]) }, "doctor rejects extra arguments")
            t.expect(CLIParser.usageText.contains("agent-lume status"), "usage documents status")
            t.expect(CLIParser.usageText.contains("doctor"), "usage documents the doctor alias")
        },

        // MARK: - v1.5: long-command runner

        TestCase("longCommandDecisionTable") { t in
            t.equal(
                LongCommand.notifyPreset(exitCode: 0, elapsedSeconds: 10, minDurationSeconds: 0, successPreset: "claude"),
                "claude",
                "success glows the requested preset"
            )
            t.equal(
                LongCommand.notifyPreset(exitCode: 0, elapsedSeconds: 10, minDurationSeconds: 0, successPreset: "cursor"),
                "grok",
                "an aliased success preset is canonicalised"
            )
            t.equal(
                LongCommand.notifyPreset(exitCode: 3, elapsedSeconds: 10, minDurationSeconds: 0, successPreset: "claude"),
                "error",
                "a failure always glows error"
            )
            t.isNil(
                LongCommand.notifyPreset(exitCode: 0, elapsedSeconds: 1, minDurationSeconds: 5, successPreset: "claude"),
                "a command under the floor stays silent"
            )
            t.equal(
                LongCommand.notifyPreset(exitCode: 0, elapsedSeconds: 5, minDurationSeconds: 5, successPreset: "claude"),
                "claude",
                "exactly the floor still glows"
            )
            t.equal(
                LongCommand.notifyPreset(exitCode: 1, elapsedSeconds: 30, minDurationSeconds: -10, successPreset: "claude"),
                "error",
                "a negative floor is clamped to zero"
            )

            t.equal(LongCommand.exitCode(for: 15, reason: .uncaughtSignal), 143, "a signal becomes 128 + sig")
            t.equal(LongCommand.exitCode(for: 0, reason: .exit), 0, "a clean exit is 0")
            t.equal(LongCommand.exitCode(for: 42, reason: .exit), 42, "a normal status is passed through")
            t.equal(LongCommand.commandNotFoundExitCode, 127, "a missing command is 127")

            t.equal(
                LongCommand.notifyArguments(preset: "error", display: .window),
                ["notify", "--agent", "error", "--detach", "--display", "window"],
                "notify arguments carry the display"
            )
            t.equal(
                LongCommand.notifyArguments(preset: "claude", display: nil),
                ["notify", "--agent", "claude", "--detach"],
                "no display flag when the config decides"
            )
        },

        TestCase("longCommandRunnerExecutesAndAnnounces") { t in
            var notified: [[String]] = []
            let assertion = MockAssertion()
            let runner = LongCommandRunner(
                notify: { notified.append($0); return true },
                makeAssertion: { assertion }
            )

            var success = RunOptions()
            success.command = ["/bin/sh", "-c", "exit 0"]
            success.agent = "claude"
            let ok = runner.run(success)
            t.equal(ok.exitCode, 0, "a clean child exits 0")
            t.equal(ok.notifyPreset, "claude", "the success preset is announced")
            t.equal(ok.elapsedSeconds >= 0, true, "elapsed time is measured")
            t.equal(notified, [["notify", "--agent", "claude", "--detach"]], "one detached notify")
            t.equal(assertion.acquires, 0, "--awake is off by default")

            var failure = RunOptions()
            failure.command = ["/bin/sh", "-c", "exit 3"]
            let bad = runner.run(failure)
            t.equal(bad.exitCode, 3, "the child's exact exit code is returned")
            t.equal(bad.notifyPreset, "error", "a failure glows error")
            t.equal(notified.last, ["notify", "--agent", "error", "--detach"], "the error notify is detached")

            // Under the floor: nothing is announced.
            var quick = RunOptions()
            quick.command = ["/bin/sh", "-c", "exit 0"]
            quick.minDurationSeconds = 30
            let before = notified.count
            let skipped = runner.run(quick)
            t.equal(skipped.exitCode, 0, "the exit code is still exact")
            t.isNil(skipped.notifyPreset, "a fast command stays silent")
            t.equal(notified.count, before, "no notify was spawned")

            // A command that does not exist.
            var missing = RunOptions()
            missing.command = ["/nonexistent/agent-lume-test-binary"]
            let notFound = runner.run(missing)
            t.equal(notFound.exitCode, LongCommand.commandNotFoundExitCode, "a missing binary is 127")
            t.isNil(notFound.notifyPreset, "a missing binary never announces")
            t.equal(notified.count, before, "still no notify")

            // --awake takes and releases exactly one assertion around the child.
            var awake = RunOptions()
            awake.command = ["/bin/sh", "-c", "exit 0"]
            awake.keepAwake = true
            _ = runner.run(awake)
            t.equal(assertion.acquires, 1, "one keep-awake assertion acquired")
            t.equal(assertion.releases, 1, "the assertion is released even on the success path")

            // An empty command is a usage error, not a crash.
            let empty = runner.run(RunOptions())
            t.equal(empty.exitCode, 2, "no command is a usage error")
            t.isNil(empty.notifyPreset, "no command never announces")
        },

        // MARK: - v1.5: status

        TestCase("statusReportFormatting") { t in
            var report = StatusReport(version: "1.5.0", binaryPath: "/Users/x/bin/agent-lume")
            t.equal(StatusFormatter.displayText(report), "headless (no displays)", "no profile is headless")

            report.profile = DisplayProfile(
                resolutionPx: CGSize(width: 3024, height: 1964),
                backingScaleFactor: 2,
                cornerRadiusPx: 40,
                notch: NotchGeometry(centerOffsetXPx: 0, widthPx: 200, heightPx: 32, cornerRadiusPx: 8),
                edrHeadroom: 1.6,
                maxFramesPerSecond: 120
            )
            report.lightMode = true
            report.lowPowerMode = true
            report.reduceMotion = false
            let display = StatusFormatter.displayText(report)
            t.expect(display.contains("3024×1964 @2x"), "resolution and scale are printed")
            t.expect(display.contains("notch 200×32 px"), "notch pixels are printed")
            t.expect(display.contains("XDR 1.60"), "EDR headroom is printed")
            t.expect(display.contains("120 Hz"), "refresh rate is printed")
            t.expect(display.contains("Light Mode"), "light mode is printed")
            t.expect(display.contains("Low Power Mode"), "low power is printed")
            t.expect(!display.contains("Reduce Motion"), "reduce motion is absent when off")

            report.profile?.notch = NotchGeometry.none
            report.profile?.edrHeadroom = 1.0
            t.expect(StatusFormatter.displayText(report).contains("no notch"), "a notchless display says so")
            t.expect(StatusFormatter.displayText(report).contains("SDR"), "an SDR display says so")

            t.equal(HookHealth.intact.glyph, "✓", "intact glyph")
            t.equal(HookHealth.drifted.glyph, "!", "drifted glyph")
            t.equal(HookHealth.absent.glyph, "—", "absent glyph")
            t.equal(
                StatusFormatter.hooksText([
                    StatusHooksEntry(agent: .claude, health: .intact),
                    StatusHooksEntry(agent: .gemini, health: .drifted),
                    StatusHooksEntry(agent: .cursor, health: .absent),
                ]),
                "claude ✓  gemini !  cursor —",
                "hooks render as an aligned glyph row"
            )

            report.pendingRevisitCount = 2
            report.revisitWatcherRunning = true
            t.equal(StatusFormatter.revisitText(report), "2 pending · watcher running", "revisit summary")
            report.pendingRevisitCount = 0
            report.revisitWatcherRunning = false
            t.equal(StatusFormatter.revisitText(report), "queue empty · watcher stopped", "empty queue summary")

            report.awakeLeaseCount = 1
            report.power = PowerSnapshot(onBattery: true, batteryPercent: 62)
            t.equal(StatusFormatter.awakeText(report), "1 lease · battery 62%", "awake summary on battery")
            report.awakeLeaseCount = 0
            report.power = PowerSnapshot(onBattery: false, batteryPercent: 80)
            t.equal(StatusFormatter.awakeText(report), "no leases · AC power 80%", "awake summary on AC")

            t.expect(StatusFormatter.modeText(.calm).hasPrefix("calm"), "calm mode hint")
            t.expect(StatusFormatter.modeText(.lively).hasPrefix("lively"), "lively mode hint")

            let home = makeHome()
            defer { cleanup(home) }
            report.loginPlistPath = home.appendingPathComponent("Library/LaunchAgents/com.agent-lume.login.plist").path
            report.otherBinaries = ["/opt/homebrew/bin/agent-lume"]
            report.hooks = [StatusHooksEntry(agent: .claude, health: .intact)]
            report.binaryPath = home.appendingPathComponent("bin/agent-lume").path
            let rendered = StatusFormatter.render(report, homeDir: home)
            t.expect(rendered.hasPrefix("agent-lume 1.5.0"), "rendered header")
            t.expect(rendered.contains("~/bin/agent-lume"), "binary path is shortened")
            t.expect(rendered.contains("another agent-lume at /opt/homebrew/bin/agent-lume"), "dual install notice")
            t.expect(rendered.contains("installed (~/Library/LaunchAgents/com.agent-lume.login.plist)"), "login install path")
            t.expect(rendered.contains("haptics"), "haptics row")

            report.loginPlistPath = nil
            t.expect(StatusFormatter.render(report, homeDir: home).contains("not installed"), "login absent row")
        },

        TestCase("configHapticsDefault") { t in
            let defaultJSON = ConfigLoader.defaultConfigJSON()
            t.expect(!defaultJSON.contains("haptics"), "the default config omits the nil haptics key")
            let decoded = PulseConfig.defaultConfig
            t.expect(decoded.resolvedHapticsEnabled, "haptics default on")

            var optedOut = PulseConfig.defaultConfig
            optedOut.haptics = false
            t.expect(!optedOut.resolvedHapticsEnabled, "an explicit false opts out")

            // Round-trips through JSON without disturbing other settings.
            if let data = try? JSONEncoder().encode(optedOut),
               let back = try? JSONDecoder().decode(PulseConfig.self, from: data) {
                t.equal(back.haptics, false, "haptics survives encode/decode")
            } else {
                t.expect(false, "config with haptics did not round-trip")
            }
        },
    ]
}
