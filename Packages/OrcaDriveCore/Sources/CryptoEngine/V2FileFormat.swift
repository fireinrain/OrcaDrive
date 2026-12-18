import CryptoKit
import Domain
import Foundation
import Security

/// Versioned chunked-AEAD file format (v2), the only format written for new
/// files. Older CTR-encrypted files are not read (AGENTS.md §7–8, docs/10 §4–5).
///
/// Layout (big-endian):
/// ```
/// header:
///   magic        5 bytes  "OCRV2"
///   version      1 byte   (2)
///   fileUUID    16 bytes
///   fileNonce    8 bytes  (random per file)
///   chunkSize    4 bytes  (plaintext bytes per chunk)
///   plaintextSize 8 bytes
///   envelopeLength 4 bytes
///   envelope     JSON-encoded WrappedKeyEnvelope
/// chunk (repeated):
///   chunkIndex      4 bytes
///   plaintextLength 4 bytes
///   ciphertext      plaintextLength bytes
///   tag             16 bytes
/// ```
///
/// Nonce = fileNonce (8 bytes) || chunkIndex (4 bytes), so nonces are unique
/// per key without relying on collision probability. AAD binds fileUUID,
/// format version, chunk index, plaintext length and chunk size.
public enum V2FileFormat {
    public static let magic = Data("OCRV2".utf8)
    public static let version: UInt8 = 2
    public static let tagLength = 16
    public static let maximumChunkSize = 16 * 1024 * 1024
    public static let minimumChunkSize = 1024
}

public struct V2FileHeader: Hashable, Sendable {
    public let fileUUID: UUID
    public let fileNonce: Data
    public let chunkSize: Int
    public let plaintextSize: Int64
    public let keyEnvelope: WrappedKeyEnvelope
    /// Byte offset of the first chunk (derived from the envelope length).
    public let chunkTableOffset: Int
}

public enum V2CryptoError: Swift.Error, Sendable, Equatable {
    case invalidHeader
    case unsupportedVersion
    case invalidChunkSize
    case corruptStructure
    case authenticationFailed
    case rangeOutOfBounds
}

// MARK: - Encrypt

public enum V2FileEncryptor {
    public static func encrypt(
        _ plaintext: Data,
        fileUUID: UUID = UUID(),
        chunkSize: Int = 4 * 1024 * 1024,
        dataKey: SymmetricKey,
        keyEnvelope: WrappedKeyEnvelope
    ) throws -> Data {
        guard chunkSize >= V2FileFormat.minimumChunkSize,
            chunkSize <= V2FileFormat.maximumChunkSize
        else {
            throw V2CryptoError.invalidChunkSize
        }

        var fileNonceBytes = [UInt8](repeating: 0, count: 8)
        guard SecRandomCopyBytes(kSecRandomDefault, fileNonceBytes.count, &fileNonceBytes) == errSecSuccess else {
            throw V2CryptoError.invalidHeader
        }
        let fileNonce = Data(fileNonceBytes)

        var output = try V2FileFormat.makeHeader(
            fileUUID: fileUUID,
            fileNonce: fileNonce,
            chunkSize: chunkSize,
            plaintextSize: Int64(plaintext.count),
            keyEnvelope: keyEnvelope
        )

        var index: UInt32 = 0
        var offset = plaintext.startIndex
        while offset < plaintext.endIndex {
            let end = min(offset + chunkSize, plaintext.endIndex)
            let chunk = plaintext[offset..<end]
            let sealed = try sealChunk(
                Data(chunk),
                chunkIndex: index,
                chunkSize: chunkSize,
                fileUUID: fileUUID,
                fileNonce: fileNonce,
                dataKey: dataKey
            )
            output.appendUInt32(index)
            output.appendUInt32(UInt32(chunk.count))
            output.append(sealed.ciphertext)
            output.append(sealed.tag)
            index += 1
            offset = end
        }
        return output
    }

    static func sealChunk(
        _ plaintext: Data,
        chunkIndex: UInt32,
        chunkSize: Int,
        fileUUID: UUID,
        fileNonce: Data,
        dataKey: SymmetricKey
    ) throws -> AES.GCM.SealedBox {
        let nonce = try V2FileFormat.chunkNonce(fileNonce: fileNonce, chunkIndex: chunkIndex)
        let aad = V2FileFormat.associatedData(
            fileUUID: fileUUID,
            chunkIndex: chunkIndex,
            plaintextLength: UInt32(plaintext.count),
            chunkSize: UInt32(chunkSize)
        )
        return try AES.GCM.seal(plaintext, using: dataKey, nonce: nonce, authenticating: aad)
    }
}

// MARK: - Decrypt / random access

public struct V2FileReader: Sendable {
    public let header: V2FileHeader
    public let plaintextSize: Int64

    private let raw: Data
    private let chunkRanges: [Range<Int>]

    public init(data: Data, dataKey: SymmetricKey) throws {
        self.raw = data
        self.header = try Self.parseHeader(from: data)
        self.plaintextSize = header.plaintextSize
        self.keyData = dataKey.withUnsafeBytes { Data($0) }

        var ranges: [Range<Int>] = []
        var cursor = header.chunkTableOffset
        var remaining = header.plaintextSize
        var expectedIndex: UInt32 = 0

        while remaining > 0 {
            guard cursor + 8 <= data.count else {
                throw V2CryptoError.corruptStructure
            }
            let index = try data.readUInt32(at: cursor)
            let length = try data.readUInt32(at: cursor + 4)
            guard index == expectedIndex else {
                throw V2CryptoError.corruptStructure
            }
            let expectedLength = UInt32(min(Int64(header.chunkSize), remaining))
            guard length == expectedLength, length > 0 else {
                throw V2CryptoError.corruptStructure
            }

            let chunkStart = cursor
            let chunkEnd = chunkStart + 8 + Int(length) + V2FileFormat.tagLength
            guard chunkEnd <= data.count else {
                throw V2CryptoError.corruptStructure
            }
            ranges.append(chunkStart..<chunkEnd)

            cursor = chunkEnd
            remaining -= Int64(length)
            expectedIndex += 1
        }
        guard remaining == 0, cursor == data.count else {
            throw V2CryptoError.corruptStructure
        }

        self.chunkRanges = ranges
    }

    /// Raw key bytes; `SymmetricKey` is recreated per operation so this struct
    /// stays `Sendable`.
    private let keyData: Data

    private var dataKey: SymmetricKey {
        SymmetricKey(data: keyData)
    }

    public var chunkCount: Int {
        chunkRanges.count
    }

    /// Full plaintext of one chunk, authenticated before returning.
    public func plaintextChunk(at index: Int) throws -> Data {
        guard chunkRanges.indices.contains(index) else {
            throw V2CryptoError.rangeOutOfBounds
        }
        let chunkRange = chunkRanges[index]
        let chunkIndex = try raw.readUInt32(at: chunkRange.lowerBound)
        let plaintextLength = try raw.readUInt32(at: chunkRange.lowerBound + 4)
        let ciphertextStart = chunkRange.lowerBound + 8
        let ciphertextEnd = ciphertextStart + Int(plaintextLength)
        let ciphertext = raw[ciphertextStart..<ciphertextEnd]
        let tag = raw[ciphertextEnd..<chunkRange.upperBound]

        let nonce = try V2FileFormat.chunkNonce(fileNonce: header.fileNonce, chunkIndex: chunkIndex)
        let aad = V2FileFormat.associatedData(
            fileUUID: header.fileUUID,
            chunkIndex: chunkIndex,
            plaintextLength: plaintextLength,
            chunkSize: UInt32(header.chunkSize)
        )

        do {
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: dataKey, authenticating: aad)
        } catch {
            throw V2CryptoError.authenticationFailed
        }
    }

    /// Random access: decrypts only the chunks that intersect `range`,
    /// always authenticating whole chunks before slicing.
    public func plaintext(range: ByteRange) throws -> Data {
        try range.validate(fileSize: plaintextSize)
        guard range.length > 0 else {
            return Data()
        }

        var result = Data()
        result.reserveCapacity(Int(range.length))
        for index in chunkRanges.indices {
            let chunkLogicalStart = Int64(index) * Int64(header.chunkSize)
            let chunkLogicalEnd = min(chunkLogicalStart + Int64(header.chunkSize), plaintextSize)
            guard chunkLogicalEnd > range.offset else {
                continue
            }
            guard chunkLogicalStart < range.endOffset else {
                break
            }

            let sliceStart = max(range.offset, chunkLogicalStart)
            let sliceEnd = min(range.endOffset, chunkLogicalEnd)
            let chunkPlaintext = try plaintextChunk(at: index)
            let localStart = Int(sliceStart - chunkLogicalStart)
            let localEnd = Int(sliceEnd - chunkLogicalStart)
            guard localEnd <= chunkPlaintext.count else {
                throw V2CryptoError.corruptStructure
            }
            result.append(chunkPlaintext[localStart..<localEnd])
        }

        guard Int64(result.count) == range.length else {
            throw V2CryptoError.corruptStructure
        }
        return result
    }

    // MARK: Header parsing

    static func parseHeader(from data: Data) throws -> V2FileHeader {
        let fixedLength = 5 + 1 + 16 + 8 + 4 + 8 + 4
        guard data.count >= fixedLength else {
            throw V2CryptoError.invalidHeader
        }
        guard data.prefix(5) == V2FileFormat.magic else {
            throw V2CryptoError.invalidHeader
        }
        let version = data[5]
        guard version == V2FileFormat.version else {
            throw V2CryptoError.unsupportedVersion
        }

        let uuidBytes = data[6..<22]
        let fileUUID = uuidFromBytes(Data(uuidBytes))
        let fileNonce = Data(data[22..<30])
        let chunkSize = Int(try data.readUInt32(at: 30))
        guard chunkSize >= V2FileFormat.minimumChunkSize,
            chunkSize <= V2FileFormat.maximumChunkSize
        else {
            throw V2CryptoError.invalidChunkSize
        }
        let plaintextSize = Int64(bitPattern: try data.readUInt64(at: 34))
        guard plaintextSize >= 0 else {
            throw V2CryptoError.invalidHeader
        }
        let envelopeLength = Int(try data.readUInt32(at: 42))
        guard envelopeLength > 0, fixedLength + envelopeLength <= data.count else {
            throw V2CryptoError.invalidHeader
        }

        let envelopeData = data[(fixedLength)..<(fixedLength + envelopeLength)]
        let envelope: WrappedKeyEnvelope
        do {
            envelope = try JSONDecoder().decode(WrappedKeyEnvelope.self, from: envelopeData)
        } catch {
            throw V2CryptoError.invalidHeader
        }

        return V2FileHeader(
            fileUUID: fileUUID,
            fileNonce: fileNonce,
            chunkSize: chunkSize,
            plaintextSize: plaintextSize,
            keyEnvelope: envelope,
            chunkTableOffset: fixedLength + envelopeLength
        )
    }
}

extension V2FileHeader {
}

extension V2FileFormat {
    static func makeHeader(
        fileUUID: UUID,
        fileNonce: Data,
        chunkSize: Int,
        plaintextSize: Int64,
        keyEnvelope: WrappedKeyEnvelope
    ) throws -> Data {
        guard fileNonce.count == 8, plaintextSize >= 0 else {
            throw V2CryptoError.invalidHeader
        }
        var output = Data()
        output.append(magic)
        output.append(version)
        output.append(contentsOf: uuidBytes(fileUUID))
        output.append(fileNonce)
        output.appendUInt32(UInt32(chunkSize))
        output.appendUInt64(UInt64(plaintextSize))

        let envelopeData = try JSONEncoder().encode(keyEnvelope)
        output.appendUInt32(UInt32(envelopeData.count))
        output.append(envelopeData)
        return output
    }

    static func chunkNonce(fileNonce: Data, chunkIndex: UInt32) throws -> AES.GCM.Nonce {
        guard fileNonce.count == 8 else {
            throw V2CryptoError.invalidHeader
        }
        var nonceData = fileNonce
        nonceData.appendUInt32(chunkIndex)
        return try AES.GCM.Nonce(data: nonceData)
    }

    static func associatedData(
        fileUUID: UUID,
        chunkIndex: UInt32,
        plaintextLength: UInt32,
        chunkSize: UInt32
    ) -> Data {
        var aad = Data()
        aad.append(contentsOf: uuidBytes(fileUUID))
        aad.append(version)
        aad.appendUInt32(chunkIndex)
        aad.appendUInt32(plaintextLength)
        aad.appendUInt32(chunkSize)
        return aad
    }
}

// MARK: - Binary helpers

func uuidBytes(_ uuid: UUID) -> [UInt8] {
    withUnsafeBytes(of: uuid.uuid) { Array($0) }
}

func uuidFromBytes(_ bytes: Data) -> UUID {
    var raw = [UInt8](repeating: 0, count: 16)
    for (index, byte) in bytes.prefix(16).enumerated() {
        raw[index] = byte
    }
    return UUID(
        uuid: (
            raw[0], raw[1], raw[2], raw[3], raw[4], raw[5], raw[6], raw[7],
            raw[8], raw[9], raw[10], raw[11], raw[12], raw[13], raw[14], raw[15]
        )
    )
}

extension Data {
    mutating func appendUInt32(_ value: UInt32) {
        var bigEndian = value.bigEndian
        Swift.withUnsafeBytes(of: &bigEndian) { append(contentsOf: $0) }
    }

    mutating func appendUInt64(_ value: UInt64) {
        var bigEndian = value.bigEndian
        Swift.withUnsafeBytes(of: &bigEndian) { append(contentsOf: $0) }
    }

    func readUInt32(at offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= count else {
            throw V2CryptoError.corruptStructure
        }
        return UInt32(self[offset]) << 24
            | UInt32(self[offset + 1]) << 16
            | UInt32(self[offset + 2]) << 8
            | UInt32(self[offset + 3])
    }

    func readUInt64(at offset: Int) throws -> UInt64 {
        guard offset >= 0, offset + 8 <= count else {
            throw V2CryptoError.corruptStructure
        }
        var value: UInt64 = 0
        for index in 0..<8 {
            value = value << 8 | UInt64(self[offset + index])
        }
        return value
    }
}
