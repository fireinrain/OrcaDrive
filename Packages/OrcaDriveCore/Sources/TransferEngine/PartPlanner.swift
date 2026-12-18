import Domain
import Foundation

/// Splits a logical file into Telegram part ranges.
///
/// `maxPartSize` is a runtime configuration value, never a hardcoded claim
/// about Telegram's limits (AGENTS.md §6, docs/08 §5).
public struct PartPlanner: Sendable {
    public let maxPartSize: Int64

    public init(maxPartSize: Int64) throws {
        guard maxPartSize > 0 else {
            throw DriveError.invalidRange
        }
        self.maxPartSize = maxPartSize
    }

    /// Contiguous, non-overlapping ranges covering `logicalSize`.
    ///
    /// An empty file yields no ranges: the remote representation of empty
    /// files is still pending TDLib verification (docs/08 §5).
    public func plan(logicalSize: Int64) throws -> [ByteRange] {
        guard logicalSize >= 0 else {
            throw DriveError.invalidRange
        }
        guard logicalSize > 0 else {
            return []
        }

        var ranges: [ByteRange] = []
        var offset: Int64 = 0
        while offset < logicalSize {
            let length = min(maxPartSize, logicalSize - offset)
            ranges.append(try ByteRange(offset: offset, length: length))
            offset += length
        }
        return ranges
    }
}

enum DataSlicing {
    /// Validated slice of an in-memory buffer.
    ///
    /// `Int64` → `Int` conversions are safe on 64-bit macOS, and the range is
    /// validated against the buffer first.
    static func slice(_ data: Data, range: ByteRange) throws -> Data {
        try range.validate(fileSize: Int64(data.count))
        return data.subdata(in: Int(range.offset)..<Int(range.endOffset))
    }
}
