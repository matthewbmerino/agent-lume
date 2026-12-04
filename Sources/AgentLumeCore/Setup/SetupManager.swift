import Foundation

// MARK: - Manager

public struct SetupManager {
    public struct HermesHome: Equatable {
        public var label: String
        public var directory: URL
        public var configURL: URL
        public var allowlistURL: URL

        public init(label: String, directory: URL) {
            self.label = label
            self.directory = directory
            self.configURL = directory.appendingPathComponent("config.yaml")
            self.allowlistURL = directory.appendingPathComponent("shell-hooks-allowlist.json")
        }
    }

    public let homeDir: URL
    public let binaryPath: String
    public let dryRun: Bool
    private let fileManager: FileManager

    public init(homeDir: URL, binaryPath: String, dryRun: Bool = false, fileManager: FileManager = .default) {
        self.homeDir = homeDir
        self.binaryPath = binaryPath
        self.dryRun = dryRun
        self.fileManager = fileManager
    }

    /// Absolute path written into hooks: GUI-launched agents rarely have
    /// ~/.local/bin or /opt/homebrew/bin on PATH.
    public static func resolveBinaryPath(
        override: String? = nil,
        homeDir: URL,
        executablePath: String? = nil
    ) -> String {
        if let override, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (override as NSString).expandingTildeInPath
            // Deliberately not symlink-resolved: `--binary /opt/homebrew/bin/agent-lume`
            // must stay on the stable formula link instead of collapsing into the
            // Cellar path that `brew upgrade` deletes.
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        if let executablePath, !executablePath.isEmpty {
            let resolved = URL(fileURLWithPath: executablePath).standardizedFileURL.resolvingSymlinksInPath().path
            return stabilizeHomebrewPath(resolved)
        }
        return homeDir.appendingPathComponent(".local/bin/agent-lume").path
    }

    /// `brew upgrade` deletes `Cellar/agent-lume/<version>/` wholesale, which
    /// silently breaks every hook and LaunchAgent that points inside it. When the
    /// resolved binary lives in a Cellar and the formula's stable
    /// `<prefix>/bin/agent-lume` symlink resolves, prefer the stable path.
    ///
    /// Only the running-executable branch is stabilized: an explicit `--binary`
    /// override is written exactly as the user gave it.
    ///
    /// Only `<prefix>/bin/agent-lume` tails are stabilized.
    public static func stabilizeHomebrewPath(
        _ resolvedPath: String,
        fileManager: FileManager = .default
    ) -> String {
        let marker = "/Cellar/agent-lume/"
        guard let range = resolvedPath.range(of: marker) else { return resolvedPath }
        let prefix = String(resolvedPath[..<range.lowerBound])
        let tail = String(resolvedPath[range.upperBound...])
        guard !prefix.isEmpty, tail.hasSuffix("/bin/agent-lume") else { return resolvedPath }
        let candidate = prefix + "/bin/agent-lume"
        // fileExists follows symlinks, so this only succeeds when the stable
        // link actually points at a binary that exists right now.
        return fileManager.fileExists(atPath: candidate) ? candidate : resolvedPath
    }

    // MARK: dual install detection

    /// Standard locations where a second `agent-lume` install may live (e.g.
    /// curl `~/.local/bin` alongside Homebrew `/opt/homebrew/bin`).
    public static func standardBinaryCandidates(homeDir: URL) -> [String] {
        [
            homeDir.appendingPathComponent(".local/bin/agent-lume").path,
            "/opt/homebrew/bin/agent-lume",
            "/usr/local/bin/agent-lume",
        ]
    }

    /// Returns any executable in `candidates` that resolves to a different
    /// physical binary than `activeBinaryPath` (symlinks to the same file are ignored).
    /// Read-only: nothing is created, copied or modified.
    public static func otherInstalledBinaries(
        activeBinaryPath: String,
        homeDir: URL,
        candidates: [String]? = nil,
        fileManager: FileManager = .default
    ) -> [String] {
        let activeReal = URL(fileURLWithPath: activeBinaryPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path

        var seen: Set<String> = [activeReal]
        var found: [String] = []
        for candidate in candidates ?? standardBinaryCandidates(homeDir: homeDir) {
            guard fileManager.isExecutableFile(atPath: candidate) else { continue }
            let candidateReal = URL(fileURLWithPath: candidate)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            guard seen.insert(candidateReal).inserted else { continue }
            found.append(candidate)
        }
        return found
    }

    // MARK: detection

    public func detectedAgents() -> [SetupAgent] {
        SetupAgent.allCases.filter(isDetected)
    }

    /// Gemini CLI is marked by its own `settings.json` **file**: `~/.gemini`
    /// alone belongs to Antigravity too, so an Antigravity-only user must never
    /// be mistaken for a Gemini CLI user. Every other agent is marked by the
    /// directory it installs into.
    public func isDetected(_ agent: SetupAgent) -> Bool {
        let url = homeDir.appendingPathComponent(agent.detectionPath)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
        switch agent {
        case .gemini: return !isDirectory.boolValue
        default: return isDirectory.boolValue
        }
    }

    public func hermesHomes() -> [HermesHome] {
        let root = homeDir.appendingPathComponent(".hermes")
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return []
        }

        var homes = [HermesHome(label: "default", directory: root)]
        let profiles = root.appendingPathComponent("profiles")
        guard let entries = try? fileManager.contentsOfDirectory(
            at: profiles,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return homes
        }

        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = entry.lastPathComponent
            if name.hasPrefix(".") { continue }
            var profileIsDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: entry.path, isDirectory: &profileIsDirectory),
                  profileIsDirectory.boolValue else { continue }
            guard fileManager.fileExists(atPath: entry.appendingPathComponent("config.yaml").path) else { continue }
            homes.append(HermesHome(label: name, directory: entry))
        }
        return homes
    }

    // MARK: install / remove

    public func install(agents: [SetupAgent]) -> [SetupAgentOutcome] {
        agents.map { install(agent: $0) }
    }

    public func remove(agents: [SetupAgent]) -> [SetupAgentOutcome] {
        agents.map { remove(agent: $0) }
    }

    public func install(agent: SetupAgent) -> SetupAgentOutcome {
        let changes: [SetupChange]
        switch agent {
        case .claude:
            let url = homeDir.appendingPathComponent(SetupAgent.claude.configPath)
            changes = [edit(url) { ClaudeSettingsEditor.apply(text: $0, binaryPath: binaryPath) }]
        case .antigravity:
            let url = homeDir.appendingPathComponent(SetupAgent.antigravity.configPath)
            changes = [edit(url) { AntigravityHooksEditor.apply(text: $0, binaryPath: binaryPath) }]
        case .codex:
            let url = homeDir.appendingPathComponent(SetupAgent.codex.configPath)
            changes = [edit(url) { CodexConfigEditor.apply(text: $0, binaryPath: binaryPath) }]
        case .hermes:
            changes = hermesChanges(install: true)
        case .cursor:
            let url = homeDir.appendingPathComponent(SetupAgent.cursor.configPath)
            changes = [edit(url) { CursorHooksEditor.apply(text: $0, binaryPath: binaryPath) }]
        case .gemini:
            let url = homeDir.appendingPathComponent(SetupAgent.gemini.configPath)
            changes = [edit(url) { GeminiCLISettingsEditor.apply(text: $0, binaryPath: binaryPath) }]
        case .opencode:
            let url = homeDir.appendingPathComponent(SetupAgent.opencode.configPath)
            changes = [edit(url) { OpenCodePluginEditor.apply(text: $0, binaryPath: binaryPath) }]
        }
        return outcome(agent, changes)
    }

    public func remove(agent: SetupAgent) -> SetupAgentOutcome {
        let changes: [SetupChange]
        switch agent {
        case .claude:
            let url = homeDir.appendingPathComponent(SetupAgent.claude.configPath)
            changes = [edit(url) { ClaudeSettingsEditor.remove(text: $0) }]
        case .antigravity:
            let url = homeDir.appendingPathComponent(SetupAgent.antigravity.configPath)
            changes = [edit(url) { AntigravityHooksEditor.remove(text: $0) }]
        case .codex:
            let url = homeDir.appendingPathComponent(SetupAgent.codex.configPath)
            changes = [edit(url) { CodexConfigEditor.remove(text: $0) }]
        case .hermes:
            changes = hermesChanges(install: false)
        case .cursor:
            let url = homeDir.appendingPathComponent(SetupAgent.cursor.configPath)
            changes = [edit(url) { CursorHooksEditor.remove(text: $0) }]
        case .gemini:
            let url = homeDir.appendingPathComponent(SetupAgent.gemini.configPath)
            changes = [edit(url) { GeminiCLISettingsEditor.remove(text: $0) }]
        case .opencode:
            let url = homeDir.appendingPathComponent(SetupAgent.opencode.configPath)
            changes = [edit(url) { OpenCodePluginEditor.remove(text: $0) }]
        }
        return outcome(agent, changes)
    }

    private func hermesChanges(install: Bool) -> [SetupChange] {
        let homes = hermesHomes()
        guard !homes.isEmpty else {
            return [SetupChange(
                path: homeDir.appendingPathComponent(SetupAgent.hermes.configPath).path,
                status: .absent,
                detail: "no Hermes install found"
            )]
        }

        var changes: [SetupChange] = []
        for home in homes {
            if install {
                changes.append(edit(home.configURL) { HermesConfigEditor.apply(text: $0, binaryPath: binaryPath) })
                changes.append(edit(home.allowlistURL) { HermesAllowlistEditor.apply(text: $0, binaryPath: binaryPath) })
            } else {
                changes.append(edit(home.configURL) { HermesConfigEditor.remove(text: $0) })
                changes.append(edit(home.allowlistURL) { HermesAllowlistEditor.remove(text: $0) })
            }
        }
        return changes
    }

    private func outcome(_ agent: SetupAgent, _ changes: [SetupChange]) -> SetupAgentOutcome {
        SetupAgentOutcome(agent: agent, detected: isDetected(agent), changes: changes)
    }

    // MARK: file IO

    private func fileExists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path)
    }

    private func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        // Strip a UTF-8 BOM so merges do not duplicate it.
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    private func edit(_ url: URL, transform: (String?) -> SetupEdit) -> SetupChange {
        let exists = fileExists(url)
        var text: String?
        if exists {
            guard let loaded = read(url) else {
                return SetupChange(path: url.path, status: .skipped, detail: "could not read file — left untouched")
            }
            text = loaded
        }
        return persist(transform(text), at: url, existed: exists)
    }

    private func persist(_ edit: SetupEdit, at url: URL, existed: Bool) -> SetupChange {
        if let reason = edit.skipReason {
            return SetupChange(path: url.path, status: .skipped, detail: reason)
        }
        // Whole-file removal (OpenCode's managed plugin), never a rewrite: the
        // editor only asks for this after confirming the managed header.
        if edit.deleteFile {
            guard existed else { return SetupChange(path: url.path, status: .absent, detail: nil) }
            guard !dryRun else { return SetupChange(path: url.path, status: .removed) }
            do {
                try fileManager.removeItem(at: url)
            } catch {
                return SetupChange(path: url.path, status: .skipped, detail: "could not delete: \(error.localizedDescription)")
            }
            return SetupChange(path: url.path, status: .removed)
        }
        if !edit.changed {
            return SetupChange(path: url.path, status: existed ? .unchanged : .absent, detail: nil)
        }
        let status: SetupStatus = existed ? .updated : .created
        if dryRun { return SetupChange(path: url.path, status: status) }
        do {
            try write(edit.text, to: url, backup: existed)
        } catch {
            return SetupChange(path: url.path, status: .skipped, detail: "could not write: \(error.localizedDescription)")
        }
        return SetupChange(path: url.path, status: status)
    }

    private func write(_ text: String, to url: URL, backup: Bool) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var permissions: NSNumber?
        if backup {
            let backupURL = url.appendingPathExtension("bak-agent-lume")
            if !fileManager.fileExists(atPath: backupURL.path) {
                try fileManager.copyItem(at: url, to: backupURL)
            }
            if let attributes = try? fileManager.attributesOfItem(atPath: url.path) {
                permissions = attributes[.posixPermissions] as? NSNumber
            }
        }

        guard let data = text.data(using: .utf8) else {
            throw NSError(domain: "agent-lume.setup", code: 1, userInfo: [NSLocalizedDescriptionKey: "not UTF-8"])
        }
        try data.write(to: url, options: .atomic)
        if let permissions {
            try? fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
    }
}
