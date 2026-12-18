import ApplicationServices
import Domain
import Foundation
import IndexStore
import Testing

@testable import TelegramCore

struct OrcaSpaceDiscoveryTests {
    private let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 100))

    private func makeSpace(
        transport: InMemoryTelegramTransport,
        chat: TelegramChat,
        items: [DriveItem]
    ) async throws -> IndexSnapshot {
        let store = OrcaIndexStore(
            peer: chat.peer,
            discovery: TransportBackedDiscovery(transport: transport, chats: [chat]),
            transport: transport,
            deviceID: DriveDeviceID()
        )
        let snapshot = IndexSnapshot(revision: 1, items: items)
        _ = try await store.publish(
            RemoteIndexSnapshot(revision: Revision(rawValue: 1), payload: try JSONEncoder().encode(snapshot)),
            expected: Revision(rawValue: 0)
        )
        return snapshot
    }

    private func rootAndChild() -> [DriveItem] {
        let root = DriveItem(
            kind: .directory, name: "OrcaDrive",
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        let child = DriveItem(
            parentID: root.id, kind: .file, name: "a.txt", logicalSize: 10,
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        return [root, child]
    }

    @Test func discoversChannelWithIndex() async throws {
        let transport = InMemoryTelegramTransport()
        let chat = TelegramChat(peer: peer, title: "My Space", isChannel: true)
        _ = try await makeSpace(transport: transport, chat: chat, items: rootAndChild())

        let discovery = OrcaSpaceDiscovery(
            discovery: TransportBackedDiscovery(transport: transport, chats: [chat])
        )
        let candidates = try await discovery.discover()

        #expect(candidates.count == 1)
        #expect(candidates[0].title == "My Space")
        #expect(candidates[0].revision == 1)
        #expect(candidates[0].snapshot.items.count == 2)
    }

    @Test func ignoresChannelsWithoutIndexAndNonChannels() async throws {
        let transport = InMemoryTelegramTransport()
        let withIndex = TelegramChat(peer: peer, title: "Has index", isChannel: true)
        let withoutIndex = TelegramChat(
            peer: PeerIdentity(peerID: RemotePeerID(rawValue: 200)), title: "Empty", isChannel: true
        )
        let group = TelegramChat(
            peer: PeerIdentity(peerID: RemotePeerID(rawValue: 300)), title: "Group", isChannel: false
        )
        _ = try await makeSpace(transport: transport, chat: withIndex, items: rootAndChild())

        let discovery = OrcaSpaceDiscovery(
            discovery: TransportBackedDiscovery(
                transport: transport, chats: [withIndex, withoutIndex, group]
            )
        )
        let candidates = try await discovery.discover()
        #expect(candidates.map(\.peer) == [peer])
    }

    @Test func corruptIndexIsReported() async throws {
        let transport = InMemoryTelegramTransport()
        let contents = AsyncThrowingStream<Data, Error> { continuation in
            continuation.yield(Data("broken".utf8))
            continuation.finish()
        }
        _ = try await transport.sendDocument(
            SendDocumentRequest(
                peer: peer,
                fileName: OrcaIndexStore.fileNamePrefix + "000000000001.x.json",
                mimeType: "application/json",
                byteCount: 6,
                contents: contents
            )
        )
        let chat = TelegramChat(peer: peer, title: "Broken", isChannel: true)
        let discovery = OrcaSpaceDiscovery(
            discovery: TransportBackedDiscovery(transport: transport, chats: [chat])
        )

        do {
            _ = try await discovery.discover()
            Issue.record("Expected corruptIndex")
        } catch let error as DriveError {
            #expect(error == .corruptIndex)
        }
    }

    @Test func importsSnapshotIntoRepository() async throws {
        let transport = InMemoryTelegramTransport()
        let chat = TelegramChat(peer: peer, title: "My Space", isChannel: true)
        _ = try await makeSpace(transport: transport, chat: chat, items: rootAndChild())

        let candidates = try await OrcaSpaceDiscovery(
            discovery: TransportBackedDiscovery(transport: transport, chats: [chat])
        ).discover()
        let candidate = try #require(candidates.first)

        let repository = InMemoryIndexRepository()
        let summary = try await OrcaSpaceImporter(repository: repository).importSpace(candidate)

        #expect(summary.itemCount == 2)
        #expect(summary.totalBytes == 10)
        let children = try await repository.children(of: summary.rootItemID, limit: 10, after: nil)
        #expect(children.items.map(\.name) == ["a.txt"])
    }

    @Test func rejectsSnapshotWithoutExactlyOneRoot() async throws {
        let file = DriveItem(
            kind: .file, name: "loose.txt",
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        let firstRoot = DriveItem(
            kind: .directory, name: "A",
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        let secondRoot = DriveItem(
            kind: .directory, name: "B",
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        let candidate = OrcaSpaceCandidate(
            peer: peer,
            title: "Broken",
            revision: 1,
            snapshot: IndexSnapshot(revision: 1, items: [file, firstRoot, secondRoot]),
            indexMessageID: RemoteMessageID(rawValue: 1)
        )

        let repository = InMemoryIndexRepository()
        do {
            _ = try await OrcaSpaceImporter(repository: repository).importSpace(candidate)
            Issue.record("Expected corruptIndex")
        } catch let error as DriveError {
            #expect(error == .corruptIndex)
        }
    }

    @Test func appliesTombstones() async throws {
        let repository = InMemoryIndexRepository()
        let root = DriveItem(
            kind: .directory, name: "Root",
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        let deleted = DriveItem(
            parentID: root.id, kind: .file, name: "gone.txt",
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        try await repository.upsert(deleted)

        let candidate = OrcaSpaceCandidate(
            peer: peer,
            title: "Space",
            revision: 2,
            snapshot: IndexSnapshot(revision: 2, items: [root, deleted], tombstones: [deleted.id]),
            indexMessageID: RemoteMessageID(rawValue: 1)
        )
        _ = try await OrcaSpaceImporter(repository: repository).importSpace(candidate)

        #expect(try await repository.item(id: deleted.id)?.status == .tombstoned)
        #expect(try await repository.trashedItems(limit: 10).count == 1)
    }
}
