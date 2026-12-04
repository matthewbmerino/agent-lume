/// Hermetic fixtures shared by every domain file: temp home / state
/// directories, JSON readers and an in-memory SQLite session table.

import Foundation
import Darwin
import SQLite3
import AppKit
import AgentLumeCore

extension TestSpec {
    static func createHermesTestDB(at url: URL, rows: [(String, String, String?)]) -> Bool {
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

    static func makeHome() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-lume-setup-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func cleanup(_ home: URL) {
        try? FileManager.default.removeItem(at: home)
    }

    /// Isolated state directory for queue / lease / lock tests.
    static func makeTempDir(_ label: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-lume-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func removeTempDir(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func makeDirectory(_ relative: String, in home: URL) {
        try? FileManager.default.createDirectory(
            at: home.appendingPathComponent(relative),
            withIntermediateDirectories: true
        )
    }

    static func writeHome(_ relative: String, _ text: String, in home: URL) {
        let url = home.appendingPathComponent(relative)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func readHome(_ relative: String, in home: URL) -> String? {
        try? String(contentsOf: home.appendingPathComponent(relative), encoding: .utf8)
    }

    static func existsHome(_ relative: String, in home: URL) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(relative).path)
    }

    static func jsonObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return any as? [String: Any]
    }

    /// Every "command" string anywhere in a JSON tree.
    static func commands(_ value: Any?) -> [String] {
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
struct MockPresence: PresenceProvider {
    var snapshotValue: PresenceSnapshot
    func snapshot() -> PresenceSnapshot { snapshotValue }
}

struct MockPower: PowerProvider {
    var snapshotValue: PowerSnapshot
    func snapshot() -> PowerSnapshot { snapshotValue }
}

/// Counts assertion traffic without touching IOPM.
final class MockAssertion: PowerAssertion {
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
