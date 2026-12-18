import CryptoEngine
import CryptoKit
import Domain
import Foundation

/// Supplies the data-encryption key for a file item.
///
/// Implementations decide where the key lives: Keychain, a passphrase-derived
/// envelope, or a test constant. The core never persists plaintext keys.
public protocol ContentKeyProviding: Sendable {
    /// Raw 32-byte key. `SymmetricKey` is not Sendable, so it never crosses
    /// the isolation boundary.
    func dataKey(for itemID: DriveItemID, descriptor: EncryptionDescriptor) async throws -> Data
}

/// Unwraps the v2 key envelope with a user passphrase (PBKDF2 + AES-GCM).
public struct PassphraseKeyProvider: ContentKeyProviding {
    private let passphrase: String

    public init(passphrase: String) {
        self.passphrase = passphrase
    }

    public func dataKey(for itemID: DriveItemID, descriptor: EncryptionDescriptor) async throws -> Data {
        guard descriptor.format == .v2AEAD,
            let envelopeData = descriptor.wrappedKeyEnvelope
        else {
            throw DriveError.unsupportedFormat
        }
        let envelope: WrappedKeyEnvelope
        do {
            envelope = try JSONDecoder().decode(WrappedKeyEnvelope.self, from: envelopeData)
        } catch {
            throw DriveError.corruptIndex
        }
        do {
            let key = try KeyEnvelope.unwrap(envelope, passphrase: passphrase)
            return key.withUnsafeBytes { Data($0) }
        } catch {
            throw DriveError.cryptoAuthenticationFailed
        }
    }
}
