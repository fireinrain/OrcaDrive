import Domain
import Foundation

/// Unwrapped data-encryption keys, cached in the shared Keychain so the File
/// Provider extension can read encrypted files without the passphrase.
///
/// Written only after an explicit user action in the app ("为 Finder 解锁"),
/// and only for files the user unlocked in this session.
public struct EncryptionKeyBundle: Sendable, Equatable {
    private let keys: [DriveItemID: Data]

    public init(keys: [DriveItemID: Data] = [:]) {
        self.keys = keys
    }

    public var count: Int { keys.count }
    public var isEmpty: Bool { keys.isEmpty }

    public subscript(itemID: DriveItemID) -> Data? {
        keys[itemID]
    }

    public func merging(_ other: [DriveItemID: Data]) -> EncryptionKeyBundle {
        EncryptionKeyBundle(keys: keys.merging(other) { _, new in new })
    }

    public func encoded() throws -> Data {
        let object = keys.reduce(into: [String: String]()) { result, pair in
            result[pair.key.rawValue.description] = pair.value.base64EncodedString()
        }
        return try JSONEncoder().encode(object)
    }

    public static func decode(_ data: Data) throws -> EncryptionKeyBundle {
        let object = try JSONDecoder().decode([String: String].self, from: data)
        var keys: [DriveItemID: Data] = [:]
        for (identifier, base64) in object {
            guard let uuid = ULID(identifier), let key = Data(base64Encoded: base64) else {
                throw DriveError.corruptIndex
            }
            keys[DriveItemID(rawValue: uuid)] = key
        }
        return EncryptionKeyBundle(keys: keys)
    }
}
