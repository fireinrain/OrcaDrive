import Domain
import Foundation
import IndexStore
import Testing

struct SQLiteIndexRepositoryTests {
    private func temporaryPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("orcadrive-index-\(ULID.generate().description).sqlite")
            .path
    }

    private func cleanup(_ path: String) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }

    private func item(
        id: DriveItemID = DriveItemID(),
        parent: DriveItemID? = nil,
        name: String,
        status: ItemSyncStatus = .current,
        parts: [RemotePart] = []
    ) -> DriveItem {
        DriveItem(
            id: id,
            parentID: parent,
            kind: .file,
            name: name,
            contentType: "application/octet-stream",
            logicalSize: 42,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            modifiedAt: Date(timeIntervalSince1970: 1_700_000_100),
            contentVersion: VersionToken(rawValue: 7),
            metadataVersion: VersionToken(rawValue: 9),
            remoteParts: parts,
            encryption: EncryptionDescriptor(format: .v2AEAD, formatVersion: 1, wrappedKeyEnvelope: Data([1, 2, 3])),
            status: status,
            legacyFields: ["app": .string("xerife-teledisco"), "extra": .integer(5)]
        )
    }

    private func part(index: Int, offset: Int64, size: Int64, messageID: Int64) -> RemotePart {
        RemotePart(
            partIndex: index,
            logicalOffset: offset,
            logicalSize: size,
            peer: PeerIdentity(peerID: RemotePeerID(rawValue: 42)),
            messageID: RemoteMessageID(rawValue: messageID),
            fileUniqueID: "unique-\(messageID)",
            remoteContentHash: Data([0xAB, 0xCD])
        )
    }

    @Test func schemaIsMigrated() async throws {
        let path = temporaryPath()
        let repository = try SQLiteIndexRepository(path: path)
        let version = try await repository.currentSchemaVersion()
        #expect(version == SQLiteIndexRepository.schemaVersion)
        await repository.close()
        cleanup(path)
    }

    @Test func itemRoundTripPreservesEveryField() async throws {
        let path = temporaryPath()
        let repository = try SQLiteIndexRepository(path: path)
        defer { cleanup(path) }

        let parent = DriveItemID()
        let id = DriveItemID()
        let original = item(
            id: id, parent: parent, name: "报告.pdf",
            parts: [
                part(index: 0, offset: 0, size: 20, messageID: 10),
                part(index: 1, offset: 20, size: 22, messageID: 11),
            ])
        try await repository.upsert(original)

        let loaded = try #require(try await repository.item(id: id))
        #expect(loaded == original)
        await repository.close()
    }

    @Test func dataSurvivesReopen() async throws {
        let path = temporaryPath()
        defer { cleanup(path) }
        let id = DriveItemID()

        do {
            let repository = try SQLiteIndexRepository(path: path)
            try await repository.upsert(item(id: id, name: "persisted.txt"))
            await repository.close()
        }

        let reopened = try SQLiteIndexRepository(path: path)
        let loaded = try #require(try await reopened.item(id: id))
        #expect(loaded.name == "persisted.txt")
        await reopened.close()
    }

    @Test func paginatesChildrenWithKeysetCursor() async throws {
        let path = temporaryPath()
        let repository = try SQLiteIndexRepository(path: path)
        defer { cleanup(path) }

        for name in ["a", "b", "c", "d", "e"] {
            try await repository.upsert(item(name: name))
        }

        let first = try await repository.children(of: nil, limit: 2, after: nil)
        #expect(first.items.map(\.name) == ["a", "b"])
        let second = try await repository.children(of: nil, limit: 2, after: try #require(first.nextCursor))
        #expect(second.items.map(\.name) == ["c", "d"])
        let third = try await repository.children(of: nil, limit: 2, after: try #require(second.nextCursor))
        #expect(third.items.map(\.name) == ["e"])
        #expect(third.nextCursor == nil)

        do {
            _ = try await repository.children(of: nil, limit: 2, after: "missing")
            Issue.record("Expected invalidRange")
        } catch let error as DriveError {
            #expect(error == .invalidRange)
        }
        await repository.close()
    }

    @Test func duplicateActiveNameInSameParentIsRejected() async throws {
        let path = temporaryPath()
        let repository = try SQLiteIndexRepository(path: path)
        defer { cleanup(path) }

        try await repository.upsert(item(name: "Report.txt"))
        do {
            // macOS volume is case-insensitive: this collides with Report.txt.
            try await repository.upsert(item(name: "report.TXT"))
            Issue.record("Expected databaseFailure")
        } catch let error as DriveError {
            #expect(error == .databaseFailure)
        }

        // A different parent has its own namespace.
        try await repository.upsert(item(parent: DriveItemID(), name: "Report.txt"))
        await repository.close()
    }

    @Test func tombstonedItemsAreHiddenButRecoverable() async throws {
        let path = temporaryPath()
        let repository = try SQLiteIndexRepository(path: path)
        defer { cleanup(path) }

        let id = DriveItemID()
        try await repository.upsert(item(id: id, name: "gone.txt", status: .tombstoned))

        let page = try await repository.children(of: nil, limit: 10, after: nil)
        #expect(page.items.isEmpty)
        #expect(try await repository.item(id: id)?.status == .tombstoned)

        // The name is free again once the old item is tombstoned.
        try await repository.upsert(item(name: "gone.txt"))
        let after = try await repository.children(of: nil, limit: 10, after: nil)
        #expect(after.items.count == 1)
        await repository.close()
    }

    @Test func journalPersistsAndRejectsStaleTransitions() async throws {
        let path = temporaryPath()
        defer { cleanup(path) }
        let operation = OperationRecord(idempotencyKey: "key-1", kind: .upload, createdAt: Date())

        do {
            let repository = try SQLiteIndexRepository(path: path)
            try await repository.enqueue(operation)
            try await repository.transition(id: operation.id, from: .queued, to: .preparing)

            do {
                try await repository.transition(id: operation.id, from: .queued, to: .uploadingParts)
                Issue.record("Expected invalidOperationTransition")
            } catch let error as DriveError {
                #expect(error == .invalidOperationTransition(from: .preparing, to: .uploadingParts))
            }

            do {
                try await repository.enqueue(OperationRecord(idempotencyKey: "key-1", kind: .upload, createdAt: Date()))
                Issue.record("Expected duplicateIdempotencyKey")
            } catch let error as DriveError {
                #expect(error == .duplicateIdempotencyKey)
            }
            await repository.close()
        }

        let reopened = try SQLiteIndexRepository(path: path)
        let recoverable = try await reopened.recoverableOperations()
        #expect(recoverable.map(\.id) == [operation.id])
        #expect(recoverable.first?.state == .preparing)
        await reopened.close()
    }

    @Test func committedOperationsAreNotRecoverable() async throws {
        let path = temporaryPath()
        let repository = try SQLiteIndexRepository(path: path)
        defer { cleanup(path) }

        let operation = OperationRecord(idempotencyKey: "key-2", kind: .download, createdAt: Date())
        try await repository.enqueue(operation)

        let states = [
            OperationState.preparing, .uploadingParts, .remotePartsConfirmed, .publishingIndex, .remoteCommitted,
            .committed,
        ]
        var current = OperationState.queued
        for next in states {
            try await repository.transition(id: operation.id, from: current, to: next)
            current = next
        }
        #expect(try await repository.recoverableOperations().isEmpty)
        await repository.close()
    }

    @Test func changeLogTracksUpsertsAndDeletes() async throws {
        let path = temporaryPath()
        let repository = try SQLiteIndexRepository(path: path)
        defer { cleanup(path) }

        let id = DriveItemID()
        try await repository.upsert(item(id: id, name: "a.txt"))
        try await repository.remove(id: id)

        #expect(try await repository.currentChangeSequence() == 2)
        let all = try await repository.changes(after: 0, limit: 10)
        #expect(all.map(\.kind) == [.upsert, .delete])
        #expect(all.map(\.itemID) == [id, id])

        let tail = try await repository.changes(after: 1, limit: 10)
        #expect(tail.map(\.kind) == [.delete])
        await repository.close()
    }

    @Test func conflictPersistenceRoundTrip() async throws {
        let path = temporaryPath()
        let repository = try SQLiteIndexRepository(path: path)
        defer { cleanup(path) }

        let local = item(name: "local.txt")
        let remote = item(name: "remote.txt")
        let conflict = ConflictRecord(
            itemID: local.id,
            baseRevision: Revision(rawValue: 1),
            localRevision: Revision(rawValue: 2),
            remoteRevision: Revision(rawValue: 3),
            fields: ["name", "contentVersion"],
            localItem: local,
            remoteItem: remote
        )
        try await repository.upsert(conflict)

        let loaded = try #require(try await repository.conflict(id: conflict.conflictID))
        #expect(loaded == conflict)

        var resolved = conflict
        resolved.resolution = .keepBoth
        try await repository.upsert(resolved)
        #expect(try await repository.conflicts(includeResolved: false).isEmpty)
        #expect(try await repository.conflicts(includeResolved: true).count == 1)

        try await repository.remove(id: conflict.conflictID)
        #expect(try await repository.conflicts(includeResolved: true).isEmpty)
        await repository.close()
    }

    @Test func closedRepositoryFailsSafely() async throws {
        let path = temporaryPath()
        defer { cleanup(path) }
        let repository = try SQLiteIndexRepository(path: path)
        await repository.close()
        do {
            _ = try await repository.item(id: DriveItemID())
            Issue.record("Expected databaseFailure")
        } catch let error as DriveError {
            #expect(error == .databaseFailure)
        }
    }
}
