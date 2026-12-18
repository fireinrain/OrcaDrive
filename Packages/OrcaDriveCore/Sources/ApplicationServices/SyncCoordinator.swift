import Domain
import Foundation
import IndexStore

/// Deterministic traversal of the local item tree.
public enum DriveItemTree {
    /// Root item (if present) plus every descendant, breadth first.
    public static func collect(
        repository: any DriveItemRepository,
        rootItemID: DriveItemID,
        pageLimit: Int = 1000
    ) async throws -> [DriveItem] {
        var byID: [DriveItemID: DriveItem] = [:]
        if let root = try await repository.item(id: rootItemID) {
            byID[root.id] = root
        }
        var queue: [DriveItemID] = [rootItemID]
        var visited: Set<DriveItemID> = [rootItemID]

        while !queue.isEmpty {
            let parent = queue.removeFirst()
            let page = try await repository.children(of: parent, limit: pageLimit, after: nil)
            for child in page.items {
                guard visited.insert(child.id).inserted else {
                    throw DriveError.corruptIndex
                }
                byID[child.id] = child
                if child.kind == .directory {
                    queue.append(child.id)
                }
            }
        }
        return Array(byID.values)
    }
}

/// Pulls the remote index, merges it into the local projection and publishes
/// the result. Concurrent writers are handled by retrying on revision conflict.
public struct SyncCoordinator: Sendable {
    public struct Outcome: Sendable, Hashable {
        public let publishedRevision: Revision
        public let adopted: Int
        public let conflicts: Int
        public let published: Bool
    }

    private let repository: any DriveItemRepository
    private let remoteIndex: any RemoteIndexStore
    private let conflicts: any ConflictRepository
    private let baseStore: (any SyncBaseStoring)?

    public init(
        repository: any DriveItemRepository,
        remoteIndex: any RemoteIndexStore,
        conflicts: any ConflictRepository,
        baseStore: (any SyncBaseStoring)? = nil
    ) {
        self.repository = repository
        self.remoteIndex = remoteIndex
        self.conflicts = conflicts
        self.baseStore = baseStore
    }

    public func synchronize(rootItemID: DriveItemID, maxAttempts: Int = 3) async throws -> Outcome {
        var attempt = 0
        while true {
            attempt += 1
            let remoteSnapshot = try? await remoteIndex.fetchCurrentIndex()
            var adopted = 0
            var conflicted = 0
            let baseSnapshot = try await baseStore?.base(for: rootItemID)
            let baseByID = Dictionary(
                uniqueKeysWithValues: (baseSnapshot?.items ?? []).map { ($0.id, $0) }
            )

            if let remoteSnapshot {
                let snapshot = try JSONDecoder().decode(IndexSnapshot.self, from: remoteSnapshot.payload)
                let coordinator = ConflictCoordinator(items: repository, conflicts: conflicts)
                for remoteItem in snapshot.items {
                    guard let local = try await repository.item(id: remoteItem.id) else {
                        try await repository.upsert(remoteItem)
                        adopted += 1
                        continue
                    }
                    guard local != remoteItem else {
                        continue
                    }
                    // With a stored base, independent edits merge automatically;
                    // without one, any difference is an explicit conflict.
                    let outcome = try await coordinator.merge(
                        base: baseByID[remoteItem.id], local: local, remote: remoteItem
                    )
                    if case .conflict = outcome {
                        conflicted += 1
                    }
                }

                // Remote tombstones: only delete locally unchanged items.
                for tombstone in snapshot.tombstones {
                    guard var local = try await repository.item(id: tombstone),
                        local.status != .tombstoned
                    else {
                        continue
                    }
                    if let baseItem = baseByID[tombstone], baseItem.contentVersion != local.contentVersion {
                        conflicted += 1
                        continue
                    }
                    local.status = .tombstoned
                    try await repository.upsert(local)
                }
            }

            let items = try await DriveItemTree.collect(repository: repository, rootItemID: rootItemID)
            let remoteItems =
                try remoteSnapshot.map {
                    try JSONDecoder().decode(IndexSnapshot.self, from: $0.payload).items
                } ?? []
            let remoteByID = Dictionary(uniqueKeysWithValues: remoteItems.map { ($0.id, $0) })

            if items.allSatisfy({ remoteByID[$0.id] == $0 }), conflicted == 0 {
                // Nothing new to publish, but the remote state is now the base.
                if let remoteSnapshot {
                    try await baseStore?.saveBase(
                        SyncBaseSnapshot(spaceID: rootItemID, revision: remoteSnapshot.revision, items: items)
                    )
                }
                return Outcome(
                    publishedRevision: remoteSnapshot?.revision ?? Revision(rawValue: 0),
                    adopted: adopted,
                    conflicts: conflicted,
                    published: false
                )
            }

            let revision = Revision(rawValue: (remoteSnapshot?.revision.rawValue ?? 0) + 1)
            let payload = try JSONEncoder().encode(
                IndexSnapshot(
                    revision: revision.rawValue,
                    items: items.sorted { $0.id.rawValue < $1.id.rawValue },
                    tombstones: items.filter { $0.status == .tombstoned }.map(\.id)
                )
            )

            do {
                let published = try await remoteIndex.publish(
                    RemoteIndexSnapshot(revision: revision, payload: payload),
                    expected: remoteSnapshot?.revision ?? Revision(rawValue: 0)
                )
                try await baseStore?.saveBase(
                    SyncBaseSnapshot(spaceID: rootItemID, revision: published, items: items)
                )
                return Outcome(
                    publishedRevision: published,
                    adopted: adopted,
                    conflicts: conflicted,
                    published: true
                )
            } catch DriveError.versionConflict where attempt < maxAttempts {
                continue
            }
        }
    }
}
