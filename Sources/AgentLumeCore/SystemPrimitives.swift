import Foundation
import Darwin

// MARK: - Ephemeral flock helper

enum LockAttempt {
    case acquired
    case busy
    case failed(Int32)
}

/// A non-blocking `flock` handle. Locks die with the file descriptor, so a crashed
/// hook never leaves a stale lock behind (unlike pid files).
final class FileLockHandle {
    private var descriptor: Int32
    private var locked = false

    init?(url: URL, create: Bool = true) {
        if create {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        }
        let fd = create ? open(url.path, O_CREAT | O_RDWR, 0o644) : open(url.path, O_RDWR)
        guard fd >= 0 else { return nil }
        descriptor = fd
    }

    deinit {
        close()
    }

    func attemptLock() -> LockAttempt {
        guard descriptor >= 0 else { return .failed(EBADF) }
        if locked { return .acquired }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            locked = true
            return .acquired
        }
        let code = errno
        return code == EWOULDBLOCK ? .busy : .failed(code)
    }

    /// Blocks until the lock is free. Only for short read-modify-write sections:
    /// the kernel drops the lock if the holder dies.
    @discardableResult
    func lockBlocking() -> Bool {
        guard descriptor >= 0 else { return false }
        if locked { return true }
        guard flock(descriptor, LOCK_EX) == 0 else { return false }
        locked = true
        return true
    }

    func unlock() {
        guard locked, descriptor >= 0 else { return }
        _ = flock(descriptor, LOCK_UN)
        locked = false
    }

    func close() {
        guard descriptor >= 0 else { return }
        unlock()
        _ = Darwin.close(descriptor)
        descriptor = -1
    }

    /// True when some other process (or handle) currently holds the lock.
    /// Read-only: a missing lock file means nobody is running.
    static func isHeld(_ url: URL) -> Bool {
        guard let handle = FileLockHandle(url: url, create: false) else { return false }
        defer { handle.close() }
        switch handle.attemptLock() {
        case .busy:
            return true
        case .acquired:
            handle.unlock()
            return false
        case .failed:
            return false
        }
    }

    /// Takes a short blocking lock, or nil when the handle cannot be created or
    /// the lock cannot be taken at all. Callers fail closed instead of racing a
    /// concurrent read-modify-write.
    static func blocking(_ url: URL) -> FileLockHandle? {
        guard let handle = FileLockHandle(url: url) else { return nil }
        guard handle.lockBlocking() else {
            handle.close()
            return nil
        }
        return handle
    }
}

// MARK: - Process identity

/// Read-only probes that decide whether a recorded pid is still the process that
/// wrote it. Pid reuse after a crash or reboot is the failure mode these guard
/// against, so every lookup is best-effort and answers nil rather than guessing.
enum ProcessIdentity {
    /// True while `pid` exists. EPERM means the process exists but belongs to
    /// another user, which still counts as alive.
    static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Short process name (`p_comm`) through the public `sysctl` interface.
    /// Returns nil when the pid is gone or unreadable.
    static func commandName(of pid: Int32) -> String? {
        guard pid > 1 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        return withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    /// Absolute path of a running process, used to confirm a pid is still our holder.
    static func processPath(pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096) // PROC_PIDPATHINFO_MAXSIZE
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(bytes: buffer[0..<Int(length)], encoding: .utf8)
    }

    /// True when `path` is an agent-lume executable of any capitalisation.
    static func isOurExecutable(path: String) -> Bool {
        let name = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        return name == SetupCommand.binaryName
    }
}
