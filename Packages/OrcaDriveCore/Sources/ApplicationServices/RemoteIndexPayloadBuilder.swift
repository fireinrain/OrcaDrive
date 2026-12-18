import Domain
import Foundation
import IndexStore

/// Builds the remote index payload for a set of local items.
///
/// Kept abstract so the same `FileUseCase` can run against opaque test
/// encodings or the real legacy Tele2Drive JSON.
public protocol RemoteIndexPayloadBuilder: Sendable {
    func makeSnapshot(revision: Revision, base: RemoteIndexSnapshot, items: [DriveItem]) throws -> RemoteIndexSnapshot
}

/// Opaque JSON encoding used by the in-memory skeleton and tests.
/// This is **not** the Tele2Drive schema and must never be published to a
/// real channel.
public struct OpaqueJSONIndexBuilder: RemoteIndexPayloadBuilder {
    public init() {}

    public func makeSnapshot(revision: Revision, base: RemoteIndexSnapshot, items: [DriveItem]) throws
        -> RemoteIndexSnapshot
    {
        let ordered = items.sorted { $0.id.rawValue.description < $1.id.rawValue.description }
        return RemoteIndexSnapshot(revision: revision, payload: try JSONEncoder().encode(ordered))
    }
}
