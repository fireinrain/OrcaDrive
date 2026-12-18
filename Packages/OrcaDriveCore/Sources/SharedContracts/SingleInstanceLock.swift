import Foundation

/// Process-wide exclusive lock so only one OrcaDrive instance owns TDLib.
///
/// A menu bar app keeps running when its window closes; launching it again
/// would create a second agent competing for the same TDLib database and hang
/// every request.
public final class SingleInstanceLock: @unchecked Sendable {
    public static let shared = SingleInstanceLock()

    private let lock = NSLock()
    private var fileDescriptor: Int32 = -1

    public init() {}

    /// Returns true when this process holds the lock (or already held it).
    public func acquire(at url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if fileDescriptor >= 0 {
            return true
        }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let descriptor = open(url.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else {
            return false
        }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            fileDescriptor = descriptor
            return true
        }
        close(descriptor)
        return false
    }

    public func release() {
        lock.lock()
        defer { lock.unlock() }
        if fileDescriptor >= 0 {
            flock(fileDescriptor, LOCK_UN)
            close(fileDescriptor)
            fileDescriptor = -1
        }
    }

    /// Default location: the App Group so every process sees the same lock.
    public static func defaultLockURL() -> URL {
        let directory: URL
        if let identifier = SharedContainer.identifier(),
            let shared = SharedContainer.sharedDirectory(identifier: identifier)
        {
            directory = shared
        } else {
            let base =
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            directory = base.appendingPathComponent("OrcaDrive", isDirectory: true)
        }
        return directory.appendingPathComponent("instance.lock")
    }
}
