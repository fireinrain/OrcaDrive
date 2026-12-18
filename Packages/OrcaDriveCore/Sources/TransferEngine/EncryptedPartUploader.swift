import CryptoEngine
import CryptoKit
import Domain
import Foundation
import TelegramCore

/// Encrypts a source file into the v2 format and uploads the ciphertext as
/// Telegram parts.
///
/// The ciphertext size is computed up front (header + plaintext + per-chunk
/// overhead) so parts can be planned before streaming. The returned content
/// hash is the SHA-256 of the *plaintext*, matching `DriveItem.contentHash`.
public struct EncryptedPartUploader: Sendable {
    private let uploader: StreamingPartUploader

    public init(transport: any TelegramTransport) {
        self.uploader = StreamingPartUploader(transport: transport)
    }

    public func upload(
        source: FileReadSource,
        plaintextSize: Int64,
        peer: PeerIdentity,
        fileName: String,
        mimeType: String? = nil,
        chunkSize: Int = 1024 * 1024,
        dataKey: SymmetricKey,
        keyEnvelope: WrappedKeyEnvelope,
        planner: PartPlanner,
        onPartUploaded: (@Sendable (RemotePart) async throws -> Void)? = nil
    ) async throws -> StreamingUploadResult {
        guard plaintextSize >= 0 else {
            throw DriveError.invalidRange
        }
        let encryptor = try V2StreamEncryptor(
            chunkSize: chunkSize,
            plaintextSize: plaintextSize,
            dataKey: dataKey,
            keyEnvelope: keyEnvelope
        )

        let envelopeLength = try JSONEncoder().encode(keyEnvelope).count
        let chunkCount =
            plaintextSize == 0
            ? 0
            : (plaintextSize + Int64(chunkSize) - 1) / Int64(chunkSize)
        // 46 = fixed header bytes; every chunk adds 8-byte header + 16-byte tag.
        let ciphertextSize =
            Int64(46 + envelopeLength)
            + plaintextSize
            + chunkCount * Int64(8 + V2FileFormat.tagLength)

        let hasher = StreamingHasher()
        let plaintextStream = AsyncThrowingStream<Data, Error>(unfolding: {
            guard let chunk = try await source.read(upToCount: 256 * 1024), !chunk.isEmpty else {
                return nil
            }
            await hasher.update(chunk)
            return chunk
        })

        let parts = try await uploader.upload(
            stream: encryptor.encrypt(plaintextStream),
            byteCount: ciphertextSize,
            peer: peer,
            fileName: fileName,
            mimeType: mimeType,
            planner: planner,
            onPartUploaded: onPartUploaded
        )
        return StreamingUploadResult(parts: parts, contentHash: await hasher.finalize())
    }
}
