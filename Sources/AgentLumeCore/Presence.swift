import Foundation
import AppKit
import CoreGraphics
import Darwin

// MARK: - Display targeting

/// Which display(s) an aura paints on.
public enum DisplayTarget: String, Codable, Equatable, CaseIterable {
    case all
    case cursor
    case main
    /// A tight halo locked to the calling agent's own window instead of the
    /// whole screen. Resolved by `WindowLocator`; when no ancestor window can be
    /// found the actuator quietly falls back to `.cursor`.
    case window

    /// Lenient parser for CLI / config values.
    public static func resolve(_ raw: String) -> DisplayTarget? {
        DisplayTarget(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Pure index selection over display frames (AppKit screen order preserved).
    public static func selectIndices(
        frames: [CGRect],
        target: DisplayTarget,
        mouseLocation: CGPoint?,
        mainIndex: Int?
    ) -> [Int] {
        switch target {
        case .all:
            return Array(frames.indices)
        case .cursor, .window:
            // `.window` only reaches the screen selector after `WindowLocator`
            // failed; painting on the display under the pointer is the calmest
            // possible fallback.
            if let mouseLocation, let hit = frames.firstIndex(where: { $0.contains(mouseLocation) }) {
                return [hit]
            }
            return primaryIndex(frames: frames, mainIndex: mainIndex)
        case .main:
            return primaryIndex(frames: frames, mainIndex: mainIndex)
        }
    }

    /// The screen the user is looking at, or index 0 when nothing else is known.
    private static func primaryIndex(frames: [CGRect], mainIndex: Int?) -> [Int] {
        if let mainIndex, frames.indices.contains(mainIndex) { return [mainIndex] }
        return frames.isEmpty ? [] : [0]
    }

    /// AppKit-backed convenience built directly on `selectIndices`.
    public static func selectScreens(
        from screens: [NSScreen],
        target: DisplayTarget,
        mouseLocation: CGPoint = NSEvent.mouseLocation,
        mainScreen: NSScreen? = NSScreen.main
    ) -> [NSScreen] {
        let frames = screens.map { $0.frame }
        let mainIndex = mainScreen.flatMap { main in screens.firstIndex { $0 === main } }
        return selectIndices(
            frames: frames,
            target: target,
            mouseLocation: mouseLocation,
            mainIndex: mainIndex
        ).compactMap { screens.indices.contains($0) ? screens[$0] : nil }
    }
}

// MARK: - Presence

/// A point-in-time reading of "is the human actually at the machine?".
public struct PresenceSnapshot: Equatable {
    public var isScreenLocked: Bool
    public var isDisplayAsleep: Bool
    public var isOnConsole: Bool
    public var idleSeconds: Double

    public init(isScreenLocked: Bool, isDisplayAsleep: Bool, isOnConsole: Bool, idleSeconds: Double) {
        self.isScreenLocked = isScreenLocked
        self.isDisplayAsleep = isDisplayAsleep
        self.isOnConsole = isOnConsole
        self.idleSeconds = idleSeconds
    }

    /// Locked, asleep, off-console, or idle past the threshold.
    public func isAway(idleThresholdSeconds: Int) -> Bool {
        if isScreenLocked || isDisplayAsleep || !isOnConsole { return true }
        return idleThresholdSeconds > 0 && idleSeconds >= Double(idleThresholdSeconds)
    }
}

public protocol PresenceProvider {
    func snapshot() -> PresenceSnapshot
}

/// Reads the live session dictionary, display sleep state and HID idle clock.
public struct LivePresenceProvider: PresenceProvider {
    public init() {}

    public func snapshot() -> PresenceSnapshot {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return PresenceSnapshot(
            isScreenLocked: presenceBool(session?["CGSSessionScreenIsLocked"], default: false),
            isDisplayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
            isOnConsole: presenceBool(session?[kCGSessionOnConsoleKey as String], default: true),
            // ~0 is the "any event" sentinel: idle time since the last HID input.
            idleSeconds: CGEventSource.secondsSinceLastEventType(
                .combinedSessionState,
                eventType: CGEventType(rawValue: ~0)!
            )
        )
    }
}

/// The session dictionary stores 0/1 as numbers, not real booleans.
private func presenceBool(_ value: Any?, default fallback: Bool) -> Bool {
    if let value = value as? Bool { return value }
    if let value = value as? Int { return value != 0 }
    if let value = value as? NSNumber { return value.boolValue }
    return fallback
}

// MARK: - State directory

public enum StateDirectory {
    /// `AGENT_LUME_STATE_DIR` when set (tests, custom installs), else ~/.cache/agent-lume.
    public static func defaultURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["AGENT_LUME_STATE_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let home = environment["HOME"] ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent(".cache/agent-lume", isDirectory: true)
    }
}

// MARK: - Pending missed-glow queue

/// A glow that arrived while the user was away, waiting to be replayed on return.
public struct PendingAura: Codable, Equatable {
    public var agent: String
    public var colorHex: String
    public var colors: [String]
    public var durationMs: Int
    public var display: DisplayTarget
    public var priority: Int
    public var createdAt: Double
    /// `ProcessInfo.systemUptime` when the entry was queued. The wall clock keeps
    /// running while the Mac sleeps, so without this an 8-hour wait window silently
    /// expires after a night with the lid closed. Optional so pre-existing queues
    /// and caller-supplied timestamps keep decoding/behaving as before.
    public var uptimeAtCreatedAt: Double?
    /// Optical surface the glow was requested with. Optional so queues written by
    /// older builds (no `shape` key) still decode; unknown values drop to nil.
    public var shape: AuraShape?

    public init(
        agent: String,
        colorHex: String,
        colors: [String],
        durationMs: Int,
        display: DisplayTarget = .all,
        priority: Int? = nil,
        createdAt: Double = Date().timeIntervalSince1970,
        uptimeAtCreatedAt: Double? = nil,
        shape: AuraShape? = nil
    ) {
        self.agent = agent
        self.colorHex = colorHex
        self.colors = colors.isEmpty ? [colorHex] : colors
        self.durationMs = durationMs
        self.display = display
        self.priority = priority ?? PendingAura.priority(for: agent)
        self.createdAt = createdAt
        self.uptimeAtCreatedAt = uptimeAtCreatedAt
        self.shape = shape
    }

    private enum CodingKeys: String, CodingKey {
        case agent
        case colorHex
        case colors
        case durationMs
        case display
        case priority
        case createdAt
        case uptimeAtCreatedAt
        case shape
    }

    /// `shape` decodes leniently: a legacy payload without the key (or with an
    /// unknown value) keeps the entry instead of failing the whole queue.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agent = try container.decode(String.self, forKey: .agent)
        colorHex = try container.decode(String.self, forKey: .colorHex)
        colors = try container.decodeIfPresent([String].self, forKey: .colors) ?? []
        durationMs = try container.decode(Int.self, forKey: .durationMs)
        display = try container.decodeIfPresent(DisplayTarget.self, forKey: .display) ?? .all
        priority = try container.decodeIfPresent(Int.self, forKey: .priority)
            ?? PendingAura.priority(for: agent)
        createdAt = try container.decode(Double.self, forKey: .createdAt)
        uptimeAtCreatedAt = try container.decodeIfPresent(Double.self, forKey: .uptimeAtCreatedAt)
        shape = try? container.decodeIfPresent(AuraShape.self, forKey: .shape)
    }

    /// Age on whichever clock is younger. A negative uptime delta means the Mac
    /// rebooted since the entry was written, so the wall clock is all we have.
    public func ageSeconds(now: Double, uptime: Double = ProcessInfo.processInfo.systemUptime) -> Double {
        let wallAge = now - createdAt
        guard let uptimeAtCreatedAt else { return wallAge }
        let uptimeAge = uptime - uptimeAtCreatedAt
        guard uptimeAge >= 0 else { return wallAge }
        return min(wallAge, uptimeAge)
    }

    /// Approvals outrank errors, which outrank ordinary completions.
    public static func priority(for agent: String) -> Int {
        switch Preset.canonicalName(agent) {
        case "approval": return 3
        case "error": return 2
        default: return 1
        }
    }

    /// Pointer alerts anchor to the live cursor; after sleep or an away gap the
    /// cursor sits at a stale spot, so revisit replays pointer glows on the bezel
    /// instead of making a returning user hunt for a parked pool of light.
    public static func replayShape(for shape: AuraShape?) -> AuraShape {
        let resolved = shape ?? AuraShape.defaultShape
        return resolved == .pointer ? .bezel : resolved
    }
}

/// Small on-disk queue at `stateDir/pending.json`, capped and deduplicated by agent.
public struct PendingQueue {
    public static let maxEntries = 8
    static let lockName = "pending.lock"

    public let directory: URL

    public var fileURL: URL { directory.appendingPathComponent("pending.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    /// Live entries, highest priority first, newest first within a priority.
    public func all(maxWaitSeconds: Int, now: Double = Date().timeIntervalSince1970) -> [PendingAura] {
        let wait = Double(max(maxWaitSeconds, 0))
        return PendingQueue.sorted(load().filter { $0.ageSeconds(now: now) <= wait })
    }

    public func top(maxWaitSeconds: Int, now: Double = Date().timeIntervalSince1970) -> PendingAura? {
        all(maxWaitSeconds: maxWaitSeconds, now: now).first
    }

    /// Pops the highest-priority entry and drops the rest of the backlog.
    public func takeTopAndClear(maxWaitSeconds: Int, now: Double = Date().timeIntervalSince1970) -> PendingAura? {
        // Fail closed: without the lock a concurrent record() could reinstate the
        // backlog we just cleared, replaying a stale glow twice.
        guard let lock = lockQueue() else { return nil }
        defer { lock.close() }

        guard let top = top(maxWaitSeconds: maxWaitSeconds, now: now) else {
            clearUnlocked()
            return nil
        }
        clearUnlocked()
        return top
    }

    /// Adds (or refreshes) an entry, pruning expired items and keeping the queue capped.
    /// The read-modify-write runs under a short blocking lock so two hooks firing at
    /// the same instant cannot lose each other's glow.
    public func record(
        _ item: PendingAura,
        maxWaitSeconds: Int,
        now: Double = Date().timeIntervalSince1970
    ) throws {
        guard let lock = lockQueue() else { throw CocoaError(.fileLocking) }
        defer { lock.close() }

        let wait = Double(max(maxWaitSeconds, 0))
        let key = Preset.canonicalName(item.agent)
        let live = load().filter { $0.ageSeconds(now: now) <= wait }

        var items = live.filter { Preset.canonicalName($0.agent) != key }
        // Only one entry per canonical agent: the newer event wins.
        let previous = live.first { Preset.canonicalName($0.agent) == key }
        items.append(previous.map { $0.createdAt > item.createdAt ? $0 : item } ?? item)

        items = PendingQueue.sorted(items)
        if items.count > PendingQueue.maxEntries {
            items = Array(items.prefix(PendingQueue.maxEntries))
        }
        try save(items)
    }

    public func clear() {
        let lock = lockQueue()
        defer { lock?.close() }
        clearUnlocked()
    }

    private func clearUnlocked() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: Storage

    /// Short blocking lock around the read-modify-write paths, so two hooks firing at
    /// the same instant cannot lose or resurrect each other's glow. Nil when the lock
    /// cannot be taken at all — callers fail closed rather than racing.
    private func lockQueue() -> FileLockHandle? {
        FileLockHandle.blocking(directory.appendingPathComponent(PendingQueue.lockName))
    }

    private static func sorted(_ items: [PendingAura]) -> [PendingAura] {
        items.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.agent < rhs.agent
        }
    }

    private func load() -> [PendingAura] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([PendingAura].self, from: data)) ?? []
    }

    private func save(_ items: [PendingAura]) throws {
        if items.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(items).write(to: fileURL, options: .atomic)
    }
}

// MARK: - Revisit waiter

/// Watches for wake / unlock and replays the queued glow once the user is back.
public enum RevisitWaiter {
    public static let lockName = "revisit.lock"
    public static let unlockNotification = Notification.Name("com.apple.screenIsUnlocked")

    /// Pure gating rule: never replay onto a locked, sleeping, off-console or
    /// actively presenting session.
    public static func shouldReplay(
        snapshot: PresenceSnapshot,
        wasTriggeredByWakeOrUnlock: Bool,
        idleThresholdSeconds: Int,
        presentationActive: Bool = false
    ) -> Bool {
        if snapshot.isScreenLocked || snapshot.isDisplayAsleep || !snapshot.isOnConsole { return false }
        if presentationActive { return false }
        if wasTriggeredByWakeOrUnlock { return true }
        // The human just moved the mouse or typed.
        return snapshot.idleSeconds < min(5.0, Double(max(idleThresholdSeconds, 1)))
    }

    public static func isWatcherRunning(stateDir: URL) -> Bool {
        FileLockHandle.isHeld(stateDir.appendingPathComponent(lockName))
    }

    /// Blocks until the glow can be replayed, then flashes it. Only one waiter ever
    /// runs: extra hooks see the held lock and exit immediately. `onReplay` replaces
    /// the flash so the wait/replay path can be tested without painting the screen.
    @discardableResult
    public static func watchAndReplay(
        stateDir: URL,
        maxWaitSeconds: Int,
        idleThresholdSeconds: Int,
        presence: PresenceProvider = LivePresenceProvider(),
        onReplay: ((PendingAura) -> Void)? = nil,
        isPresentationActive: () -> Bool = { OverlayEtiquette.livePresentationActive() }
    ) -> Int32 {
        guard let lock = FileLockHandle(url: stateDir.appendingPathComponent(lockName)) else { return 0 }
        defer { lock.close() }
        switch lock.attemptLock() {
        case .acquired:
            break
        case .busy, .failed:
            return 0
        }
        defer { lock.unlock() }

        let queue = PendingQueue(directory: stateDir)
        let maxWait = max(maxWaitSeconds, 0)
        guard queue.top(maxWaitSeconds: maxWait) != nil else { return 0 }

        let signals = WakeSignals()
        defer { signals.stop() }

        let deadline = Date().addingTimeInterval(Double(maxWait))
        while !CancelFlag.shared.isCancelled {
            guard queue.top(maxWaitSeconds: maxWait) != nil else { return 0 }
            if shouldReplay(
                snapshot: presence.snapshot(),
                wasTriggeredByWakeOrUnlock: signals.triggered,
                idleThresholdSeconds: idleThresholdSeconds,
                presentationActive: isPresentationActive()
            ) {
                // Let the unlock / wake animation settle before painting.
                guard settle(seconds: 0.35) else { return 0 }
                guard let item = queue.takeTopAndClear(maxWaitSeconds: maxWait) else { return 0 }
                if let onReplay {
                    onReplay(item)
                } else {
                    _ = ScreenEdgeGlowActuator().flash(
                        .init(
                            colorHex: item.colorHex,
                            colors: item.colors,
                            durationMs: item.durationMs,
                            display: item.display,
                            agent: item.agent,
                            motionStyle: AuraMotionStyle.resolve(preset: item.agent),
                            // Every production caller injects a config-aware
                            // `onReplay`, so this default only covers a legacy
                            // queue entry replayed by a bare waiter.
                            shape: PendingAura.replayShape(for: item.shape)
                        )
                    )
                }
                return 0
            }
            if Date() >= deadline { break }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.5))
        }
        return 0
    }

    /// Sleeps in short slices so SIGINT/SIGTERM still cancel promptly.
    private static func settle(seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if CancelFlag.shared.isCancelled { return false }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        return !CancelFlag.shared.isCancelled
    }
}

/// Wake / unlock notifications for the waiter, owned by one small object so the
/// observers are always removed again.
final class WakeSignals: @unchecked Sendable {
    private let workspaceCenter: NotificationCenter
    private let distributedCenter: DistributedNotificationCenter
    private var observers: [NSObjectProtocol] = []
    private let lock = NSLock()
    private var fired = false

    init(
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributedCenter: DistributedNotificationCenter = .default()
    ) {
        self.workspaceCenter = workspaceCenter
        self.distributedCenter = distributedCenter

        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(workspaceCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.mark()
            })
        }
        observers.append(distributedCenter.addObserver(
            forName: RevisitWaiter.unlockNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.mark()
        })
    }

    deinit {
        stop()
    }

    var triggered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fired
    }

    func mark() {
        lock.lock()
        fired = true
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let tokens = observers
        observers = []
        lock.unlock()
        for token in tokens {
            workspaceCenter.removeObserver(token)
            distributedCenter.removeObserver(token)
        }
    }
}
