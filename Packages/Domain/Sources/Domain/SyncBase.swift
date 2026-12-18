import Foundation

/// Last synchronized remote state of one space, used as the common base for
/// three-way merges.
public struct SyncBaseSnapshot: Hashable, Codable, Sendable {
    public let spaceID: DriveItemID
    public let revision: Revision
    public let items: [DriveItem]
    public let savedAt: Date

    public init(spaceID: DriveItemID, revision: Revision, items: [DriveItem], savedAt: Date = Date()) {
        self.spaceID = spaceID
        self.revision = revision
        self.items = items
        self.savedAt = savedAt
    }
}

public protocol SyncBaseStoring: Sendable {
    func saveBase(_ snapshot: SyncBaseSnapshot) async throws
    func base(for spaceID: DriveItemID) async throws -> SyncBaseSnapshot?
    func clearBase(for spaceID: DriveItemID) async throws
}
