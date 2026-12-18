import Domain
import Foundation
import SecureStorage
import Testing

struct KeychainStoreTests {
    private func makeStore() -> KeychainStore {
        KeychainStore(configuration: .init(service: "com.orcadrive.tests.\(ULID.generate().description)"))
    }

    @Test func roundTripAndRemove() throws {
        let store = makeStore()
        let account = "api-hash"
        try store.set(Data("secret-value".utf8), for: account)

        #expect(try store.data(for: account) == Data("secret-value".utf8))

        try store.set(Data("rotated".utf8), for: account)
        #expect(try store.data(for: account) == Data("rotated".utf8))

        try store.remove(account: account)
        #expect(try store.data(for: account) == nil)
    }

    @Test func missingAccountReturnsNil() throws {
        #expect(try makeStore().data(for: "absent") == nil)
    }

    @Test func removeMissingAccountIsIdempotent() throws {
        try makeStore().remove(account: "absent")
    }
}
