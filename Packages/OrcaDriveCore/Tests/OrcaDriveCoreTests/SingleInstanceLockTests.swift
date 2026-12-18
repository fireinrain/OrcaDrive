import Domain
import Foundation
import SharedContracts
import Testing

struct SingleInstanceLockTests {
    @Test func onlyOneHolderAtATime() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lock-\(ULID.generate().description)")
        defer { try? FileManager.default.removeItem(at: url) }

        let first = SingleInstanceLock.shared
        #expect(first.acquire(at: url))
        // Re-acquiring from the same holder succeeds.
        #expect(first.acquire(at: url))

        let second = SingleInstanceLock()
        #expect(second.acquire(at: url) == false)

        first.release()
        #expect(second.acquire(at: url))
        second.release()
    }
}
