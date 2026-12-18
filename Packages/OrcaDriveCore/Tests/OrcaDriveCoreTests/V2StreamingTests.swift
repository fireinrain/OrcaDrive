import CryptoKit
import Domain
import Foundation
import Testing

@testable import CryptoEngine

struct V2StreamingTests {
    private let plaintext = Data((0..<2500).map { UInt8($0 % 251) })

    private func stream(_ pieces: [Data]) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            for piece in pieces {
                continuation.yield(piece)
            }
            continuation.finish()
        }
    }

    private func collect(_ stream: AsyncThrowingStream<Data, Error>) async throws -> Data {
        var result = Data()
        for try await piece in stream {
            result.append(piece)
        }
        return result
    }

    private func split(_ data: Data, _ sizes: [Int]) -> [Data] {
        var pieces: [Data] = []
        var offset = 0
        var index = 0
        while offset < data.count {
            let size = sizes[index % sizes.count]
            let end = min(offset + size, data.count)
            pieces.append(data.subdata(in: offset..<end))
            offset = end
            index += 1
        }
        return pieces
    }

    private func makeKey() throws -> (key: SymmetricKey, envelope: WrappedKeyEnvelope) {
        let key = try KeyEnvelope.generateDataEncryptionKey()
        let envelope = try KeyEnvelope.wrap(
            key: key, passphrase: "stream-test", iterations: PBKDF2.minimumIterations
        )
        return (key, envelope)
    }

    @Test func streamRoundTrip() async throws {
        let (key, envelope) = try makeKey()
        let encryptor = try V2StreamEncryptor(
            chunkSize: 1024, plaintextSize: Int64(plaintext.count), dataKey: key, keyEnvelope: envelope
        )

        let encrypted = try await collect(encryptor.encrypt(stream(split(plaintext, [1, 7, 513, 1024]))))
        let decrypted = try await collect(
            V2StreamDecryptor(dataKey: key).decrypt(stream(split(encrypted, [3, 100, 2048, 5])))
        )
        #expect(decrypted == plaintext)
    }

    @Test func streamOutputIsReadableByBufferedReader() async throws {
        let (key, envelope) = try makeKey()
        let encryptor = try V2StreamEncryptor(
            chunkSize: 1024, plaintextSize: Int64(plaintext.count), dataKey: key, keyEnvelope: envelope
        )
        let encrypted = try await collect(encryptor.encrypt(stream(split(plaintext, [333]))))

        let reader = try V2FileReader(data: encrypted, dataKey: key)
        #expect(try reader.plaintext(range: ByteRange(offset: 0, length: Int64(plaintext.count))) == plaintext)
    }

    @Test func bufferedOutputDecryptsAsStream() async throws {
        let (key, envelope) = try makeKey()
        let encrypted = try V2FileEncryptor.encrypt(
            plaintext, chunkSize: 1024, dataKey: key, keyEnvelope: envelope
        )
        let decrypted = try await collect(
            V2StreamDecryptor(dataKey: key).decrypt(stream(split(encrypted, [17, 999])))
        )
        #expect(decrypted == plaintext)
    }

    @Test func emptyFileRoundTrip() async throws {
        let (key, envelope) = try makeKey()
        let encryptor = try V2StreamEncryptor(plaintextSize: 0, dataKey: key, keyEnvelope: envelope)
        let encrypted = try await collect(encryptor.encrypt(stream([])))
        let decrypted = try await collect(V2StreamDecryptor(dataKey: key).decrypt(stream([encrypted])))
        #expect(decrypted.isEmpty)
    }

    @Test func tamperedChunkFailsAuthentication() async throws {
        let (key, envelope) = try makeKey()
        let encryptor = try V2StreamEncryptor(
            chunkSize: 1024, plaintextSize: Int64(plaintext.count), dataKey: key, keyEnvelope: envelope
        )
        var encrypted = try await collect(encryptor.encrypt(stream(split(plaintext, [777]))))

        let envelopeLength = Int(try encrypted.readUInt32(at: 42))
        let chunkStart = 46 + envelopeLength
        encrypted[chunkStart + 8] ^= 0xFF

        do {
            _ = try await collect(V2StreamDecryptor(dataKey: key).decrypt(stream([encrypted])))
            Issue.record("Expected authenticationFailed")
        } catch let error as V2CryptoError {
            #expect(error == .authenticationFailed)
        }
    }

    @Test func declaredSizeMismatchFails() async throws {
        let (key, envelope) = try makeKey()
        let encryptor = try V2StreamEncryptor(
            chunkSize: 1024, plaintextSize: 100, dataKey: key, keyEnvelope: envelope
        )
        do {
            _ = try await collect(encryptor.encrypt(stream([Data(repeating: 1, count: 90)])))
            Issue.record("Expected corruptStructure")
        } catch let error as V2CryptoError {
            #expect(error == .corruptStructure)
        }
    }
}
