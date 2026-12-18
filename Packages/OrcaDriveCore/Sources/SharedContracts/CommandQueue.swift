import Domain
import Foundation

/// File-based request/response channel between the File Provider extension
/// and the app, through the App Group container.
///
/// The extension cannot look up the app's embedded XPC service by name
/// ("No such process"), so requests travel as files:
///
/// ```
/// <group>/Commands/<request ULID>.request.json
/// <group>/Commands/<request ULID>.response.json
/// ```
///
/// Writes are atomic (temp file + rename): a reader never sees a half file.
public struct CommandQueue: Sendable {
    public struct Configuration: Sendable {
        public var directory: URL
        public var pollInterval: TimeInterval
        public var responseTimeout: TimeInterval

        public init(
            directory: URL,
            pollInterval: TimeInterval = 0.05,
            responseTimeout: TimeInterval = 3600
        ) {
            self.directory = directory
            self.pollInterval = pollInterval
            self.responseTimeout = responseTimeout
        }
    }

    public enum QueueError: Swift.Error, Sendable, Equatable {
        case unavailable
        case timedOut
        case malformed
    }

    private let configuration: Configuration

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    public var directory: URL {
        configuration.directory
    }

    /// Client side: writes the request and waits for the response.
    public func send(_ request: AgentRequest) async throws -> AgentResponse {
        try ensureDirectory()
        let id = ULID.generate()
        let requestURL = Self.requestURL(directory: configuration.directory, id: id)
        let responseURL = Self.responseURL(directory: configuration.directory, id: id)

        let encoded = try AgentCodec.encodeRequest(
            AgentRequest(id: id, command: request.command)
        )
        try writeAtomically(encoded, to: requestURL)

        let deadline = Date().addingTimeInterval(configuration.responseTimeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: responseURL) {
                try? FileManager.default.removeItem(at: responseURL)
                do {
                    return try AgentCodec.decodeResponse(data)
                } catch {
                    throw QueueError.malformed
                }
            }
            try await Task.sleep(nanoseconds: UInt64(configuration.pollInterval * 1_000_000_000))
        }
        try? FileManager.default.removeItem(at: requestURL)
        throw QueueError.timedOut
    }

    /// Server side: pending requests, oldest first.
    public func pendingRequests() throws -> [(id: ULID, url: URL)] {
        try ensureDirectory()
        let files = try FileManager.default.contentsOfDirectory(
            at: configuration.directory, includingPropertiesForKeys: nil
        )
        return
            files
            .filter { $0.lastPathComponent.hasSuffix(".request.json") }
            .compactMap { url -> (ULID, URL)? in
                let name = url.lastPathComponent
                let idPart = String(name.prefix(while: { $0 != "." }))
                guard let id = ULID(idPart) else {
                    return nil
                }
                return (id, url)
            }
            .sorted { $0.0 < $1.0 }
    }

    /// Server side: writes the response for a request.
    public func respond(to id: ULID, with response: AgentResponse) throws {
        let data = try AgentCodec.encodeResponse(response)
        try writeAtomically(
            data, to: Self.responseURL(directory: configuration.directory, id: id)
        )
    }

    /// Server side: drops a request that was answered or is unreadable.
    public func finish(_ id: ULID) {
        try? FileManager.default.removeItem(
            at: Self.requestURL(directory: configuration.directory, id: id)
        )
    }

    /// Removes stale files older than the given age (crash leftovers).
    public func prune(olderThan age: TimeInterval) {
        guard
            let files = try? FileManager.default.contentsOfDirectory(
                at: configuration.directory, includingPropertiesForKeys: [.contentModificationDateKey]
            )
        else {
            return
        }
        let cutoff = Date().addingTimeInterval(-age)
        for file in files {
            let modified =
                (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            if modified < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    // MARK: - Internals

    public static func requestURL(directory: URL, id: ULID) -> URL {
        directory.appendingPathComponent("\(id.description).request.json")
    }

    public static func responseURL(directory: URL, id: ULID) -> URL {
        directory.appendingPathComponent("\(id.description).response.json")
    }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(
            at: configuration.directory, withIntermediateDirectories: true
        )
    }

    private func writeAtomically(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(ULID.generate().description).tmp")
        try data.write(to: temporary, options: .atomic)
        // rename replaces the destination atomically on the same volume
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: temporary, to: url)
    }
}
