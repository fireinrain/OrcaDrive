import Domain
import Foundation

/// Field-level three-way merge outcome for one item (docs/09 §5).
public enum MergeOutcome: Equatable, Sendable {
    case merged(DriveItem)
    case conflict(MergeConflict)
}

public struct MergeConflict: Equatable, Sendable {
    public let itemID: DriveItemID
    /// Sorted names of the fields both sides changed differently.
    public let fields: [String]
    public let local: DriveItem
    public let remote: DriveItem

    public init(itemID: DriveItemID, fields: [String], local: DriveItem, remote: DriveItem) {
        self.itemID = itemID
        self.fields = fields
        self.local = local
        self.remote = remote
    }
}

/// Conservative merge skeleton.
///
/// Rules:
/// - local-only change → keep local;
/// - remote-only change → take remote;
/// - same change on both sides → mergeable;
/// - both sides changed a field differently → conflict, never last-write-wins;
/// - delete vs modified survivor → conflict (tombstone is kept for the user to resolve).
public struct IndexMerger: Sendable {
    public init() {}

    public func merge(base: DriveItem?, local: DriveItem, remote: DriveItem) -> MergeOutcome {
        guard local.id == remote.id else {
            return .conflict(MergeConflict(itemID: local.id, fields: ["id"], local: local, remote: remote))
        }

        var merged = local
        var conflicts: [String] = []

        merged.name = resolve("name", base: base?.name, local: local.name, remote: remote.name, conflicts: &conflicts)
        merged.normalizedName = merged.name.precomposedStringWithCanonicalMapping
        merged.parentID = resolve(
            "parentID", base: base?.parentID, local: local.parentID, remote: remote.parentID, conflicts: &conflicts
        )
        merged.contentVersion = resolve(
            "contentVersion", base: base?.contentVersion, local: local.contentVersion, remote: remote.contentVersion,
            conflicts: &conflicts
        )
        merged.metadataVersion = resolve(
            "metadataVersion", base: base?.metadataVersion, local: local.metadataVersion,
            remote: remote.metadataVersion,
            conflicts: &conflicts
        )

        resolveDeletion(base: base, local: local, remote: remote, merged: &merged, conflicts: &conflicts)

        guard conflicts.isEmpty else {
            return .conflict(
                MergeConflict(itemID: local.id, fields: conflicts.sorted(), local: local, remote: remote)
            )
        }
        return .merged(merged)
    }

    // MARK: - Internals

    private func resolve<T: Equatable>(
        _ field: String,
        base: T?,
        local: T,
        remote: T,
        conflicts: inout [String]
    ) -> T {
        if local == remote {
            return local
        }
        if let base {
            if local == base {
                return remote
            }
            if remote == base {
                return local
            }
        }
        conflicts.append(field)
        return local
    }

    private func resolveDeletion(
        base: DriveItem?,
        local: DriveItem,
        remote: DriveItem,
        merged: inout DriveItem,
        conflicts: inout [String]
    ) {
        let localDeleted = local.status == .tombstoned
        let remoteDeleted = remote.status == .tombstoned
        guard localDeleted != remoteDeleted else {
            return
        }

        let survivor = localDeleted ? remote : local
        let survivorUnchangedFromBase =
            base.map { baseline in
                survivor.name == baseline.name
                    && survivor.parentID == baseline.parentID
                    && survivor.contentVersion == baseline.contentVersion
            } ?? false

        if survivorUnchangedFromBase {
            // Safe: the other side only deleted something nobody edited.
            merged.status = .tombstoned
        } else {
            // Delete vs modification: never silently pick one.
            conflicts.append("status")
            merged.status = local.status
        }
    }
}
