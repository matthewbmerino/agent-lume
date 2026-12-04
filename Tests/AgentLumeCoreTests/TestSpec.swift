import Foundation
import Darwin
import SQLite3
import AppKit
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

        TestCase("antigravityPreToolUseRouting") { t in
            func payload(_ object: [String: Any]) -> Data {
                (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            }
            func decide(_ object: [String: Any]) -> NotificationDecision {
                HookDecision.antigravity(payload: payload(object))
            }

            for tool in ["ask_question", "notify_user", "request_user_input", "ask_user", "Ask_Question"] {
                let decision = decide(["hookEventName": "PreToolUse", "toolCall": ["name": tool]])
                t.equal(decision.presetName, "approval", "\(tool) asks the user")
                t.expect(decision.reason.contains(tool), "\(tool) is named in the reason")
            }
            t.equal(
                decide(["hook_event_name": "pre_tool_use", "tool_call": ["name": "ask_question"]]).presetName,
                "approval",
                "snake_case event and tool call keys"
            )
            t.equal(
                decide(["hookEventName": "PreToolUse", "toolName": "notify_user"]).presetName,
                "approval",
                "flat toolName fallback"
            )
            t.equal(
                decide(["hookEventName": "PreToolUse", "tool_name": "request_user_input"]).presetName,
                "approval",
                "flat tool_name fallback"
            )
            t.expect(
                decide(["hookEventName": "PreToolUse", "toolCall": ["name": "bash"]]).isNoOp,
                "an ordinary tool is ignored"
            )
            t.expect(
                decide(["hookEventName": "PreToolUse", "toolCall": ["name": "  "]]).isNoOp,
                "a blank tool name is ignored"
            )
            t.expect(
                decide(["hookEventName": "PreToolUse"]).isNoOp,
                "PreToolUse without a tool is ignored"
            )

            // Stop routing is untouched by the new branch.
            t.equal(decide(["terminationReason": "NO_TOOLL_CALL"]).presetName, "antigravity", "Stop still completes")
            t.equal(decide(["hookEventName": "Stop", "terminationReason": "ERROR"]).presetName, "error", "Stop still errors")

            // stdout contract: PreToolUse needs an explicit decision, everything else `{}`.
            t.equal(
                HookDecision.antigravityResponseJSON(payload: payload(["hookEventName": "PreToolUse", "toolCall": ["name": "bash"]])),
                #"{"decision":"allow"}"#,
                "PreToolUse answers allow even when it glows nothing"
            )
            t.equal(
                HookDecision.antigravityResponseJSON(payload: payload(["hook_event_name": "pre_tool_use"])),
                #"{"decision":"allow"}"#,
                "snake_case PreToolUse answers allow"
            )
            t.equal(
                HookDecision.antigravityResponseJSON(payload: payload(["hookEventName": "Stop"])),
                "{}",
                "Stop keeps the historical empty object"
            )
            t.equal(HookDecision.antigravityResponseJSON(payload: nil), "{}", "nil payload answers {}")
            t.equal(HookDecision.antigravityResponseJSON(payload: Data("not json".utf8)), "{}", "malformed payload answers {}")

            // A mid-flow question must break through calm mode even inside a delegated,
            // not-fully-idle Antigravity subagent.
            let delegated = [
                "ANTIGRAVITY_AGENT": "1",
                "ANTIGRAVITY_SOURCE_METADATA": #"{"conversationId":"child-2","rootConversationId":"root-1"}"#,
            ]
            let approvalPayload = payload([
                "hookEventName": "PreToolUse",
                "toolCall": ["name": "ask_question"],
                "fullyIdle": false,
            ])
            t.isNil(
                DelegationFilter.suppressionReason(
                    mode: .calm,
                    preset: "approval",
                    sourceAgent: "antigravity",
                    environment: delegated,
                    payload: approvalPayload
                ),
                "PreToolUse ask_question breaks through calm mode inside a subagent"
            )
            t.isNotNil(
                DelegationFilter.suppressionReason(
                    mode: .calm,
                    preset: "antigravity",
                    sourceAgent: "antigravity",
                    environment: delegated,
                    payload: approvalPayload
                ),
                "the same subagent's completion is still muted"
            )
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

        TestCase("hermesHumanInputRouting") { t in
            func decide(_ json: String) -> NotificationDecision {
                HookDecision.hermes(payload: json.data(using: .utf8))
            }

            for event in ["on_human_input_request", "pre_approval_request", "on_session_prompt", "ON_HUMAN_INPUT_REQUEST"] {
                let decision = decide("{\"hook_event_name\":\"\(event)\"}")
                t.equal(decision.presetName, "approval", "\(event) needs a human")
                t.expect(decision.reason.contains(event), "\(event) is named in the reason")
            }
            t.equal(
                decide("{\"event\":\"on_human_input_request\"}").presetName,
                "approval",
                "the short event key works too"
            )
            t.equal(
                decide("{\"extra\":{\"event\":\"on_human_input_request\"}}").presetName,
                "approval",
                "an event nested in extra works too"
            )
            // The approval branch wins over a stale completion flag.
            t.equal(
                decide("{\"hook_event_name\":\"on_human_input_request\",\"extra\":{\"completed\":true}}").presetName,
                "approval",
                "human input outranks a completion flag"
            )
            t.equal(
                decide("{\"hook_event_name\":\"on_session_end\",\"extra\":{\"completed\":true}}").presetName,
                "hermes",
                "session end still completes normally"
            )

            let delegated = ["ANTIGRAVITY_AGENT": "1"]
            t.isNil(
                DelegationFilter.suppressionReason(
                    mode: .calm,
                    preset: "approval",
                    sourceAgent: "hermes",
                    environment: delegated
                ),
                "Hermes approval breaks through calm mode"
            )
            t.isNotNil(
                DelegationFilter.suppressionReason(
                    mode: .calm,
                    preset: "hermes",
                    sourceAgent: "hermes",
                    environment: delegated
                ),
                "Hermes completion stays muted in calm mode"
            )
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

        // MARK: - setup: detection

        TestCase("setupAgentDetection") { t in
            let home = makeHome()
            defer { cleanup(home) }
            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume", dryRun: true)

            t.equal(manager.detectedAgents(), [], "empty home detects nothing")
            t.equal(manager.hermesHomes().count, 0, "no Hermes homes without ~/.hermes")

            makeDirectory(".claude", in: home)
            makeDirectory(".gemini/config", in: home)
            makeDirectory(".codex", in: home)
            writeHome(".hermes/config.yaml", "model: hermes\n", in: home)
            writeHome(".hermes/profiles/alpha/config.yaml", "model: alpha\n", in: home)
            writeHome(".hermes/profiles/beta/config.yaml", "model: beta\n", in: home)
            makeDirectory(".hermes/profiles/scratch", in: home)
            writeHome(".hermes/profiles/.hidden/config.yaml", "model: hidden\n", in: home)

            t.equal(manager.detectedAgents(), [.claude, .antigravity, .codex, .hermes], "all four agents detected")
            t.equal(manager.hermesHomes().map { $0.label }, ["default", "alpha", "beta"], "profiles with config.yaml only")

            t.equal(SetupAgent.resolve("agy"), .antigravity, "agy alias")
            t.equal(SetupAgent.resolve(" AGY "), .antigravity, "alias trimmed and lowercased")
            t.equal(SetupAgent.resolve("chatgpt"), .codex, "chatgpt alias")
            t.equal(SetupAgent.resolve("openai"), .codex, "openai alias")
            t.equal(SetupAgent.resolve("claude-code"), .claude, "claude-code alias")
            t.equal(SetupAgent.resolve("anthropic"), .claude, "anthropic alias")
            t.equal(SetupAgent.resolve("Hermes"), .hermes, "canonical name resolves")
            t.isNil(SetupAgent.resolve("frobnicate"), "unknown agent is nil")
            t.equal(SetupAgent.allCases.count, 4, "four supported agents")
            t.equal(SetupAgent.names, "claude, antigravity, codex, hermes", "names list")
        },

        TestCase("setupBinaryPathResolution") { t in
            let home = makeHome()
            defer { cleanup(home) }

            t.expect(
                SetupManager.resolveBinaryPath(override: "/opt/bin/agent-lume", homeDir: home, executablePath: "/usr/x").hasSuffix("/opt/bin/agent-lume"),
                "override wins"
            )
            t.expect(
                SetupManager.resolveBinaryPath(homeDir: home, executablePath: "/usr/local/bin/agent-lume").hasSuffix("/usr/local/bin/agent-lume"),
                "running executable is used"
            )
            t.equal(
                SetupManager.resolveBinaryPath(homeDir: home).hasSuffix("/.local/bin/agent-lume"),
                true,
                "falls back to ~/.local/bin"
            )
            t.equal(SetupFormat.shorten(home.appendingPathComponent(".claude/settings.json").path, homeDir: home), "~/.claude/settings.json", "home shortened")
            t.equal(SetupFormat.shorten("/var/log/other", homeDir: home), "/var/log/other", "outside home untouched")
        },

        TestCase("setupCommandOwnershipPredicate") { t in
            // The program, never the arguments, decides ownership.
            for command in [
                "/opt/agent-lume hook-hermes",
                "~/.local/bin/agent-lume hook-agy",
                "'/opt/My Tools/agent-lume' notify --agent approval --detach",
                "exec \"/opt/agent-lume\" notify --agent claude --detach",
                "/usr/bin/env AGENT_LUME_DEBUG=1 /opt/agent-lume hook-hermes",
                "/usr/bin/env -u FOO /opt/agent-lume hook-hermes",
                "AGENT_LUME_DEBUG=1 '/opt/agent-lume' hook-hermes",
                "/opt/agent-lume hook-hermes # hand-edited comment",
            ] {
                t.expect(SetupCommand.isOurCommandString(command), "owned: \(command)")
            }

            for command in [
                "echo \"check agent-lume status\"",
                "echo agent-lume",
                "/usr/bin/env -u agent-lume /usr/bin/true",
                "/usr/local/bin/my-agent-lume notify --agent claude",
                "agent-lume-helper hook-hermes",
                "python3 /opt/agent-lume hook-hermes",
                "/bin/sh -c '/opt/agent-lume hook-hermes'",
                "'/opt/agent-lume hook-hermes",
                "",
            ] {
                t.expect(!SetupCommand.isOurCommandString(command), "not owned: \(command)")
            }

            // The sub-command predicate is exact too.
            t.expect(SetupCommand.isOurCommandString("/opt/agent-lume hook-hermes", running: ["hook-hermes"]), "hook-hermes matches")
            t.expect(SetupCommand.isOurCommandString("exec \"/opt/agent-lume\" hook-hermes --quiet", running: ["hook-hermes"]), "leading exec is peeled")
            t.expect(!SetupCommand.isOurCommandString("/opt/agent-lume notify --agent approval --detach", running: ["hook-hermes"]), "notify is not the hook")
            t.expect(!SetupCommand.isOurCommandString("/opt/agent-lume hook-agy", running: ["hook-hermes"]), "hook-agy is a different hook")
            t.expect(!SetupCommand.isOurCommandString("echo \"/opt/agent-lume hook-hermes\"", running: ["hook-hermes"]), "a wrapper is never ours")
        },

        // MARK: - setup: Claude Code

        TestCase("setupClaudeMerge") { t in
            let home = makeHome()
            defer { cleanup(home) }
            let original = """
            {
              "model": "opus",
              "permissions": { "allow": ["Bash"] },
              "hooks": {
                "Stop": [
                  { "hooks": [ { "type": "command", "command": "echo done", "timeout": 3 } ] }
                ]
              }
            }
            """
            writeHome(".claude/settings.json", original, in: home)
            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume")

            let outcome = manager.install(agent: .claude)
            t.expect(outcome.detected, "claude detected")
            t.equal(outcome.changes.count, 1, "one config file")
            t.equal(outcome.changes.first?.status, .updated, "settings.json updated")
            t.expect(existsHome(".claude/settings.json.bak-agent-lume", in: home), "backup written")
            t.equal(readHome(".claude/settings.json.bak-agent-lume", in: home), original, "backup is the untouched original")

            guard let text = readHome(".claude/settings.json", in: home), let root = jsonObject(text) else {
                t.expect(false, "settings.json unreadable")
                return
            }
            t.equal(root["model"] as? String, "opus", "model preserved")
            t.equal((root["permissions"] as? [String: Any])?["allow"] as? [String], ["Bash"], "permissions preserved")

            let hooks = root["hooks"] as? [String: Any]
            let stop = commands(hooks?["Stop"])
            t.expect(stop.contains("echo done"), "existing Stop hook kept")
            t.expect(stop.contains("/opt/agent-lume notify --agent claude --detach"), "claude Stop hook added")

            let notification = hooks?["Notification"] as? [Any]
            t.equal(notification?.count, 1, "one Notification group")
            let group = notification?.first as? [String: Any]
            t.equal(group?["matcher"] as? String, "permission_prompt|elicitation_dialog", "notification matcher")
            t.equal(commands(group?["hooks"]), ["/opt/agent-lume notify --agent approval --detach"], "approval hook")

            let preToolUse = hooks?["PreToolUse"] as? [Any]
            t.equal(preToolUse?.count, 1, "one PreToolUse group")
            let question = preToolUse?.first as? [String: Any]
            t.equal(question?["matcher"] as? String, "AskUserQuestion", "AskUserQuestion matcher")
            t.equal(commands(question?["hooks"]), ["/opt/agent-lume notify --agent approval --detach"], "mid-flow question approval hook")

            t.equal(manager.install(agent: .claude).changes.first?.status, .unchanged, "re-run is idempotent")

            let moved = SetupManager(homeDir: home, binaryPath: "/usr/local/bin/agent-lume")
            t.equal(moved.install(agent: .claude).changes.first?.status, .updated, "path change rewrites")
            guard let updatedText = readHome(".claude/settings.json", in: home), let updated = jsonObject(updatedText) else {
                t.expect(false, "updated settings.json unreadable")
                return
            }
            let all = commands(updated)
            t.expect(!all.contains { $0.contains("/opt/agent-lume") }, "stale path gone")
            t.equal(all.filter { $0.contains("agent-lume") }.count, 3, "still exactly three hooks")
            t.expect(all.contains("/usr/local/bin/agent-lume notify --agent claude --detach"), "Stop path refreshed")
            t.expect(all.contains("/usr/local/bin/agent-lume notify --agent approval --detach"), "Notification path refreshed")
            t.equal(
                commands((updated["hooks"] as? [String: Any])?["PreToolUse"]),
                ["/usr/local/bin/agent-lume notify --agent approval --detach"],
                "PreToolUse path refreshed"
            )

            t.equal(moved.remove(agent: .claude).changes.first?.status, .updated, "remove rewrites")
            guard let strippedText = readHome(".claude/settings.json", in: home), let stripped = jsonObject(strippedText) else {
                t.expect(false, "stripped settings.json unreadable")
                return
            }
            t.equal(commands(stripped).filter { $0.contains("agent-lume") }.count, 0, "all agent-lume hooks stripped")
            t.expect(commands(stripped).contains("echo done"), "user hook survives")
            t.equal(stripped["model"] as? String, "opus", "settings survive removal")
            t.expect((stripped["hooks"] as? [String: Any])?["Notification"] == nil, "empty Notification array dropped")
            t.expect((stripped["hooks"] as? [String: Any])?["PreToolUse"] == nil, "empty PreToolUse array dropped")
            t.equal(moved.remove(agent: .claude).changes.first?.status, .unchanged, "second remove is a no-op")

            let fresh = ClaudeSettingsEditor.apply(text: nil, binaryPath: "/opt/agent-lume")
            t.expect(fresh.changed, "fresh settings.json created")
            t.expect(fresh.text.contains("\"hooks\""), "fresh file has hooks")
            t.expect(!ClaudeSettingsEditor.apply(text: fresh.text, binaryPath: "/opt/agent-lume").changed, "fresh file is a fixed point")
            t.expect(!ClaudeSettingsEditor.remove(text: nil).changed, "removing from nothing is a no-op")
        },

        TestCase("setupClaudeKeepsForeignShapes") { t in
            let broken = ClaudeSettingsEditor.apply(text: "{ nope", binaryPath: "/opt/agent-lume")
            t.expect(!broken.changed, "invalid JSON untouched")
            t.isNotNil(broken.skipReason, "invalid JSON explains the skip")

            let scalarHooks = ClaudeSettingsEditor.apply(text: #"{"hooks": "nope"}"#, binaryPath: "/opt/agent-lume")
            t.expect(!scalarHooks.changed, "scalar hooks untouched")
            t.isNotNil(scalarHooks.skipReason, "scalar hooks explains the skip")

            let foreign = """
            {
              "hooks": {
                "Notification": [
                  { "matcher": "something_else", "hooks": [ { "type": "command", "command": "echo keep", "timeout": 2 } ] }
                ]
              }
            }
            """
            let merged = ClaudeSettingsEditor.apply(text: foreign, binaryPath: "/opt/agent-lume")
            t.expect(merged.changed, "matcher group added")
            guard let root = jsonObject(merged.text) else { t.expect(false, "merged hooks unreadable"); return }
            let notification = (root["hooks"] as? [String: Any])?["Notification"] as? [Any]
            t.equal(notification?.count, 2, "foreign Notification group preserved")
            t.equal(notification?.first.flatMap { ($0 as? [String: Any])?["matcher"] as? String }, "something_else", "foreign matcher intact")
            t.equal(commands(notification?.first), ["echo keep"], "foreign command intact")
        },

        TestCase("claudePreToolUseCoexistence") { t in
            let bin = "/opt/agent-lume"
            // A user (or another tool) already owns both PreToolUse shapes we care about:
            // a Bash guard that blocks on failure, and its own AskUserQuestion notifier.
            let foreign = """
            {
              "hooks": {
                "PreToolUse": [
                  {
                    "matcher": "Bash",
                    "onFailure": "block",
                    "hooks": [
                      { "type": "command", "command": "agent-enclave guard", "timeout": 4 }
                    ]
                  },
                  {
                    "matcher": "AskUserQuestion",
                    "hooks": [
                      { "type": "command", "command": "/usr/local/bin/other-notifier ask", "timeout": 4 }
                    ]
                  }
                ]
              }
            }
            """
            let applied = ClaudeSettingsEditor.apply(text: foreign, binaryPath: bin)
            t.expect(applied.changed, "our PreToolUse group is added")
            guard let root = jsonObject(applied.text) else { t.expect(false, "merged settings unreadable"); return }
            let groups = (root["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
            t.equal(groups.count, 3, "foreign groups are never grafted onto")
            t.equal(groups.first?["matcher"] as? String, "Bash", "foreign Bash matcher intact")
            t.equal(groups.first?["onFailure"] as? String, "block", "foreign onFailure intact")
            t.equal(commands(groups.first?["hooks"]), ["agent-enclave guard"], "foreign Bash command intact")
            t.equal(groups[1]["matcher"] as? String, "AskUserQuestion", "foreign question matcher intact")
            t.equal(commands(groups[1]["hooks"]), ["/usr/local/bin/other-notifier ask"], "foreign question command intact")
            t.equal(groups.last?["matcher"] as? String, "AskUserQuestion", "our sibling group carries the matcher")
            t.equal(commands(groups.last?["hooks"]), ["\(bin) notify --agent approval --detach"], "our approval hook is alone")

            t.expect(!ClaudeSettingsEditor.apply(text: applied.text, binaryPath: bin).changed, "the merged shape is a fixed point")

            // A lookalike program is not ours, so it must never be rewritten or removed.
            let lookalike = #"{"hooks":{"PreToolUse":[{"matcher":"AskUserQuestion","hooks":[{"type":"command","command":"/usr/local/bin/my-agent-lume notify","timeout":4}]}]}}"#
            let untouched = ClaudeSettingsEditor.apply(text: lookalike, binaryPath: bin)
            t.expect(untouched.changed, "our group is still added next to the lookalike")
            guard let lookalikeRoot = jsonObject(untouched.text) else { t.expect(false, "lookalike settings unreadable"); return }
            let lookalikeGroups = (lookalikeRoot["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
            t.equal(lookalikeGroups.count, 2, "the lookalike keeps its own group")
            t.equal(commands(lookalikeGroups.first?["hooks"]), ["/usr/local/bin/my-agent-lume notify"], "lookalike command intact")
            let lookalikeRemoved = ClaudeSettingsEditor.remove(text: untouched.text)
            t.expect(lookalikeRemoved.changed, "remove drops only ours")
            guard let finalRoot = jsonObject(lookalikeRemoved.text) else { t.expect(false, "stripped lookalike unreadable"); return }
            let survivors = (finalRoot["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
            t.equal(survivors.count, 1, "the lookalike group survives removal")
            t.equal(commands(survivors.first?["hooks"]), ["/usr/local/bin/my-agent-lume notify"], "lookalike untouched to the byte")

            let removed = ClaudeSettingsEditor.remove(text: applied.text)
            t.expect(removed.changed, "remove rewrites the merged file")
            guard let stripped = jsonObject(removed.text) else { t.expect(false, "stripped settings unreadable"); return }
            let remaining = (stripped["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
            t.equal(remaining.count, 2, "both foreign groups survive removal")
            t.equal(remaining.first?["onFailure"] as? String, "block", "onFailure survives removal")
            t.equal(commands(remaining.compactMap { $0["hooks"] }).sorted(), ["/usr/local/bin/other-notifier ask", "agent-enclave guard"], "foreign commands survive removal")
        },

        // MARK: - setup: Antigravity

        TestCase("setupAntigravityHooks") { t in
            let existing = """
            {
              "other-tool": { "Stop": [ { "type": "command", "command": "echo hi", "timeout": 1 } ] },
              "settings": { "enabled": true }
            }
            """
            let applied = AntigravityHooksEditor.apply(text: existing, binaryPath: "/opt/agent-lume")
            t.expect(applied.changed, "agent-lume key added")
            guard let root = jsonObject(applied.text) else { t.expect(false, "hooks.json unreadable"); return }
            t.expect(root["other-tool"] != nil, "other hook keys untouched")
            t.equal((root["settings"] as? [String: Any])?["enabled"] as? Bool, true, "settings untouched")
            let entry = ((root["agent-lume"] as? [String: Any])?["Stop"] as? [[String: Any]])?.first
            t.equal(entry?["type"] as? String, "command", "entry type")
            t.equal(entry?["command"] as? String, "/opt/agent-lume hook-agy", "entry command")
            t.equal(entry?["timeout"] as? Int, 5, "entry timeout")

            t.equal(
                ((root["agent-lume"] as? [String: Any])?["Stop"] as? [Any])?.count,
                1,
                "exactly one Stop entry"
            )
            let preToolGroups = (root["agent-lume"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]
            t.equal(preToolGroups?.count, 1, "exactly one PreToolUse group")
            t.equal(preToolGroups?.first?["matcher"] as? String, "ask_question|notify_user|request_user_input", "user-prompt matcher")
            let preToolEntry = (preToolGroups?.first?["hooks"] as? [[String: Any]])?.first
            t.equal(preToolEntry?["type"] as? String, "command", "PreToolUse entry type")
            t.equal(preToolEntry?["command"] as? String, "/opt/agent-lume hook-agy", "PreToolUse command")
            t.equal(preToolEntry?["timeout"] as? Int, 5, "PreToolUse timeout")

            // Upgrading a v1.3 Stop-only install grows the PreToolUse group in place.
            let stopOnly = #"{"agent-lume":{"Stop":[{"type":"command","command":"~/.local/bin/agent-lume hook-agy","timeout":5}]}}"#
            let upgraded = AntigravityHooksEditor.apply(text: stopOnly, binaryPath: "/opt/agent-lume")
            t.expect(upgraded.changed, "a Stop-only install is upgraded")
            guard let upgradeRoot = jsonObject(upgraded.text) else { t.expect(false, "upgraded hooks.json unreadable"); return }
            t.expect((upgradeRoot["agent-lume"] as? [String: Any])?["PreToolUse"] != nil, "PreToolUse added on upgrade")
            t.equal(((upgradeRoot["agent-lume"] as? [String: Any])?["Stop"] as? [Any])?.count, 1, "the Stop entry is not duplicated")
            t.expect(!upgraded.text.contains("~/.local/bin"), "the stale path is rewritten")
            t.expect(!AntigravityHooksEditor.apply(text: upgraded.text, binaryPath: "/opt/agent-lume").changed, "the upgrade is a fixed point")

            t.expect(!AntigravityHooksEditor.apply(text: applied.text, binaryPath: "/opt/agent-lume").changed, "idempotent")

            let moved = AntigravityHooksEditor.apply(text: applied.text, binaryPath: "/usr/local/bin/agent-lume")
            t.expect(moved.changed, "path updated")
            t.expect(moved.text.contains("/usr/local/bin/agent-lume hook-agy"), "new path written")
            t.expect(!moved.text.contains("/opt/agent-lume"), "old path gone")

            let removed = AntigravityHooksEditor.remove(text: moved.text)
            t.expect(removed.changed, "agent-lume key removed")
            guard let stripped = jsonObject(removed.text) else { t.expect(false, "stripped hooks.json unreadable"); return }
            t.expect(stripped["agent-lume"] == nil, "agent-lume gone")
            t.expect(stripped["other-tool"] != nil, "other tool kept")
            t.expect(!AntigravityHooksEditor.remove(text: removed.text).changed, "second remove is a no-op")

            let created = AntigravityHooksEditor.apply(text: nil, binaryPath: "/opt/agent-lume")
            t.expect(created.changed, "fresh file created")
            t.expect(created.text.contains("\"agent-lume\""), "fresh file names the key")

            let broken = AntigravityHooksEditor.apply(text: "{ nope", binaryPath: "/opt/agent-lume")
            t.expect(!broken.changed, "invalid JSON untouched")
            t.isNotNil(broken.skipReason, "invalid JSON explains the skip")
        },

        // MARK: - setup: Codex

        TestCase("setupCodexTOML") { t in
            let original = """
            # my config
            model = "gpt-5"
            approval_policy = "never"

            [model]
            effort = "high"
            """
            let applied = CodexConfigEditor.apply(text: original, binaryPath: "/opt/agent-lume")
            t.expect(applied.changed, "notify inserted")
            t.expect(applied.text.contains("notify = ["), "notify array")
            t.expect(applied.text.contains("--agent codex"), "codex notify command")
            t.expect(applied.text.contains("# my config"), "comment preserved")
            t.expect(applied.text.contains("approval_policy = \"never\""), "other keys preserved")

            if let notify = applied.text.range(of: "notify ="), let table = applied.text.range(of: "[model]") {
                t.expect(notify.lowerBound < table.lowerBound, "notify precedes the first table header")
            } else {
                t.expect(false, "notify or table marker missing")
            }
            t.equal(applied.text.components(separatedBy: "\n").filter { $0.hasPrefix("notify =") }.count, 1, "single notify line")

            t.expect(!CodexConfigEditor.apply(text: applied.text, binaryPath: "/opt/agent-lume").changed, "idempotent")

            let moved = CodexConfigEditor.apply(text: applied.text, binaryPath: "/usr/local/bin/agent-lume")
            t.expect(moved.changed, "path update rewrites")
            t.expect(moved.text.contains("/usr/local/bin/agent-lume"), "new path present")
            t.expect(!moved.text.contains("/opt/agent-lume"), "old path gone")
            t.equal(moved.text.components(separatedBy: "\n").filter { $0.hasPrefix("notify =") }.count, 1, "still one notify line")

            let removal = CodexConfigEditor.remove(text: moved.text)
            t.expect(removal.changed, "notify removed")
            t.expect(!removal.text.contains("notify"), "no notify left")
            t.expect(removal.text.contains("[model]"), "table preserved")
            t.expect(!CodexConfigEditor.remove(text: removal.text).changed, "second remove is a no-op")

            let fresh = CodexConfigEditor.apply(text: nil, binaryPath: "/opt/agent-lume")
            t.expect(fresh.changed, "missing file created")
            t.equal(fresh.text.components(separatedBy: "\n").filter { !$0.isEmpty }.count, 1, "created file is just notify")
        },

        TestCase("setupCodexKeepsForeignNotify") { t in
            let unrelated = "notify = [\"say\", \"done\"]\n\n[model]\nx = 1\n"
            let skipped = CodexConfigEditor.apply(text: unrelated, binaryPath: "/opt/agent-lume")
            t.expect(!skipped.changed, "unrelated notify not clobbered")
            t.expect(skipped.skipReason?.contains("notify") == true, "skip reason names the existing notify")
            t.expect(!CodexConfigEditor.remove(text: unrelated).changed, "remove leaves foreign notify alone")

            let multiline = """
            notify = [
              "/bin/sh",
              "-c",
              "exec \\"/old/agent-lume\\" notify --agent codex --detach",
            ]

            [model]
            x = 1
            """
            let collapsed = CodexConfigEditor.apply(text: multiline, binaryPath: "/opt/agent-lume")
            t.expect(collapsed.changed, "multiline notify rewritten")
            t.equal(collapsed.text.components(separatedBy: "\n").filter { $0.hasPrefix("notify =") }.count, 1, "collapsed to one line")
            t.expect(collapsed.text.contains("[model]"), "table kept")
            t.expect(collapsed.text.contains("exec \\\"/opt/agent-lume\\\""), "quoted executable inside the shell script")

            let noTable = CodexConfigEditor.apply(text: "model = \"gpt-5\"\n", binaryPath: "/opt/agent-lume")
            t.expect(noTable.changed, "notify appended without tables")
            t.expect(noTable.text.contains("notify = ["), "notify present")

            let spaced = CodexConfigEditor.canonicalLine(binaryPath: "/opt/My Tools/agent-lume")
            t.expect(spaced.contains("exec \\\"/opt/My Tools/agent-lume\\\""), "paths with spaces stay quoted")
        },

        // MARK: - setup: Hermes

        TestCase("setupHermesConfigEditor") { t in
            let bin = "/opt/agent-lume"

            let empty = HermesConfigEditor.apply(text: nil, binaryPath: bin)
            t.expect(empty.changed, "hooks block created")
            t.expect(empty.text.contains("hooks:"), "hooks key written")
            t.expect(empty.text.contains("  on_session_end:"), "session-end event written")
            t.expect(empty.text.contains("  on_human_input_request:"), "human-input event written")
            t.equal(empty.text.components(separatedBy: "\n").filter { $0.contains("command: \"/opt/agent-lume hook-hermes\"") }.count, 2, "both events carry the command")
            t.equal(empty.text.components(separatedBy: "\n").filter { $0 == "      timeout: 5" }.count, 2, "both events carry a timeout")
            t.expect(!HermesConfigEditor.apply(text: empty.text, binaryPath: bin).changed, "idempotent")

            let withOther = """
            model: hermes

            hooks:
              on_subagent_stop:
                - command: "echo hi"
            """
            let merged = HermesConfigEditor.apply(text: withOther, binaryPath: bin)
            t.expect(merged.changed, "added to an existing hooks block")
            t.equal(merged.text.components(separatedBy: "\n").filter { $0 == "hooks:" }.count, 1, "never a second top-level hooks key")
            t.expect(merged.text.contains("on_subagent_stop"), "other event preserved")
            t.expect(merged.text.contains("echo hi"), "other command preserved")
            t.expect(merged.text.contains("on_human_input_request"), "human-input event added")
            t.equal(merged.text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count, 2, "both of our hooks added")
            t.expect(!HermesConfigEditor.apply(text: merged.text, binaryPath: bin).changed, "merged form is a fixed point")

            let withSessionEnd = """
            hooks:
              on_session_end:
                - command: "echo first"
                  timeout: 3
              other:
                - command: "echo other"
            """
            let appended = HermesConfigEditor.apply(text: withSessionEnd, binaryPath: bin)
            t.expect(appended.changed, "item appended to the existing list")
            t.expect(appended.text.contains("echo first"), "existing session-end item kept")
            t.expect(appended.text.contains("echo other"), "sibling event kept")
            t.expect(appended.text.contains("on_human_input_request"), "human-input event added alongside the sibling")
            t.equal(appended.text.components(separatedBy: "\n").filter { $0.contains("- command:") }.count, 4, "four commands")
            if let first = appended.text.range(of: "echo first"),
               let ours = appended.text.range(of: "hook-hermes"),
               let other = appended.text.range(of: "echo other") {
                t.expect(first.lowerBound < ours.lowerBound && ours.lowerBound < other.lowerBound, "item lands inside on_session_end")
            } else {
                t.expect(false, "ordering markers missing")
            }
            t.expect(!HermesConfigEditor.apply(text: appended.text, binaryPath: bin).changed, "appended form is a fixed point")

            let moved = HermesConfigEditor.apply(text: appended.text, binaryPath: "/usr/local/bin/agent-lume")
            t.expect(moved.changed, "path updated in place")
            t.expect(moved.text.contains("/usr/local/bin/agent-lume hook-hermes"), "new path present")
            t.expect(!moved.text.contains("/opt/agent-lume"), "old path gone")
            t.equal(moved.text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count, 2, "exactly one hook line per event")

            let inline = HermesConfigEditor.apply(text: "hooks: {}\n", binaryPath: bin)
            t.expect(!inline.changed, "inline hooks not rewritten")
            t.isNotNil(inline.skipReason, "inline hooks explains the skip")
        },

        TestCase("setupHermesTwoEventUpgrade") { t in
            let bin = "/opt/agent-lume"
            // A v1.3.3 install plus a foreign agent-enclave `pre_tool_call` approval.
            let legacy = """
            model: hermes

            hooks:
              pre_tool_call:
                - command: "agent-enclave guard"
                  timeout: 4
              on_session_end:
                - command: "/old/agent-lume hook-hermes"
                  timeout: 5
            """
            let upgraded = HermesConfigEditor.apply(text: legacy, binaryPath: bin)
            t.expect(upgraded.changed, "the legacy install is upgraded")
            t.expect(upgraded.text.contains("pre_tool_call:"), "foreign event header survives")
            t.expect(upgraded.text.contains("agent-enclave guard"), "foreign command survives")
            t.expect(upgraded.text.contains("/opt/agent-lume hook-hermes"), "our path is refreshed")
            t.expect(!upgraded.text.contains("/old/agent-lume"), "the stale path is gone")
            t.expect(upgraded.text.contains("on_human_input_request:"), "the second event is added")
            t.equal(upgraded.text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count, 2, "one hook per event, no duplicate")
            t.equal(upgraded.text.components(separatedBy: "\n").filter { $0 == "hooks:" }.count, 1, "one hooks block")
            t.expect(!HermesConfigEditor.apply(text: upgraded.text, binaryPath: bin).changed, "the upgrade is a fixed point")

            // A command that merely mentions agent-lume is somebody else's hook.
            let lookalike = """
            hooks:
              on_session_end:
                - command: "echo \"check agent-lume status\""
                  timeout: 2
            """
            let grown = HermesConfigEditor.apply(text: lookalike, binaryPath: bin)
            t.expect(grown.changed, "our hook is added next to the lookalike")
            t.expect(grown.text.contains("echo \"check agent-lume status\""), "the lookalike command is untouched")
            t.equal(grown.text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count, 2, "both events are still wired")
            let shrunk = HermesConfigEditor.remove(text: grown.text)
            t.expect(shrunk.text.contains("echo \"check agent-lume status\""), "remove never claims the lookalike")
            t.expect(!shrunk.text.contains("hook-hermes"), "our hooks are gone")

            // Quoted command lines with trailing YAML `# comments` must still be claimed and removable.
            let commented = """
            model: hermes
            other_section:
              on_session_end:
            hooks:
              on_session_end:
                - command: "/opt/agent-lume hook-hermes"  # our notifier
                  timeout: 5
              on_human_input_request:
                - command: '/opt/agent-lume hook-hermes' # single-quoted note
                  timeout: 5
            """
            let adopted = HermesConfigEditor.apply(text: commented, binaryPath: bin)
            t.equal(
                adopted.text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count,
                2,
                "commented quoted hooks are adopted without duplicating"
            )
            let cleanedCommented = HermesConfigEditor.remove(text: commented)
            t.expect(cleanedCommented.changed, "remove deletes commented quoted hooks")
            t.expect(!cleanedCommented.text.contains("hook-hermes"), "no commented hook survives remove")
            t.expect(cleanedCommented.text.contains("other_section:\n  on_session_end:"), "empty header outside hooks: survives remove")
        },

        TestCase("setupHermesCRLFUpgrade") { t in
            let bin = "/opt/agent-lume"
            // A config file edited on Windows: every line ends CRLF.
            let crlf = "model: hermes\r\n\r\nhooks:\r\n  pre_tool_call:\r\n    - command: \"agent-enclave guard\"\r\n  on_session_end:\r\n    - command: \"/old/agent-lume hook-hermes\"\r\n      timeout: 5\r\n"
            let upgraded = HermesConfigEditor.apply(text: crlf, binaryPath: bin)
            t.expect(upgraded.changed, "a CRLF install is upgraded")
            t.equal(upgraded.text.components(separatedBy: "\n").filter { $0 == "hooks:" }.count, 1, "no duplicate hooks block")
            t.expect(upgraded.text.contains("pre_tool_call:"), "foreign event survives CRLF input")
            t.expect(upgraded.text.contains("on_human_input_request:"), "the second event is added")
            t.expect(!upgraded.text.contains("\r"), "the rewritten file uses clean line endings")
            t.expect(!upgraded.text.contains("/old/agent-lume"), "the stale path is gone")
            t.expect(!HermesConfigEditor.apply(text: upgraded.text, binaryPath: bin).changed, "the CRLF upgrade is a fixed point")

            let stripped = HermesConfigEditor.remove(text: upgraded.text)
            t.expect(!stripped.text.contains("hook-hermes"), "our hooks are removed")
            t.expect(stripped.text.contains("agent-enclave guard"), "the foreign hook survives removal")
        },

        TestCase("setupHermesConfigRemoval") { t in
            let installed = """
            model: hermes

            hooks:
              on_session_end:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
              on_human_input_request:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
            """
            let stripped = HermesConfigEditor.remove(text: installed)
            t.expect(stripped.changed, "both hooks removed")
            t.expect(!stripped.text.contains("hook-hermes"), "commands gone")
            t.expect(!stripped.text.contains("on_session_end"), "empty event dropped")
            t.expect(!stripped.text.contains("on_human_input_request"), "empty human-input event dropped")
            t.expect(!stripped.text.contains("hooks:"), "empty hooks block dropped")
            t.equal(stripped.text, "model: hermes\n", "file back to its pre-install shape")
            t.expect(!HermesConfigEditor.remove(text: stripped.text).changed, "second remove is a no-op")

            let withSibling = """
            hooks:
              on_session_end:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
              on_human_input_request:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
              other:
                - command: "echo other"
            """
            let kept = HermesConfigEditor.remove(text: withSibling)
            t.expect(kept.changed, "hooks removed")
            t.expect(!kept.text.contains("on_session_end"), "empty event header dropped")
            t.expect(!kept.text.contains("on_human_input_request"), "empty human-input header dropped")
            t.expect(kept.text.contains("hooks:"), "hooks block kept for the sibling")
            t.expect(kept.text.contains("echo other"), "sibling preserved")

            // agent-enclave's pre_tool_call must survive byte-for-byte.
            let withForeign = """
            hooks:
              pre_tool_call:
                - command: "agent-enclave guard"
                  timeout: 4
              on_session_end:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
              on_human_input_request:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
            """
            let preserved = HermesConfigEditor.remove(text: withForeign)
            t.expect(!preserved.text.contains("hook-hermes"), "our hooks removed")
            t.expect(preserved.text.contains("pre_tool_call:"), "foreign event header preserved")
            t.equal(preserved.text.components(separatedBy: "\n").filter { $0.contains("agent-enclave guard") }.count, 1, "foreign command preserved exactly once")
            t.expect(preserved.text.contains("timeout: 4"), "foreign timeout preserved")
            t.expect(preserved.text.contains("hooks:"), "hooks block stays for the foreign event")

            let unrelated = "hooks:\n  other:\n    - command: \"echo\"\n"
            t.expect(!HermesConfigEditor.remove(text: unrelated).changed, "unrelated file untouched")
        },

        TestCase("setupHermesCommentOnlyBlockRemoval") { t in
            // Removing our only items must not leave `on_session_end:` as a null key
            // just because the user left a comment inside it.
            let annotated = """
            model: hermes

            hooks:
              # agent-lume
              on_session_end:
                # turn finished
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
              on_human_input_request:
                - command: "/opt/agent-lume hook-hermes"
                  timeout: 5
            """
            let stripped = HermesConfigEditor.remove(text: annotated)
            t.expect(!stripped.text.contains("hook-hermes"), "both hooks removed")
            t.expect(!stripped.text.contains("on_session_end:"), "the comment-only event header is dropped")
            t.expect(!stripped.text.contains("on_human_input_request:"), "the empty human-input event is dropped")
            t.expect(!stripped.text.contains("hooks:"), "the comment-only hooks block is dropped")
            t.equal(stripped.text, "model: hermes\n", "nothing but the original key remains")
            t.expect(!HermesConfigEditor.remove(text: stripped.text).changed, "second remove is a no-op")
        },

        TestCase("setupHermesAllowlistEditor") { t in
            let bin = "/opt/agent-lume"
            let fresh = HermesAllowlistEditor.apply(text: nil, binaryPath: bin)
            t.expect(fresh.changed, "allowlist created")
            guard let created = jsonObject(fresh.text) else { t.expect(false, "allowlist unreadable"); return }
            let entries = created["approvals"] as? [[String: Any]]
            t.equal(entries?.count, 2, "one approval per event")
            t.equal(entries?.first?["event"] as? String, "on_session_end", "session-end approval event")
            t.equal(entries?.last?["event"] as? String, "on_human_input_request", "human-input approval event")
            t.equal(entries?.first?["command"] as? String, "/opt/agent-lume hook-hermes", "approval command")

            let existing = """
            {
              "version": 2,
              "approvals": [
                { "event": "on_session_end", "command": "/old/agent-lume hook-hermes" },
                { "event": "on_tool_call", "command": "make deploy" }
              ]
            }
            """
            let merged = HermesAllowlistEditor.apply(text: existing, binaryPath: bin)
            t.expect(merged.changed, "allowlist updated")
            guard let root = jsonObject(merged.text) else { t.expect(false, "merged allowlist unreadable"); return }
            t.equal(root["version"] as? Int, 2, "other keys preserved")
            let approvals = root["approvals"] as? [[String: Any]] ?? []
            t.equal(approvals.count, 3, "no duplicate approval, the missing event is added")
            t.equal(approvals.first?["command"] as? String, "/opt/agent-lume hook-hermes", "path refreshed")
            t.expect(approvals.contains { $0["event"] as? String == "on_human_input_request" && $0["command"] as? String == "/opt/agent-lume hook-hermes" }, "human-input approval added")
            t.expect(approvals.contains { $0["command"] as? String == "make deploy" }, "unrelated approval kept")
            t.expect(!HermesAllowlistEditor.apply(text: merged.text, binaryPath: bin).changed, "idempotent")

            let removed = HermesAllowlistEditor.remove(text: merged.text)
            t.expect(removed.changed, "approvals removed")
            guard let after = jsonObject(removed.text) else { t.expect(false, "stripped allowlist unreadable"); return }
            let remaining = after["approvals"] as? [[String: Any]] ?? []
            t.equal(remaining.count, 1, "only the unrelated approval remains")
            t.equal(remaining.first?["command"] as? String, "make deploy", "unrelated approval survives")
            t.expect(!HermesAllowlistEditor.remove(text: removed.text).changed, "second remove is a no-op")
        },

        TestCase("setupHermesAllowlistTwoEventUpgrade") { t in
            let bin = "/opt/agent-lume"
            // v1.3.3 wired only on_session_end; agent-enclave owns pre_tool_call.
            let legacy = """
            {
              "approvals": [
                { "event": "on_session_end", "command": "/old/agent-lume hook-hermes" },
                { "event": "pre_tool_call", "command": "agent-enclave guard" }
              ]
            }
            """
            let upgraded = HermesAllowlistEditor.apply(text: legacy, binaryPath: bin)
            t.expect(upgraded.changed, "the allowlist is upgraded")
            guard let root = jsonObject(upgraded.text) else { t.expect(false, "upgraded allowlist unreadable"); return }
            let approvals = root["approvals"] as? [[String: Any]] ?? []
            t.equal(approvals.count, 3, "both of ours plus the foreign approval")
            t.equal(approvals.filter { $0["event"] as? String == "on_session_end" }.count, 1, "no duplicate session-end approval")
            t.equal(approvals.filter { $0["event"] as? String == "on_human_input_request" && $0["command"] as? String == "/opt/agent-lume hook-hermes" }.count, 1, "human-input approval added")
            t.expect(approvals.contains { $0["event"] as? String == "pre_tool_call" && $0["command"] as? String == "agent-enclave guard" }, "agent-enclave pre_tool_call preserved")
            t.expect(!upgraded.text.contains("/old/agent-lume"), "the stale path is gone")
            t.expect(!HermesAllowlistEditor.apply(text: upgraded.text, binaryPath: bin).changed, "the upgrade is a fixed point")

            let stripped = HermesAllowlistEditor.remove(text: upgraded.text)
            guard let strippedRoot = jsonObject(stripped.text) else { t.expect(false, "stripped allowlist unreadable"); return }
            let survivors = strippedRoot["approvals"] as? [[String: Any]] ?? []
            t.equal(survivors.count, 1, "only the foreign approval survives removal")
            t.equal(survivors.first?["event"] as? String, "pre_tool_call", "agent-enclave event intact")
            t.equal(survivors.first?["command"] as? String, "agent-enclave guard", "agent-enclave command intact")
        },

        TestCase("setupHermesProfiles") { t in
            let home = makeHome()
            defer { cleanup(home) }
            writeHome(".hermes/config.yaml", "model: hermes\n", in: home)
            writeHome(".hermes/profiles/alpha/config.yaml", "model: alpha\n", in: home)
            writeHome(".hermes/profiles/beta/config.yaml", "model: beta\n", in: home)
            makeDirectory(".hermes/profiles/notes", in: home)

            let manager = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume")
            let outcome = manager.install(agent: .hermes)
            t.expect(outcome.detected, "hermes detected")
            t.equal(manager.hermesHomes().map { $0.label }, ["default", "alpha", "beta"], "profile discovery")
            t.equal(outcome.changes.count, 6, "config + allowlist for default and two profiles")
            t.expect(outcome.changes.allSatisfy { $0.status.isWrite }, "every file written")

            for relative in [".hermes/config.yaml", ".hermes/profiles/alpha/config.yaml", ".hermes/profiles/beta/config.yaml"] {
                let text = readHome(relative, in: home) ?? ""
                t.expect(text.contains("hook-hermes"), "\(relative) wired")
                t.expect(text.contains("on_session_end:"), "\(relative) wires session end")
                t.expect(text.contains("on_human_input_request:"), "\(relative) wires human input")
                t.equal(text.components(separatedBy: "\n").filter { $0.contains("hook-hermes") }.count, 2, "\(relative) has one hook per event")
                t.expect(text.contains("model:"), "\(relative) keeps existing keys")
                t.expect(existsHome(relative + ".bak-agent-lume", in: home), "\(relative) backed up")
            }
            t.equal(readHome(".hermes/config.yaml.bak-agent-lume", in: home), "model: hermes\n", "backup is byte-identical")
            for relative in [".hermes/shell-hooks-allowlist.json", ".hermes/profiles/alpha/shell-hooks-allowlist.json", ".hermes/profiles/beta/shell-hooks-allowlist.json"] {
                let text = readHome(relative, in: home) ?? ""
                t.expect(text.contains("hook-hermes"), "\(relative) approves the hook")
                let approvals = (jsonObject(text)?["approvals"] as? [[String: Any]]) ?? []
                t.equal(approvals.count, 2, "\(relative) approves both events")
                t.equal(
                    Set(approvals.compactMap { $0["event"] as? String }),
                    Set(["on_session_end", "on_human_input_request"]),
                    "\(relative) names both events"
                )
            }

            let again = manager.install(agent: .hermes)
            t.expect(again.changes.allSatisfy { $0.status == .unchanged }, "hermes re-run is idempotent")
            t.equal(readHome(".hermes/config.yaml.bak-agent-lume", in: home), "model: hermes\n", "re-run does not overwrite the backup")

            let removal = manager.remove(agent: .hermes)
            t.expect(removal.changes.allSatisfy { $0.status.isWrite }, "removal rewrites")
            for relative in [".hermes/config.yaml", ".hermes/profiles/alpha/config.yaml", ".hermes/profiles/beta/config.yaml"] {
                let text = readHome(relative, in: home) ?? ""
                t.expect(!text.contains("hook-hermes"), "\(relative) cleaned")
                t.expect(!text.contains("hooks:"), "\(relative) has no empty hooks block")
            }
        },

        // MARK: - setup: dry run & manager safety

        TestCase("setupDryRunIsReadOnly") { t in
            let home = makeHome()
            defer { cleanup(home) }
            let settings = "{\n  \"model\": \"opus\"\n}\n"
            let codex = "model = \"gpt-5\"\n"
            writeHome(".claude/settings.json", settings, in: home)
            writeHome(".codex/config.toml", codex, in: home)
            makeDirectory(".gemini/config", in: home)

            let dry = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume", dryRun: true)
            let outcomes = dry.install(agents: [.claude, .antigravity, .codex])
            let statuses = outcomes.flatMap { $0.changes }.map { $0.status }

            t.expect(statuses.contains(.updated), "dry run reports would-update")
            t.expect(statuses.contains(.created), "dry run reports would-create")
            t.equal(readHome(".claude/settings.json", in: home), settings, "dry run left settings.json untouched")
            t.equal(readHome(".codex/config.toml", in: home), codex, "dry run left config.toml untouched")
            t.expect(!existsHome(".claude/settings.json.bak-agent-lume", in: home), "no backup in dry run")
            t.expect(!existsHome(".gemini/config/hooks.json", in: home), "dry run created nothing")
            t.expect(!existsHome(".gemini/config/hooks.json.bak-agent-lume", in: home), "no stray backup")

            let real = SetupManager(homeDir: home, binaryPath: "/opt/agent-lume")
            t.equal(real.install(agent: .claude).changes.first?.status, .updated, "real run updates")
            t.equal(readHome(".claude/settings.json.bak-agent-lume", in: home), settings, "backup holds the original")

            let configured = readHome(".claude/settings.json", in: home)
            _ = dry.remove(agents: [.claude])
            t.equal(readHome(".claude/settings.json", in: home), configured, "dry-run remove is read-only")

            t.expect(existsHome(".claude/settings.json.bak-agent-lume", in: home), "remove keeps the backup")
            _ = real.remove(agents: [.claude])
            t.expect(existsHome(".claude/settings.json.bak-agent-lume", in: home), "cleanup never deletes a backup")
        },

        // MARK: - setup: CLI

        TestCase("setupPromptNeverWritesOnEof") { t in
            t.expect(!SetupPrompt.confirmed(nil), "EOF is a no")
            t.expect(!SetupPrompt.confirmed("n"), "n is a no")
            t.expect(!SetupPrompt.confirmed("N"), "N is a no")
            t.expect(!SetupPrompt.confirmed("  no  "), "padded no is a no")
            t.expect(SetupPrompt.confirmed(""), "bare Enter is a yes")
            t.expect(SetupPrompt.confirmed("  "), "whitespace Enter is a yes")
            t.expect(SetupPrompt.confirmed("y"), "y is a yes")
        },

        TestCase("cliParsingSetup") { t in
            if case let .setup(bare)? = try? CLIParser.parse(["setup"]) {
                t.equal(bare.agents, [], "bare setup auto-detects")
                t.expect(!bare.assumeYes && !bare.dryRun && !bare.remove && !bare.noPreview, "flags default off")
                t.isNil(bare.binary, "no binary override")
            } else {
                t.expect(false, "bare setup did not parse")
            }

            if case let .setup(named)? = try? CLIParser.parse(["setup", "claude", "codex"]) {
                t.equal(named.agents, [.claude, .codex], "explicit agents")
            } else {
                t.expect(false, "named setup did not parse")
            }

            if case let .setup(aliased)? = try? CLIParser.parse(["setup", "agy", "chatgpt", "CLAUDE"]) {
                t.equal(aliased.agents, [.antigravity, .codex, .claude], "aliases resolve, order preserved")
            } else {
                t.expect(false, "alias setup did not parse")
            }

            if case let .setup(deduped)? = try? CLIParser.parse(["setup", "claude", "claude-code", "anthropic"]) {
                t.equal(deduped.agents, [.claude], "duplicates collapse")
            } else {
                t.expect(false, "dedupe setup did not parse")
            }

            if case let .setup(flagged)? = try? CLIParser.parse([
                "setup", "hermes", "--yes", "--dry-run", "--remove", "--no-preview", "--binary", "/tmp/agent-lume",
            ]) {
                t.expect(flagged.assumeYes, "--yes")
                t.expect(flagged.dryRun, "--dry-run")
                t.expect(flagged.remove, "--remove")
                t.expect(flagged.noPreview, "--no-preview")
                t.equal(flagged.binary, "/tmp/agent-lume", "--binary value")
            } else {
                t.expect(false, "flagged setup did not parse")
            }

            if case let .setup(short)? = try? CLIParser.parse(["setup", "-y"]) {
                t.expect(short.assumeYes, "-y")
            } else {
                t.expect(false, "-y did not parse")
            }

            t.throwsError({ _ = try CLIParser.parse(["setup", "frobnicate"]) }, "unknown agent rejected")
            t.throwsError({ _ = try CLIParser.parse(["setup", "--wat"]) }, "unknown setup flag rejected")
            t.throwsError({ _ = try CLIParser.parse(["setup", "--binary"]) }, "missing binary value rejected")

            do {
                _ = try CLIParser.parse(["setup", "frobnicate"])
            } catch let error as CLIError {
                t.expect(error.description.contains("claude"), "error lists valid agents")
            } catch {
                t.expect(false, "unexpected error type")
            }

            t.expect(CLIParser.usageText.contains("agent-lume setup"), "usage documents setup")
            t.expect(CLIParser.usageText.contains("--remove"), "usage documents --remove")
        },

        // MARK: - v1.2: display targeting

        TestCase("displayTargetSelection") { t in
            t.equal(DisplayTarget.allCases.count, 3, "three targets")
            t.equal(DisplayTarget.resolve("cursor"), .cursor, "lowercase value")
            t.equal(DisplayTarget.resolve("  MAIN "), .main, "trimmed and lowercased")
            t.equal(DisplayTarget.resolve("ALL"), .all, "uppercase value")
            t.isNil(DisplayTarget.resolve("secondary"), "unknown target is nil")
            t.isNil(DisplayTarget.resolve(""), "empty target is nil")
            t.equal(DisplayTarget.cursor.rawValue, "cursor", "raw value round trip")

            let frames = [
                CGRect(x: 0, y: 0, width: 1920, height: 1080),
                CGRect(x: 1920, y: 0, width: 1280, height: 800),
            ]
            t.equal(DisplayTarget.selectIndices(frames: frames, target: .all, mouseLocation: nil, mainIndex: 0), [0, 1], "all keeps screen order")
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .cursor, mouseLocation: CGPoint(x: 2000, y: 100), mainIndex: 0),
                [1],
                "cursor hits the secondary display"
            )
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .cursor, mouseLocation: CGPoint(x: 50, y: 50), mainIndex: 1),
                [0],
                "cursor hits the primary display"
            )
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .cursor, mouseLocation: CGPoint(x: 9000, y: 9000), mainIndex: 1),
                [1],
                "cursor miss falls back to main"
            )
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .cursor, mouseLocation: nil, mainIndex: 1),
                [1],
                "nil cursor falls back to main"
            )
            t.equal(DisplayTarget.selectIndices(frames: frames, target: .main, mouseLocation: nil, mainIndex: 1), [1], "main index")
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .main, mouseLocation: nil, mainIndex: 9),
                [0],
                "main out of range falls back to 0"
            )
            t.equal(
                DisplayTarget.selectIndices(frames: frames, target: .cursor, mouseLocation: .zero, mainIndex: nil),
                [0],
                "missing main index falls back to 0"
            )
            t.equal(DisplayTarget.selectIndices(frames: [], target: .all, mouseLocation: nil, mainIndex: nil), [], "no screens: all is empty")
            t.equal(DisplayTarget.selectIndices(frames: [], target: .cursor, mouseLocation: .zero, mainIndex: 0), [], "no screens: cursor is empty")
            t.equal(DisplayTarget.selectIndices(frames: [], target: .main, mouseLocation: nil, mainIndex: 0), [], "no screens: main is empty")
        },

        // MARK: - v1.2: presence

        TestCase("presenceAwayDetection") { t in
            func snapshot(locked: Bool = false, asleep: Bool = false, console: Bool = true, idle: Double = 10) -> PresenceSnapshot {
                PresenceSnapshot(isScreenLocked: locked, isDisplayAsleep: asleep, isOnConsole: console, idleSeconds: idle)
            }
            t.expect(!snapshot().isAway(idleThresholdSeconds: 180), "present and recently active")
            t.expect(snapshot(locked: true).isAway(idleThresholdSeconds: 180), "locked is away")
            t.expect(snapshot(asleep: true).isAway(idleThresholdSeconds: 180), "display asleep is away")
            t.expect(snapshot(console: false).isAway(idleThresholdSeconds: 180), "off console is away")
            t.expect(snapshot(idle: 180).isAway(idleThresholdSeconds: 180), "idle at the threshold is away")
            t.expect(snapshot(idle: 180.1).isAway(idleThresholdSeconds: 180), "idle past the threshold is away")
            t.expect(!snapshot(idle: 179.9).isAway(idleThresholdSeconds: 180), "idle just under the threshold is present")

            let barelyActive = snapshot(idle: 179)
            t.expect(!barelyActive.isAway(idleThresholdSeconds: 180), "idle below the threshold is present")
            t.expect(!snapshot(idle: 5000).isAway(idleThresholdSeconds: 0), "zero threshold ignores idle time")
            t.expect(!snapshot(idle: 0).isAway(idleThresholdSeconds: 0), "zero threshold with no idle time")
            t.expect(snapshot(locked: true, idle: 0).isAway(idleThresholdSeconds: 0), "zero threshold still catches a locked screen")
            t.expect(!snapshot(idle: 3).isAway(idleThresholdSeconds: -5), "negative threshold behaves like zero")
        },

        // MARK: - v1.2: revisit replay policy

        TestCase("revisitReplayPolicy") { t in
            func snapshot(locked: Bool = false, asleep: Bool = false, console: Bool = true, idle: Double = 120) -> PresenceSnapshot {
                PresenceSnapshot(isScreenLocked: locked, isDisplayAsleep: asleep, isOnConsole: console, idleSeconds: idle)
            }

            t.expect(
                !RevisitWaiter.shouldReplay(snapshot: snapshot(), wasTriggeredByWakeOrUnlock: false, idleThresholdSeconds: 180),
                "still idle 120s does not replay"
            )
            t.expect(
                RevisitWaiter.shouldReplay(snapshot: snapshot(), wasTriggeredByWakeOrUnlock: true, idleThresholdSeconds: 180),
                "a wake or unlock event replays"
            )
            t.expect(
                RevisitWaiter.shouldReplay(snapshot: snapshot(idle: 2), wasTriggeredByWakeOrUnlock: false, idleThresholdSeconds: 180),
                "fresh HID under 5s replays"
            )
            t.expect(
                !RevisitWaiter.shouldReplay(snapshot: snapshot(idle: 4.9), wasTriggeredByWakeOrUnlock: false, idleThresholdSeconds: 1),
                "idle above a 1s threshold waits"
            )
            t.expect(
                RevisitWaiter.shouldReplay(snapshot: snapshot(idle: 0.4), wasTriggeredByWakeOrUnlock: false, idleThresholdSeconds: 0),
                "zero threshold replays as soon as the user is back"
            )
            t.expect(
                !RevisitWaiter.shouldReplay(snapshot: snapshot(locked: true, idle: 0), wasTriggeredByWakeOrUnlock: true, idleThresholdSeconds: 180),
                "locking never replays, even on a wake notification"
            )
            t.expect(
                !RevisitWaiter.shouldReplay(snapshot: snapshot(asleep: true, idle: 0), wasTriggeredByWakeOrUnlock: true, idleThresholdSeconds: 180),
                "a sleeping display never replays"
            )
            t.expect(
                !RevisitWaiter.shouldReplay(snapshot: snapshot(console: false, idle: 0), wasTriggeredByWakeOrUnlock: true, idleThresholdSeconds: 180),
                "an off-console session never replays"
            )
        },

        TestCase("revisitWatcherLock") { t in
            let dir = makeTempDir("revisit-lock")
            defer { removeTempDir(dir) }
            let lockURL = dir.appendingPathComponent(RevisitWaiter.lockName)

            t.expect(!RevisitWaiter.isWatcherRunning(stateDir: dir), "no lock file means no waiter")
            t.expect(!FileManager.default.fileExists(atPath: lockURL.path), "probing for a waiter writes nothing")

            let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
            t.expect(descriptor >= 0, "lock file opened")
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }

            t.equal(flock(descriptor, LOCK_EX | LOCK_NB), 0, "test takes the waiter lock")
            t.expect(RevisitWaiter.isWatcherRunning(stateDir: dir), "a held lock reports a running waiter")
            t.equal(flock(descriptor, LOCK_UN), 0, "test releases the waiter lock")
            t.expect(!RevisitWaiter.isWatcherRunning(stateDir: dir), "a released lock reports stopped")
        },

        // MARK: - v1.2: pending queue

        TestCase("pendingQueuePriority") { t in
            let dir = makeTempDir("pending-priority")
            defer { removeTempDir(dir) }
            let queue = PendingQueue(directory: dir)

            t.equal(queue.all(maxWaitSeconds: 3600, now: 1000).count, 0, "empty queue reads as empty")
            t.isNil(queue.top(maxWaitSeconds: 3600, now: 1000), "no top entry when empty")

            let claude = PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200, createdAt: 100)
            let error = PendingAura(agent: "error", colorHex: "#C1121F", colors: ["#C1121F"], durationMs: 2400, createdAt: 200)
            let approval = PendingAura(agent: "approval", colorHex: "#FFD60A", colors: ["#FFD60A"], durationMs: 2400, createdAt: 300)
            try? queue.record(claude, maxWaitSeconds: 3600, now: 1000)
            try? queue.record(error, maxWaitSeconds: 3600, now: 1000)
            try? queue.record(approval, maxWaitSeconds: 3600, now: 1000)

            t.equal(queue.all(maxWaitSeconds: 3600, now: 1000).map { $0.agent }, ["approval", "error", "claude"], "approval > error > claude")
            t.equal(queue.all(maxWaitSeconds: 3600, now: 1000).map { $0.priority }, [3, 2, 1], "priority values")
            t.equal(queue.top(maxWaitSeconds: 3600, now: 1000)?.agent, "approval", "top entry is the approval")

            try? queue.record(PendingAura(agent: "codex", colorHex: "#6366F1", colors: ["#6366F1"], durationMs: 2200, createdAt: 400), maxWaitSeconds: 3600, now: 1000)
            t.equal(
                queue.all(maxWaitSeconds: 3600, now: 1000).map { $0.agent },
                ["approval", "error", "codex", "claude"],
                "same priority is ordered newest first"
            )

            try? queue.record(PendingAura(agent: "claude-code", colorHex: "#00FF00", colors: ["#00FF00"], durationMs: 2200, createdAt: 500), maxWaitSeconds: 3600, now: 1000)
            let deduped = queue.all(maxWaitSeconds: 3600, now: 1000)
            t.equal(deduped.count, 4, "claude-code collapses onto claude")
            t.equal(
                deduped.first { Preset.canonicalName($0.agent) == "claude" }?.colorHex,
                "#00FF00",
                "the newer event wins the dedupe"
            )

            try? queue.record(PendingAura(agent: "claude", colorHex: "#111111", colors: ["#111111"], durationMs: 2200, createdAt: 10), maxWaitSeconds: 3600, now: 1000)
            t.equal(
                queue.all(maxWaitSeconds: 3600, now: 1000).first { Preset.canonicalName($0.agent) == "claude" }?.colorHex,
                "#00FF00",
                "an older duplicate is ignored"
            )

            let taken = queue.takeTopAndClear(maxWaitSeconds: 3600, now: 1000)
            t.equal(taken?.agent, "approval", "takeTopAndClear returns the top entry")
            t.equal(queue.all(maxWaitSeconds: 3600, now: 1000).count, 0, "takeTopAndClear clears the backlog")
            t.expect(!FileManager.default.fileExists(atPath: queue.fileURL.path), "an emptied queue removes pending.json")
            t.isNil(queue.takeTopAndClear(maxWaitSeconds: 3600, now: 1000), "taking from an empty queue is nil")
        },

        TestCase("pendingQueueExpiryAndCap") { t in
            let expiryDir = makeTempDir("pending-expiry")
            defer { removeTempDir(expiryDir) }
            let queue = PendingQueue(directory: expiryDir)
            try? queue.record(PendingAura(agent: "hermes", colorHex: "#0A84FF", colors: ["#0A84FF"], durationMs: 2200, createdAt: 0), maxWaitSeconds: 600, now: 0)
            t.equal(queue.all(maxWaitSeconds: 600, now: 599).count, 1, "live just before the window closes")
            t.equal(queue.all(maxWaitSeconds: 600, now: 601).count, 0, "pruned once the window closes")
            try? queue.record(PendingAura(agent: "hermes", colorHex: "#0A84FF", colors: ["#0A84FF"], durationMs: 2200, createdAt: 700), maxWaitSeconds: 600, now: 700)
            t.equal(queue.all(maxWaitSeconds: 600, now: 700).count, 1, "a fresh event survives alongside the stale one")
            t.isNil(queue.top(maxWaitSeconds: 600, now: 5000), "everything expires eventually")

            // A corrupt queue is discarded (not resurrected) and the next event saves cleanly.
            let brokenDir = makeTempDir("pending-broken")
            defer { removeTempDir(brokenDir) }
            let broken = PendingQueue(directory: brokenDir)
            try? "{ not json".write(to: broken.fileURL, atomically: true, encoding: .utf8)
            t.equal(broken.all(maxWaitSeconds: 600, now: 100).count, 0, "a corrupt queue reads as empty")
            try? broken.record(PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200, createdAt: 100), maxWaitSeconds: 600, now: 100)
            let repaired = broken.all(maxWaitSeconds: 600, now: 100)
            t.equal(repaired.count, 1, "a corrupt backlog is dropped on the next save")
            t.equal(repaired.first?.agent, "claude", "only the new event survives")

            let capDir = makeTempDir("pending-cap")
            defer { removeTempDir(capDir) }
            let capped = PendingQueue(directory: capDir)
            for index in 0..<10 {
                try? capped.record(
                    PendingAura(agent: "agent\(index)", colorHex: "#0A84FF", colors: ["#0A84FF"], durationMs: 2200, createdAt: Double(index)),
                    maxWaitSeconds: 3600,
                    now: 100
                )
            }
            let survivors = capped.all(maxWaitSeconds: 3600, now: 100)
            t.equal(survivors.count, PendingQueue.maxEntries, "queue is capped")
            t.equal(survivors.first?.agent, "agent9", "newest entry leads")
            t.expect(!survivors.contains { $0.agent == "agent0" }, "the oldest entries are dropped")
            capped.clear()
            t.expect(!FileManager.default.fileExists(atPath: capped.fileURL.path), "clear removes the file")
        },

        TestCase("pendingQueueSleepSafeExpiry") { t in
            let anchor = ProcessInfo.processInfo.systemUptime
            let item = PendingAura(
                agent: "claude",
                colorHex: "#D97757",
                colors: ["#D97757"],
                durationMs: 2200,
                createdAt: 0,
                uptimeAtCreatedAt: 100
            )
            t.equal(item.ageSeconds(now: 1000, uptime: 150), 50, "the younger uptime clock wins")
            t.equal(item.ageSeconds(now: 1000, uptime: 5000), 1000, "the younger wall clock wins")
            t.equal(item.ageSeconds(now: 1000, uptime: 50), 1000, "uptime going backwards (reboot) falls back to the wall clock")
            let legacy = PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200, createdAt: 0)
            t.equal(legacy.ageSeconds(now: 1000, uptime: 50), 1000, "a legacy entry has only the wall clock")

            let dir = makeTempDir("pending-sleep")
            defer { removeTempDir(dir) }
            let queue = PendingQueue(directory: dir)

            // Queued before an overnight sleep: the wall clock races ahead but the
            // machine's uptime says only a minute has passed, so the glow survives.
            try? queue.record(
                PendingAura(agent: "approval", colorHex: "#FFD60A", colors: ["#FFD60A"], durationMs: 2400, createdAt: 100, uptimeAtCreatedAt: anchor - 60),
                maxWaitSeconds: 600,
                now: 100
            )
            t.equal(queue.all(maxWaitSeconds: 600, now: 100_000).count, 1, "an overnight sleep does not expire the glow")

            // A genuine 2-hour-old entry still expires.
            try? queue.record(
                PendingAura(agent: "hermes", colorHex: "#0A84FF", colors: ["#0A84FF"], durationMs: 2200, createdAt: 100, uptimeAtCreatedAt: anchor - 7200),
                maxWaitSeconds: 600,
                now: 100
            )
            let live = queue.all(maxWaitSeconds: 600, now: 100_000)
            t.equal(live.map { $0.agent }, ["approval"], "the genuinely old entry is pruned")

            // Approval priority is independent of arrival order.
            try? queue.record(
                PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200, createdAt: 900),
                maxWaitSeconds: 3600,
                now: 1000
            )
            t.equal(queue.top(maxWaitSeconds: 3600, now: 1000)?.agent, "approval", "the older approval still outranks a newer completion")
            t.equal(queue.takeTopAndClear(maxWaitSeconds: 3600, now: 1000)?.agent, "approval", "replay takes the approval first")
            t.equal(queue.all(maxWaitSeconds: 3600, now: 1000).count, 0, "the backlog is dropped after replay")
        },

        // MARK: - v1.2: battery floor

        TestCase("powerBatteryFloor") { t in
            t.expect(PowerSnapshot(onBattery: true, batteryPercent: 12).shouldReleaseForBattery(minBatteryPercent: 20), "below the floor on battery")
            t.expect(!PowerSnapshot(onBattery: true, batteryPercent: 20).shouldReleaseForBattery(minBatteryPercent: 20), "at the floor keeps holding")
            t.expect(!PowerSnapshot(onBattery: true, batteryPercent: 80).shouldReleaseForBattery(minBatteryPercent: 20), "above the floor keeps holding")
            t.expect(!PowerSnapshot(onBattery: false, batteryPercent: 5).shouldReleaseForBattery(minBatteryPercent: 20), "AC power ignores the floor")
            t.expect(!PowerSnapshot(onBattery: true, batteryPercent: nil).shouldReleaseForBattery(minBatteryPercent: 20), "a desktop with no battery ignores the floor")
            t.expect(!PowerSnapshot(onBattery: true, batteryPercent: 3).shouldReleaseForBattery(minBatteryPercent: 0), "a zero floor disables the check")
            t.expect(!PowerSnapshot(onBattery: true, batteryPercent: 3).shouldReleaseForBattery(minBatteryPercent: -5), "a negative floor disables the check")
            t.expect(PowerSnapshot(onBattery: true, batteryPercent: 12).shouldReleaseForBattery(minBatteryPercent: 13), "one percent under a tight floor trips")
        },

        // MARK: - v1.2: awake leases

        TestCase("awakeLeaseStore") { t in
            let dir = makeTempDir("awake-leases")
            defer { removeTempDir(dir) }
            let store = AwakeLeaseStore(directory: dir)

            t.equal(store.activeLeases(now: 1000).count, 0, "no leases to start")
            t.equal(store.effectiveMinBattery(now: 1000), AwakeConfig.defaultMinBatteryPercent, "default floor without leases")

            t.equal(try? store.upsert(session: "a", ttlSeconds: 60, minBatteryPercent: 15, now: 1000).expiresAt, 1060, "ttl applied")
            t.equal(store.activeLeases(now: 1000).count, 1, "one lease")
            t.equal(store.effectiveMinBattery(now: 1000), 15, "floor from a single lease")

            _ = try? store.upsert(session: "b", ttlSeconds: 600, minBatteryPercent: 40, now: 1000)
            t.equal(store.activeLeases(now: 1000).count, 2, "two leases")
            t.equal(store.effectiveMinBattery(now: 1000), 15, "the release point follows the least restrictive lease")

            t.equal(try? store.upsert(session: "a", ttlSeconds: 300, minBatteryPercent: 15, now: 1010).expiresAt, 1310, "refresh extends the lease")
            t.equal(store.activeLeases(now: 1010).count, 2, "refresh never duplicates a session")

            _ = try? store.upsert(session: "opt-out", ttlSeconds: 600, minBatteryPercent: 0, now: 1010)
            t.equal(store.effectiveMinBattery(now: 1010), 0, "a zero-floor lease disables the battery floor")
            t.expect(
                !PowerSnapshot(onBattery: true, batteryPercent: 4).shouldReleaseForBattery(minBatteryPercent: store.effectiveMinBattery(now: 1010)),
                "a zero-floor lease keeps the hold alive at any charge"
            )
            t.equal(try? store.remove(session: "opt-out", now: 1010), 2, "the opt-out lease is removed")

            t.equal(store.activeLeases(now: 1400).count, 1, "expired leases are pruned")
            t.equal(store.effectiveMinBattery(now: 1400), 40, "the floor follows the live lease")
            t.equal(try? store.remove(session: "b", now: 1400), 0, "remove returns the remaining count")
            t.equal(store.activeLeases(now: 1400).count, 0, "the last lease is gone")
            t.equal(try? store.remove(session: "nobody", now: 1400), 0, "removing an unknown session is harmless")

            _ = try? store.upsert(session: "c", ttlSeconds: 60, minBatteryPercent: 10, now: 3000)
            t.equal(store.activeLeases(now: 3000).count, 1, "lease written again")
            store.clear()
            t.equal(store.activeLeases(now: 3000).count, 0, "clear empties the store")
            t.expect(!FileManager.default.fileExists(atPath: store.fileURL.path), "clear removes the lease file")

            t.equal(try? store.upsert(session: "d", ttlSeconds: 0, minBatteryPercent: 500, now: 4000).expiresAt, 4001, "ttl has a one second floor")
            t.equal(store.activeLeases(now: 4000).first?.minBatteryPercent, 100, "battery percent is clamped")
            store.clear()
        },

        TestCase("awakeControllerLifecycle") { t in
            let dir = makeTempDir("awake-hold")
            defer { removeTempDir(dir) }
            let controller = AwakeController()
            let acPower = MockPower(snapshotValue: PowerSnapshot(onBattery: false, batteryPercent: nil))
            let empty = MockAssertion()

            t.equal(controller.hold(stateDir: dir, power: acPower, assertion: empty), 0, "the holder exits when no leases exist")
            t.equal(empty.acquires, 0, "nothing is asserted for an empty queue")
            t.expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(AwakeController.pidFileName).path), "the pid file is cleaned up")
            t.expect(!controller.isHolding(stateDir: dir), "the lock is released")

            let lockPath = dir.appendingPathComponent(AwakeController.lockName).path
            let descriptor = open(lockPath, O_CREAT | O_RDWR, 0o644)
            guard descriptor >= 0 else { t.expect(false, "awake lock opened"); return }
            t.equal(flock(descriptor, LOCK_EX | LOCK_NB), 0, "test takes the awake lock")
            _ = try? AwakeLeaseStore(directory: dir).upsert(session: "s", ttlSeconds: 60, minBatteryPercent: 20, now: Date().timeIntervalSince1970)
            t.equal(controller.hold(stateDir: dir, power: acPower, assertion: MockAssertion()), 0, "a second holder bows out")
            t.expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("awake-leases.json").path), "the busy holder left the leases alone")
            flock(descriptor, LOCK_UN)
            close(descriptor)

            _ = try? AwakeLeaseStore(directory: dir).upsert(session: "s", ttlSeconds: 60, minBatteryPercent: 40, now: Date().timeIntervalSince1970)
            let lowBattery = MockAssertion()
            let drained = controller.hold(
                stateDir: dir,
                power: MockPower(snapshotValue: PowerSnapshot(onBattery: true, batteryPercent: 5)),
                assertion: lowBattery
            )
            t.equal(drained, 0, "the battery floor exits cleanly")
            t.equal(lowBattery.acquires, 0, "nothing is asserted below the floor")
            t.equal(AwakeLeaseStore(directory: dir).activeLeases().count, 0, "the battery floor clears the leases")

            // Stale-holder detection compares the executable basename, case-insensitively.
            t.expect(AwakeController.isOurProcessPath("/usr/local/bin/agent-lume"), "our binary is recognised")
            t.expect(AwakeController.isOurProcessPath("/opt/Agent-Lume"), "capitalisation still self-heals")
            t.expect(!AwakeController.isOurProcessPath("/usr/local/bin/agent-lume-helper"), "a helper is never signalled")
            t.expect(!AwakeController.isOurProcessPath("/usr/local/bin/my-agent-lume"), "a lookalike is never signalled")
            t.expect(!AwakeController.isOurProcessPath("/bin/sh"), "an unrelated process is never signalled")
        },

        TestCase("awakeRunCommand") { t in
            let controller = AwakeController()
            let acPower = MockPower(snapshotValue: PowerSnapshot(onBattery: false, batteryPercent: nil))

            let assertion = MockAssertion()
            let status = controller.runCommand(
                ["/bin/sh", "-c", "exit 7"],
                ttlSeconds: 60,
                minBatteryPercent: 20,
                power: acPower,
                assertion: assertion
            )
            t.equal(status, 7, "the child's exit code is returned")
            t.equal(assertion.acquires, 1, "the assertion is taken once")
            t.equal(assertion.releases, 1, "the assertion is released")

            let breaching = MockAssertion()
            let started = Date()
            let code = controller.runCommand(
                ["/bin/sh", "-c", "sleep 0.3; exit 0"],
                ttlSeconds: 60,
                minBatteryPercent: 50,
                power: MockPower(snapshotValue: PowerSnapshot(onBattery: true, batteryPercent: 3)),
                assertion: breaching
            )
            t.equal(code, 0, "the child still reports its own status")
            t.equal(breaching.releases, 1, "the battery floor dropped the assertion exactly once")
            t.expect(Date().timeIntervalSince(started) >= 0.25, "the child was not killed by the floor")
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

        // MARK: - v1.2: waiter replay & holder safety

        TestCase("revisitWatchReplay") { t in
            let dir = makeTempDir("revisit-replay")
            defer { removeTempDir(dir) }
            let queue = PendingQueue(directory: dir)
            try? queue.record(
                PendingAura(agent: "approval", colorHex: "#FFD60A", colors: Preset.approvalPalette, durationMs: 2400, display: .main),
                maxWaitSeconds: 60
            )

            let present = MockPresence(snapshotValue: PresenceSnapshot(
                isScreenLocked: false,
                isDisplayAsleep: false,
                isOnConsole: true,
                idleSeconds: 0.2
            ))
            var replayed: PendingAura?
            let code = RevisitWaiter.watchAndReplay(
                stateDir: dir,
                maxWaitSeconds: 60,
                idleThresholdSeconds: 180,
                presence: present
            ) { replayed = $0 }

            t.equal(code, 0, "replay exits 0")
            t.equal(replayed?.agent, "approval", "the queued glow is replayed")
            t.equal(replayed?.display, .main, "the display target survives the queue")
            t.equal(replayed?.priority, 3, "the priority survives the queue")
            t.equal(queue.all(maxWaitSeconds: 60).count, 0, "a replay clears the backlog")
            t.expect(!RevisitWaiter.isWatcherRunning(stateDir: dir), "the waiter releases its lock")

            // A second waiter must bow out rather than double up.
            try? queue.record(PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200), maxWaitSeconds: 60)
            let lockPath = dir.appendingPathComponent(RevisitWaiter.lockName).path
            let descriptor = open(lockPath, O_CREAT | O_RDWR, 0o644)
            guard descriptor >= 0 else { t.expect(false, "waiter lock opened"); return }
            t.equal(flock(descriptor, LOCK_EX | LOCK_NB), 0, "test takes the waiter lock")
            var secondReplay = false
            let busyCode = RevisitWaiter.watchAndReplay(
                stateDir: dir,
                maxWaitSeconds: 60,
                idleThresholdSeconds: 180,
                presence: present
            ) { _ in secondReplay = true }
            t.equal(busyCode, 0, "a second waiter exits cleanly")
            t.expect(!secondReplay, "only one waiter ever replays")
            t.equal(queue.all(maxWaitSeconds: 60).count, 1, "the backlog waits for the live waiter")
            flock(descriptor, LOCK_UN)
            close(descriptor)
        },

        TestCase("awakeStopHolderSafety") { t in
            let dir = makeTempDir("awake-stop")
            defer { removeTempDir(dir) }
            let controller = AwakeController()
            let pidURL = dir.appendingPathComponent(AwakeController.pidFileName)

            // No lock held: the pid file is historical, nothing to signal.
            try? "\(getpid())".write(to: pidURL, atomically: true, encoding: .utf8)
            controller.stopHolderIfNeeded(stateDir: dir)
            t.expect(FileManager.default.fileExists(atPath: pidURL.path), "a pid file without a live lock is left alone")

            let lockPath = dir.appendingPathComponent(AwakeController.lockName).path
            let descriptor = open(lockPath, O_CREAT | O_RDWR, 0o644)
            guard descriptor >= 0 else { t.expect(false, "awake lock opened"); return }
            t.equal(flock(descriptor, LOCK_EX | LOCK_NB), 0, "test holds the awake lock")

            // Lock held, pid long gone: the stale file is swept away.
            try? "999999".write(to: pidURL, atomically: true, encoding: .utf8)
            controller.stopHolderIfNeeded(stateDir: dir)
            t.expect(!FileManager.default.fileExists(atPath: pidURL.path), "a dead pid is swept away")

            // Lock held, live pid belonging to another program: never signalled.
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sleep")
            child.arguments = ["5"]
            try? child.run()
            defer { child.terminate() }
            try? "\(child.processIdentifier)".write(to: pidURL, atomically: true, encoding: .utf8)
            controller.stopHolderIfNeeded(stateDir: dir)
            t.expect(child.isRunning, "a recycled pid belonging to another program is never signalled")

            flock(descriptor, LOCK_UN)
            close(descriptor)
        },

        // MARK: - v1.2: runner deferral

        TestCase("runnerDefersAwayGlow") { t in
            let dir = makeTempDir("runner-defer")
            defer { removeTempDir(dir) }

            let away = MockPresence(snapshotValue: PresenceSnapshot(
                isScreenLocked: true,
                isDisplayAsleep: false,
                isOnConsole: true,
                idleSeconds: 0
            ))
            var deferred: PendingAura?
            let runner = Runner(config: .defaultConfig, presenceProvider: away, stateDir: dir) { pending in
                deferred = pending
            }

            guard let preset = Preset.builtin("approval") else { t.expect(false, "approval preset missing"); return }
            let request = PulseRequest(preset: preset, detach: false, display: .cursor, revisit: true, revisitIdleSeconds: 180)

            t.equal(runner.execute(request), 0, "a deferred glow still exits 0")
            t.equal(deferred?.agent, "approval", "the handler saw the pending glow")
            t.equal(deferred?.display, .cursor, "the display target travels with the glow")
            t.equal(deferred?.priority, PendingAura.priority(for: "approval"), "the approval priority is attached")

            let stashed = PendingQueue(directory: dir).all(maxWaitSeconds: Runner(config: .defaultConfig).config.resolvedRevisitMaxWaitSeconds)
            t.equal(stashed.count, 1, "exactly one glow is stashed")
            t.equal(stashed.first?.agent, "approval", "the stashed agent")
            t.equal(stashed.first?.colorHex, "#FFD60A", "the stashed colour")
            t.equal(stashed.first?.colors, Preset.approvalPalette, "the stashed palette")
            t.equal(stashed.first?.durationMs, 2400, "the stashed duration")

            let description = runner.describe(request)
            t.expect(description.contains("display=cursor"), "describe names the display")
            t.expect(description.contains("revisit=true"), "describe names the revisit state")
            t.expect(description.contains("revisitIdleSeconds=180"), "describe names the idle threshold")
            t.expect(description.contains("mode=calm"), "describe names the mode")
        },

        // MARK: - v1.2: calm vs lively notification mode

        TestCase("notificationModeAndDelegationFilter") { t in
            t.equal(NotificationMode.defaultMode, .calm, "calm is the default mode")
            t.equal(NotificationMode.resolve("calm"), .calm, "calm parses")
            t.equal(NotificationMode.resolve("LIVELY"), .lively, "lively parses case-insensitively")
            t.equal(NotificationMode.resolve("top-level"), .calm, "top-level alias")
            t.isNil(NotificationMode.resolve("hyper"), "unknown mode is nil")

            let inAgy = ["ANTIGRAVITY_AGENT": "1"]
            let inClaude = ["CLAUDECODE": "1"]
            let inCodex = ["CODEX_THREAD_ID": "t-123"]
            let cleanEnv: [String: String] = [:]

            t.equal(DelegationFilter.outerOrchestrator(environment: inAgy), "antigravity", "detects Antigravity parent")
            t.equal(DelegationFilter.outerOrchestrator(environment: inClaude), "claude", "detects Claude parent")
            t.equal(DelegationFilter.outerOrchestrator(environment: inCodex), "codex", "detects Codex parent")
            t.isNil(DelegationFilter.outerOrchestrator(environment: cleanEnv), "clean shell has no parent orchestrator")

            // Calm mode suppresses delegated child completions and child errors.
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: inAgy),
                "Hermes inside Antigravity is muted in calm mode"
            )
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "hermes", environment: inAgy),
                "Hermes error inside Antigravity is muted in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: inAgy),
                "top-level Antigravity glows in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "antigravity", environment: inAgy),
                "top-level Antigravity error glows in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "approval", sourceAgent: "hermes", environment: inAgy),
                "approval ALWAYS breaks through in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: cleanEnv),
                "standalone Hermes glows in calm mode"
            )
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "codex", sourceAgent: nil, environment: inClaude),
                "Codex inside Claude Code is muted in calm mode"
            )

            // Nested subagents of the same orchestrator are muted in calm mode.
            let hermesChild = ["HERMES_PARENT_SESSION_ID": "sess-1"]
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: hermesChild),
                "nested Hermes subagent is muted in calm mode"
            )
            let agySubagentEnv = [
                "ANTIGRAVITY_AGENT": "1",
                "ANTIGRAVITY_SOURCE_METADATA": #"{"conversationId":"child-2","rootConversationId":"root-1"}"#,
            ]
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: agySubagentEnv),
                "nested Antigravity subagent is muted in calm mode"
            )
            let agyRootEnv = [
                "ANTIGRAVITY_AGENT": "1",
                "ANTIGRAVITY_SOURCE_METADATA": #"{"conversationId":"root-1","rootConversationId":"root-1"}"#,
            ]
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: agyRootEnv),
                "root Antigravity conversation glows in calm mode"
            )
            let subagentPayload = Data(#"{"hook_event_name":"subagent_stop","completed":true}"#.utf8)
            t.isNotNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: cleanEnv, payload: subagentPayload),
                "subagent_stop payload is muted in calm mode"
            )

            // Lively mode never suppresses delegated children or subagents.
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "hermes", sourceAgent: "hermes", environment: inAgy),
                "lively mode glows for delegated Hermes"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "hermes", sourceAgent: "hermes", environment: hermesChild),
                "lively mode glows for nested Hermes subagents"
            )
        },

        TestCase("modeConfigPromptAndCLI") { t in
            let dir = makeTempDir("mode-config")
            defer { removeTempDir(dir) }
            let configURL = dir.appendingPathComponent("config.json")

            // setMode creates a clean minimal config and preserves existing fields.
            try? ConfigLoader.setMode(.lively, at: configURL)
            t.equal(ConfigLoader.load(from: configURL).config.resolvedMode, .lively, "lively persisted")

            let custom = ##"{"version":1,"display":"cursor","presets":{"claude":{"color":"#112233"}}}"##
            try? custom.write(to: configURL, atomically: true, encoding: .utf8)
            try? ConfigLoader.setMode(.calm, at: configURL)
            let reloaded = ConfigLoader.load(from: configURL).config
            t.equal(reloaded.resolvedMode, .calm, "mode updated to calm")
            t.equal(reloaded.resolvedDisplay, .cursor, "existing display preserved")
            t.equal(reloaded.preset(for: "claude").colorHex, "#112233", "existing preset preserved")

            // SetupPrompt.chooseMode safety.
            t.isNil(SetupPrompt.chooseMode(nil, fallback: .calm), "EOF returns nil")
            t.equal(SetupPrompt.chooseMode("", fallback: .calm), .calm, "Enter accepts calm fallback")
            t.equal(SetupPrompt.chooseMode("   ", fallback: .lively), .lively, "Enter accepts lively fallback")
            t.equal(SetupPrompt.chooseMode("1", fallback: .lively), .calm, "1 chooses calm")
            t.equal(SetupPrompt.chooseMode("2", fallback: .calm), .lively, "2 chooses lively")
            t.equal(SetupPrompt.chooseMode("lively", fallback: .calm), .lively, "lively word works")
            t.isNil(SetupPrompt.chooseMode("9", fallback: .calm), "invalid choice returns nil")

            // CLI parsing for mode command and --mode/--source flags.
            t.equal(try? CLIParser.parse(["mode"]), .mode(nil), "bare mode queries current mode")
            t.equal(try? CLIParser.parse(["mode", "calm"]), .mode(.calm), "mode calm")
            t.equal(try? CLIParser.parse(["mode", "lively"]), .mode(.lively), "mode lively")
            t.throwsError({ _ = try CLIParser.parse(["mode", "loud"]) }, "unknown mode rejected")

            if case let .notify(n)? = try? CLIParser.parse(["notify", "--agent", "error", "--mode", "lively", "--source", "hermes"]) {
                t.equal(n.mode, .lively, "notify --mode")
                t.equal(n.source, "hermes", "notify --source")
            } else {
                t.expect(false, "notify --mode/--source did not parse")
            }
            if case let .setup(s)? = try? CLIParser.parse(["setup", "--mode", "lively", "--yes"]) {
                t.equal(s.mode, .lively, "setup --mode")
                t.expect(s.assumeYes, "setup --yes")
            } else {
                t.expect(false, "setup --mode did not parse")
            }

            // Runner suppresses delegated child glow before defer/draw in calm mode.
            let away = MockPresence(snapshotValue: PresenceSnapshot(isScreenLocked: true, isDisplayAsleep: false, isOnConsole: true, idleSeconds: 0))
            var suppressedReason: String?
            var deferred = false
            let runner = Runner(
                config: .defaultConfig,
                presenceProvider: away,
                stateDir: dir,
                environment: ["ANTIGRAVITY_AGENT": "1"],
                onDefer: { _ in deferred = true },
                onSuppress: { suppressedReason = $0 }
            )
            let hermesPreset = Preset.builtin("hermes")!
            let calmReq = PulseRequest(preset: hermesPreset, detach: false, mode: .calm, sourceAgent: "hermes")
            t.equal(runner.execute(calmReq), 0, "suppressed notify exits 0")
            t.equal(suppressedReason, "calm:delegated-by-antigravity", "calm suppresses delegated Hermes")
            t.expect(!deferred, "suppressed glow is never stashed into revisit queue")

            let livelyReq = PulseRequest(preset: hermesPreset, detach: false, mode: .lively, sourceAgent: "hermes")
            t.equal(runner.execute(livelyReq), 0, "lively notify exits 0")
            t.expect(deferred, "lively mode proceeds to defer/draw")
        },

        TestCase("hermesGatewayCalmModeSuppression") { t in
            let tempHome = makeTempDir("hermes-gateway-calm")
            defer { removeTempDir(tempHome) }

            let defaultHermesDir = tempHome.appendingPathComponent(".hermes", isDirectory: true)
            let bettingHermesDir = defaultHermesDir.appendingPathComponent("profiles/betting", isDirectory: true)
            try? FileManager.default.createDirectory(at: defaultHermesDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: bettingHermesDir, withIntermediateDirectories: true)

            let defaultDB = defaultHermesDir.appendingPathComponent("state.db")
            let bettingDB = bettingHermesDir.appendingPathComponent("state.db")

            t.expect(
                createHermesTestDB(
                    at: defaultDB,
                    rows: [
                        ("local-oneshot-1", "oneshot", nil),
                        ("local-cron-1", "cron", nil),
                        ("sub-worker-1", "subagent", "local-oneshot-1"),
                        ("child-desktop-1", "desktop", "local-parent-1"),
                        ("local-desktop-1", "desktop", nil),
                        ("local-cli-1", "cli", nil),
                        ("local-interactive-1", "local", nil),
                        ("local-telegram-1", "telegram", nil),
                    ]
                ),
                "created temp default state.db"
            )
            t.expect(
                createHermesTestDB(
                    at: bettingDB,
                    rows: [
                        ("local-betting-oneshot", "oneshot", nil),
                    ]
                ),
                "created temp betting profile state.db"
            )

            // Gateway daemon environment: NO ANTIGRAVITY_AGENT or outer orchestrator env vars.
            let gatewayEnv = [
                "HOME": tempHome.path,
                "HERMES_HOME": defaultHermesDir.path,
            ]

            func payload(_ obj: [String: Any]) -> Data {
                (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
            }

            // Delegated oneshot via gateway is suppressed in calm mode (both completion and error).
            let oneshotPayload = payload([
                "hook_event_name": "on_session_end",
                "session_id": "local-oneshot-1",
                "profile": "default",
                "extra": ["completed": true, "failed": false, "interrupted": false, "platform": "local"],
            ])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: oneshotPayload),
                "calm:hermes-oneshot",
                "gateway oneshot completion suppressed in calm mode"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "hermes", environment: gatewayEnv, payload: oneshotPayload),
                "calm:hermes-oneshot",
                "gateway oneshot error suppressed in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: oneshotPayload),
                "gateway oneshot glows in lively mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "approval", sourceAgent: "hermes", environment: gatewayEnv, payload: oneshotPayload),
                "approval still breaks through in calm mode"
            )

            // Cron and subagent sessions are suppressed in calm mode.
            let cronPayload = payload(["session_id": "local-cron-1", "extra": ["completed": true]])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: cronPayload),
                "calm:hermes-cron",
                "gateway cron suppressed in calm mode"
            )
            let subagentPayload = payload(["session_id": "sub-worker-1", "extra": ["completed": true]])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: subagentPayload),
                "calm:nested-subagent",
                "gateway subagent with parent_session_id suppressed in calm mode"
            )
            let childDesktopPayload = payload(["session_id": "child-desktop-1", "extra": ["completed": true]])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: childDesktopPayload),
                "calm:nested-subagent",
                "any child session with parent_session_id suppressed in calm mode"
            )

            // Real interactive Hermes sessions still glow normally in calm mode.
            for interactiveId in ["local-desktop-1", "local-cli-1", "local-interactive-1", "local-telegram-1"] {
                let interactivePayload = payload(["session_id": interactiveId, "extra": ["completed": true]])
                t.isNil(
                    DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: interactivePayload),
                    "interactive Hermes session '\(interactiveId)' glows in calm mode"
                )
            }

            // Profile fallback when multiplexed gateway keeps HERMES_HOME at default root.
            let bettingPayload = payload([
                "session_id": "local-betting-oneshot",
                "profile": "betting",
                "extra": ["completed": true],
            ])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: bettingPayload),
                "calm:hermes-oneshot",
                "named profile state.db resolves under ~/.hermes/profiles/<profile>"
            )

            // Direct payload hints (kanban_task_id, parent_session_id, source) work even without DB.
            let emptyEnv = ["HOME": tempHome.appendingPathComponent("no-hermes").path]
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: emptyEnv, payload: payload(["extra": ["kanban_task_id": "task-42"]])),
                "calm:hermes-kanban",
                "kanban_task_id suppresses directly from payload"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: emptyEnv, payload: payload(["extra": ["parent_session_id": "p-1"]])),
                "calm:nested-subagent",
                "parent_session_id suppresses directly from payload"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: emptyEnv, payload: payload(["extra": ["source": "oneshot"]])),
                "calm:hermes-oneshot",
                "payload source=oneshot suppresses directly"
            )

            // Missing DB or unknown session_id fails open cleanly.
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: emptyEnv, payload: payload(["session_id": "unknown-id"])),
                "missing state.db fails open"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: gatewayEnv, payload: payload(["session_id": "not-in-db"])),
                "unknown session_id fails open"
            )

            // Path traversal profile names are ignored.
            let urls = HermesSessionLookup.candidateStateDBURLs(profile: "../escape", environment: ["HOME": tempHome.path])
            t.expect(!urls.contains { $0.path.contains("escape") }, "unsafe profile name ignored")
        },

        TestCase("antigravityFullyIdleCalmSuppression") { t in
            func payload(_ obj: [String: Any]) -> Data {
                (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
            }

            let pendingBg = payload([
                "terminationReason": "NO_TOOL_CALL",
                "fullyIdle": false,
                "conversationId": "conv-root-1",
            ])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: pendingBg),
                "calm:background-tasks-active",
                "Antigravity Stop with fullyIdle=false is suppressed in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: pendingBg),
                "Antigravity Stop with fullyIdle=false still glows in lively mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "antigravity", environment: [:], payload: pendingBg),
                "Antigravity ERROR still breaks through even when fullyIdle=false"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "approval", sourceAgent: "antigravity", environment: [:], payload: pendingBg),
                "approval still breaks through when fullyIdle=false"
            )

            let snakePending = payload(["terminationReason": "NO_TOOL_CALL", "fully_idle": false])
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: snakePending),
                "calm:background-tasks-active",
                "snake_case fully_idle=false is also suppressed in calm mode"
            )

            let idleTrue = payload(["terminationReason": "NO_TOOL_CALL", "fullyIdle": true])
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: idleTrue),
                "Antigravity Stop with fullyIdle=true glows normally in calm mode"
            )

            let omittedIdle = payload(["terminationReason": "NO_TOOL_CALL"])
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: omittedIdle),
                "Antigravity Stop without fullyIdle glows normally"
            )

            let numericZero = payload(["terminationReason": "NO_TOOL_CALL", "fullyIdle": 0])
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "antigravity", sourceAgent: "antigravity", environment: [:], payload: numericZero),
                "integer 0 does not false-positive as boolean false"
            )
        },

        TestCase("hermesCalmModeProfileScanAndActiveDelegations") { t in
            let tempHome = makeTempDir("hermes-calm-delegations")
            defer { removeTempDir(tempHome) }

            let rootDir = tempHome.appendingPathComponent(".hermes", isDirectory: true)
            let bettingDir = rootDir.appendingPathComponent("profiles/betting", isDirectory: true)
            let deskDir = rootDir.appendingPathComponent("profiles/desk", isDirectory: true)
            try? FileManager.default.createDirectory(at: bettingDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: deskDir, withIntermediateDirectories: true)

            let now = Date().timeIntervalSince1970
            let recent = now - 30
            let stale = now - 7200

            func execSQL(_ dbURL: URL, _ sql: String) -> Bool {
                var db: OpaquePointer?
                guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
                    if let db { sqlite3_close(db) }
                    return false
                }
                defer { sqlite3_close(db) }
                return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
            }

            let rootDB = rootDir.appendingPathComponent("state.db")
            let bettingDB = bettingDir.appendingPathComponent("state.db")
            let deskDB = deskDir.appendingPathComponent("state.db")

            t.expect(execSQL(rootDB, """
                CREATE TABLE sessions (
                    id TEXT PRIMARY KEY,
                    source TEXT NOT NULL,
                    parent_session_id TEXT,
                    started_at REAL NOT NULL,
                    ended_at REAL
                );
                CREATE TABLE async_delegations (
                    delegation_id TEXT PRIMARY KEY,
                    origin_session TEXT NOT NULL DEFAULT '',
                    origin_ui_session_id TEXT NOT NULL DEFAULT '',
                    origin_session_id TEXT,
                    parent_session_id TEXT,
                    state TEXT NOT NULL,
                    dispatched_at REAL NOT NULL,
                    completed_at REAL,
                    updated_at REAL NOT NULL
                );
                INSERT INTO sessions VALUES ('parent-child-active', 'local', NULL, \(recent), NULL);
                INSERT INTO sessions VALUES ('child-running', 'subagent', 'parent-child-active', \(recent), NULL);
                INSERT INTO sessions VALUES ('parent-async-active', 'local', NULL, \(recent), NULL);
                INSERT INTO async_delegations VALUES ('deleg-1', '', '', 'parent-async-active', 'parent-async-active', 'running', \(recent), NULL, \(recent));
                INSERT INTO sessions VALUES ('parent-async-done', 'local', NULL, \(recent), NULL);
                INSERT INTO async_delegations VALUES ('deleg-2', '', '', 'parent-async-done', 'parent-async-done', 'completed', \(recent), \(recent), \(recent));
                INSERT INTO sessions VALUES ('parent-stale-orphan', 'local', NULL, \(recent), NULL);
                INSERT INTO sessions VALUES ('child-stale', 'subagent', 'parent-stale-orphan', \(stale), NULL);
                INSERT INTO async_delegations VALUES ('deleg-stale', '', '', 'parent-stale-orphan', 'parent-stale-orphan', 'running', \(stale), NULL, \(stale));
            """), "created root DB with active/completed/stale delegations")

            t.expect(execSQL(bettingDB, """
                CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT NOT NULL, parent_session_id TEXT);
                INSERT INTO sessions VALUES ('20261203_153108_539012', 'subagent', 'local-betting-parent');
            """), "created betting profile DB")

            t.expect(execSQL(deskDB, """
                CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT NOT NULL, parent_session_id TEXT);
                INSERT INTO sessions VALUES ('local-desk-cron-1', 'cron', NULL);
            """), "created desk profile DB")

            func payload(_ obj: [String: Any]) -> Data {
                (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
            }

            // Default gateway env without profile hint still discovers betting & desk profile DBs.
            let defaultEnv = ["HOME": tempHome.path, "HERMES_HOME": rootDir.path]
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "20261203_153108_539012"])),
                "calm:nested-subagent",
                "profile fallback scan suppresses betting subagent even when profile is omitted"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "local-desk-cron-1"])),
                "calm:hermes-cron",
                "profile fallback scan suppresses desk cron even when profile is omitted"
            )

            // HERMES_HOME pointing to a profile still discovers sibling profiles & root DB.
            let bettingEnv = ["HOME": tempHome.path, "HERMES_HOME": bettingDir.path]
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: bettingEnv, payload: payload(["session_id": "local-desk-cron-1"])),
                "calm:hermes-cron",
                "profile HERMES_HOME still discovers sibling profile DB"
            )

            // Parent with active child session or in-flight async delegation stays silent in calm mode.
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-child-active"])),
                "calm:hermes-delegations-active",
                "parent with unfinished child session suppressed in calm mode"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-async-active"])),
                "calm:hermes-delegations-active",
                "parent with in-flight async delegation suppressed in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-async-active"])),
                "parent error breaks through even when async delegation is active"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-async-active"])),
                "parent glows in lively mode even when async delegation is active"
            )

            // Completed delegations and stale (>1h) orphans do NOT mute the parent.
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-async-done"])),
                "parent glows once async delegations are completed"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: defaultEnv, payload: payload(["session_id": "parent-stale-orphan"])),
                "stale (>1h) orphaned rows do not permanently mute parent"
            )

            // Payload platform & turn_origin direct hints work without DB.
            let noDBEnv = ["HOME": tempHome.appendingPathComponent("empty").path]
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: noDBEnv, payload: payload(["extra": ["platform": "cron"]])),
                "calm:hermes-cron",
                "payload extra.platform=cron suppresses directly"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: noDBEnv, payload: payload(["extra": ["turn_origin": "background_review"]])),
                "calm:hermes-background_review",
                "payload extra.turn_origin=background_review suppresses directly"
            )
        },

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
        },

        TestCase("causticUniformsStride") { t in
            t.equal(MetalAuraLayout.uniformsStride, 176, "CausticUniforms stride matches the MSL layout")
            t.equal(MetalAuraLayout.uniformsStride % 16, 0, "stride is 16-byte aligned")
            t.equal(48 + 8 * 16, 176, "eight float4 colours follow the 48-byte prologue")
            let source = MetalAuraLayout.causticShaderSource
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
        },

        // MARK: - v1.3.1 login self-heal (hermetic)

        TestCase("setupStabilizesHomebrewCellarPath") { t in
            // Temp roots live under /var, itself a symlink to /private/var, so
            // full-path equality needs a pre-resolved root.
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            let home = root.appendingPathComponent("agent-lume-homebrew-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: home) }

            let prefix = home.appendingPathComponent("opt/homebrew", isDirectory: true)
            let cellar = prefix.appendingPathComponent("Cellar/agent-lume/1.3.1/bin/agent-lume")
            try? FileManager.default.createDirectory(at: cellar.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "#!/bin/sh\nexit 0\n".write(to: cellar, atomically: true, encoding: .utf8)

            let stable = prefix.appendingPathComponent("bin/agent-lume")
            try? FileManager.default.createDirectory(at: stable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.createSymbolicLink(
                atPath: stable.path,
                withDestinationPath: "../Cellar/agent-lume/1.3.1/bin/agent-lume"
            )

            t.equal(
                SetupManager.resolveBinaryPath(homeDir: home, executablePath: cellar.path),
                stable.path,
                "a Cellar binary resolves to the stable prefix/bin symlink"
            )
            t.equal(SetupManager.stabilizeHomebrewPath(cellar.path), stable.path, "stabilize returns the symlink path")

            // An explicit --binary override always wins verbatim.
            t.equal(
                SetupManager.resolveBinaryPath(override: cellar.path, homeDir: home, executablePath: "/usr/bin/agent-lume"),
                cellar.path,
                "override beats the running executable and is never stabilized"
            )
            t.equal(
                SetupManager.resolveBinaryPath(override: "/opt/bin/agent-lume", homeDir: home, executablePath: cellar.path),
                "/opt/bin/agent-lume",
                "override is written literally"
            )
            t.equal(
                SetupManager.resolveBinaryPath(override: stable.path, homeDir: home, executablePath: "/usr/bin/agent-lume"),
                stable.path,
                "a symlinked override stays on the stable link instead of collapsing into the Cellar"
            )

            // Without a live stable symlink the Cellar path is the only option.
            try? FileManager.default.removeItem(at: stable)
            t.equal(
                SetupManager.resolveBinaryPath(homeDir: home, executablePath: cellar.path),
                cellar.path,
                "a missing stable symlink leaves the Cellar path alone"
            )
            t.equal(SetupManager.stabilizeHomebrewPath(cellar.path), cellar.path, "no dangling rewrite")

            // Only `<prefix>/bin/agent-lume` tails are stabilized.
            t.equal(
                SetupManager.stabilizeHomebrewPath("\(prefix.path)/Cellar/agent-lume/1.3.1/libexec/agent-lume"),
                "\(prefix.path)/Cellar/agent-lume/1.3.1/libexec/agent-lume",
                "non-bin tails are untouched"
            )
            t.equal(
                SetupManager.stabilizeHomebrewPath("/usr/local/bin/agent-lume"),
                "/usr/local/bin/agent-lume",
                "non-Cellar paths are untouched"
            )
            t.equal(
                SetupManager.stabilizeHomebrewPath("/opt/homebrew/Cellar/other-tool/1.0/bin/agent-lume"),
                "/opt/homebrew/Cellar/other-tool/1.0/bin/agent-lume",
                "another formula's Cellar is untouched"
            )
        },

        TestCase("loginAgentPlistRenderAndLifecycle") { t in
            let home = makeHome()
            defer { cleanup(home) }
            let binary = "/opt/homebrew/bin/agent-lume"

            guard let data = try? LoginAgent.renderPlist(binaryPath: binary),
                  let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
                  let plist = object as? [String: Any] else {
                t.expect(false, "the login plist did not render as a property list")
                return
            }
            t.equal(plist["Label"] as? String, "com.agent-lume.login", "label")
            t.equal(plist["RunAtLoad"] as? Bool, true, "RunAtLoad is true")
            t.isNil(plist["KeepAlive"], "no KeepAlive: the job must not restart")
            t.equal(plist["LimitLoadToSessionType"] as? String, "Aqua", "Aqua GUI session only")
            t.equal(plist["ProcessType"] as? String, "Background", "background process type")
            t.equal(plist["Nice"] as? Int, 10, "nice 10")
            t.equal(plist["ProgramArguments"] as? [String], [binary, "boot"], "empty agents boot the auto-heal path")

            let text = String(decoding: data, as: UTF8.self)
            t.expect(text.hasPrefix("<?xml"), "rendered as XML, not hand-built text")
            t.expect(!text.contains("KeepAlive"), "KeepAlive appears nowhere in the plist")

            guard let scopedData = try? LoginAgent.renderPlist(binaryPath: binary, agents: [.codex, .claude, .codex]),
                  let scopedObject = try? PropertyListSerialization.propertyList(from: scopedData, format: nil),
                  let scoped = scopedObject as? [String: Any] else {
                t.expect(false, "the scoped login plist did not render")
                return
            }
            t.equal(
                scoped["ProgramArguments"] as? [String],
                [binary, "boot", "claude", "codex"],
                "explicit agents are deduplicated into canonical order"
            )

            let plistURL = LoginAgent.plistURL(homeDir: home)
            let dry = LoginAgentManager(homeDir: home, binaryPath: binary, dryRun: true)
            t.expect(!dry.isInstalled(), "nothing installed yet")
            t.equal(dry.install().status, .created, "dry run reports the plist it would create")
            t.expect(!FileManager.default.fileExists(atPath: plistURL.path), "dry run wrote nothing")

            let manager = LoginAgentManager(homeDir: home, binaryPath: binary)
            t.equal(manager.install().status, .created, "first install creates the plist")
            t.expect(manager.isInstalled(), "plist exists")
            let attributes = try? FileManager.default.attributesOfItem(atPath: plistURL.path)
            t.equal((attributes?[.posixPermissions] as? NSNumber)?.intValue, 0o644, "plist is mode 0644")
            t.equal(manager.install().status, .unchanged, "a byte-identical re-install is a no-op")

            let moved = LoginAgentManager(homeDir: home, binaryPath: "/usr/local/bin/agent-lume")
            t.equal(moved.install().status, .updated, "a new binary rewrites the plist")
            t.equal(manager.install(agents: [.claude]).status, .updated, "a narrower agent set rewrites the plist")
            guard let rewritten = try? Data(contentsOf: plistURL),
                  let rewrittenObject = try? PropertyListSerialization.propertyList(from: rewritten, format: nil),
                  let rewrittenPlist = rewrittenObject as? [String: Any] else {
                t.expect(false, "the rewritten plist is unreadable")
                return
            }
            t.equal(
                rewrittenPlist["ProgramArguments"] as? [String],
                [binary, "boot", "claude"],
                "the plist follows the binary and agent set it was installed with"
            )

            t.equal(dry.remove().status, .removed, "dry run reports the removal")
            t.expect(manager.isInstalled(), "dry run kept the plist")
            t.equal(manager.remove().status, .removed, "real remove deletes the plist")
            t.expect(!manager.isInstalled(), "plist gone")
            t.equal(manager.remove().status, .absent, "removing again reports absent")
            t.equal(dry.remove().status, .absent, "dry run on a missing plist reports absent")
        },

        TestCase("bootRunnerHealsDriftedHooksAndStaleState") { t in
            let home = makeHome()
            defer { cleanup(home) }
            let stateDir = makeTempDir("boot-state")
            defer { removeTempDir(stateDir) }
            let binary = "/opt/agent-lume"
            let now = Date().timeIntervalSince1970

            writeHome(".claude/settings.json", "{\n  \"model\": \"opus\"\n}\n", in: home)
            writeHome(
                ".gemini/config/hooks.json",
                """
                {
                  "other-tool": { "Stop": [ { "type": "command", "command": "echo hi", "timeout": 1 } ] },
                  "agent-lume": { "Stop": [ { "type": "command", "command": "~/.local/bin/agent-lume hook-agy", "timeout": 5 } ] }
                }

                """,
                in: home
            )
            makeDirectory(".codex", in: home)
            writeHome(
                ".hermes/config.yaml",
                "model: hermes\n\nhooks:\n  on_session_end:\n    - command: \"/opt/agent-lume hook-hermes\"\n      timeout: 5\n",
                in: home
            )
            writeHome(
                ".hermes/shell-hooks-allowlist.json",
                "{\n  \"approvals\": [\n    { \"event\": \"on_session_end\", \"command\": \"/opt/agent-lume hook-hermes\" }\n  ]\n}\n",
                in: home
            )

            let pidURL = stateDir.appendingPathComponent(AwakeController.pidFileName)
            let store = AwakeLeaseStore(directory: stateDir)
            let queue = PendingQueue(directory: stateDir)
            let expiredLeases = "[\n  { \"session\": \"pre-reboot\", \"createdAt\": 1000, \"expiresAt\": 1060, \"minBatteryPercent\": 20 }\n]\n"
            try? "424242".write(to: pidURL, atomically: true, encoding: .utf8)
            try? expiredLeases.write(to: store.fileURL, atomically: true, encoding: .utf8)
            try? queue.record(
                PendingAura(agent: "claude", colorHex: "#D97757", colors: ["#D97757"], durationMs: 2200, createdAt: now),
                maxWaitSeconds: 3600,
                now: now
            )

            func treeSnapshot(_ root: URL) -> [String: Data] {
                var files: [String: Data] = [:]
                guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
                    return files
                }
                for case let url as URL in walker {
                    let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                    files[url.path] = isDirectory ? Data("<dir>".utf8) : ((try? Data(contentsOf: url)) ?? Data())
                }
                return files
            }

            let homeBefore = treeSnapshot(home)
            let stateBefore = treeSnapshot(stateDir)

            let dry = BootRunner(homeDir: home, stateDir: stateDir, binaryPath: binary, dryRun: true)
            let dryReport = dry.run()
            t.equal(dryReport.healedAgents, [.claude, .antigravity, .codex, .hermes], "dry run reports the drifted agents")
            t.equal(dryReport.unchangedAgents, [], "a Stop-only Hermes install is drifted too")
            t.equal(dryReport.skippedAgents, [], "nothing skipped")
            t.expect(dryReport.cleanedStaleAwakePID, "dry run spots the stale awake.pid")
            t.expect(dryReport.cleanedExpiredAwakeStore, "dry run spots the expired lease store")
            t.equal(dryReport.pendingRevisitCount, 1, "the surviving glow is counted")
            t.expect(!dryReport.startedRevisitWatcher, "dry run never spawns the watcher")
            t.equal(treeSnapshot(home), homeBefore, "dry run wrote nothing under the temp home")
            t.equal(treeSnapshot(stateDir), stateBefore, "dry run wrote nothing to the state directory")

            var watcherSpawns = 0
            let real = BootRunner(homeDir: home, stateDir: stateDir, binaryPath: binary) {
                watcherSpawns += 1
                return true
            }
            let report = real.run()
            t.equal(report.healedAgents, [.claude, .antigravity, .codex, .hermes], "the real run heals the same agents")
            t.equal(report.unchangedAgents, [], "every agent was drifted")
            t.expect(report.cleanedStaleAwakePID, "stale awake.pid swept")
            t.expect(report.cleanedExpiredAwakeStore, "expired leases cleared")
            t.equal(report.pendingRevisitCount, 1, "the pending glow survives the sweep")
            t.expect(report.startedRevisitWatcher, "the replay watcher is resumed")
            t.equal(watcherSpawns, 1, "exactly one watcher spawn")

            let hooksText = readHome(".gemini/config/hooks.json", in: home) ?? ""
            t.expect(hooksText.contains("/opt/agent-lume hook-agy"), "hooks.json now points at the absolute binary")
            t.expect(!hooksText.contains("~/.local/bin"), "the tilde path is gone")
            t.expect(hooksText.contains("other-tool"), "foreign hook keys survive the repair")
            t.expect(hooksText.contains("PreToolUse"), "the repair upgrades to PreToolUse")
            t.expect(hooksText.contains("ask_question|notify_user|request_user_input"), "the mid-flow matcher is wired")
            t.expect((readHome(".claude/settings.json", in: home) ?? "").contains("notify --agent claude"), "claude Stop hook wired")
            t.expect((readHome(".claude/settings.json", in: home) ?? "").contains("AskUserQuestion"), "claude mid-flow hook wired")
            t.expect((readHome(".codex/config.toml", in: home) ?? "").contains("notify = ["), "codex notify wired")
            let hermesConfig = readHome(".hermes/config.yaml", in: home) ?? ""
            t.expect(hermesConfig.contains("on_human_input_request:"), "the boot upgrade adds Hermes human-input wiring")
            let allowlist = jsonObject(readHome(".hermes/shell-hooks-allowlist.json", in: home) ?? "")
            t.equal((allowlist?["approvals"] as? [[String: Any]])?.count, 2, "the boot upgrade approves both Hermes events")
            t.expect(!FileManager.default.fileExists(atPath: pidURL.path), "stale awake.pid removed")
            t.expect(!FileManager.default.fileExists(atPath: store.fileURL.path), "expired lease store removed")
            t.equal(queue.all(maxWaitSeconds: 3600).count, 1, "the pending glow is still queued")

            let again = real.run()
            t.equal(again.healedAgents, [], "a second boot heals nothing")
            t.equal(again.unchangedAgents.count, 4, "all four agents are wired")
            t.expect(!again.cleanedStaleAwakePID, "no stale pid on the second boot")
            t.expect(!again.cleanedExpiredAwakeStore, "no expired store on the second boot")

            // A live holder owns awake.lock: none of its files may be touched.
            try? "12345".write(to: pidURL, atomically: true, encoding: .utf8)
            try? expiredLeases.write(to: store.fileURL, atomically: true, encoding: .utf8)
            let lockURL = stateDir.appendingPathComponent(AwakeController.lockName)
            let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
            guard descriptor >= 0 else { t.expect(false, "awake lock opened"); return }
            t.equal(flock(descriptor, LOCK_EX | LOCK_NB), 0, "the test takes the awake lock")
            let busy = real.run()
            t.expect(!busy.cleanedStaleAwakePID, "no sweep while a holder owns the awake lock")
            t.expect(!busy.cleanedExpiredAwakeStore, "no lease clear while a holder owns the awake lock")
            t.expect(FileManager.default.fileExists(atPath: pidURL.path), "awake.pid survives a live holder")
            t.expect(FileManager.default.fileExists(atPath: store.fileURL.path), "the lease store survives a live holder")
            flock(descriptor, LOCK_UN)
            close(descriptor)

            // An explicit agent subset only touches the agents it names.
            writeHome(".codex/config.toml", "model = \"gpt-5\"\n", in: home)
            let driftedCodex = readHome(".codex/config.toml", in: home)
            let scoped = real.run(explicitAgents: [.claude])
            t.equal(scoped.healedAgents, [], "a scoped boot heals nothing new for claude")
            t.equal(scoped.unchangedAgents, [.claude], "only the named agent is consulted")
            t.equal(scoped.skippedAgents, [], "nothing skipped")
            t.equal(readHome(".codex/config.toml", in: home), driftedCodex, "codex is untouched by a scoped boot")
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

        // MARK: - v1.3.2 deep-work hardening (hermetic)

        TestCase("runnerHoldBypassesRevisitWhenAway") { t in
            let dir = makeTempDir("runner-hold-revisit")
            defer { removeTempDir(dir) }

            let away = MockPresence(snapshotValue: PresenceSnapshot(
                isScreenLocked: true,
                isDisplayAsleep: false,
                isOnConsole: true,
                idleSeconds: 0
            ))
            var deferred: PendingAura?
            var drawn: [String] = []
            let runner = Runner(
                config: .defaultConfig,
                presenceProvider: away,
                stateDir: dir,
                onDefer: { deferred = $0 },
                onDraw: { drawn.append($0.agent) }
            )

            guard let preset = Preset.builtin("approval") else { t.expect(false, "approval preset missing"); return }

            let held = PulseRequest(
                preset: preset, detach: false, hold: true, display: .main,
                revisit: true, revisitIdleSeconds: 180
            )
            t.equal(runner.execute(held), 0, "a held glow exits 0")
            t.equal(drawn, ["approval"], "--hold draws even while the user is away")
            t.isNil(deferred, "--hold is never deferred into revisit")
            t.expect(
                !FileManager.default.fileExists(atPath: PendingQueue(directory: dir).fileURL.path),
                "a held glow is never queued"
            )
            t.expect(
                !FileManager.default.fileExists(atPath: dir.appendingPathComponent(AuraCoordinator.fileName).path),
                "the lease is released after the draw"
            )

            let transient = PulseRequest(
                preset: preset, detach: false, display: .main,
                revisit: true, revisitIdleSeconds: 180
            )
            t.equal(runner.execute(transient), 0, "a transient glow exits 0")
            t.equal(deferred?.agent, "approval", "a non-hold glow still defers while away")
            t.equal(drawn.count, 1, "nothing extra was drawn")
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

        TestCase("delegationFilterHermesOrchestratorAndChildContext") { t in
            let hermesSession = ["HERMES_SESSION_ID": "local-123"]
            t.equal(
                DelegationFilter.outerOrchestrator(environment: hermesSession),
                "hermes",
                "HERMES_SESSION_ID names Hermes as the orchestrator"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "claude", sourceAgent: "claude", environment: hermesSession),
                "calm:delegated-by-hermes",
                "Claude inside Hermes is muted in calm mode"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "codex", sourceAgent: "codex", environment: hermesSession),
                "calm:delegated-by-hermes",
                "Codex inside Hermes is muted in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: hermesSession),
                "the outer Hermes session still glows"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "error", sourceAgent: "hermes", environment: hermesSession),
                "the outer Hermes error still glows"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "approval", sourceAgent: "claude", environment: hermesSession),
                "approvals break through a Hermes parent"
            )

            let nestedInAntigravity = ["ANTIGRAVITY_AGENT": "1", "HERMES_SESSION_ID": "local-123"]
            t.equal(
                DelegationFilter.outerOrchestrator(environment: nestedInAntigravity),
                "antigravity",
                "Antigravity outranks Hermes when both are inherited"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: nestedInAntigravity),
                "calm:delegated-by-antigravity",
                "Hermes inside Antigravity is a delegated child"
            )

            let childContext = ["HERMES_DELEGATED_CHILD_CONTEXT": "1"]
            t.expect(
                DelegationFilter.isNestedSubagent(environment: childContext),
                "HERMES_DELEGATED_CHILD_CONTEXT marks a nested subagent"
            )
            t.equal(
                DelegationFilter.suppressionReason(mode: .calm, preset: "hermes", sourceAgent: "hermes", environment: childContext),
                "calm:nested-subagent",
                "a delegated Hermes child is muted in calm mode"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .lively, preset: "hermes", sourceAgent: "hermes", environment: childContext),
                "lively mode glows for delegated children"
            )
            t.isNil(
                DelegationFilter.suppressionReason(mode: .calm, preset: "approval", sourceAgent: "hermes", environment: childContext),
                "a nested child's approval still breaks through"
            )
        },

        TestCase("setupDetectsDualInstalledBinaries") { t in
            let home = makeHome()
            defer { cleanup(home) }

            func makeExecutable(_ relative: String, _ body: String) -> String {
                let url = home.appendingPathComponent(relative)
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? body.write(to: url, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes(
                    [.posixPermissions: NSNumber(value: 0o755)],
                    ofItemAtPath: url.path
                )
                return url.path
            }

            let local = makeExecutable("local/agent-lume", "#!/bin/sh\nexit 0\n")
            let brew = makeExecutable("brew/agent-lume", "#!/bin/sh\nsleep 1\n")

            t.equal(
                SetupManager.otherInstalledBinaries(activeBinaryPath: local, homeDir: home, candidates: [local, brew]),
                [brew],
                "a second distinct executable is reported"
            )

            // A symlink to the active binary is the same install, not a duplicate.
            let linkURL = home.appendingPathComponent("link/agent-lume")
            try? FileManager.default.createDirectory(
                at: linkURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: brew)
            t.equal(
                SetupManager.otherInstalledBinaries(activeBinaryPath: brew, homeDir: home, candidates: [linkURL.path, brew]),
                [],
                "a symlink to the same binary is not a duplicate"
            )

            // Two links to the same target collapse into one report.
            let secondLink = home.appendingPathComponent("link2/agent-lume")
            try? FileManager.default.createDirectory(
                at: secondLink.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.createSymbolicLink(atPath: secondLink.path, withDestinationPath: brew)
            t.equal(
                SetupManager.otherInstalledBinaries(activeBinaryPath: local, homeDir: home, candidates: [linkURL.path, secondLink.path]),
                [linkURL.path],
                "duplicate targets are reported once"
            )

            // Non-executable and missing candidates are ignored.
            let plain = home.appendingPathComponent("plain/agent-lume")
            try? FileManager.default.createDirectory(
                at: plain.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? "not a program\n".write(to: plain, atomically: true, encoding: .utf8)
            t.equal(
                SetupManager.otherInstalledBinaries(activeBinaryPath: local, homeDir: home, candidates: [plain.path]),
                [],
                "a non-executable file is ignored"
            )
            t.equal(
                SetupManager.otherInstalledBinaries(
                    activeBinaryPath: local,
                    homeDir: home,
                    candidates: [home.appendingPathComponent("gone/agent-lume").path]
                ),
                [],
                "a missing candidate is ignored"
            )

            t.equal(
                SetupManager.standardBinaryCandidates(homeDir: home),
                [
                    home.appendingPathComponent(".local/bin/agent-lume").path,
                    "/opt/homebrew/bin/agent-lume",
                    "/usr/local/bin/agent-lume",
                ],
                "standard candidates cover curl and both Homebrew prefixes"
            )

            // Detection is strictly read-only.
            let before = try? Data(contentsOf: URL(fileURLWithPath: brew))
            _ = SetupManager.otherInstalledBinaries(activeBinaryPath: local, homeDir: home)
            t.equal(try? Data(contentsOf: URL(fileURLWithPath: brew)), before, "detection mutates nothing")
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
    ]

    private static func createHermesTestDB(at url: URL, rows: [(String, String, String?)]) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return false
        }
        defer { sqlite3_close(db) }
        let createSQL = "CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT NOT NULL, parent_session_id TEXT);"
        guard sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK else { return false }

        let insertSQL = "INSERT INTO sessions (id, source, parent_session_id) VALUES (?1, ?2, ?3);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (id, source, parent) in rows {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_text(stmt, 1, id, -1, transient)
            sqlite3_bind_text(stmt, 2, source, -1, transient)
            if let parent {
                sqlite3_bind_text(stmt, 3, parent, -1, transient)
            } else {
                sqlite3_bind_null(stmt, 3)
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
        }
        return true
    }

    // MARK: - Setup fixtures (hermetic: every path comes from a temp home)

    private static func makeHome() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-lume-setup-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func cleanup(_ home: URL) {
        try? FileManager.default.removeItem(at: home)
    }

    /// Isolated state directory for queue / lease / lock tests.
    private static func makeTempDir(_ label: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-lume-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func removeTempDir(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private static func makeDirectory(_ relative: String, in home: URL) {
        try? FileManager.default.createDirectory(
            at: home.appendingPathComponent(relative),
            withIntermediateDirectories: true
        )
    }

    private static func writeHome(_ relative: String, _ text: String, in home: URL) {
        let url = home.appendingPathComponent(relative)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func readHome(_ relative: String, in home: URL) -> String? {
        try? String(contentsOf: home.appendingPathComponent(relative), encoding: .utf8)
    }

    private static func existsHome(_ relative: String, in home: URL) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(relative).path)
    }

    private static func jsonObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return any as? [String: Any]
    }

    /// Every "command" string anywhere in a JSON tree.
    private static func commands(_ value: Any?) -> [String] {
        guard let value else { return [] }
        if let dict = value as? [String: Any] {
            var found: [String] = []
            if let command = dict["command"] as? String { found.append(command) }
            for (key, nested) in dict where key != "command" {
                found.append(contentsOf: commands(nested))
            }
            return found
        }
        if let array = value as? [Any] {
            return array.flatMap { commands($0) }
        }
        return []
    }
}

// MARK: - Test doubles

/// Fixed presence reading, so the away path never depends on the live session.
private struct MockPresence: PresenceProvider {
    var snapshotValue: PresenceSnapshot
    func snapshot() -> PresenceSnapshot { snapshotValue }
}

private struct MockPower: PowerProvider {
    var snapshotValue: PowerSnapshot
    func snapshot() -> PowerSnapshot { snapshotValue }
}

/// Counts assertion traffic without touching IOPM.
private final class MockAssertion: PowerAssertion {
    private(set) var acquires = 0
    private(set) var releases = 0

    func acquire(reason: String) -> Bool {
        acquires += 1
        return true
    }

    func release() {
        releases += 1
    }
}
