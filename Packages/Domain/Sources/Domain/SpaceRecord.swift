import Foundation

/// One logical drive space: a root Telegram channel plus its local projection.
public struct SpaceRecord: Hashable, Codable, Sendable {
    /// Same value as the root `DriveItem` ID of the space.
    public let spaceID: DriveItemID
    public let accountID: DriveAccountID?
    /// TDLib chat ID of the root channel.
    public let rootPeerID: RemotePeerID
    public let title: String
    /// Legacy marker, e.g. `#teledisco-v1`.
    public let marker: String?
    public let remoteRevision: Int64
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        spaceID: DriveItemID,
        accountID: DriveAccountID? = nil,
        rootPeerID: RemotePeerID,
        title: String,
        marker: String? = nil,
        remoteRevision: Int64 = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.spaceID = spaceID
        self.accountID = accountID
        self.rootPeerID = rootPeerID
        self.title = title
        self.marker = marker
        self.remoteRevision = remoteRevision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public protocol SpaceRepository: Sendable {
    func upsert(_ space: SpaceRecord) async throws
    func spaces() async throws -> [SpaceRecord]
    func space(id: DriveItemID) async throws -> SpaceRecord?
    func removeSpace(id: DriveItemID) async throws
}
