import Domain
import Foundation
import IndexStore
import Testing

struct IndexRepositoryTests {
    private func item(
        name: String,
        parent: DriveItemID? = nil,
        contentVersion: Int64 = 1
    ) -> DriveItem {
        DriveItem(
            parentID: parent,
            kind: .file,
            name: name,
            contentVersion: VersionToken(rawValue: contentVersion),
            metadataVersion: VersionToken(rawValue: contentVersion)
        )
    }

    @Test func paginatesChildrenDeterministically() async throws {
        let repository = InMemoryIndexRepository()
        for name in ["a", "b", "c", "d", "e"] {
            try await repository.upsert(item(name: name))
        }

        let first = try await repository.children(of: nil, limit: 2, after: nil)
        #expect(first.items.map(\.name) == ["a", "b"])
        let cursor = try #require(first.nextCursor)

        let second = try await repository.children(of: nil, limit: 2, after: cursor)
        #expect(second.items.map(\.name) == ["c", "d"])

        let third = try await repository.children(of: nil, limit: 2, after: try #require(second.nextCursor))
        #expect(third.items.map(\.name) == ["e"])
        #expect(third.nextCursor == nil)
    }

    @Test func childrenAreScopedToParent() async throws {
        let repository = InMemoryIndexRepository()
        let parent = DriveItemID()
        try await repository.upsert(item(name: "child", parent: parent))
        try await repository.upsert(item(name: "root"))

        let rootPage = try await repository.children(of: nil, limit: 10, after: nil)
        #expect(rootPage.items.map(\.name) == ["root"])

        let childPage = try await repository.children(of: parent, limit: 10, after: nil)
        #expect(childPage.items.map(\.name) == ["child"])
    }

    @Test func invalidPaginationInputsAreRejected() async throws {
        let repository = InMemoryIndexRepository()
        do {
            _ = try await repository.children(of: nil, limit: 0, after: nil)
            Issue.record("Expected invalidRange")
        } catch let error as DriveError {
            #expect(error == .invalidRange)
        }
        do {
            _ = try await repository.children(of: nil, limit: 10, after: "missing-cursor")
            Issue.record("Expected invalidRange")
        } catch let error as DriveError {
            #expect(error == .invalidRange)
        }
    }

    @Test func journalEnforcesUniqueIdempotencyKey() async throws {
        let journal = InMemoryIndexRepository()
        let now = Date()
        let operation = OperationRecord(idempotencyKey: "same-key", kind: .upload, createdAt: now)
        try await journal.enqueue(operation)

        do {
            try await journal.enqueue(OperationRecord(idempotencyKey: "same-key", kind: .upload, createdAt: now))
            Issue.record("Expected duplicateIdempotencyKey")
        } catch let error as DriveError {
            #expect(error == .duplicateIdempotencyKey)
        }
    }

    @Test func journalUsesCompareAndSetTransitions() async throws {
        let journal = InMemoryIndexRepository()
        let operation = OperationRecord(idempotencyKey: "k", kind: .upload, createdAt: Date())
        try await journal.enqueue(operation)

        try await journal.transition(id: operation.id, from: .queued, to: .preparing)

        do {
            // Stale expected state must be rejected.
            try await journal.transition(id: operation.id, from: .queued, to: .uploadingParts)
            Issue.record("Expected invalidOperationTransition")
        } catch let error as DriveError {
            #expect(error == .invalidOperationTransition(from: .preparing, to: .uploadingParts))
        }

        let recoverable = try await journal.recoverableOperations()
        #expect(recoverable.map(\.id) == [operation.id])
    }

    @Test func committedOperationsAreNotRecoverable() async throws {
        let journal = InMemoryIndexRepository()
        let operation = OperationRecord(idempotencyKey: "k", kind: .upload, createdAt: Date())
        try await journal.enqueue(operation)

        let path: [OperationState] = [
            .preparing, .uploadingParts, .remotePartsConfirmed, .publishingIndex, .remoteCommitted, .committed,
        ]
        var current = OperationState.queued
        for next in path {
            try await journal.transition(id: operation.id, from: current, to: next)
            current = next
        }

        #expect(try await journal.recoverableOperations().isEmpty)
    }

    @Test func missingOperationIsReported() async throws {
        let journal = InMemoryIndexRepository()
        do {
            try await journal.transition(id: OperationID(), from: .queued, to: .preparing)
            Issue.record("Expected operationNotFound")
        } catch let error as DriveError {
            #expect(error == .operationNotFound)
        }
    }
}
