import ApplicationServices
import Domain
import Foundation
import SecureStorage
import Testing

struct SharedEncryptionKeyTests {
    @Test func bundleRoundTripsAndMerges() throws {
        let first = DriveItemID()
        let second = DriveItemID()
        let bundle = EncryptionKeyBundle()
            .merging([first: Data([1, 2]), second: Data([3])])

        #expect(bundle.count == 2)
        let decoded = try EncryptionKeyBundle.decode(bundle.encoded())
        #expect(decoded == bundle)

        let merged = decoded.merging([first: Data([9])])
        #expect(merged[first] == Data([9]))
        #expect(merged[second] == Data([3]))
    }

    @Test func providerReadsSharedBundleAndFailsForUnknownItems() async throws {
        let keychain = KeychainStore(
            configuration: .init(service: "com.orcadrive.tests.\(ULID.generate().description)")
        )
        let account = "encryption.deks"
        let item = DriveItemID()
        let key = Data(repeating: 7, count: 32)
        try keychain.set(EncryptionKeyBundle().merging([item: key]).encoded(), for: account)

        let provider = SharedKeychainKeyProvider(keychain: keychain, account: account)
        let descriptor = EncryptionDescriptor(format: .v2AEAD, formatVersion: 2)
        #expect(try await provider.dataKey(for: item, descriptor: descriptor) == key)

        do {
            _ = try await provider.dataKey(for: DriveItemID(), descriptor: descriptor)
            Issue.record("Expected cryptoAuthenticationFailed")
        } catch let error as DriveError {
            #expect(error == .cryptoAuthenticationFailed)
        }
    }
}
