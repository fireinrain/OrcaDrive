import CryptoKit
import Foundation

/// Content hashing for integrity checks.
///
/// SHA-256 of the plaintext file is kept as private local metadata; syncing it
/// to the remote index is a user policy decision (AGENTS.md §2, docs/08 §10).
public enum ContentHash {
    public static func sha256(of data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    public static func sha256Hex(of data: Data) -> String {
        sha256(of: data).map { String(format: "%02x", $0) }.joined()
    }
}
