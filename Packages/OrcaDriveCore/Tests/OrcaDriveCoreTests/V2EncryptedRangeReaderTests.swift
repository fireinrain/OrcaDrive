import CryptoKit
import Domain
import Foundation
import Testing

@testable import CryptoEngine

struct V2EncryptedRangeReaderTests {
    private let plaintext = Data((0..<2500).map { UInt8($0 % 251) })

    private final class FetchRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [ByteRange] = []

        func append(_ range: ByteRange) {
            lock.lock()
            defer { lock.unlock() }
            requests.append(range)
        }

        var all: [ByteRange] {
            lock.lock()
            defer { lock.unlock() }
            return requests
        }
    }

    private func makeEncrypted() throws -> (data: Data, key: SymmetricKey) {
        let key = try KeyEnvelope.generateDataEncryptionKey()
        let envelope = try KeyEnvelope.wrap(
            key: key, passphrase: "range-test", iterations: PBKDF2.minimumIterations
        )
        let data = try V2FileEncryptor.encrypt(
            plaintext, chunkSize: 1024, dataKey: key, keyEnvelope: envelope
        )
        return (data, key)
    }

    private func makeReader(
        encrypted: Data,
        key: SymmetricKey,
        recorder: FetchRecorder
    ) -> V2EncryptedRangeReader {
        V2EncryptedRangeReader(
            fetch: { range in
                recorder.append(range)
                try range.validate(fileSize: Int64(encrypted.count))
                return encrypted.subdata(in: Int(range.offset)..<Int(range.endOffset))
            },
            dataKey: key.withUnsafeBytes { Data($0) }
        )
    }

    @Test func readsArbitraryPlaintextRanges() async throws {
        let encrypted = try makeEncrypted()
        let recorder = FetchRecorder()
        let reader = makeReader(encrypted: encrypted.data, key: encrypted.key, recorder: recorder)

        let offsets: [Int64] = [0, 1, 1023, 1024, 1025, 2047, 2048, 2499]
        for offset in offsets {
            for length in [Int64(0), 1, 2, 1024] where offset + length <= Int64(plaintext.count) {
                let range = try ByteRange(offset: offset, length: length)
                let expected = plaintext.subdata(in: Int(offset)..<Int(offset + length))
                #expect(try await reader.readPlaintext(range: range) == expected)
            }
            let rest = try ByteRange(offset: offset, length: Int64(plaintext.count) - offset)
            #expect(try await reader.readPlaintext(range: rest) == plaintext.subdata(in: Int(offset)..<plaintext.count))
        }
    }

    @Test func fetchesWholeChunksOnly() async throws {
        let encrypted = try makeEncrypted()
        let recorder = FetchRecorder()
        let reader = makeReader(encrypted: encrypted.data, key: encrypted.key, recorder: recorder)

        _ = try await reader.readPlaintext(range: try ByteRange(offset: 2040, length: 20))

        // Two chunks intersect [2040, 2060): 1024..2048 and 2048..2500.
        // They are the last two fetches (the header fetches come first).
        let chunkRequests = Array(recorder.all.suffix(2))
        #expect(chunkRequests.count == 2)
        #expect(chunkRequests[0].offset < chunkRequests[1].offset)
        #expect(chunkRequests[0].length == Int64(8 + 1024 + V2FileFormat.tagLength))
        #expect(chunkRequests[1].length == Int64(8 + 452 + V2FileFormat.tagLength))
    }

    @Test func wrongKeyFailsAuthentication() async throws {
        let encrypted = try makeEncrypted()
        let otherKey = try KeyEnvelope.generateDataEncryptionKey()
        let reader = makeReader(encrypted: encrypted.data, key: otherKey, recorder: FetchRecorder())
        do {
            _ = try await reader.readPlaintext(range: try ByteRange(offset: 0, length: 10))
            Issue.record("Expected authenticationFailed")
        } catch let error as V2CryptoError {
            #expect(error == .authenticationFailed)
        }
    }

    @Test func rangeBeyondFileIsRejected() async throws {
        let encrypted = try makeEncrypted()
        let reader = makeReader(encrypted: encrypted.data, key: encrypted.key, recorder: FetchRecorder())
        do {
            _ = try await reader.readPlaintext(range: try ByteRange(offset: 2400, length: 200))
            Issue.record("Expected invalidRange")
        } catch let error as DriveError {
            #expect(error == .invalidRange)
        }
    }
}
