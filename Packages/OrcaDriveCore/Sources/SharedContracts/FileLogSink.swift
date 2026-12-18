import Foundation

/// Rotating plain-text log file, in addition to OSLog.
///
/// OSLog has no user-visible directory, so a bounded text log lives next to it
/// for support ("打开日志目录"). Lock-protected: logging is synchronous and must
/// stay ordered without blocking callers on an actor hop.
public final class FileLogSink: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var directory: URL
        public var fileName: String
        public var maxFileSize: Int
        public var maxArchivedFiles: Int
        /// nil follows the shared runtime setting.
        public var minimumLevel: LogLevel?

        public init(
            directory: URL,
            fileName: String = "orcadrive.log",
            maxFileSize: Int = 2 * 1024 * 1024,
            maxArchivedFiles: Int = 3,
            minimumLevel: LogLevel? = nil
        ) {
            self.directory = directory
            self.fileName = fileName
            self.maxFileSize = maxFileSize
            self.maxArchivedFiles = maxArchivedFiles
            self.minimumLevel = minimumLevel
        }
    }

    public let configuration: Configuration

    private let lock = NSLock()
    private var handle: FileHandle?
    private var writtenBytes = 0
    private let formatter: ISO8601DateFormatter

    public init(configuration: Configuration) throws {
        self.configuration = configuration
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.formatter = formatter

        try FileManager.default.createDirectory(
            at: configuration.directory, withIntermediateDirectories: true
        )
        let url = configuration.directory.appendingPathComponent(configuration.fileName)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        self.handle = handle
        self.writtenBytes = Int((try? handle.offset()) ?? 0)
    }

    /// Default location: the shared App Group so app, extension and agent
    /// write to one directory.
    public static func defaultDirectory() -> URL {
        if let identifier = SharedContainer.identifier(),
            let shared = SharedContainer.sharedDirectory(identifier: identifier)
        {
            return shared.appendingPathComponent("Logs", isDirectory: true)
        }
        let base =
            FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Logs/OrcaDrive", isDirectory: true)
    }

    public var logDirectory: URL {
        configuration.directory
    }

    public var currentLogURL: URL {
        configuration.directory.appendingPathComponent(configuration.fileName)
    }

    public func append(level: LogLevel, category: String, message: String) {
        lock.lock()
        defer { lock.unlock() }

        let minimum = configuration.minimumLevel ?? LogSettings.currentLevel()
        guard level >= minimum, let handle else {
            return
        }

        let line = "\(formatter.string(from: Date())) [\(level)] [\(category)] \(message)\n"
        let data = Data(line.utf8)
        rotateIfNeeded(incoming: data.count)
        try? handle.write(contentsOf: data)
        writtenBytes += data.count
    }

    private func rotateIfNeeded(incoming: Int) {
        guard writtenBytes + incoming > configuration.maxFileSize else {
            return
        }
        guard let handle else {
            return
        }
        try? handle.synchronize()
        try? handle.close()
        self.handle = nil

        let fileManager = FileManager.default
        let base = currentLogURL
        // Shift archives: .3 <- .2 <- .1 <- current
        for index in stride(from: configuration.maxArchivedFiles, through: 1, by: -1) {
            let target = base.appendingPathExtension("\(index)")
            try? fileManager.removeItem(at: target)
            let source =
                index == 1
                ? base
                : base.appendingPathExtension("\(index - 1)")
            if fileManager.fileExists(atPath: source.path) {
                try? fileManager.moveItem(at: source, to: target)
            }
        }
        fileManager.createFile(atPath: base.path, contents: nil)
        if let reopened = try? FileHandle(forWritingTo: base) {
            self.handle = reopened
            writtenBytes = 0
        }
    }

    public func flush() {
        lock.lock()
        defer { lock.unlock() }
        try? handle?.synchronize()
    }
}

/// Process-wide sink installation (one per app/extension/agent process).
public enum FileLogSinkRegistry {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var sink: FileLogSink?
    }

    private static let box = Box()

    public static var shared: FileLogSink? {
        box.lock.lock()
        defer { box.lock.unlock() }
        return box.sink
    }

    public static func install(_ sink: FileLogSink?) {
        box.lock.lock()
        defer { box.lock.unlock() }
        box.sink = sink
    }
}
