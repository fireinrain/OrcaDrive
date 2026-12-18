import Domain
import Foundation
import IndexStore
import SyncEngine

/// Detects merge conflicts and persists them for user resolution.
///
/// Nothing is overwritten automatically: a conflict is stored with both
/// snapshots, and only an explicit user resolution changes items
/// (docs/09 §5, AGENTS.md §2).
public struct ConflictCoordinator: Sendable {
    private let items: any DriveItemRepository
    private let conflicts: any ConflictRepository
    private let merger = IndexMerger()
    private let normalizer = FilenameNormalizer()

    public init(items: any DriveItemRepository, conflicts: any ConflictRepository) {
        self.items = items
        self.conflicts = conflicts
    }

    @discardableResult
    public func merge(base: DriveItem?, local: DriveItem, remote: DriveItem) async throws -> MergeOutcome {
        let outcome = merger.merge(base: base, local: local, remote: remote)
        switch outcome {
        case .merged(let merged):
            try await items.upsert(merged)
        case .conflict(let conflict):
            try await conflicts.upsert(
                ConflictRecord(
                    itemID: conflict.itemID,
                    baseRevision: base?.contentVersion,
                    localRevision: conflict.local.contentVersion,
                    remoteRevision: conflict.remote.contentVersion,
                    fields: conflict.fields,
                    localItem: conflict.local,
                    remoteItem: conflict.remote
                )
            )
        }
        return outcome
    }

    public func resolve(conflictID: ConflictID, resolution: ConflictRecord.Resolution) async throws {
        guard var record = try await conflicts.conflict(id: conflictID) else {
            throw DriveError.itemNotFound
        }
        guard record.resolution == .unresolved else {
            throw DriveError.versionConflict
        }

        switch resolution {
        case .unresolved:
            throw DriveError.operationNotSupported

        case .keepLocal:
            try await items.upsert(record.localItem)

        case .keepRemote:
            try await items.upsert(record.remoteItem)

        case .keepBoth:
            let siblings = try await items.children(of: record.localItem.parentID, limit: 1000, after: nil)
            let existingKeys = Set(siblings.items.map { normalizer.collisionKey(for: $0.name) })
            let copyName = normalizer.uniqueName(
                for: record.remoteItem.name, existingCollisionKeys: existingKeys
            )
            let remote = record.remoteItem
            let copy = DriveItem(
                parentID: record.localItem.parentID,
                kind: remote.kind,
                name: copyName,
                contentType: remote.contentType,
                logicalSize: remote.logicalSize,
                createdAt: remote.createdAt,
                modifiedAt: remote.modifiedAt,
                contentVersion: remote.contentVersion,
                metadataVersion: remote.metadataVersion,
                remoteParts: remote.remoteParts,
                encryption: remote.encryption,
                status: remote.status,
                contentHash: remote.contentHash,
                legacyFields: remote.legacyFields
            )
            try await items.upsert(copy)
        }

        record.resolution = resolution
        try await conflicts.upsert(record)
    }
}
