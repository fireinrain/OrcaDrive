import CommonCrypto
import Foundation

/// PBKDF2-HMAC-SHA256 via Apple's CommonCrypto.
///
/// Used only to derive a key-wrapping key from a user passphrase. Parameters
/// are stored with the envelope, bounded on read, and versioned
/// (docs/10 §5, §9).
public enum PBKDF2 {
    public static let minimumIterations = 10_000
    public static let maximumIterations = 10_000_000
    /// OWASP-style starting point; must be re-calibrated on target hardware.
    public static let defaultIterations = 210_000
    public static let defaultSaltLength = 16

    public enum KDFError: Swift.Error, Sendable, Equatable {
        case invalidParameters
        case derivationFailed
    }

    public static func deriveKey(
        password: String,
        salt: Data,
        iterations: Int,
        keyLength: Int = 32
    ) throws -> Data {
        guard !salt.isEmpty, salt.count <= 64,
            (minimumIterations...maximumIterations).contains(iterations),
            keyLength > 0, keyLength <= 64
        else {
            throw KDFError.invalidParameters
        }

        let passwordData = Data(password.utf8)
        var derived = Data(repeating: 0, count: keyLength)

        let status: Int32 = passwordData.withUnsafeBytes { passwordBuffer in
            salt.withUnsafeBytes { saltBuffer in
                derived.withUnsafeMutableBytes { derivedBuffer in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.bindMemory(to: Int8.self).baseAddress,
                        passwordBuffer.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress,
                        saltBuffer.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedBuffer.bindMemory(to: UInt8.self).baseAddress,
                        keyLength
                    )
                }
            }
        }

        guard status == kCCSuccess else {
            throw KDFError.derivationFailed
        }
        return derived
    }
}
