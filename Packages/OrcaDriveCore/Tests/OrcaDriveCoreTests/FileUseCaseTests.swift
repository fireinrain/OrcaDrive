import ApplicationServices
import CacheEngine
import Domain
import Foundation
import IndexStore
import TelegramCore
import Testing
import TransferEngine

/// Fails every outbound document send.
private actor FailingSendTransport: TelegramTransport {
    func sendDocument(_ request: SendDocumentRequest) async throws -> SentDocument {
        throw DriveError.networkUnavailable
    }

    func downloadRange(_ request: DownloadRangeRequest) async throws -> Data {
        throw DriveError.networkUnavailable
    }

    func deleteMessage(peer: PeerIdentity, messageID: RemoteMessageID) async throws {}

    func pinMessage(peer: PeerIdentity, messageID: RemoteMessageID, silently: Bool) async throws {}
}

struct FileUseCaseTests {
    private let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 555))
    private let payload = Data((0..<40).map { UInt8($0 % 251) })

    private func makeUseCase(
        maxPartSize: Int64 = 16,
        cache: (any BlockCache)? = nil
    ) async throws -> (
        useCase: FileUseCase,
        transport: InMemoryTelegramTransport,
        repository: InMemoryIndexRepository,
        remoteIndex: InMemoryRemoteIndexStore
    ) {
        let transport = InMemoryTelegramTransport()
        let repository = InMemoryIndexRepository()
        let remoteIndex = InMemoryRemoteIndexStore()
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
            remoteIndex: remoteIndex,
            transport: transport,
            planner: try PartPlanner(maxPartSize: maxPartSize),
            rootItemID: rootID,
            rootPeer: peer,
            payloadBuilder: OpaqueJSONIndexBuilder(),
            cache: cache
        )
        return (useCase, transport, repository, remoteIndex)
    }

    @Test func createFileEndToEnd() async throws {
        let (useCase, transport, _, remoteIndex) = try await makeUseCase()

        let item = try await useCase.createFile(name: "report.bin", contents: payload)

        #expect(item.name == "report.bin")
        #expect(item.logicalSize == Int64(payload.count))
        #expect(item.remoteParts.map(\.logicalOffset) == [0, 16, 32])
        #expect(item.remoteParts.map(\.logicalSize) == [16, 16, 8])
        #expect(await transport.storedDocumentCount() == 3)
        #expect(try await remoteIndex.fetchCurrentIndex().revision == Revision(rawValue: 1))

        let operations = try await useCase.listChildren(of: nil)
        #expect(operations.items.map(\.id).contains(item.id))
    }

    @Test func fullAndPartialReadsRoundTrip() async throws {
        let (useCase, _, _, _) = try await makeUseCase()
        let item = try await useCase.createFile(name: "report.bin", contents: payload)

        let full = try await useCase.fetchRange(
            itemID: item.id, range: try ByteRange(offset: 0, length: Int64(payload.count))
        )
        #expect(full == payload)

        let partial = try await useCase.fetchRange(itemID: item.id, range: try ByteRange(offset: 10, length: 20))
        #expect(partial == payload.subdata(in: 10..<30))
    }

    @Test func unsafeNameIsSanitized() async throws {
        let (useCase, _, _, _) = try await makeUseCase()
        let item = try await useCase.createFile(name: "a/b:c.txt", contents: Data([1, 2, 3]))
        #expect(item.name == "a:b：c.txt")
    }

    @Test func deleteTombstonesAndLeavesRecoverableOperation() async throws {
        let (useCase, _, repository, _) = try await makeUseCase()
        let item = try await useCase.createFile(name: "report.bin", contents: payload)

        try await useCase.deleteItem(id: item.id)

        let stored = try #require(try await repository.item(id: item.id))
        #expect(stored.status == .tombstoned)

        let recoverable = try await repository.recoverableOperations()
        #expect(recoverable.count == 1)
        #expect(recoverable.first?.kind == .delete)
    }

    @Test func duplicateNameInSameParentIsRejected() async throws {
        let (useCase, _, _, _) = try await makeUseCase()
        _ = try await useCase.createFile(name: "same.txt", contents: Data([1]))
        do {
            _ = try await useCase.createFile(name: "SAME.TXT", contents: Data([2]))
            Issue.record("Expected nameConflict")
        } catch let error as DriveError {
            #expect(error == .nameConflict)
        }
    }

    @Test func renameUpdatesNameAndPublishedIndex() async throws {
        let (useCase, _, repository, remoteIndex) = try await makeUseCase()
        let item = try await useCase.createFile(name: "old.txt", contents: Data([1, 2, 3]))

        let renamed = try await useCase.renameItem(id: item.id, newName: "new.txt")
        #expect(renamed.name == "new.txt")
        #expect(renamed.metadataVersion > item.metadataVersion)

        let stored = try #require(try await repository.item(id: item.id))
        #expect(stored.name == "new.txt")

        let snapshot = try await remoteIndex.fetchCurrentIndex()
        let published = try JSONDecoder().decode([DriveItem].self, from: snapshot.payload)
        #expect(published.contains { $0.id == item.id && $0.name == "new.txt" })
    }

    @Test func renameOntoExistingNameIsRejected() async throws {
        let (useCase, _, _, _) = try await makeUseCase()
        _ = try await useCase.createFile(name: "taken.txt", contents: Data([1]))
        let other = try await useCase.createFile(name: "other.txt", contents: Data([2]))
        do {
            _ = try await useCase.renameItem(id: other.id, newName: "taken.txt")
            Issue.record("Expected nameConflict")
        } catch let error as DriveError {
            #expect(error == .nameConflict)
        }
    }

    @Test func moveIntoOwnDescendantIsRejected() async throws {
        let (useCase, _, _, _) = try await makeUseCase()
        let a = try await useCase.createDirectory(name: "A")
        let b = try await useCase.createDirectory(parentID: a.id, name: "B")

        do {
            _ = try await useCase.moveItem(id: a.id, newParentID: b.id)
            Issue.record("Expected invalidMove")
        } catch let error as DriveError {
            #expect(error == .invalidMove)
        }
    }

    @Test func moveChangesParent() async throws {
        let (useCase, _, repository, _) = try await makeUseCase()
        let target = try await useCase.createDirectory(name: "Target")
        let file = try await useCase.createFile(name: "f.txt", contents: Data([1]))

        let moved = try await useCase.moveItem(id: file.id, newParentID: target.id)
        #expect(moved.parentID == target.id)

        let stored = try #require(try await repository.item(id: file.id))
        #expect(stored.parentID == target.id)
    }

    @Test func replaceContentsPublishesNewVersion() async throws {
        let (useCase, transport, _, _) = try await makeUseCase()
        let original = Data((0..<40).map { UInt8($0) })
        let item = try await useCase.createFile(name: "r.bin", contents: original)
        let oldPartIDs = Set(item.remoteParts.map(\.partID))

        let replacement = Data((0..<25).map { UInt8(200 - $0) })
        let updated = try await useCase.replaceContents(id: item.id, contents: replacement)

        #expect(updated.id == item.id)
        #expect(updated.logicalSize == 25)
        #expect(updated.contentVersion > item.contentVersion)
        #expect(updated.contentHash == ContentHash.sha256(of: replacement))
        #expect(Set(updated.remoteParts.map(\.partID)).isDisjoint(with: oldPartIDs))

        let readBack = try await useCase.fetchRange(itemID: item.id, range: try ByteRange(offset: 0, length: 25))
        #expect(readBack == replacement)

        // 3 old parts + 2 new parts: old messages are kept until explicit cleanup.
        #expect(await transport.storedDocumentCount() == 5)
    }

    @Test func repeatedReadsUseBlockCache() async throws {
        let cache = InMemoryBlockCache(capacityBytes: 1 << 20)
        let (useCase, transport, _, _) = try await makeUseCase(maxPartSize: 16, cache: cache)
        let payload = Data((0..<40).map { UInt8($0) })
        let item = try await useCase.createFile(name: "cache.bin", contents: payload)

        _ = try await useCase.fetchRange(itemID: item.id, range: try ByteRange(offset: 0, length: 20))
        let afterFirst = await transport.downloadRequests()

        _ = try await useCase.fetchRange(itemID: item.id, range: try ByteRange(offset: 0, length: 20))
        #expect(await transport.downloadRequests() == afterFirst)

        _ = try await useCase.fetchRange(itemID: item.id, range: try ByteRange(offset: 20, length: 20))
        #expect(await transport.downloadRequests() > afterFirst)
    }

    @Test func cacheKeysFollowContentVersion() async throws {
        let cache = InMemoryBlockCache(capacityBytes: 1 << 20)
        let (useCase, transport, _, _) = try await makeUseCase(maxPartSize: 16, cache: cache)
        let item = try await useCase.createFile(name: "v.bin", contents: Data((0..<40).map { UInt8($0) }))

        _ = try await useCase.fetchRange(itemID: item.id, range: try ByteRange(offset: 0, length: 40))
        let afterFirst = await transport.downloadRequests()

        _ = try await useCase.replaceContents(id: item.id, contents: Data((0..<40).map { UInt8(255 - $0) }))
        let updated = try await useCase.fetchRange(itemID: item.id, range: try ByteRange(offset: 0, length: 40))
        #expect(await transport.downloadRequests() > afterFirst)
        #expect(updated == Data((0..<40).map { UInt8(255 - $0) }))
    }

    @Test func deleteThenRestoreBringsItemBack() async throws {
        let (useCase, _, repository, _) = try await makeUseCase()
        let item = try await useCase.createFile(name: "restore.txt", contents: Data([1]))

        try await useCase.deleteItem(id: item.id)
        #expect(try await repository.trashedItems(limit: 10).map(\.id) == [item.id])

        let restored = try await useCase.restoreItem(id: item.id)
        #expect(restored.status == .current)
        #expect(try await repository.trashedItems(limit: 10).isEmpty)

        let children = try await useCase.listChildren(of: nil)
        #expect(children.items.contains { $0.id == item.id })
    }

    @Test func restoreRejectsNameCollision() async throws {
        let (useCase, _, _, _) = try await makeUseCase()
        let item = try await useCase.createFile(name: "collide.txt", contents: Data([1]))
        try await useCase.deleteItem(id: item.id)
        _ = try await useCase.createFile(name: "collide.txt", contents: Data([2]))

        do {
            _ = try await useCase.restoreItem(id: item.id)
            Issue.record("Expected nameConflict")
        } catch let error as DriveError {
            #expect(error == .nameConflict)
        }
    }

    @Test func restoreOfLiveItemIsRejected() async throws {
        let (useCase, _, _, _) = try await makeUseCase()
        let item = try await useCase.createFile(name: "live.txt", contents: Data([1]))
        do {
            _ = try await useCase.restoreItem(id: item.id)
            Issue.record("Expected itemNotFound")
        } catch let error as DriveError {
            #expect(error == .itemNotFound)
        }
    }

    @Test func cancelledUploadDoesNotStartOrPublish() async throws {
        let (useCase, transport, repository, _) = try await makeUseCase()

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await useCase.createFile(name: "cancel.bin", contents: Data(repeating: 1, count: 40))
        }
        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // expected
        }

        #expect(await transport.storedDocumentCount() == 0)
        #expect(try await repository.recoverableOperations().isEmpty)
    }

    @Test func uploadFailureLeavesOperationForReconciliation() async throws {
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
            transport: FailingSendTransport(),
            planner: try PartPlanner(maxPartSize: 16),
            rootItemID: rootID,
            rootPeer: peer,
            payloadBuilder: OpaqueJSONIndexBuilder()
        )

        do {
            _ = try await useCase.createFile(name: "fail.bin", contents: Data(repeating: 1, count: 40))
            Issue.record("Expected networkUnavailable")
        } catch let error as DriveError {
            #expect(error == .networkUnavailable)
        }

        let recoverable = try await repository.recoverableOperations()
        #expect(recoverable.count == 1)
        #expect(recoverable.first?.state == .needsReconciliation)
    }

    @Test func fetchingUnknownItemFails() async throws {
        let (useCase, _, _, _) = try await makeUseCase()
        do {
            _ = try await useCase.fetchRange(itemID: DriveItemID(), range: try ByteRange(offset: 0, length: 1))
            Issue.record("Expected itemNotFound")
        } catch let error as DriveError {
            #expect(error == .itemNotFound)
        }
    }
}
