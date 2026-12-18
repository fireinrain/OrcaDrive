import Domain
import Foundation
import SecureStorage

/// Supplies file data keys from the shared Keychain bundle written by the app.
///
/// The extension never sees the passphrase; it only gets keys the user
/// explicitly unlocked for Finder.
public struct SharedKeychainKeyProvider: ContentKeyProviding {
    private let keychain: KeychainStore
    private let account: String

    public init(keychain: KeychainStore, account: String = SharedKeychain.encryptionKeysAccount) {
        self.keychain = keychain
        self.account = account
    }

    public func dataKey(for itemID: DriveItemID, descriptor: EncryptionDescriptor) async throws -> Data {
        guard let encoded = try keychain.data(for: account),
            let bundle = try? EncryptionKeyBundle.decode(encoded),
            let key = bundle[itemID]
        else {
            // Locked: the user has not unlocked this file for Finder.
            throw DriveError.cryptoAuthenticationFailed
        }
        return key
    }
}
