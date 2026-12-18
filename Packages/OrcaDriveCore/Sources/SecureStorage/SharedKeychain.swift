import Foundation
import Security

/// Keychain items shared by app, File Provider extension and Telegram agent.
///
/// The access group must be listed in `keychain-access-groups` in every
/// target's entitlements. Only unwrapped file keys (DEKs) are stored here,
/// never the user's passphrase (AGENTS.md §8).
public enum SharedKeychain {
    public static let service = "com.fireinrian.orcadrive.shared"
    /// Suffix of the access group; the real value is prefixed with the Team ID.
    public static let accessGroupSuffix = "com.fireinrian.orcadrive.shared"
    /// Account holding the JSON-encoded `EncryptionKeyBundle`.
    public static let encryptionKeysAccount = "encryption.deks"

    /// Reads the first `keychain-access-groups` entitlement of this process.
    public static func accessGroup() -> String? {
        guard let task = SecTaskCreateFromSelf(nil),
            let value = SecTaskCopyValueForEntitlement(
                task, "keychain-access-groups" as CFString, nil
            ),
            let groups = value as? [String]
        else {
            return nil
        }
        return groups.first
    }

    /// Keychain store bound to the shared group, when entitled.
    public static func store() -> KeychainStore? {
        guard let accessGroup = accessGroup() else {
            return nil
        }
        return KeychainStore(configuration: .init(service: service, accessGroup: accessGroup))
    }
}
