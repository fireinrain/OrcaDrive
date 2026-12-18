import Domain
import Foundation

/// Bounded copy into the App Group staging directory.
///
/// Large payloads never travel through one XPC `Data` argument: the sender
/// stages the file in the shared container and only sends the path, which the
/// receiver validates before reading (docs/17 §5).
public struct StagingArea: Sendable {
    public let directory: URL
    private let chunkSize: Int

    public init(directory: URL, chunkSize: Int = 1024 * 1024) {
        self.directory = directory
        self.chunkSize = max(4096, chunkSize)
    }

    /// Copies `sourceURL` into staging in bounded chunks.
    /// Returns the staged path and exact byte count.
    public func stage(fileAt sourceURL: URL) throws -> (path: String, byteCount: Int64) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("\(ULID.generate().description).staged")
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let target: FileHandle
        do {
            target = try FileHandle(forWritingTo: destination)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        guard let input = try? FileHandle(forReadingFrom: sourceURL) else {
            try? target.close()
            try? FileManager.default.removeItem(at: destination)
            throw CocoaError(.fileNoSuchFile)
        }

        var written: Int64 = 0
        do {
            while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
                try target.write(contentsOf: chunk)
                written += Int64(chunk.count)
            }
            try input.close()
            try target.close()
        } catch {
            try? input.close()
            try? target.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return (destination.path, written)
    }

    public func remove(path: String) {
        // Only files inside the staging directory are ever removed.
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard standardized.hasPrefix(directory.standardizedFileURL.path + "/") else {
            return
        }
        try? FileManager.default.removeItem(atPath: standardized)
    }
}
