import Domain
import Foundation

/// Durable change record used by File Provider change enumeration.
///
/// The change log is part of the local projection, not the remote protocol.
/// File Provider sync anchors point at these sequences, and an anchor may only
/// advance after the corresponding changes are persisted (docs/06 §6, docs/09 §4).
public struct SyncChange: Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case upsert
        case delete
    }

    public let sequence: Int64
    public let itemID: DriveItemID
    public let kind: Kind
    public let changedAt: Date

    public init(sequence: Int64, itemID: DriveItemID, kind: Kind, changedAt: Date) {
        self.sequence = sequence
        self.itemID = itemID
        self.kind = kind
        self.changedAt = changedAt
    }
}

public protocol ChangeLog: Sendable {
    func currentChangeSequence() async throws -> Int64
    func changes(after sequence: Int64, limit: Int) async throws -> [SyncChange]
}
