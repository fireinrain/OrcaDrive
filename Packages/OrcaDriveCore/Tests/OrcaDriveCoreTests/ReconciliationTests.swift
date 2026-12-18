import ApplicationServices
import Domain
import Foundation
import IndexStore
import Testing
import TransferEngine

@testable import TelegramCore

private struct StubProbe: RemoteMessageProbing {
    let exists: Set<RemoteMessageID>
    let shouldFail: Bool

    init(exists: Set<RemoteMessageID> = [], shouldFail: Bool = false) {
        self.exists = exists
        self.shouldFail = shouldFail
    }

    func exists(peer: PeerIdentity, messageID: RemoteMessageID) async throws -> Bool {
        if shouldFail {
            throw DriveError.networkUnavailable
        }
        return exists.contains(messageID)
    }
}

/// Succeeds for the first N sends, then fails (ambiguous remote state).
private actor PartialFailTransport: TelegramTransport {
    private let base: InMemoryTelegramTransport
    private var remainingSuccesses: Int

    init(base: InMemoryTelegramTransport, successes: Int) {
        self.base = base
        self.remainingSuccesses = successes
    }

    func sendDocument(_ request: SendDocumentRequest) async throws -> SentDocument {
        guard remainingSuccesses > 0 else {
            throw DriveError.networkUnavailable
        }
        remainingSuccesses -= 1
        return try await base.sendDocument(request)
    }

    func downloadRange(_ request: DownloadRangeRequest) async throws -> Data {
        try await base.downloadRange(request)
    }

    func deleteMessage(peer: PeerIdentity, messageID: RemoteMessageID) async throws {}

    func pinMessage(peer: PeerIdentity, messageID: RemoteMessageID, silently: Bool) async throws {}
}

struct ReconciliationTests {
    private let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 100))

    private func makeNeedsReconciliationOperation(
        repository: InMemoryIndexRepository,
        parts: [RemotePart]
    ) async throws -> OperationID {
        let operation = OperationRecord(idempotencyKey: ULID.generate().description, kind: .upload, createdAt: Date())
        try await repository.enqueue(operation)
        try await repository.transition(id: operation.id, from: .queued, to: .preparing)
        try await repository.transition(id: operation.id, from: .preparing, to: .uploadingParts)
        for part in parts {
            try await repository.record(part, for: operation.id)
        }
        try await repository.transition(id: operation.id, from: .uploadingParts, to: .needsReconciliation)
        return operation.id
    }

    private func part(_ messageID: Int64, index: Int) -> RemotePart {
        RemotePart(
            partIndex: index,
            logicalOffset: Int64(index) * 10,
            logicalSize: 10,
            peer: peer,
            messageID: RemoteMessageID(rawValue: messageID)
        )
    }

    @Test func noRecordedPartsIsRequeued() async throws {
        let repository = InMemoryIndexRepository()
        let operationID = try await makeNeedsReconciliationOperation(repository: repository, parts: [])

        let service = ReconciliationService(
            journal: repository, parts: repository, probe: StubProbe()
        )
        let results = await service.run()
        #expect(results[operationID] == .requeued)

        let recoverable = try await repository.recoverableOperations()
        #expect(recoverable.first?.state == .queued)
    }

    @Test func allPartsPresentMarksCommitted() async throws {
        let repository = InMemoryIndexRepository()
        let operationID = try await makeNeedsReconciliationOperation(
            repository: repository, parts: [part(1, index: 0), part(2, index: 1)]
        )
        let probe = StubProbe(exists: [RemoteMessageID(rawValue: 1), RemoteMessageID(rawValue: 2)])
        let service = ReconciliationService(journal: repository, parts: repository, probe: probe)
        let results = await service.run()

        #expect(results[operationID] == .committed)
        #expect(try await repository.parts(for: operationID).isEmpty)
        let recoverable = try await repository.recoverableOperations()
        #expect(recoverable.isEmpty)
    }

    @Test func missingPartLeavesOperationUntouched() async throws {
        let repository = InMemoryIndexRepository()
        let operationID = try await makeNeedsReconciliationOperation(
            repository: repository, parts: [part(1, index: 0), part(2, index: 1)]
        )
        let probe = StubProbe(exists: [RemoteMessageID(rawValue: 1)])
        let service = ReconciliationService(journal: repository, parts: repository, probe: probe)
        let results = await service.run()

        #expect(results[operationID] == .unresolved)
        #expect(try await repository.parts(for: operationID).count == 2)
        let recoverable = try await repository.recoverableOperations()
        #expect(recoverable.first?.state == .needsReconciliation)
    }

    @Test func probeFailureLeavesOperationUntouched() async throws {
        let repository = InMemoryIndexRepository()
        let operationID = try await makeNeedsReconciliationOperation(
            repository: repository, parts: [part(1, index: 0)]
        )
        let service = ReconciliationService(
            journal: repository, parts: repository, probe: StubProbe(shouldFail: true)
        )
        let results = await service.run()
        #expect(results[operationID] == .unresolved)
    }

    @Test func partsArePersistedDuringUploadAndClearedAfterCommit() async throws {
        let transport = InMemoryTelegramTransport()
        let partial = PartialFailTransport(base: transport, successes: 1)
        let repository = InMemoryIndexRepository()
        let rootID = DriveItemID()
        try await repository.upsert(
            DriveItem(
                id: rootID, kind: .directory, name: "Root",
                contentVersion: VersionToken(rawValue: 0), metadataVersion: VersionToken(rawValue: 0)
            )
        )
        let useCase = FileUseCase(
            repository: repository,
            journal: repository,
            remoteIndex: InMemoryRemoteIndexStore(),
            transport: partial,
            planner: try PartPlanner(maxPartSize: 16),
            rootItemID: rootID,
            rootPeer: peer,
            payloadBuilder: OpaqueJSONIndexBuilder(),
            pendingParts: repository
        )

        do {
            _ = try await useCase.createFile(name: "partial.bin", contents: Data(repeating: 1, count: 40))
            Issue.record("Expected networkUnavailable")
        } catch let error as DriveError {
            #expect(error == .networkUnavailable)
        }

        let operation = try #require(try await repository.recoverableOperations().first)
        #expect(operation.state == .needsReconciliation)
        let recorded = try await repository.parts(for: operation.id)
        #expect(recorded.count == 1)
        #expect(recorded.first?.messageID == RemoteMessageID(rawValue: 1))
    }
}
