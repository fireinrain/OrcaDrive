/// A slice of a requested logical range that maps onto one remote part.
///
/// `remoteOffset` is the offset inside the Telegram document message;
/// `logicalOffset` is the offset inside the logical file (docs/17 §6).
public struct PartSlice: Hashable, Sendable {
    public let partID: PartID
    public let remoteOffset: Int64
    public let length: Int64
    public let logicalOffset: Int64

    public init(partID: PartID, remoteOffset: Int64, length: Int64, logicalOffset: Int64) {
        self.partID = partID
        self.remoteOffset = remoteOffset
        self.length = length
        self.logicalOffset = logicalOffset
    }
}

/// Pure range → part mapping. Implementations perform no IO and are
/// independently fuzz-testable (docs/17 §6).
public protocol PartRangeMapping: Sendable {
    func slices(for range: ByteRange, in manifest: PartManifest) throws -> [PartSlice]
}

public struct DefaultPartRangeMapping: PartRangeMapping {
    public init() {}

    public func slices(for range: ByteRange, in manifest: PartManifest) throws -> [PartSlice] {
        try range.validate(fileSize: manifest.logicalSize)
        guard range.length > 0 else {
            return []
        }

        let lower = range.offset
        let upper = range.endOffset
        var slices: [PartSlice] = []
        var covered: Int64 = 0

        for part in manifest.parts {
            guard let partEnd = part.logicalEndOffset else {
                throw DriveError.corruptPartManifest
            }
            if partEnd <= lower {
                continue
            }
            if part.logicalOffset >= upper {
                break
            }

            let sliceStart = max(lower, part.logicalOffset)
            let sliceEnd = min(upper, partEnd)
            let length = sliceEnd - sliceStart
            guard length > 0 else {
                continue
            }

            let localStart = sliceStart - part.logicalOffset
            slices.append(
                PartSlice(
                    partID: part.partID,
                    remoteOffset: localStart,
                    length: length,
                    logicalOffset: sliceStart
                )
            )
            covered += length
        }

        guard covered == range.length else {
            // Manifest and request disagree: never pad with zeros.
            throw DriveError.corruptPartManifest
        }
        return slices
    }
}
