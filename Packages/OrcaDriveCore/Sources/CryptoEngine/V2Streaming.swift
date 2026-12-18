import CryptoKit
import Foundation
import Security

/// Streaming v2 writer: emits the header once, then authenticated chunks.
///
/// The plaintext size must be known up front (it is part of the header). Only
/// one `chunkSize` buffer is held in memory.
public struct V2StreamEncryptor: Sendable {
    private let fileUUID: UUID
    private let chunkSize: Int
    private let plaintextSize: Int64
    private let keyData: Data
    private let keyEnvelope: WrappedKeyEnvelope

    public init(
        fileUUID: UUID = UUID(),
        chunkSize: Int = 4 * 1024 * 1024,
        plaintextSize: Int64,
        dataKey: SymmetricKey,
        keyEnvelope: WrappedKeyEnvelope
    ) throws {
        guard chunkSize >= V2FileFormat.minimumChunkSize,
            chunkSize <= V2FileFormat.maximumChunkSize,
            plaintextSize >= 0
        else {
            throw V2CryptoError.invalidChunkSize
        }
        self.fileUUID = fileUUID
        self.chunkSize = chunkSize
        self.plaintextSize = plaintextSize
        self.keyData = dataKey.withUnsafeBytes { Data($0) }
        self.keyEnvelope = keyEnvelope
    }

    public func encrypt(_ source: AsyncThrowingStream<Data, Error>) -> AsyncThrowingStream<Data, Error> {
        let fileUUID = self.fileUUID
        let chunkSize = self.chunkSize
        let plaintextSize = self.plaintextSize
        let keyData = self.keyData
        let keyEnvelope = self.keyEnvelope

        return AsyncThrowingStream { continuation in
            Task { @Sendable in
                do {
                    var fileNonceBytes = [UInt8](repeating: 0, count: 8)
                    guard SecRandomCopyBytes(kSecRandomDefault, fileNonceBytes.count, &fileNonceBytes) == errSecSuccess
                    else {
                        throw V2CryptoError.invalidHeader
                    }
                    let fileNonce = Data(fileNonceBytes)
                    continuation.yield(
                        try V2FileFormat.makeHeader(
                            fileUUID: fileUUID,
                            fileNonce: fileNonce,
                            chunkSize: chunkSize,
                            plaintextSize: plaintextSize,
                            keyEnvelope: keyEnvelope
                        )
                    )

                    let dataKey = SymmetricKey(data: keyData)
                    var buffer = Data()
                    var chunkIndex: UInt32 = 0
                    var total: Int64 = 0

                    func emit(_ plaintext: Data) throws {
                        let sealed = try V2FileEncryptor.sealChunk(
                            plaintext,
                            chunkIndex: chunkIndex,
                            chunkSize: chunkSize,
                            fileUUID: fileUUID,
                            fileNonce: fileNonce,
                            dataKey: dataKey
                        )
                        var output = Data()
                        output.appendUInt32(chunkIndex)
                        output.appendUInt32(UInt32(plaintext.count))
                        output.append(sealed.ciphertext)
                        output.append(sealed.tag)
                        continuation.yield(output)
                        chunkIndex += 1
                    }

                    for try await piece in source {
                        buffer.append(piece)
                        total += Int64(piece.count)
                        guard total <= plaintextSize else {
                            throw V2CryptoError.corruptStructure
                        }
                        while buffer.count >= chunkSize {
                            let chunk = buffer.prefix(chunkSize)
                            buffer.removeFirst(chunkSize)
                            try emit(Data(chunk))
                        }
                    }

                    guard total == plaintextSize else {
                        throw V2CryptoError.corruptStructure
                    }
                    if !buffer.isEmpty {
                        try emit(buffer)
                    } else if plaintextSize > 0, chunkIndex == 0 {
                        throw V2CryptoError.corruptStructure
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}

/// Streaming v2 reader: validates the header and authenticates each chunk
/// before yielding its plaintext.
public struct V2StreamDecryptor: Sendable {
    private let keyData: Data

    public init(dataKey: SymmetricKey) {
        self.keyData = dataKey.withUnsafeBytes { Data($0) }
    }

    public func decrypt(_ source: AsyncThrowingStream<Data, Error>) -> AsyncThrowingStream<Data, Error> {
        let keyData = self.keyData
        return AsyncThrowingStream { continuation in
            Task { @Sendable in
                do {
                    var parser = V2StreamParser(keyData: keyData)
                    for try await piece in source {
                        for plaintext in try parser.consume(piece) {
                            continuation.yield(plaintext)
                        }
                    }
                    try parser.finish()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}

/// Incremental parser shared by the streaming decryptor.
struct V2StreamParser {
    private let keyData: Data
    private var buffer = Data()
    private var header: V2FileHeader?
    private var expectedIndex: UInt32 = 0
    private var plaintextConsumed: Int64 = 0

    init(keyData: Data) {
        self.keyData = keyData
    }

    mutating func consume(_ input: Data) throws -> [Data] {
        buffer.append(input)
        var output: [Data] = []

        while true {
            if header == nil {
                guard buffer.count >= 46 else {
                    break
                }
                let envelopeLength = Int(try buffer.readUInt32(at: 42))
                let headerLength = 46 + envelopeLength
                guard buffer.count >= headerLength else {
                    break
                }
                header = try V2FileReader.parseHeader(from: Data(buffer.prefix(headerLength)))
                buffer = Data(buffer.dropFirst(headerLength))
                continue
            }

            guard let header, buffer.count >= 8 else {
                break
            }
            let index = try buffer.readUInt32(at: 0)
            let length = UInt32(try buffer.readUInt32(at: 4))
            let total = 8 + Int(length) + V2FileFormat.tagLength
            guard buffer.count >= total else {
                break
            }

            let remaining = header.plaintextSize - plaintextConsumed
            guard index == expectedIndex,
                remaining > 0,
                length > 0,
                Int64(length) == min(Int64(header.chunkSize), remaining)
            else {
                throw V2CryptoError.corruptStructure
            }

            let ciphertext = buffer[8..<(8 + Int(length))]
            let tag = buffer[(8 + Int(length))..<total]
            let nonce = try V2FileFormat.chunkNonce(fileNonce: header.fileNonce, chunkIndex: index)
            let aad = V2FileFormat.associatedData(
                fileUUID: header.fileUUID,
                chunkIndex: index,
                plaintextLength: length,
                chunkSize: UInt32(header.chunkSize)
            )

            let plaintext: Data
            do {
                let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
                plaintext = try AES.GCM.open(box, using: SymmetricKey(data: keyData), authenticating: aad)
            } catch {
                throw V2CryptoError.authenticationFailed
            }

            buffer = Data(buffer.dropFirst(total))
            expectedIndex += 1
            plaintextConsumed += Int64(length)
            output.append(plaintext)
        }
        return output
    }

    mutating func finish() throws {
        guard buffer.isEmpty,
            let header,
            plaintextConsumed == header.plaintextSize
        else {
            throw V2CryptoError.corruptStructure
        }
    }
}
