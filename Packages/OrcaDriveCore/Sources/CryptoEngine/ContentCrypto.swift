import Domain
import Foundation

/// Streaming content encryption boundary (docs/17 §2).
///
/// Real implementations must use audited AEAD primitives only
/// (AGENTS.md §8). The legacy CTR reader and the v2 chunked AES-GCM writer
/// are blocked on the legacy source audit and test vectors.
public protocol ContentCrypto: Sendable {
    func encrypt(
        _ source: AsyncThrowingStream<Data, Error>,
        descriptor: EncryptionDescriptor
    ) -> AsyncThrowingStream<Data, Error>

    func decrypt(
        _ source: AsyncThrowingStream<Data, Error>,
        descriptor: EncryptionDescriptor
    ) -> AsyncThrowingStream<Data, Error>
}

/// Development placeholder that performs **no** encryption.
///
/// This type exists so the skeleton can be wired end-to-end before the
/// audited crypto lands. It must never be used for user data; production
/// code paths must inject a real AEAD implementation.
public struct PlaintextCrypto: ContentCrypto {
    public init() {}

    public func encrypt(
        _ source: AsyncThrowingStream<Data, Error>,
        descriptor: EncryptionDescriptor
    ) -> AsyncThrowingStream<Data, Error> {
        source
    }

    public func decrypt(
        _ source: AsyncThrowingStream<Data, Error>,
        descriptor: EncryptionDescriptor
    ) -> AsyncThrowingStream<Data, Error> {
        source
    }
}
