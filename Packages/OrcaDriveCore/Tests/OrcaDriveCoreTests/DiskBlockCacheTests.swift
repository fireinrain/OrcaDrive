import CacheEngine
import Domain
import Foundation
import Testing

/// Thread-safe adjustable clock for TTL tests.
private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) {
        self.date = date
    }

    func advance(_ interval: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        date = date.addingTimeInterval(interval)
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return date
    }
}

struct DiskBlockCacheTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("block-cache-\(ULID.generate().description)")
    }

    private func key(_ offset: Int64, item: DriveItemID = DriveItemID()) -> CacheKey {
        CacheKey(
            accountID: DriveAccountID(),
            itemID: item,
            contentVersion: VersionToken(rawValue: 1),
            partID: PartID(),
            blockOffset: offset,
            blockLength: 4,
            cryptoFormatVersion: 2
        )
    }

    @Test func storeAndReadBack() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = try DiskBlockCache(directory: directory, capacityBytes: 1024)

        let k = key(0)
        let payload = Data([1, 2, 3, 4])
        await cache.store(payload, for: k)
        #expect(await cache.block(for: k) == payload)
    }

    @Test func entriesSurviveReopenWithLruOrder() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let a = key(0)
        let b = key(4)
        do {
            let cache = try DiskBlockCache(directory: directory, capacityBytes: 8)
            await cache.store(Data([1, 1, 1, 1]), for: a)
            await cache.store(Data([2, 2, 2, 2]), for: b)
            // Touch A so B is the LRU entry.
            _ = await cache.block(for: a)
        }

        let reopened = try DiskBlockCache(directory: directory, capacityBytes: 8)
        #expect(await reopened.entryCount() == 2)
        await reopened.store(Data([3, 3, 3, 3]), for: key(8))
        #expect(await reopened.block(for: b) == nil)
        #expect(await reopened.block(for: a) != nil)
    }

    @Test func oversizedBlockIsEvictedImmediately() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = try DiskBlockCache(directory: directory, capacityBytes: 4)

        let k = key(0)
        await cache.store(Data(repeating: 0, count: 8), for: k)
        #expect(await cache.block(for: k) == nil)
        #expect(await cache.currentCost() == 0)
    }

    @Test func corruptedFileIsDropped() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = try DiskBlockCache(directory: directory, capacityBytes: 1024)

        let k = key(0)
        await cache.store(Data([9, 9, 9, 9]), for: k)

        // Corrupt every data file.
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "block" {
            try Data([0, 0, 0, 0]).write(to: file)
        }

        #expect(await cache.block(for: k) == nil)
        #expect(await cache.currentCost() == 0)
    }

    @Test func replaceUpdatesCost() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = try DiskBlockCache(directory: directory, capacityBytes: 100)

        let k = key(0)
        await cache.store(Data(repeating: 0, count: 4), for: k)
        await cache.store(Data(repeating: 0, count: 10), for: k)
        #expect(await cache.currentCost() == 10)
        #expect(await cache.entryCount() == 1)
    }

    @Test func expiredEntriesAreDroppedOnRead() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = MutableClock(Date(timeIntervalSince1970: 1_000))
        let cache = try DiskBlockCache(
            directory: directory, capacityBytes: 1024, maximumAge: 60, now: { clock.now }
        )

        let k = key(0)
        await cache.store(Data([1, 2, 3, 4]), for: k)

        clock.advance(30)
        #expect(await cache.block(for: k) != nil)  // refreshes last access

        clock.advance(45)
        #expect(await cache.block(for: k) != nil)  // 45s since last access

        clock.advance(61)
        #expect(await cache.block(for: k) == nil)
        #expect(await cache.currentCost() == 0)
    }

    @Test func evictionPurgesExpiredEntries() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = MutableClock(Date(timeIntervalSince1970: 1_000))
        let cache = try DiskBlockCache(
            directory: directory, capacityBytes: 1024, maximumAge: 10, now: { clock.now }
        )

        let older = key(0)
        let newer = key(4)
        await cache.store(Data([1]), for: older)
        clock.advance(5)
        await cache.store(Data([2]), for: newer)
        clock.advance(6)  // first entry is now 11s old, second 6s

        await cache.evictIfNeeded()
        #expect(await cache.entryCount() == 1)
        #expect(await cache.block(for: older) == nil)
        #expect(await cache.block(for: newer) != nil)
    }

    @Test func noTemporaryFilesRemainAfterWrites() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = try DiskBlockCache(directory: directory, capacityBytes: 1024)
        await cache.store(Data([1, 2, 3, 4]), for: key(0))

        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 2)  // one .block + one .json
    }
}
