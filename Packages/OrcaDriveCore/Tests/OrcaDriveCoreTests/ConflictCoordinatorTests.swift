import ApplicationServices
import Domain
import Foundation
import IndexStore
import SyncEngine
import Testing

struct ConflictCoordinatorTests {
    private func item(
        id: DriveItemID = DriveItemID(),
        name: String,
        parent: DriveItemID? = nil,
        contentVersion: Int64 = 1
    ) -> DriveItem {
        DriveItem(
            id: id,
            parentID: parent,
            kind: .file,
            name: name,
            logicalSize: 10,
            contentVersion: VersionToken(rawValue: contentVersion),
            metadataVersion: VersionToken(rawValue: contentVersion)
        )
    }

    private func makeConflict(
        repository: InMemoryIndexRepository
    ) async throws -> (coordinator: ConflictCoordinator, local: DriveItem, remote: DriveItem) {
        let base = item(name: "a.txt")
        let local = item(id: base.id, name: "local.txt")
        let remote = item(id: base.id, name: "remote.txt")
        try await repository.upsert(local)

        let coordinator = ConflictCoordinator(items: repository, conflicts: repository)
        _ = try await coordinator.merge(base: base, local: local, remote: remote)
        return (coordinator, local, remote)
    }

    @Test func conflictIsPersistedWithoutOverwritingLocal() async throws {
        let repository = InMemoryIndexRepository()
        _ = try await makeConflict(repository: repository)

        let conflicts = try await repository.conflicts(includeResolved: false)
        let conflict = try #require(conflicts.first)
        let stored = try #require(try await repository.item(id: conflict.itemID))
        #expect(stored.name == "local.txt")

        #expect(conflicts.count == 1)
        #expect(conflicts[0].fields == ["name"])
        #expect(conflicts[0].localItem.name == "local.txt")
        #expect(conflicts[0].remoteItem.name == "remote.txt")
        #expect(conflicts[0].resolution == .unresolved)
    }

    @Test func mergedOutcomeIsApplied() async throws {
        let repository = InMemoryIndexRepository()
        let base = item(name: "a.txt")
        let local = item(id: base.id, name: "renamed.txt")
        let remote = item(id: base.id, name: "a.txt")
        try await repository.upsert(local)

        let coordinator = ConflictCoordinator(items: repository, conflicts: repository)
        let outcome = try await coordinator.merge(base: base, local: local, remote: remote)
        if case .merged = outcome {
        } else {
            Issue.record("Expected merged outcome")
        }
        #expect(try await repository.conflicts(includeResolved: false).isEmpty)
        #expect(try await repository.item(id: base.id)?.name == "renamed.txt")
    }

    @Test func resolveKeepRemoteReplacesLocal() async throws {
        let repository = InMemoryIndexRepository()
        let (coordinator, local, remote) = try await makeConflict(repository: repository)
        let conflict = try #require(try await repository.conflicts(includeResolved: false).first)

        try await coordinator.resolve(conflictID: conflict.conflictID, resolution: .keepRemote)

        #expect(try await repository.item(id: local.id)?.name == remote.name)
        #expect(try await repository.conflicts(includeResolved: false).isEmpty)
        let resolved = try #require(try await repository.conflict(id: conflict.conflictID))
        #expect(resolved.resolution == .keepRemote)
    }

    @Test func resolveKeepLocalKeepsLocal() async throws {
        let repository = InMemoryIndexRepository()
        let (coordinator, local, _) = try await makeConflict(repository: repository)
        let conflict = try #require(try await repository.conflicts(includeResolved: false).first)

        try await coordinator.resolve(conflictID: conflict.conflictID, resolution: .keepLocal)
        #expect(try await repository.item(id: local.id)?.name == "local.txt")
    }

    @Test func resolveKeepBothCreatesUniqueCopy() async throws {
        let repository = InMemoryIndexRepository()
        let (coordinator, local, remote) = try await makeConflict(repository: repository)
        // Force a name collision for the copy.
        try await repository.upsert(item(name: remote.name, parent: local.parentID))
        let conflict = try #require(try await repository.conflicts(includeResolved: false).first)

        try await coordinator.resolve(conflictID: conflict.conflictID, resolution: .keepBoth)

        let page = try await repository.children(of: local.parentID, limit: 100, after: nil)
        let names = Set(page.items.map(\.name))
        #expect(names.contains("local.txt"))
        #expect(names.contains("remote (2).txt"))
    }

    @Test func resolvingTwiceIsRejected() async throws {
        let repository = InMemoryIndexRepository()
        let (coordinator, _, _) = try await makeConflict(repository: repository)
        let conflict = try #require(try await repository.conflicts(includeResolved: false).first)

        try await coordinator.resolve(conflictID: conflict.conflictID, resolution: .keepLocal)
        do {
            try await coordinator.resolve(conflictID: conflict.conflictID, resolution: .keepRemote)
            Issue.record("Expected versionConflict")
        } catch let error as DriveError {
            #expect(error == .versionConflict)
        }
    }
}
