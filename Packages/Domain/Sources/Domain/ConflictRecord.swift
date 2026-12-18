import Foundation

public struct ConflictID: Hashable, Codable, Sendable, RawRepresentable {
    public let rawValue: ULID

    public init(rawValue: ULID) { self.rawValue = rawValue }
    public init() { self.rawValue = ULID.generate() }
}

/// A field-level merge conflict between local and remote revisions.
///
/// `localItem`/`remoteItem`/`fields` extend the draft schema in docs/09 §2:
/// without the snapshots a conflict could be detected but never resolved.
public struct ConflictRecord: Hashable, Codable, Sendable {
    public enum Resolution: String, Codable, Sendable, CaseIterable {
        case unresolved
        case keepLocal
        case keepRemote
        case keepBoth
    }

    public let conflictID: ConflictID
    public let itemID: DriveItemID
    public let baseRevision: Revision?
    public let localRevision: Revision
    public let remoteRevision: Revision
    public var resolution: Resolution
    public let fields: [String]
    public let localItem: DriveItem
    public let remoteItem: DriveItem
    public let createdAt: Date

    public init(
        conflictID: ConflictID = ConflictID(),
        itemID: DriveItemID,
        baseRevision: Revision?,
        localRevision: Revision,
        remoteRevision: Revision,
        resolution: Resolution = .unresolved,
        fields: [String],
        localItem: DriveItem,
        remoteItem: DriveItem,
        createdAt: Date = Date()
    ) {
        self.conflictID = conflictID
        self.itemID = itemID
        self.baseRevision = baseRevision
        self.localRevision = localRevision
        self.remoteRevision = remoteRevision
        self.resolution = resolution
        self.fields = fields
        self.localItem = localItem
        self.remoteItem = remoteItem
        self.createdAt = createdAt
    }
}

public protocol ConflictRepository: Sendable {
    func upsert(_ conflict: ConflictRecord) async throws
    func conflicts(includeResolved: Bool) async throws -> [ConflictRecord]
    func conflict(id: ConflictID) async throws -> ConflictRecord?
    func remove(id: ConflictID) async throws
}
