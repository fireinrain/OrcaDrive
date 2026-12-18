import Foundation

public enum DriveItemKind: String, Codable, Sendable, CaseIterable {
    case file
    case directory
}

public enum ItemSyncStatus: String, Codable, Sendable, CaseIterable {
    case current
    case pending
    case conflicted
    case remoteMissing
    case tombstoned
}

/// Non-secret encryption metadata only.
///
/// Plaintext keys, passphrases and TDLib database keys belong in Keychain
/// (AGENTS.md §8). This descriptor may hold the *wrapped* key envelope that
/// the legacy protocol stores in the index.
public struct EncryptionDescriptor: Hashable, Codable, Sendable {
    public enum Format: String, Codable, Sendable, CaseIterable {
        case legacyCTR
        case v2AEAD
    }

    public let format: Format
    public let formatVersion: Int
    public let wrappedKeyEnvelope: Data?
    public let chunkSizeHint: Int64?

    public init(
        format: Format,
        formatVersion: Int,
        wrappedKeyEnvelope: Data? = nil,
        chunkSizeHint: Int64? = nil
    ) {
        self.format = format
        self.formatVersion = formatVersion
        self.wrappedKeyEnvelope = wrappedKeyEnvelope
        self.chunkSizeHint = chunkSizeHint
    }
}

/// Logical file or directory as the user sees it.
///
/// The primary key is a stable local ULID, never a filename, Telegram message
/// ID or TDLib file ID (docs/17 §1, docs/21 §2).
public struct DriveItem: Hashable, Codable, Sendable, Identifiable {
    public let id: DriveItemID
    public var parentID: DriveItemID?
    public var kind: DriveItemKind
    public var name: String
    public var normalizedName: String
    public var contentType: String?
    public var logicalSize: Int64?
    public var createdAt: Date?
    public var modifiedAt: Date?
    public var contentVersion: VersionToken
    public var metadataVersion: VersionToken
    public var remoteParts: [RemotePart]
    public var encryption: EncryptionDescriptor?
    public var status: ItemSyncStatus
    /// SHA-256 of the plaintext content, when known. Never uploaded without
    /// the user's explicit policy (docs/09 §2).
    public var contentHash: Data?
    /// Unknown legacy JSON fields, preserved verbatim for round-tripping.
    public var legacyFields: [String: JSONValue]

    public init(
        id: DriveItemID = DriveItemID(),
        parentID: DriveItemID? = nil,
        kind: DriveItemKind,
        name: String,
        normalizedName: String? = nil,
        contentType: String? = nil,
        logicalSize: Int64? = nil,
        createdAt: Date? = nil,
        modifiedAt: Date? = nil,
        contentVersion: VersionToken,
        metadataVersion: VersionToken,
        remoteParts: [RemotePart] = [],
        encryption: EncryptionDescriptor? = nil,
        status: ItemSyncStatus = .current,
        contentHash: Data? = nil,
        legacyFields: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.parentID = parentID
        self.kind = kind
        self.name = name
        self.normalizedName = normalizedName ?? name.precomposedStringWithCanonicalMapping
        self.contentType = contentType
        self.logicalSize = logicalSize
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.contentVersion = contentVersion
        self.metadataVersion = metadataVersion
        self.remoteParts = remoteParts
        self.encryption = encryption
        self.status = status
        self.contentHash = contentHash
        self.legacyFields = legacyFields
    }
}
