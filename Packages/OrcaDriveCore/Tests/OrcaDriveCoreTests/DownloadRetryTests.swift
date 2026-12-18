import Domain
import Foundation
import Testing
import TransferEngine

@testable import TelegramCore

/// Fails a configurable number of downloads before succeeding.
private actor FlakyTransport: TelegramTransport {
    private let base: InMemoryTelegramTransport
    private var remainingFailures: Int
    private let failure: DriveError
    private(set) var attempts = 0

    init(base: InMemoryTelegramTransport, failures: Int, failure: DriveError = .networkUnavailable) {
        self.base = base
        self.remainingFailures = failures
        self.failure = failure
    }

    func sendDocument(_ request: SendDocumentRequest) async throws -> SentDocument {
        try await base.sendDocument(request)
    }

    func downloadRange(_ request: DownloadRangeRequest) async throws -> Data {
        attempts += 1
        if remainingFailures > 0 {
            remainingFailures -= 1
            throw failure
        }
        return try await base.downloadRange(request)
    }

    func deleteMessage(peer: PeerIdentity, messageID: RemoteMessageID) async throws {
        try await base.deleteMessage(peer: peer, messageID: messageID)
    }

    func pinMessage(peer: PeerIdentity, messageID: RemoteMessageID, silently: Bool) async throws {
        try await base.pinMessage(peer: peer, messageID: messageID, silently: silently)
    }
}

struct DownloadRetryTests {
    private let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 100))
    private let payload = Data((0..<35).map { UInt8($0 % 251) })

    private func makeManifest(_ transport: InMemoryTelegramTransport) async throws -> PartManifest {
        let parts = try await PartUploader(transport: transport).upload(
            payload, peer: peer, fileName: "retry.bin", planner: try PartPlanner(maxPartSize: 10)
        )
        return try PartManifest(logicalSize: Int64(payload.count), parts: parts)
    }

    @Test func transientFailuresAreRetried() async throws {
        let base = InMemoryTelegramTransport()
        let manifest = try await makeManifest(base)
        let flaky = FlakyTransport(base: base, failures: 2)
        let policy = try RetryPolicy(maxAttempts: 5, baseDelay: 0.001, maxDelay: 0.01, jitterFraction: 0)

        let data = try await RangeDownloader(
            transport: flaky, maxConcurrentParts: 1, retryPolicy: policy
        ).download(manifest: manifest, range: try ByteRange(offset: 0, length: Int64(payload.count)))

        #expect(data == payload)
        // 4 parts, the first needed 2 retries.
        #expect(await flaky.attempts == 6)
    }

    @Test func permanentFailuresAreNotRetried() async throws {
        let base = InMemoryTelegramTransport()
        let manifest = try await makeManifest(base)
        let flaky = FlakyTransport(base: base, failures: 100, failure: .permissionDenied)
        let policy = try RetryPolicy(maxAttempts: 5, baseDelay: 0.001, jitterFraction: 0)

        do {
            _ = try await RangeDownloader(
                transport: flaky, maxConcurrentParts: 1, retryPolicy: policy
            ).download(manifest: manifest, range: try ByteRange(offset: 0, length: 10))
            Issue.record("Expected permissionDenied")
        } catch let error as DriveError {
            #expect(error == .permissionDenied)
        }
        #expect(await flaky.attempts == 1)
    }

    @Test func retriesStopAtMaxAttempts() async throws {
        let base = InMemoryTelegramTransport()
        let manifest = try await makeManifest(base)
        let flaky = FlakyTransport(base: base, failures: 100)
        let policy = try RetryPolicy(maxAttempts: 3, baseDelay: 0.001, jitterFraction: 0)

        do {
            _ = try await RangeDownloader(
                transport: flaky, maxConcurrentParts: 1, retryPolicy: policy
            ).download(manifest: manifest, range: try ByteRange(offset: 0, length: 10))
            Issue.record("Expected networkUnavailable")
        } catch let error as DriveError {
            #expect(error == .networkUnavailable)
        }
        #expect(await flaky.attempts == 3)
    }

    @Test func withoutPolicyFailuresSurfaceImmediately() async throws {
        let base = InMemoryTelegramTransport()
        let manifest = try await makeManifest(base)
        let flaky = FlakyTransport(base: base, failures: 100)

        do {
            _ = try await RangeDownloader(transport: flaky, maxConcurrentParts: 1)
                .download(manifest: manifest, range: try ByteRange(offset: 0, length: 10))
            Issue.record("Expected networkUnavailable")
        } catch let error as DriveError {
            #expect(error == .networkUnavailable)
        }
        #expect(await flaky.attempts == 1)
    }
}
