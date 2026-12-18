import Domain
import Foundation
import TelegramCore
import Testing
import TransferEngine

struct TransferPipelineTests {
    private let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 100))
    private let payload = Data((0..<35).map { UInt8($0 % 251) })

    @Test func uploadSplitsIntoContiguousParts() async throws {
        let transport = InMemoryTelegramTransport()
        let uploader = PartUploader(transport: transport)
        let planner = try PartPlanner(maxPartSize: 10)

        let parts = try await uploader.upload(payload, peer: peer, fileName: "a.bin", planner: planner)

        #expect(parts.map(\.partIndex) == [0, 1, 2, 3])
        #expect(parts.map(\.logicalOffset) == [0, 10, 20, 30])
        #expect(parts.map(\.logicalSize) == [10, 10, 10, 5])
        _ = try PartManifest(logicalSize: Int64(payload.count), parts: parts)

        let stored = await transport.storedDocumentCount()
        #expect(stored == 4)
    }

    @Test func emptyUploadHasNoParts() async throws {
        let transport = InMemoryTelegramTransport()
        let uploader = PartUploader(transport: transport)
        let parts = try await uploader.upload(
            Data(), peer: peer, fileName: "empty", planner: try PartPlanner(maxPartSize: 10))
        #expect(parts.isEmpty)
        _ = try PartManifest(logicalSize: 0, parts: parts)
    }

    @Test func downloadAcrossPartsReturnsExactBytes() async throws {
        let transport = InMemoryTelegramTransport()
        let planner = try PartPlanner(maxPartSize: 10)
        let parts = try await PartUploader(transport: transport).upload(
            payload, peer: peer, fileName: "a.bin", planner: planner)
        let manifest = try PartManifest(logicalSize: Int64(payload.count), parts: parts)
        let downloader = RangeDownloader(transport: transport)

        let range = try ByteRange(offset: 8, length: 20)
        let downloaded = try await downloader.download(manifest: manifest, range: range)
        #expect(downloaded == payload.subdata(in: 8..<28))
    }

    @Test func fullRangeDownloadMatchesPayload() async throws {
        let transport = InMemoryTelegramTransport()
        let parts = try await PartUploader(transport: transport).upload(
            payload, peer: peer, fileName: "a.bin", planner: try PartPlanner(maxPartSize: 10)
        )
        let manifest = try PartManifest(logicalSize: Int64(payload.count), parts: parts)
        let downloaded = try await RangeDownloader(transport: transport).download(
            manifest: manifest, range: try ByteRange(offset: 0, length: Int64(payload.count))
        )
        #expect(downloaded == payload)
    }

    @Test func outOfBoundsRangeIsRejected() async throws {
        let transport = InMemoryTelegramTransport()
        let parts = try await PartUploader(transport: transport).upload(
            payload, peer: peer, fileName: "a.bin", planner: try PartPlanner(maxPartSize: 10)
        )
        let manifest = try PartManifest(logicalSize: Int64(payload.count), parts: parts)
        let downloader = RangeDownloader(transport: transport)

        do {
            _ = try await downloader.download(manifest: manifest, range: try ByteRange(offset: 30, length: 10))
            Issue.record("Expected invalidRange")
        } catch let error as DriveError {
            #expect(error == .invalidRange)
        }
    }

    @Test func deletedRemoteMessageIsNoLongerReadable() async throws {
        let transport = InMemoryTelegramTransport()
        let parts = try await PartUploader(transport: transport).upload(
            payload, peer: peer, fileName: "a.bin", planner: try PartPlanner(maxPartSize: 10)
        )
        let manifest = try PartManifest(logicalSize: Int64(payload.count), parts: parts)
        let downloader = RangeDownloader(transport: transport)

        try await transport.deleteMessage(peer: parts[1].peer, messageID: parts[1].messageID)

        do {
            _ = try await downloader.download(manifest: manifest, range: try ByteRange(offset: 12, length: 2))
            Issue.record("Expected remoteObjectNotFound")
        } catch let error as DriveError {
            #expect(error == .remoteObjectNotFound)
        }
    }

    @Test func transportRejectsByteCountMismatch() async throws {
        let transport = InMemoryTelegramTransport()
        let contents = AsyncThrowingStream<Data, Error> { continuation in
            continuation.yield(Data([1, 2, 3]))
            continuation.finish()
        }
        do {
            _ = try await transport.sendDocument(
                SendDocumentRequest(peer: peer, fileName: "x", mimeType: nil, byteCount: 5, contents: contents)
            )
            Issue.record("Expected integrityCheckFailed")
        } catch let error as DriveError {
            #expect(error == .integrityCheckFailed)
        }
    }
}
