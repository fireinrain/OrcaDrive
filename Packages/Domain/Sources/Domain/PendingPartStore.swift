import Foundation

/// Persists each remote part as soon as it is confirmed, so a crash between
/// upload and index commit can be reconciled (docs/08 §9, docs/21 §8).
public protocol PendingPartStore: Sendable {
    func record(_ part: RemotePart, for operationID: OperationID) async throws
    func parts(for operationID: OperationID) async throws -> [RemotePart]
    func clearParts(for operationID: OperationID) async throws
}

/// Checks whether a remote message still exists.
public protocol RemoteMessageProbing: Sendable {
    func exists(peer: PeerIdentity, messageID: RemoteMessageID) async throws -> Bool
}
