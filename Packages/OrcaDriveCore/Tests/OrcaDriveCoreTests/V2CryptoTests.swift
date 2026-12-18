import CryptoKit
import Domain
import Foundation
import Testing

@testable import CryptoEngine

struct V2CryptoTests {
    private let plaintext = Data((0..<2500).map { UInt8($0 % 251) })

    private func makeEncrypted(
        plaintext: Data,
        chunkSize: Int = 1024
    ) throws -> (data: Data, key: SymmetricKey, fileUUID: UUID, envelope: WrappedKeyEnvelope) {
        let key = try KeyEnvelope.generateDataEncryptionKey()
        let envelope = try KeyEnvelope.wrap(
            key: key, passphrase: "test-passphrase", iterations: PBKDF2.minimumIterations
        )
        let fileUUID = UUID()
        let encrypted = try V2FileEncryptor.encrypt(
            plaintext,
            fileUUID: fileUUID,
            chunkSize: chunkSize,
            dataKey: key,
            keyEnvelope: envelope
        )
        return (encrypted, key, fileUUID, envelope)
    }

    private func chunkRanges(_ data: Data) throws -> [Range<Int>] {
        let envelopeLength = Int(try data.readUInt32(at: 42))
        var cursor = 46 + envelopeLength
        var ranges: [Range<Int>] = []
        while cursor < data.count {
            let length = Int(try data.readUInt32(at: cursor + 4))
            let end = cursor + 8 + length + V2FileFormat.tagLength
            ranges.append(cursor..<end)
            cursor = end
        }
        return ranges
    }

    // MARK: - Key envelope

    @Test func keyEnvelopeRoundTrip() throws {
        let key = try KeyEnvelope.generateDataEncryptionKey()
        let envelope = try KeyEnvelope.wrap(
            key: key, passphrase: "correct horse", iterations: PBKDF2.minimumIterations
        )
        let unwrapped = try KeyEnvelope.unwrap(envelope, passphrase: "correct horse")
        #expect(
            key.withUnsafeBytes { Data($0) } == unwrapped.withUnsafeBytes { Data($0) }
        )
    }

    @Test func wrongPassphraseFails() throws {
        let key = try KeyEnvelope.generateDataEncryptionKey()
        let envelope = try KeyEnvelope.wrap(
            key: key, passphrase: "right", iterations: PBKDF2.minimumIterations
        )
        #expect(throws: KeyEnvelope.EnvelopeError.wrongPassphraseOrCorruptKey) {
            _ = try KeyEnvelope.unwrap(envelope, passphrase: "wrong")
        }
    }

    @Test func kdfRejectsUnboundedParameters() {
        #expect(throws: PBKDF2.KDFError.invalidParameters) {
            _ = try PBKDF2.deriveKey(
                password: "x", salt: Data(repeating: 1, count: 16), iterations: 1
            )
        }
        #expect(throws: PBKDF2.KDFError.invalidParameters) {
            _ = try PBKDF2.deriveKey(
                password: "x", salt: Data(repeating: 1, count: 16), iterations: 10_000_001
            )
        }
        #expect(throws: PBKDF2.KDFError.invalidParameters) {
            _ = try PBKDF2.deriveKey(password: "x", salt: Data(), iterations: 10_000)
        }
    }

    // MARK: - Round trip

    @Test func multiChunkRoundTrip() throws {
        let encrypted = try makeEncrypted(plaintext: plaintext)
        let reader = try V2FileReader(data: encrypted.data, dataKey: encrypted.key)
        #expect(reader.plaintextSize == Int64(plaintext.count))
        #expect(reader.chunkCount == 3)
        #expect(try reader.plaintext(range: ByteRange(offset: 0, length: Int64(plaintext.count))) == plaintext)
    }

    @Test func exactMultipleOfChunkSize() throws {
        let exact = Data(repeating: 7, count: 2048)
        let encrypted = try makeEncrypted(plaintext: exact)
        let reader = try V2FileReader(data: encrypted.data, dataKey: encrypted.key)
        #expect(reader.chunkCount == 2)
        #expect(try reader.plaintext(range: ByteRange(offset: 0, length: 2048)) == exact)
    }

    @Test func emptyFile() throws {
        let encrypted = try makeEncrypted(plaintext: Data())
        let reader = try V2FileReader(data: encrypted.data, dataKey: encrypted.key)
        #expect(reader.chunkCount == 0)
        #expect(try reader.plaintext(range: ByteRange(offset: 0, length: 0)).isEmpty)
    }

    // MARK: - Random access

    @Test func rangeReadsMatchPlaintextAtEveryBoundary() throws {
        let encrypted = try makeEncrypted(plaintext: plaintext)
        let reader = try V2FileReader(data: encrypted.data, dataKey: encrypted.key)
        let size = Int64(plaintext.count)

        let offsets: [Int64] = [0, 1, 1023, 1024, 1025, 2047, 2048, 2499, 2500]
        for offset in offsets {
            for length in [Int64(0), 1, 2, 1024, 1025] where offset + length <= size {
                let range = try ByteRange(offset: offset, length: length)
                let expected = plaintext.subdata(in: Int(offset)..<Int(offset + length))
                #expect(try reader.plaintext(range: range) == expected)
            }
            if offset < size {
                let rest = try ByteRange(offset: offset, length: size - offset)
                #expect(try reader.plaintext(range: rest) == plaintext.subdata(in: Int(offset)..<Int(size)))
            }
        }
    }

    @Test func rangeBeyondFileIsRejected() throws {
        let encrypted = try makeEncrypted(plaintext: plaintext)
        let reader = try V2FileReader(data: encrypted.data, dataKey: encrypted.key)
        #expect(throws: DriveError.invalidRange) {
            _ = try reader.plaintext(range: ByteRange(offset: 2000, length: 1000))
        }
    }

    // MARK: - Tampering

    @Test func wrongKeyFailsAuthentication() throws {
        let encrypted = try makeEncrypted(plaintext: plaintext)
        let otherKey = try KeyEnvelope.generateDataEncryptionKey()
        let reader = try V2FileReader(data: encrypted.data, dataKey: otherKey)
        #expect(throws: V2CryptoError.authenticationFailed) {
            _ = try reader.plaintextChunk(at: 0)
        }
    }

    @Test func tamperedCiphertextFails() throws {
        let encrypted = try makeEncrypted(plaintext: plaintext)
        var tampered = encrypted.data
        let ranges = try chunkRanges(tampered)
        let target = ranges[1].lowerBound + 8
        tampered[target] ^= 0xFF

        let reader = try V2FileReader(data: tampered, dataKey: encrypted.key)
        #expect(throws: V2CryptoError.authenticationFailed) {
            _ = try reader.plaintextChunk(at: 1)
        }
    }

    @Test func tamperedTagFails() throws {
        let encrypted = try makeEncrypted(plaintext: plaintext)
        var tampered = encrypted.data
        let ranges = try chunkRanges(tampered)
        tampered[ranges[0].upperBound - 1] ^= 0x01

        let reader = try V2FileReader(data: tampered, dataKey: encrypted.key)
        #expect(throws: V2CryptoError.authenticationFailed) {
            _ = try reader.plaintextChunk(at: 0)
        }
    }

    @Test func swappedChunksFail() throws {
        let encrypted = try makeEncrypted(plaintext: plaintext)
        var tampered = encrypted.data
        let ranges = try chunkRanges(tampered)
        let first = tampered[ranges[0]]
        let second = tampered[ranges[1]]
        #expect(first.count == second.count)
        tampered.replaceSubrange(ranges[0], with: second)
        tampered.replaceSubrange(ranges[1], with: first)

        // Either the chunk index check rejects the structure up front, or the
        // AAD-bound chunk index fails authentication on read.
        do {
            let reader = try V2FileReader(data: tampered, dataKey: encrypted.key)
            #expect(throws: V2CryptoError.authenticationFailed) {
                _ = try reader.plaintextChunk(at: 0)
            }
        } catch let error as V2CryptoError {
            #expect(error == .corruptStructure)
        }
    }

    @Test func truncatedFileIsRejected() throws {
        let encrypted = try makeEncrypted(plaintext: plaintext)
        let truncated = encrypted.data.dropLast(1)
        #expect(throws: V2CryptoError.corruptStructure) {
            _ = try V2FileReader(data: Data(truncated), dataKey: encrypted.key)
        }
    }

    @Test func badMagicIsRejected() throws {
        let encrypted = try makeEncrypted(plaintext: plaintext)
        var tampered = encrypted.data
        tampered[0] = 0x00
        #expect(throws: V2CryptoError.invalidHeader) {
            _ = try V2FileReader(data: tampered, dataKey: encrypted.key)
        }
    }

    @Test func invalidChunkSizeIsRejected() throws {
        let encrypted = try makeEncrypted(plaintext: plaintext)
        var tampered = encrypted.data
        tampered[30] = 0
        tampered[31] = 0
        tampered[32] = 0
        tampered[33] = 1  // chunkSize = 1, below the minimum
        #expect(throws: V2CryptoError.invalidChunkSize) {
            _ = try V2FileReader(data: tampered, dataKey: encrypted.key)
        }
    }
}
