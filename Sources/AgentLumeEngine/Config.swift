import Foundation

// MARK: - Colour

public struct RGB: Equatable {
    public let r: Double
    public let g: Double
    public let b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = min(max(r, 0), 1)
        self.g = min(max(g, 0), 1)
        self.b = min(max(b, 0), 1)
    }

    /// Accepts "#RRGGBB", "RRGGBB", "#RGB", "RGB", and 8-digit "#RRGGBBAA" (alpha ignored).
    public init?(hex raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("#") { s.removeFirst() }
        if s.hasPrefix("0x") { s.removeFirst(2) }
        guard !s.isEmpty, s.allSatisfy({ $0.isHexDigit }) else { return nil }

        switch s.count {
        case 3:
            let chars = Array(s)
            var expanded = ""
            for c in chars { expanded.append(c); expanded.append(c) }
            self.init(hexTriplet: expanded)
        case 6, 8:
            self.init(hexTriplet: String(s.prefix(6)))
        default:
            return nil
        }
    }

    private init?(hexTriplet s: String) {
        guard s.count == 6,
              let rr = UInt32(s.prefix(2), radix: 16),
              let gg = UInt32(s.dropFirst(2).prefix(2), radix: 16),
              let bb = UInt32(s.dropFirst(4).prefix(2), radix: 16) else { return nil }
        self.init(r: Double(rr) / 255.0, g: Double(gg) / 255.0, b: Double(bb) / 255.0)
    }

    public var hex: String {
        String(
            format: "#%02X%02X%02X",
            Int((r * 255).rounded()),
            Int((g * 255).rounded()),
            Int((b * 255).rounded())
        )
    }

    /// Blends this colour toward `other` by `amount` in 0...1.
    public func mixed(with other: RGB, amount: Double) -> RGB {
        let t = min(max(amount, 0), 1)
        return RGB(
            r: r + (other.r - r) * t,
            g: g + (other.g - g) * t,
            b: b + (other.b - b) * t
        )
    }

    /// Parses a comma-separated hex palette ("#4285F4,#34A853,#FBBC05").
    /// Returns nil if empty or if any entry is invalid.
    public static func parsePalette(_ csv: String) -> [String]? {
        let tokens = csv
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        var out: [String] = []
        for token in tokens {
            guard let rgb = RGB(hex: token) else { return nil }
            out.append(rgb.hex)
        }
        return out
    }
}

// MARK: - Preset

public struct Preset: Equatable {
    /// Aura length in milliseconds.
    public static let defaultDurationMs = 2200
    public static let minDurationMs = 300
    public static let maxDurationMs = 15000

    public var name: String
    public var colorHex: String
    public var colors: [String]
    public var durationMs: Int

    public init(
        name: String,
        colorHex: String,
        colors: [String]? = nil,
        durationMs: Int = Preset.defaultDurationMs
    ) {
        self.name = name
        self.colorHex = colorHex
        self.colors = (colors?.isEmpty == false) ? colors! : [colorHex]
        self.durationMs = Preset.clampDuration(durationMs)
    }

    public static func clampDuration(_ ms: Int) -> Int {
        min(max(ms, minDurationMs), maxDurationMs)
    }

    // MARK: Brand palettes

    /// Shared Google product spectrum (Antigravity, Gemini CLI, etc.).
    public static let googlePalette: [String] = [
        "#4285F4", // electric blue
        "#26C6DA", // aqua teal
        "#34A853", // fresh green
        "#FBBC05", // luminous gold
        "#FF6D3B", // coral orange
        "#EA4335", // vivid red
        "#B366FF", // soft orchid violet
    ]

    public static let antigravityPalette: [String] = googlePalette
    public static let geminiPalette: [String] = googlePalette

    /// Crisp white and electric blue.
    public static let hermesPalette: [String] = [
        "#FFFFFF", // crisp luminous white
        "#E0F2FE", // ice mist
        "#38BDF8", // bright sky blue
        "#0A84FF", // electric apple blue
        "#FFFFFF", // twin white specular wave
        "#60A5FA", // soft azure
        "#1D4ED8", // deep sapphire
        "#BAE6FD", // cool pale blue
    ]

    /// Anthropic warm terracotta, coral and peach.
    public static let claudePalette: [String] = [
        "#D97757", // terracotta
        "#E8956F", // warm coral
        "#F6C2A8", // pale peach
        "#C85A32", // burnt sienna
        "#FFAD85", // apricot
        "#B54A27", // deep rust
    ]

    /// OpenAI blue, violet and white.
    public static let codexPalette: [String] = [
        "#3B82F6", // blue
        "#6366F1", // indigo
        "#8B5CF6", // violet
        "#C4B5FD", // lavender
        "#FFFFFF", // white
        "#4C1D95", // deep violet
    ]

    /// Grok Build (xAI): black-hole obsidian, chrome silver and stark white.
    public static let grokPalette: [String] = [
        "#FFFFFF", // stark event-horizon white
        "#D4D4D8", // liquid chrome silver
        "#3F3F46", // gunmetal graphite
        "#09090B", // obsidian black-hole core
        "#F4F4F5", // bright platinum crest
        "#71717A", // titanium steel
    ]

    /// Bright solar yellow for approval / input-needed states. No orange.
    public static let approvalPalette: [String] = [
        "#FFE600", // bright canary yellow
        "#FFD60A", // Apple system yellow
        "#FFF4A3", // pale luminous crest
        "#F5C400", // rich gold
        "#FFEA00", // vivid yellow
    ]

    /// Deep crimson alert. No amber, pink or white.
    public static let errorPalette: [String] = [
        "#C1121F", // deep scarlet
        "#7A0019", // dark crimson
        "#E01E37", // scarlet
        "#6A040F", // deep crimson
        "#A4161A", // crimson
        "#BA1826", // red
    ]

    /// Neutral white-and-ice palette for ad-hoc use.
    public static let customPalette: [String] = [
        "#FFFFFF",
        "#BAE6FD",
        "#60A5FA",
    ]

    // MARK: Built-ins

    /// Resolves a user-supplied name to its canonical preset key.
    /// Aliases are matched case-insensitively and trimmed.
    public static func canonicalName(_ raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "agy": return "antigravity"
        case "claude-code", "anthropic": return "claude"
        case "chatgpt", "openai": return "codex"
        case "grok-build", "xai", "cursor": return "grok"
        case "gemini-cli", "google": return "gemini"
        case "attention", "waiting", "input": return "approval"
        default: return key
        }
    }

    public static func builtin(_ name: String) -> Preset? {
        switch canonicalName(name) {
        case "antigravity":
            return Preset(name: "antigravity", colorHex: "#4285F4", colors: antigravityPalette)
        case "gemini":
            return Preset(name: "gemini", colorHex: "#4285F4", colors: geminiPalette)
        case "hermes":
            return Preset(name: "hermes", colorHex: "#0A84FF", colors: hermesPalette)
        case "claude":
            return Preset(name: "claude", colorHex: "#D97757", colors: claudePalette)
        case "codex":
            return Preset(name: "codex", colorHex: "#6366F1", colors: codexPalette)
        case "grok":
            return Preset(name: "grok", colorHex: "#D4D4D8", colors: grokPalette)
        case "approval":
            return Preset(name: "approval", colorHex: "#FFD60A", colors: approvalPalette, durationMs: 2400)
        case "error":
            return Preset(name: "error", colorHex: "#C1121F", colors: errorPalette, durationMs: 2400)
        case "custom":
            return Preset(name: "custom", colorHex: "#FFFFFF", colors: customPalette)
        default:
            return nil
        }
    }

    public static let builtinNames: [String] = [
        "antigravity", "hermes", "claude", "codex", "grok", "gemini", "approval", "error", "custom",
    ]

    /// Order used by `agent-lume showcase`: the six brand border auras.
    public static let showcaseNames: [String] = [
        "antigravity", "hermes", "claude", "codex", "grok", "gemini",
    ]
}

/// Partial override as written in ~/.config/agent-lume/config.json.
/// Legacy keys from older versions (channels, blink timing, hardware overrides)
/// are silently ignored on decode, so existing user configs keep working.
public struct PresetOverride: Codable, Equatable {
    public var color: String?
    public var colors: [String]?
    public var durationMs: Int?

    public init(color: String? = nil, colors: [String]? = nil, durationMs: Int? = nil) {
        self.color = color
        self.colors = colors
        self.durationMs = durationMs
    }

    /// Applies this override onto a base preset. Invalid values are ignored (base kept).
    public func apply(to base: inout Preset) {
        if let color, let rgb = RGB(hex: color) {
            base.colorHex = rgb.hex
            if colors == nil { base.colors = [rgb.hex] }
        }
        if let colors {
            let valid = colors.compactMap { RGB(hex: $0)?.hex }
            if !valid.isEmpty {
                base.colors = valid
                if color == nil { base.colorHex = valid[0] }
            }
        }
        if let durationMs, durationMs > 0 {
            base.durationMs = Preset.clampDuration(durationMs)
        }
    }
}

// MARK: - Notification mode

/// Controls whether delegated child agents / subagents also glow.
public enum NotificationMode: String, Codable, Equatable, CaseIterable {
    /// Only the top-level agent you prompted glows when the full job finishes.
    /// Approvals still break through so nothing stalls silently.
    case calm
    /// Every agent glows as it finishes, including delegated child agents.
    case lively

    public static let defaultMode: NotificationMode = .calm

    public static func resolve(_ raw: String) -> NotificationMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "calm", "quiet", "top-level", "toplevel": return .calm
        case "lively", "all", "verbose": return .lively
        default: return nil
        }
    }
}

// MARK: - Revisit & awake config

/// Sleep / away revisit settings: defer the glow until the human is back.
public struct RevisitConfig: Codable, Equatable {
    public static let defaultIdleSeconds = 180
    public static let defaultMaxWaitSeconds = 28800 // 8 hours

    public var enabled: Bool?
    public var idleSeconds: Int?
    public var maxWaitSeconds: Int?

    public init(enabled: Bool? = nil, idleSeconds: Int? = nil, maxWaitSeconds: Int? = nil) {
        self.enabled = enabled
        self.idleSeconds = idleSeconds
        self.maxWaitSeconds = maxWaitSeconds
    }

    /// Field-by-field merge, user wins where it speaks.
    public static func merge(base: RevisitConfig?, user: RevisitConfig?) -> RevisitConfig? {
        guard let user else { return base }
        guard var merged = base else { return user }
        if let enabled = user.enabled { merged.enabled = enabled }
        if let idleSeconds = user.idleSeconds { merged.idleSeconds = idleSeconds }
        if let maxWaitSeconds = user.maxWaitSeconds { merged.maxWaitSeconds = maxWaitSeconds }
        return merged
    }
}

/// Keep-awake settings for `agent-lume awake`.
public struct AwakeConfig: Codable, Equatable {
    public static let defaultTTLSeconds = 3600 // 1 hour
    public static let defaultMinBatteryPercent = 20

    public var ttlSeconds: Int?
    public var minBatteryPercent: Int?

    public init(ttlSeconds: Int? = nil, minBatteryPercent: Int? = nil) {
        self.ttlSeconds = ttlSeconds
        self.minBatteryPercent = minBatteryPercent
    }

    public static func merge(base: AwakeConfig?, user: AwakeConfig?) -> AwakeConfig? {
        guard let user else { return base }
        guard var merged = base else { return user }
        if let ttlSeconds = user.ttlSeconds { merged.ttlSeconds = ttlSeconds }
        if let minBatteryPercent = user.minBatteryPercent { merged.minBatteryPercent = minBatteryPercent }
        return merged
    }
}

public struct PulseConfig: Codable, Equatable {
    public var version: Int
    public var presets: [String: PresetOverride]
    public var mode: NotificationMode?
    public var display: DisplayTarget?
    public var revisit: RevisitConfig?
    public var awake: AwakeConfig?
    /// Subtle Force Touch trackpad ticks on approval / error. Optional so the
    /// default JSON stays byte-identical for existing configs.
    public var haptics: Bool?
    /// Optical surface: `bezel` (full perimeter) or `notch` (camera halo).
    /// Optional so a v1.4.0 config without the key keeps decoding untouched.
    public var shape: AuraShape?
    /// Composited optical surfaces, e.g. `["notch", "pointer"]`. Optional so every
    /// existing config without the key decodes and paints byte-for-byte as before.
    public var surfaces: [AuraSurface]?
    /// Per-cue surface overrides keyed by preset name (`{"claude": ["window"]}`).
    public var eventSurfaces: [String: [AuraSurface]]?

    public init(
        version: Int = 1,
        presets: [String: PresetOverride] = [:],
        mode: NotificationMode? = nil,
        display: DisplayTarget? = nil,
        revisit: RevisitConfig? = nil,
        awake: AwakeConfig? = nil,
        haptics: Bool? = nil,
        shape: AuraShape? = nil,
        surfaces: [AuraSurface]? = nil,
        eventSurfaces: [String: [AuraSurface]]? = nil
    ) {
        self.version = version
        self.presets = presets
        self.mode = mode
        self.display = display
        self.revisit = revisit
        self.awake = awake
        self.haptics = haptics
        self.shape = shape
        self.surfaces = surfaces
        self.eventSurfaces = eventSurfaces
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case presets
        case mode
        case display
        case revisit
        case awake
        case haptics
        case shape
        case surfaces
        case eventSurfaces
    }

    /// A typo in one of the v1.2 keys must not silently discard the user's whole preset
    /// table (hook children send the warning to /dev/null), so the new keys decode
    /// leniently: an invalid value drops just that key and the default takes over.
    /// `presets` stays strict so genuine corruption is still reported.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Every optional key is lenient: one typo drops just that key, never the
        // whole file. Older configs without these keys take the defaults.
        version = (try? container.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        presets = try container.decodeIfPresent([String: PresetOverride].self, forKey: .presets) ?? [:]
        mode = try? container.decodeIfPresent(NotificationMode.self, forKey: .mode)
        display = try? container.decodeIfPresent(DisplayTarget.self, forKey: .display)
        revisit = try? container.decodeIfPresent(RevisitConfig.self, forKey: .revisit)
        awake = try? container.decodeIfPresent(AwakeConfig.self, forKey: .awake)
        haptics = try? container.decodeIfPresent(Bool.self, forKey: .haptics)
        shape = try? container.decodeIfPresent(AuraShape.self, forKey: .shape)
        surfaces = try? container.decodeIfPresent([AuraSurface].self, forKey: .surfaces)
        eventSurfaces = try? container.decodeIfPresent([String: [AuraSurface]].self, forKey: .eventSurfaces)
    }

    // MARK: Resolved values (v1.1.0 configs lack the new keys entirely)

    public var resolvedMode: NotificationMode { mode ?? NotificationMode.defaultMode }

    public var resolvedDisplay: DisplayTarget { display ?? .all }

    public var resolvedRevisitEnabled: Bool { revisit?.enabled ?? true }

    public var resolvedRevisitIdleSeconds: Int {
        max(revisit?.idleSeconds ?? RevisitConfig.defaultIdleSeconds, 0)
    }

    public var resolvedRevisitMaxWaitSeconds: Int {
        max(revisit?.maxWaitSeconds ?? RevisitConfig.defaultMaxWaitSeconds, 1)
    }

    public var resolvedAwakeTTLSeconds: Int {
        max(awake?.ttlSeconds ?? AwakeConfig.defaultTTLSeconds, 1)
    }

    public var resolvedAwakeMinBatteryPercent: Int {
        min(max(awake?.minBatteryPercent ?? AwakeConfig.defaultMinBatteryPercent, 0), 100)
    }

    /// Haptics default on; a config that says `"haptics": false` opts out.
    public var resolvedHapticsEnabled: Bool { haptics ?? true }

    /// Optical surface: unset means the classic full-perimeter bezel wash.
    public var resolvedShape: AuraShape { shape ?? AuraShape.defaultShape }

    /// The surfaces a cue should paint, resolved without touching AppKit.
    ///
    /// Precedence, highest first:
    /// 1. the per-cue entry in `eventSurfaces` (keyed by canonical preset name),
    /// 2. the global `surfaces` list,
    /// 3. the v1.5.0 `display`/`shape` pair — `.window` paints the window halo,
    ///    any other display paints `resolvedShape`.
    ///
    /// A config that predates `surfaces` therefore resolves to exactly the one
    /// silhouette it painted before.
    public func resolvedSurfaces(forEvent event: String? = nil) -> [AuraSurface] {
        if let event {
            let key = Preset.canonicalName(event)
            if let scoped = eventSurfaces?[key], !scoped.isEmpty {
                return AuraSurface.deduped(scoped)
            }
            if let exact = eventSurfaces?[event], !exact.isEmpty {
                return AuraSurface.deduped(exact)
            }
        }
        if let surfaces, !surfaces.isEmpty {
            return AuraSurface.deduped(surfaces)
        }
        if resolvedDisplay == .window {
            return [.window]
        }
        return [AuraSurface(shape: resolvedShape)]
    }

    public static var defaultConfig: PulseConfig {
        var presets: [String: PresetOverride] = [:]
        for name in Preset.builtinNames {
            guard let preset = Preset.builtin(name) else { continue }
            presets[name] = PresetOverride(
                color: preset.colorHex,
                colors: preset.colors,
                durationMs: preset.durationMs
            )
        }
        return PulseConfig(
            version: 1,
            presets: presets,
            mode: NotificationMode.defaultMode,
            display: .all,
            revisit: RevisitConfig(
                enabled: true,
                idleSeconds: RevisitConfig.defaultIdleSeconds,
                maxWaitSeconds: RevisitConfig.defaultMaxWaitSeconds
            ),
            awake: AwakeConfig(
                ttlSeconds: AwakeConfig.defaultTTLSeconds,
                minBatteryPercent: AwakeConfig.defaultMinBatteryPercent
            )
        )
    }

    /// Resolves a preset name against builtins + config overrides. Aliases
    /// (`agy`, `claude-code`, `anthropic`, `chatgpt`, `openai`, `gemini-cli`, …)
    /// resolve to their canonical preset.
    public func preset(for name: String, colorsOverride: String? = nil) -> Preset {
        let key = Preset.canonicalName(name)
        var base = Preset.builtin(key) ?? Preset.builtin("custom")!
        base.name = key
        if let override = presets[key] {
            override.apply(to: &base)
        }
        if let colorsOverride, let palette = RGB.parsePalette(colorsOverride) {
            base.colorHex = palette[0]
            base.colors = palette
        }
        return base
    }

    /// True when `name` is a built-in preset (or alias) or defined in this config.
    public func isKnown(_ name: String) -> Bool {
        let key = Preset.canonicalName(name)
        return Preset.builtin(key) != nil || presets[key] != nil
    }

    /// Merges a user config over the defaults (user wins). Keys are canonicalised,
    /// so an override written under an alias (`claude-code`) lands on `claude`.
    /// Unknown keys are preserved.
    public static func merge(base: PulseConfig, user: PulseConfig) -> PulseConfig {
        var merged = base
        merged.version = max(base.version, user.version)
        for (name, override) in user.presets {
            let key = Preset.canonicalName(name)
            if let existing = merged.presets[key] {
                merged.presets[key] = PulseConfig.merge(override: override, over: existing)
            } else {
                merged.presets[key] = override
            }
        }
        if let mode = user.mode { merged.mode = mode }
        if let display = user.display { merged.display = display }
        merged.revisit = RevisitConfig.merge(base: base.revisit, user: user.revisit)
        merged.awake = AwakeConfig.merge(base: base.awake, user: user.awake)
        if let haptics = user.haptics { merged.haptics = haptics }
        if let shape = user.shape { merged.shape = shape }
        // A user surface list replaces the base wholesale: surfaces are one
        // composed signal, not a keyed table, so partial merging would paint a
        // set the user never asked for.
        if let surfaces = user.surfaces { merged.surfaces = surfaces }
        if let eventSurfaces = user.eventSurfaces { merged.eventSurfaces = eventSurfaces }
        return merged
    }

    public static func merge(override: PresetOverride, over base: PresetOverride) -> PresetOverride {
        var out = base
        if let v = override.color {
            out.color = v
            if override.colors == nil { out.colors = nil }
        }
        if let v = override.colors {
            out.colors = v
            // A palette replacement without an explicit colour lets the palette
            // drive the primary colour (apply() picks the first stop).
            if override.color == nil { out.color = nil }
        }
        if let v = override.durationMs { out.durationMs = v }
        return out
    }
}

// MARK: - Config IO

public enum ConfigLoader {
    /// ~/.config/agent-lume/config.json, overridable with AGENT_LUME_CONFIG (used by tests).
    public static func defaultConfigURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["AGENT_LUME_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        let home = environment["HOME"] ?? NSHomeDirectory()
        return URL(fileURLWithPath: home)
            .appendingPathComponent(".config/agent-lume/config.json")
    }

    public struct LoadResult: Equatable {
        public var config: PulseConfig
        public var warning: String?
        public var loadedFromDisk: Bool
    }

    public static func load(from url: URL) -> LoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return LoadResult(config: .defaultConfig, warning: nil, loadedFromDisk: false)
        }
        do {
            let data = try Data(contentsOf: url)
            if data.isEmpty {
                return LoadResult(config: .defaultConfig, warning: "config is empty; using defaults", loadedFromDisk: false)
            }
            let user = try JSONDecoder().decode(PulseConfig.self, from: data)
            return LoadResult(
                config: PulseConfig.merge(base: .defaultConfig, user: user),
                warning: nil,
                loadedFromDisk: true
            )
        } catch {
            return LoadResult(
                config: .defaultConfig,
                warning: "invalid config at \(url.path) (\(error.localizedDescription)); using defaults",
                loadedFromDisk: false
            )
        }
    }

    public static func defaultConfigJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(PulseConfig.defaultConfig),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    @discardableResult
    public static func writeDefaultConfig(to url: URL, overwrite: Bool = false) throws -> Bool {
        if FileManager.default.fileExists(atPath: url.path), !overwrite { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try defaultConfigJSON().write(to: url, atomically: true, encoding: .utf8)
        return true
    }

    /// Updates just the `"mode"` key in `config.json`, preserving all other settings.
    /// Creates a minimal `{"mode": "..."}` file if none exists yet.
    public static func setMode(_ mode: NotificationMode, at url: URL) throws {
        var root: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            if !data.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw NSError(
                        domain: "agent-lume.config",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "existing config is not a JSON object"]
                    )
                }
                root = parsed
            }
        }
        root["mode"] = mode.rawValue
        let data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        var text = String(data: data, encoding: .utf8) ?? "{}"
        if !text.hasSuffix("\n") { text += "\n" }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - Request

public struct PulseRequest: Equatable {
    public var agent: String
    public var colorHex: String
    public var colors: [String]
    public var durationMs: Int
    public var detach: Bool
    public var hold: Bool
    public var mode: NotificationMode
    public var sourceAgent: String?
    public var display: DisplayTarget
    public var revisit: Bool
    public var revisitIdleSeconds: Int
    /// Optical surface for this aura (`bezel` or `notch`).
    public var shape: AuraShape

    public init(
        preset: Preset,
        detach: Bool,
        hold: Bool = false,
        mode: NotificationMode = NotificationMode.defaultMode,
        sourceAgent: String? = nil,
        display: DisplayTarget = .all,
        revisit: Bool = true,
        revisitIdleSeconds: Int = RevisitConfig.defaultIdleSeconds,
        shape: AuraShape = AuraShape.defaultShape
    ) {
        self.agent = preset.name
        self.colorHex = preset.colorHex
        self.colors = preset.colors.isEmpty ? [preset.colorHex] : preset.colors
        self.durationMs = preset.durationMs
        self.detach = detach
        self.hold = hold
        self.mode = mode
        self.sourceAgent = sourceAgent.map { Preset.canonicalName($0) }
        self.display = display
        self.revisit = revisit
        self.revisitIdleSeconds = max(revisitIdleSeconds, 0)
        self.shape = shape
    }

    /// Builds the final request from a preset + CLI overrides.
    public static func resolve(
        preset: Preset,
        colorsCSV: String?,
        durationMs: Int?,
        detach: Bool,
        hold: Bool = false,
        mode: NotificationMode = NotificationMode.defaultMode,
        sourceAgent: String? = nil,
        display: DisplayTarget = .all,
        revisit: Bool = true,
        revisitIdleSeconds: Int = RevisitConfig.defaultIdleSeconds,
        shape: AuraShape = AuraShape.defaultShape
    ) -> PulseRequest? {
        var finalPreset = preset
        if let colorsCSV {
            guard let palette = RGB.parsePalette(colorsCSV) else { return nil }
            finalPreset.colorHex = palette[0]
            finalPreset.colors = palette
        }
        if let durationMs {
            guard durationMs > 0 else { return nil }
            finalPreset.durationMs = Preset.clampDuration(durationMs)
        }
        return PulseRequest(
            preset: finalPreset,
            detach: detach,
            hold: hold,
            mode: mode,
            sourceAgent: sourceAgent,
            display: display,
            revisit: revisit,
            revisitIdleSeconds: revisitIdleSeconds,
            shape: shape
        )
    }
}
