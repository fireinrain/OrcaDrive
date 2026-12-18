import Foundation

/// Half-open byte range `[offset, offset + length)` inside a logical file.
///
/// Construction rejects negative values and `Int64` overflow so downstream
/// arithmetic can rely on the invariant (docs/08 §7, docs/21 §6).
public struct ByteRange: Hashable, Sendable {
    public let offset: Int64
    public let length: Int64

    public init(offset: Int64, length: Int64) throws {
        guard offset >= 0, length >= 0 else {
            throw DriveError.invalidRange
        }
        let (_, overflow) = offset.addingReportingOverflow(length)
        guard !overflow else {
            throw DriveError.invalidRange
        }
        self.offset = offset
        self.length = length
    }

    /// Exclusive upper bound. Safe because `init` rejects overflow.
    public var endOffset: Int64 {
        offset + length
    }

    public var isEmpty: Bool {
        length == 0
    }

    /// Checks the range against a logical file size: `0 <= offset <= end <= fileSize`.
    public func validate(fileSize: Int64) throws {
        guard fileSize >= 0, endOffset <= fileSize else {
            throw DriveError.invalidRange
        }
    }

    public func contains(_ other: ByteRange) -> Bool {
        offset <= other.offset && other.endOffset <= endOffset
    }

    /// Intersection with another range, or `nil` when they do not overlap.
    public func intersection(with other: ByteRange) -> ByteRange? {
        let lower = max(offset, other.offset)
        let upper = min(endOffset, other.endOffset)
        guard lower < upper else {
            return nil
        }
        // Bounds are proven valid above; force-free construction.
        return try? ByteRange(offset: lower, length: upper - lower)
    }
}

// MARK: - Codable

extension ByteRange: Codable {
    private enum CodingKeys: String, CodingKey {
        case offset
        case length
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let offset = try container.decode(Int64.self, forKey: .offset)
        let length = try container.decode(Int64.self, forKey: .length)
        do {
            try self.init(offset: offset, length: length)
        } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .length,
                in: container,
                debugDescription: "Invalid byte range: offset \(offset), length \(length)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(offset, forKey: .offset)
        try container.encode(length, forKey: .length)
    }
}
