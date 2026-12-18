import CryptoKit
import Domain
import Foundation

/// Reads plaintext ranges from a v2-encrypted file stored remotely.
///
/// The caller supplies a ciphertext fetcher (typically backed by the part map
/// and the Telegram transport). Only whole encrypted chunks are fetched,
/// authenticated and then sliced, matching docs/10 §5.
public actor V2EncryptedRangeReader {
    public typealias CiphertextFetcher = @Sendable (ByteRange) async throws -> Data

    private static let fixedHeaderLength = 46

    private let fetch: CiphertextFetcher
    private let keyData: Data
    private var header: V2FileHeader?
    private var headerLength = 0

    /// `dataKey` is the raw 32-byte key. Raw bytes are used because
    /// `SymmetricKey` is not `Sendable` and must not cross into the actor.
    public init(fetch: @escaping CiphertextFetcher, dataKey: Data) {
        self.fetch = fetch
        self.keyData = dataKey
    }

    public func readPlaintext(range: ByteRange) async throws -> Data {
        let header = try await loadHeader()
        try range.validate(fileSize: header.plaintextSize)
        guard range.length > 0 else {
            return Data()
        }

        let chunkSize = Int64(header.chunkSize)
        let firstIndex = range.offset / chunkSize
        let lastIndex = (range.endOffset - 1) / chunkSize

        var result = Data()
        result.reserveCapacity(Int(range.length))

        for index in firstIndex...lastIndex {
            let chunkPlainStart = index * chunkSize
            let chunkPlainLength = min(chunkSize, header.plaintextSize - chunkPlainStart)
            let cipherOffset = headerLength + Int(index) * (8 + header.chunkSize + V2FileFormat.tagLength)
            let cipherLength = 8 + Int(chunkPlainLength) + V2FileFormat.tagLength

            let blob = try await fetch(
                try ByteRange(offset: Int64(cipherOffset), length: Int64(cipherLength))
            )
            guard Int64(blob.count) == Int64(cipherLength) else {
                throw V2CryptoError.corruptStructure
            }
            let plaintext = try Self.authenticate(
                blob: blob,
                expectedIndex: UInt32(index),
                plaintextLength: UInt32(chunkPlainLength),
                header: header,
                keyData: keyData
            )

            let sliceStart = max(range.offset, chunkPlainStart) - chunkPlainStart
            let sliceEnd = min(range.endOffset, chunkPlainStart + chunkPlainLength) - chunkPlainStart
            guard sliceEnd <= Int64(plaintext.count), sliceStart < sliceEnd else {
                throw V2CryptoError.corruptStructure
            }
            result.append(plaintext[Int(sliceStart)..<Int(sliceEnd)])
        }

        guard Int64(result.count) == range.length else {
            throw V2CryptoError.corruptStructure
        }
        return result
    }

    // MARK: - Header

    private func loadHeader() async throws -> V2FileHeader {
        if let header {
            return header
        }

        let fixed = try await fetch(
            try ByteRange(offset: 0, length: Int64(Self.fixedHeaderLength))
        )
        guard fixed.count == Self.fixedHeaderLength else {
            throw V2CryptoError.invalidHeader
        }
        let envelopeLength = Int(try fixed.readUInt32(at: 42))
        guard envelopeLength > 0 else {
            throw V2CryptoError.invalidHeader
        }
        let envelope = try await fetch(
            try ByteRange(offset: Int64(Self.fixedHeaderLength), length: Int64(envelopeLength))
        )
        guard envelope.count == envelopeLength else {
            throw V2CryptoError.invalidHeader
        }

        let parsed = try V2FileReader.parseHeader(from: fixed + envelope)
        header = parsed
        headerLength = Self.fixedHeaderLength + envelopeLength
        return parsed
    }

    // MARK: - Chunk authentication

    private static func authenticate(
        blob: Data,
        expectedIndex: UInt32,
        plaintextLength: UInt32,
        header: V2FileHeader,
        keyData: Data
    ) throws -> Data {
        guard blob.count >= 8 else {
            throw V2CryptoError.corruptStructure
        }
        let index = try blob.readUInt32(at: 0)
        let length = try blob.readUInt32(at: 4)
        guard index == expectedIndex, length == plaintextLength else {
            throw V2CryptoError.corruptStructure
        }

        let ciphertext = blob[8..<(8 + Int(length))]
        let tag = blob[(8 + Int(length))..<blob.count]
        let nonce = try V2FileFormat.chunkNonce(fileNonce: header.fileNonce, chunkIndex: index)
        let aad = V2FileFormat.associatedData(
            fileUUID: header.fileUUID,
            chunkIndex: index,
            plaintextLength: length,
            chunkSize: UInt32(header.chunkSize)
        )

        do {
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: SymmetricKey(data: keyData), authenticating: aad)
        } catch {
            throw V2CryptoError.authenticationFailed
        }
    }
}
