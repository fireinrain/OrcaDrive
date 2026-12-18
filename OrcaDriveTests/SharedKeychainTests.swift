import Domain
import SecureStorage
import XCTest

/// Runs inside the sandboxed app host: verifies both the default Keychain
/// group and the shared access group used by the File Provider extension.
final class SharedKeychainTests: XCTestCase {
    func testDefaultKeychainStillWorks() throws {
        let store = KeychainStore(
            configuration: .init(service: "com.fireinrian.orcadrive.tests.\(ULID.generate().description)")
        )
        let account = "default-group"
        defer { try? store.remove(account: account) }
        try store.set(Data([4, 5]), for: account)
        XCTAssertEqual(try store.data(for: account), Data([4, 5]))
    }

    func testSharedKeychainAccessGroup() throws {
        let store = try XCTUnwrap(SharedKeychain.store(), "shared keychain not entitled")
        let account = "shared-\(ULID.generate().description)"
        defer { try? store.remove(account: account) }
        try store.set(Data([1, 2, 3]), for: account)
        XCTAssertEqual(try store.data(for: account), Data([1, 2, 3]))
    }
}
