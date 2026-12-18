import Foundation

/// One Telegram document message that carries a slice of a logical file.
///
/// `partIndex`, `logicalOffset` and `logicalSize` describe the part's place in
/// the logical file. The remote locator (`peer` + `messageID`) is the durable
/// cross-device reference; `fileUniqueID` is a hint only, and TDLib local file
/// IDs are never persisted here (docs/04 §7, docs/09 §2).
public struct RemotePart: Hashable, Codable, Sendable {
    public let partID: PartID
    public let partIndex: Int
    public let logicalOffset: Int64
    public let logicalSize: Int64
    public let peer: PeerIdentity
    public let messageID: RemoteMessageID
    public let fileUniqueID: String?
    public let remoteContentHash: Data?
    /// Legacy AES-CTR IV (base64) of this part, from the old index `cx` field.
    /// Only meaningful for legacy-encrypted files.
    public let ctrEncryptionIV: String?

    public init(
        partID: PartID = PartID(),
        partIndex: Int,
        logicalOffset: Int64,
        logicalSize: Int64,
        peer: PeerIdentity,
        messageID: RemoteMessageID,
        fileUniqueID: String? = nil,
        remoteContentHash: Data? = nil,
        ctrEncryptionIV: String? = nil
    ) {
        self.partID = partID
        self.partIndex = partIndex
        self.logicalOffset = logicalOffset
        self.logicalSize = logicalSize
        self.peer = peer
        self.messageID = messageID
        self.fileUniqueID = fileUniqueID
        self.remoteContentHash = remoteContentHash
        self.ctrEncryptionIV = ctrEncryptionIV
    }

    /// Exclusive end offset, or `nil` on overflow.
    public var logicalEndOffset: Int64? {
        let (end, overflow) = logicalOffset.addingReportingOverflow(logicalSize)
        return overflow ? nil : end
    }
}

/// Validated, ordered part list of one logical file.
///
/// Invariants (docs/05 §5):
/// - part indices are consecutive starting at 0;
/// - logical ranges are contiguous, non-overlapping and gap-free, starting at 0;
/// - the total size equals `logicalSize`;
/// - part IDs and remote locators are unique.
///
/// Empty files are the documented special case: either no part, or a single
/// zero-length part. Which representation the legacy protocol uses still
/// requires source audit / fixture verification.
public struct PartManifest: Hashable, Sendable {
    public let logicalSize: Int64
    public let parts: [RemotePart]

    public init(logicalSize: Int64, parts: [RemotePart]) throws {
        guard logicalSize >= 0 else {
            throw DriveError.invalidPartManifest
        }

        var seenPartIDs = Set<PartID>()
        var seenLocators = Set<RemoteLocatorKey>()
        var expectedOffset: Int64 = 0

        for (expectedIndex, part) in parts.enumerated() {
            guard part.partIndex == expectedIndex, part.logicalSize >= 0 else {
                throw DriveError.invalidPartManifest
            }
            guard part.logicalOffset == expectedOffset else {
                // Covers both gaps and overlaps.
                throw DriveError.invalidPartManifest
            }
            guard let end = part.logicalEndOffset else {
                throw DriveError.invalidPartManifest
            }
            guard seenPartIDs.insert(part.partID).inserted else {
                throw DriveError.invalidPartManifest
            }
            let locator = RemoteLocatorKey(peer: part.peer, messageID: part.messageID)
            guard seenLocators.insert(locator).inserted else {
                throw DriveError.invalidPartManifest
            }
            expectedOffset = end
        }

        if logicalSize == 0 {
            guard parts.count <= 1, parts.allSatisfy({ $0.logicalSize == 0 }) else {
                throw DriveError.invalidPartManifest
            }
        } else {
            guard expectedOffset == logicalSize,
                parts.allSatisfy({ $0.logicalSize > 0 })
            else {
                throw DriveError.invalidPartManifest
            }
        }

        self.logicalSize = logicalSize
        self.parts = parts
    }
}

/// Uniqueness key for a remote message locator.
struct RemoteLocatorKey: Hashable, Sendable {
    let peer: PeerIdentity
    let messageID: RemoteMessageID
}
