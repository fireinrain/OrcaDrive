import Domain
import Foundation
import Testing
import TransferEngine

@testable import TelegramCore

struct StreamingUploadTests {
    private let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 100))

    private func makeFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(ULID.generate().description)
        try data.write(to: url)
        return url
    }

    @Test func streamingUploadMatchesBufferedContent() async throws {
        let payload = Data((0..<40).map { UInt8($0 % 251) })
        let url = try makeFile(payload)
        defer { try? FileManager.default.removeItem(at: url) }

        let transport = InMemoryTelegramTransport()
        let source = try FileReadSource(url: url)
        let uploaded = try await StreamingPartUploader(transport: transport, chunkSize: 7).upload(
            source: source,
            byteCount: Int64(payload.count),
            peer: peer,
            fileName: "stream.bin",
            planner: try PartPlanner(maxPartSize: 16)
        )

        let parts = uploaded.parts
        #expect(parts.map(\.logicalOffset) == [0, 16, 32])
        #expect(parts.map(\.logicalSize) == [16, 16, 8])
        #expect(uploaded.contentHash == ContentHash.sha256(of: payload))

        let manifest = try PartManifest(logicalSize: Int64(payload.count), parts: parts)
        let downloaded = try await RangeDownloader(transport: transport).download(
            manifest: manifest, range: try ByteRange(offset: 0, length: Int64(payload.count))
        )
        #expect(downloaded == payload)
        await source.close()
    }

    @Test func truncatedSourceFailsWithoutSendingPartialParts() async throws {
        let url = try makeFile(Data(repeating: 1, count: 10))
        defer { try? FileManager.default.removeItem(at: url) }

        let transport = InMemoryTelegramTransport()
        let source = try FileReadSource(url: url)

        do {
            _ = try await StreamingPartUploader(transport: transport, chunkSize: 4).upload(
                source: source,
                byteCount: 20,
                peer: peer,
                fileName: "short.bin",
                planner: try PartPlanner(maxPartSize: 16)
            )
            Issue.record("Expected corruptIndex")
        } catch let error as DriveError {
            #expect(error == .corruptIndex)
        }

        // First part (16 bytes) could not be completed from a 10-byte file,
        // so nothing was committed.
        #expect(await transport.storedDocumentCount() == 0)
    }

    @Test func progressReportsCumulativeBytes() async throws {
        let payload = Data(repeating: 3, count: 30)
        let url = try makeFile(payload)
        defer { try? FileManager.default.removeItem(at: url) }

        let transport = InMemoryTelegramTransport()
        let source = try FileReadSource(url: url)
        let reported = ReportedProgress()
        _ = try await StreamingPartUploader(transport: transport, chunkSize: 8).upload(
            source: source,
            byteCount: 30,
            peer: peer,
            fileName: "p.bin",
            planner: try PartPlanner(maxPartSize: 20),
            progress: { value in reported.append(value) }
        )
        #expect(reported.values == [20, 30])
        await source.close()
    }
}

/// Thread-safe progress recorder for the @Sendable callback.
private final class ReportedProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int64] = []

    func append(_ value: Int64) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(value)
    }

    var values: [Int64] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
