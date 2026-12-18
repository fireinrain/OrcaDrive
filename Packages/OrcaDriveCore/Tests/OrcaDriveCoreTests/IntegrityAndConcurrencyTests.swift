import ApplicationServices
import Domain
import Foundation
import IndexStore
import Testing
import TransferEngine

@testable import TelegramCore

/// Wraps a real in-memory transport and flips the first downloaded byte.
private actor CorruptingTransport: TelegramTransport {
    private let base: InMemoryTelegramTransport

    init(base: InMemoryTelegramTransport) {
        self.base = base
    }

    func sendDocument(_ request: SendDocumentRequest) async throws -> SentDocument {
        try await base.sendDocument(request)
    }

    func downloadRange(_ request: DownloadRangeRequest) async throws -> Data {
        var data = try await base.downloadRange(request)
        if !data.isEmpty {
            data[0] ^= 0xFF
        }
        return data
    }

    func deleteMessage(peer: PeerIdentity, messageID: RemoteMessageID) async throws {
        try await base.deleteMessage(peer: peer, messageID: messageID)
    }

    func pinMessage(peer: PeerIdentity, messageID: RemoteMessageID, silently: Bool) async throws {
        try await base.pinMessage(peer: peer, messageID: messageID, silently: silently)
    }
}

/// Records the maximum number of simultaneous range downloads.
private actor ConcurrencyTrackingTransport: TelegramTransport {
    private let base: InMemoryTelegramTransport
    private var active = 0
    private(set) var maxActive = 0

    init(base: InMemoryTelegramTransport) {
        self.base = base
    }

    func sendDocument(_ request: SendDocumentRequest) async throws -> SentDocument {
        try await base.sendDocument(request)
    }

    func downloadRange(_ request: DownloadRangeRequest) async throws -> Data {
        active += 1
        maxActive = max(maxActive, active)
        defer { active -= 1 }
        try await Task.sleep(nanoseconds: 5_000_000)
        return try await base.downloadRange(request)
    }

    func deleteMessage(peer: PeerIdentity, messageID: RemoteMessageID) async throws {
        try await base.deleteMessage(peer: peer, messageID: messageID)
    }

    func pinMessage(peer: PeerIdentity, messageID: RemoteMessageID, silently: Bool) async throws {
        try await base.pinMessage(peer: peer, messageID: messageID, silently: silently)
    }
}

struct IntegrityAndConcurrencyTests {
    private let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 100))
    private let payload = Data((0..<35).map { UInt8($0 % 251) })

    @Test func sha256KnownVectors() {
        #expect(ContentHash.sha256Hex(of: Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(
            ContentHash.sha256Hex(of: Data("abc".utf8))
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func corruptDownloadFailsWholeFileVerification() async throws {
        let base = InMemoryTelegramTransport()
        let transport = CorruptingTransport(base: base)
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
            transport: transport,
            planner: try PartPlanner(maxPartSize: 16),
            rootItemID: rootID,
            rootPeer: peer,
            payloadBuilder: OpaqueJSONIndexBuilder()
        )
        let item = try await useCase.createFile(name: "c.bin", contents: payload)
        #expect(item.contentHash == ContentHash.sha256(of: payload))

        do {
            _ = try await useCase.fetchRange(
                itemID: item.id, range: try ByteRange(offset: 0, length: Int64(payload.count))
            )
            Issue.record("Expected integrityCheckFailed")
        } catch let error as DriveError {
            #expect(error == .integrityCheckFailed)
        }
    }

    @Test func partDownloadsAreBounded() async throws {
        let base = InMemoryTelegramTransport()
        let tracking = ConcurrencyTrackingTransport(base: base)
        let parts = try await PartUploader(transport: base).upload(
            payload, peer: peer, fileName: "a.bin", planner: try PartPlanner(maxPartSize: 10)
        )
        let manifest = try PartManifest(logicalSize: Int64(payload.count), parts: parts)

        let result = try await RangeDownloader(transport: tracking, maxConcurrentParts: 2).download(
            manifest: manifest, range: try ByteRange(offset: 0, length: Int64(payload.count))
        )

        #expect(result == payload)
        #expect(await tracking.maxActive == 2)
    }

    @Test func sequentialDownloadsNeverOverlap() async throws {
        let base = InMemoryTelegramTransport()
        let tracking = ConcurrencyTrackingTransport(base: base)
        let parts = try await PartUploader(transport: base).upload(
            payload, peer: peer, fileName: "a.bin", planner: try PartPlanner(maxPartSize: 10)
        )
        let manifest = try PartManifest(logicalSize: Int64(payload.count), parts: parts)

        _ = try await RangeDownloader(transport: tracking, maxConcurrentParts: 1).download(
            manifest: manifest, range: try ByteRange(offset: 0, length: Int64(payload.count))
        )
        #expect(await tracking.maxActive == 1)
    }
}
