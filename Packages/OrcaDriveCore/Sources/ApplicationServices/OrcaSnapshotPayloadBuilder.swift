import Domain
import Foundation
import IndexStore

/// Builds the OrcaDrive protocol snapshot payload (ADR-007).
///
/// The remote index stores a full-state snapshot per revision; multi-device
/// merging happens locally before publishing.
public struct OrcaSnapshotPayloadBuilder: RemoteIndexPayloadBuilder {
    public init() {}

    public func makeSnapshot(
        revision: Revision,
        base: RemoteIndexSnapshot,
        items: [DriveItem]
    ) throws -> RemoteIndexSnapshot {
        let ordered = items.sorted { $0.id.rawValue < $1.id.rawValue }
        let snapshot = IndexSnapshot(
            revision: revision.rawValue,
            items: ordered,
            tombstones: ordered.filter { $0.status == .tombstoned }.map(\.id)
        )
        return RemoteIndexSnapshot(
            revision: revision,
            payload: try JSONEncoder().encode(snapshot)
        )
    }
}
