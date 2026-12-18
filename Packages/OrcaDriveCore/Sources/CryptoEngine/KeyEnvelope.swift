import CryptoKit
import Foundation
import Security

/// Password-wrapped data-encryption key (KEK via PBKDF2, DEK via AES-GCM).
///
/// Only the wrapped envelope is ever persisted or uploaded; the passphrase and
/// the plaintext DEK never leave memory (AGENTS.md §8, docs/10 §2).
public struct WrappedKeyEnvelope: Hashable, Codable, Sendable {
    public static let currentVersion = 1

    public let version: Int
    public let salt: Data
    public let iterations: Int
    public let nonce: Data
    public let wrappedKey: Data

    public init(
        version: Int = WrappedKeyEnvelope.currentVersion, salt: Data, iterations: Int, nonce: Data, wrappedKey: Data
    ) {
        self.version = version
        self.salt = salt
        self.iterations = iterations
        self.nonce = nonce
        self.wrappedKey = wrappedKey
    }
}

public enum KeyEnvelope {
    public enum EnvelopeError: Swift.Error, Sendable, Equatable {
        case unsupportedVersion
        case invalidParameters
        case wrongPassphraseOrCorruptKey
    }

    public static let keyLength = 32

    /// 32 random bytes from the system CSPRNG.
    public static func generateDataEncryptionKey() throws -> SymmetricKey {
        var bytes = [UInt8](repeating: 0, count: keyLength)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw EnvelopeError.invalidParameters
        }
        return SymmetricKey(data: Data(bytes))
    }

    public static func wrap(
        key: SymmetricKey,
        passphrase: String,
        iterations: Int = PBKDF2.defaultIterations
    ) throws -> WrappedKeyEnvelope {
        var salt = [UInt8](repeating: 0, count: PBKDF2.defaultSaltLength)
        guard SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt) == errSecSuccess else {
            throw EnvelopeError.invalidParameters
        }
        let saltData = Data(salt)
        let kekData = try PBKDF2.deriveKey(password: passphrase, salt: saltData, iterations: iterations)
        let kek = SymmetricKey(data: kekData)

        let sealed = try AES.GCM.seal(key.withUnsafeBytes { Data($0) }, using: kek)
        let nonce = sealed.nonce.withUnsafeBytes { Data($0) }
        return WrappedKeyEnvelope(
            salt: saltData,
            iterations: iterations,
            nonce: nonce,
            wrappedKey: sealed.ciphertext + sealed.tag
        )
    }

    public static func unwrap(_ envelope: WrappedKeyEnvelope, passphrase: String) throws -> SymmetricKey {
        guard envelope.version == WrappedKeyEnvelope.currentVersion else {
            throw EnvelopeError.unsupportedVersion
        }
        guard envelope.wrappedKey.count == keyLength + 16 else {
            throw EnvelopeError.invalidParameters
        }
        let kekData = try PBKDF2.deriveKey(
            password: passphrase, salt: envelope.salt, iterations: envelope.iterations
        )
        let kek = SymmetricKey(data: kekData)

        let ciphertext = envelope.wrappedKey.prefix(keyLength)
        let tag = envelope.wrappedKey.suffix(16)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: envelope.nonce),
                ciphertext: ciphertext,
                tag: tag
            )
            let rawKey = try AES.GCM.open(box, using: kek)
            guard rawKey.count == keyLength else {
                throw EnvelopeError.invalidParameters
            }
            return SymmetricKey(data: rawKey)
        } catch {
            throw EnvelopeError.wrongPassphraseOrCorruptKey
        }
    }
}
