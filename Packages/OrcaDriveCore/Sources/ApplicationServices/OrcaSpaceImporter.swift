import Domain
import Foundation

public struct OrcaSpaceImportSummary: Hashable, Sendable {
    public let rootItemID: DriveItemID
    public let itemCount: Int
    public let totalBytes: Int64

    public init(rootItemID: DriveItemID, itemCount: Int, totalBytes: Int64) {
        self.rootItemID = rootItemID
        self.itemCount = itemCount
        self.totalBytes = totalBytes
    }
}

/// Writes a discovered OrcaDrive snapshot into the local projection.
///
/// The snapshot must describe exactly one root directory; multiple or zero
/// roots indicate a corrupt index and are rejected instead of guessed.
public struct OrcaSpaceImporter: Sendable {
    private let repository: any DriveItemRepository

    public init(repository: any DriveItemRepository) {
        self.repository = repository
    }

    public func importSpace(_ candidate: OrcaSpaceCandidate) async throws -> OrcaSpaceImportSummary {
        let roots = candidate.snapshot.items.filter { $0.parentID == nil }
        guard roots.count == 1, let root = roots.first, root.kind == .directory else {
            throw DriveError.corruptIndex
        }

        for item in candidate.snapshot.items {
            try await repository.upsert(item)
        }
        for tombstone in candidate.snapshot.tombstones {
            guard var item = try await repository.item(id: tombstone) else {
                continue
            }
            item.status = .tombstoned
            try await repository.upsert(item)
        }

        let totalBytes = candidate.snapshot.items.reduce(Int64(0)) { $0 + ($1.logicalSize ?? 0) }
        return OrcaSpaceImportSummary(
            rootItemID: root.id,
            itemCount: candidate.snapshot.items.count,
            totalBytes: totalBytes
        )
    }
}
