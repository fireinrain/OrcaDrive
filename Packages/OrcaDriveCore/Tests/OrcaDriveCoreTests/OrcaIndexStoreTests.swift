import ApplicationServices
import Domain
import Foundation
import IndexStore
import Testing

@testable import TelegramCore

/// Fails the first N pin requests (simulates a busy chat request chain).
private actor FlakyPinTransport: TelegramTransport {
    private let base: InMemoryTelegramTransport
    private var remainingFailures: Int
    private(set) var pinAttempts = 0

    init(base: InMemoryTelegramTransport, failures: Int) {
        self.base = base
        self.remainingFailures = failures
    }

    func sendDocument(_ request: SendDocumentRequest) async throws -> SentDocument {
        try await base.sendDocument(request)
    }

    func downloadRange(_ request: DownloadRangeRequest) async throws -> Data {
        try await base.downloadRange(request)
    }

    func deleteMessage(peer: PeerIdentity, messageID: RemoteMessageID) async throws {
        try await base.deleteMessage(peer: peer, messageID: messageID)
    }

    func pinMessage(peer: PeerIdentity, messageID: RemoteMessageID, silently: Bool) async throws {
        pinAttempts += 1
        if remainingFailures > 0 {
            remainingFailures -= 1
            throw DriveError.networkUnavailable
        }
        try await base.pinMessage(peer: peer, messageID: messageID, silently: silently)
    }
}

struct OrcaIndexStoreTests {
    private let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 100))
    private let device = DriveDeviceID()

    private func makeStore(
        transport: InMemoryTelegramTransport,
        device: DriveDeviceID
    ) -> OrcaIndexStore {
        OrcaIndexStore(
            peer: peer,
            discovery: TransportBackedDiscovery(transport: transport),
            transport: transport,
            deviceID: device
        )
    }

    private func item(_ name: String) -> DriveItem {
        DriveItem(
            kind: .file,
            name: name,
            logicalSize: 3,
            contentVersion: VersionToken(rawValue: 1),
            metadataVersion: VersionToken(rawValue: 1)
        )
    }

    private func payload(_ items: [DriveItem], revision: Int64) throws -> Data {
        try JSONEncoder().encode(IndexSnapshot(revision: revision, items: items))
    }

    @Test func publishThenReadBack() async throws {
        let transport = InMemoryTelegramTransport()
        let store = makeStore(transport: transport, device: device)

        do {
            _ = try await store.fetchCurrentIndex()
            Issue.record("Expected itemNotFound")
        } catch let error as DriveError {
            #expect(error == .itemNotFound)
        }

        let revision = try await store.publish(
            RemoteIndexSnapshot(revision: Revision(rawValue: 1), payload: try payload([item("a.txt")], revision: 1)),
            expected: Revision(rawValue: 0)
        )
        #expect(revision == Revision(rawValue: 1))

        // The marker is searchable in Telegram (message caption).
        let messages = await transport.recentMessages(in: peer, limit: 10)
        #expect(messages.contains { $0.text?.contains(OrcaIndexStore.channelMarker) == true })

        let fetched = try await store.fetchCurrentIndex()
        #expect(fetched.revision == Revision(rawValue: 1))
        let snapshot = try JSONDecoder().decode(IndexSnapshot.self, from: fetched.payload)
        #expect(snapshot.items.map(\.name) == ["a.txt"])
    }

    @Test func staleExpectedRevisionIsRejected() async throws {
        let transport = InMemoryTelegramTransport()
        let store = makeStore(transport: transport, device: device)

        _ = try await store.publish(
            RemoteIndexSnapshot(revision: Revision(rawValue: 1), payload: try payload([], revision: 1)),
            expected: Revision(rawValue: 0)
        )
        let countAfterFirst = await transport.storedDocumentCount()

        do {
            _ = try await store.publish(
                RemoteIndexSnapshot(revision: Revision(rawValue: 2), payload: try payload([], revision: 2)),
                expected: Revision(rawValue: 0)
            )
            Issue.record("Expected versionConflict")
        } catch let error as DriveError {
            #expect(error == .versionConflict)
        }
        #expect(await transport.storedDocumentCount() == countAfterFirst)
    }

    @Test func recordsFormAHashChain() async throws {
        let transport = InMemoryTelegramTransport()
        let store = makeStore(transport: transport, device: device)

        _ = try await store.publish(
            RemoteIndexSnapshot(revision: Revision(rawValue: 1), payload: try payload([item("one")], revision: 1)),
            expected: Revision(rawValue: 0)
        )
        let first = try #require(try await store.loadState()?.record)

        _ = try await store.publish(
            RemoteIndexSnapshot(
                revision: Revision(rawValue: 2), payload: try payload([item("one"), item("two")], revision: 2)),
            expected: Revision(rawValue: 1)
        )
        let second = try #require(try await store.loadState()?.record)

        let firstHash = try first.contentHash()
        #expect(second.baseRevision == first.revision)
        #expect(second.previousHash == firstHash)
        #expect(second.deviceSequence == first.deviceSequence + 1)
        try second.validate(previous: first)
    }

    @Test func pinRetriesTransientFailures() async throws {
        let base = InMemoryTelegramTransport()
        let flaky = FlakyPinTransport(base: base, failures: 2)
        let store = OrcaIndexStore(
            peer: peer,
            discovery: TransportBackedDiscovery(transport: base),
            transport: flaky,
            deviceID: device
        )

        let revision = try await store.publish(
            RemoteIndexSnapshot(revision: Revision(rawValue: 1), payload: try payload([], revision: 1)),
            expected: Revision(rawValue: 0)
        )

        #expect(revision == Revision(rawValue: 1))
        #expect(await flaky.pinAttempts == 3)
    }

    @Test func corruptRecordIsReported() async throws {
        let transport = InMemoryTelegramTransport()
        let contents = AsyncThrowingStream<Data, Error> { continuation in
            continuation.yield(Data("not-json".utf8))
            continuation.finish()
        }
        _ = try await transport.sendDocument(
            SendDocumentRequest(
                peer: peer,
                fileName: OrcaIndexStore.fileNamePrefix + "000000000001.x.json",
                mimeType: "application/json",
                byteCount: 8,
                contents: contents
            )
        )

        let store = makeStore(transport: transport, device: device)
        do {
            _ = try await store.fetchCurrentIndex()
            Issue.record("Expected corruptIndex")
        } catch let error as DriveError {
            #expect(error == .corruptIndex)
        }
    }
}
