import Foundation
import AgentLumeCore

/// The single source of truth for behaviour tests. XCTest and the swiftc
/// verification runner both iterate `TestSpec.cases`.
public enum TestSpec {
    public static let cases: [TestCase] = [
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

        TestCase("antigravityHookRouting") { t in
            func decide(_ json: String) -> NotificationDecision {
                HookDecision.antigravity(payload: json.data(using: .utf8))
            }
            t.equal(decide("{\"terminationReason\":\"NO_TOOL_CALL\",\"fullyIdle\":true}").presetName, "antigravity", "NO_TOOL_CALL")
            t.equal(decide("{\"terminationReason\":\"ERROR\"}").presetName, "error", "ERROR")
            t.equal(decide("{\"terminationReason\":\"error\"}").presetName, "error", "lowercase error")
            t.expect(decide("{\"terminationReason\":\"USER_CANCELED\"}").isNoOp, "USER_CANCELED is a no-op")
            t.expect(decide("{\"terminationReason\":\"USER_CANCELLED\"}").isNoOp, "USER_CANCELLED spelling")
            t.equal(decide("{\"fullyIdle\":true}").presetName, "antigravity", "missing reason treated as completion")
            t.equal(decide("{\"terminationReason\":\"WEIRD_NEW_REASON\"}").presetName, "antigravity", "unknown reason")
            t.expect(decide("not json at all").isNoOp, "malformed stdin is a no-op")
            t.expect(HookDecision.antigravity(payload: nil).isNoOp, "nil payload is a no-op")
            t.expect(HookDecision.antigravity(payload: Data()).isNoOp, "empty payload is a no-op")
            t.expect(decide("[1,2,3]").isNoOp, "non-object JSON is a no-op")
            t.expect(decide("{\"terminationReason\":\"ERROR\"}").reason.contains("ERROR"), "reason string captured")
        },

        TestCase("hermesHookRouting") { t in
            func decide(_ json: String) -> NotificationDecision {
                HookDecision.hermes(payload: json.data(using: .utf8))
            }
            t.equal(decide("{\"hook_event_name\":\"on_session_end\",\"extra\":{\"completed\":true,\"failed\":false,\"interrupted\":false}}").presetName, "hermes", "completed")
            t.equal(decide("{\"extra\":{\"failed\":true}}").presetName, "error", "failed")
            t.expect(decide("{\"extra\":{\"interrupted\":true}}").isNoOp, "interrupted no-op")
            t.expect(decide("{\"extra\":{\"failed\":true,\"interrupted\":true}}").isNoOp, "interrupted wins over failed")
            t.equal(decide("{\"failed\":\"true\"}").presetName, "error", "stringly bool")
            t.equal(decide("{\"failed\":1}").presetName, "error", "numeric bool")
            t.equal(decide("{\"hook_event_name\":\"on_session_end\"}").presetName, "hermes", "bare session end")
            t.expect(decide("").isNoOp, "empty is a no-op")
            t.expect(decide("{oops").isNoOp, "malformed is a no-op")
        },

        TestCase("hookSpawnArguments") { t in
            let notify = NotificationDecision.notify("error", "failed")
            t.equal(HookDecision.notifyArguments(for: notify), ["notify", "--agent", "error", "--detach"], "notify argv")
            t.equal(HookDecision.notifyArguments(for: notify, detach: false), ["notify", "--agent", "error"], "inline argv")
            t.isNil(HookDecision.notifyArguments(for: .noOp("cancel")), "no-op spawns nothing")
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
            for style in ["notch", "horizon", "deck", "orb", "glass"] {
                t.expect(!usage.contains(style), "usage is free of the '\(style)' style")
            }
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
    ]
}
