import CacheEngine
import Domain
import Foundation
import Testing

struct BlockCacheTests {
    private func key(_ offset: Int64, length: Int64 = 4) -> CacheKey {
        CacheKey(
            accountID: DriveAccountID(),
            itemID: DriveItemID(),
            contentVersion: VersionToken(rawValue: 1),
            partID: PartID(),
            blockOffset: offset,
            blockLength: length,
            cryptoFormatVersion: 1
        )
    }

    @Test func evictsLeastRecentlyUsed() async {
        let cache = InMemoryBlockCache(capacityBytes: 8)
        let a = key(0)
        let b = key(4)
        let c = key(8)

        await cache.store(Data(repeating: 1, count: 4), for: a)
        await cache.store(Data(repeating: 2, count: 4), for: b)

        // Touch A so B becomes the least recently used entry.
        _ = await cache.block(for: a)

        await cache.store(Data(repeating: 3, count: 4), for: c)
        #expect(await cache.block(for: b) == nil)
        #expect(await cache.block(for: a) != nil)
        #expect(await cache.block(for: c) != nil)
    }

    @Test func oversizedBlockEvictsItself() async {
        let cache = InMemoryBlockCache(capacityBytes: 4)
        let k = key(0)
        await cache.store(Data(repeating: 0, count: 8), for: k)
        #expect(await cache.block(for: k) == nil)
        #expect(await cache.currentCost() == 0)
    }

    @Test func replacingKeyUpdatesCost() async {
        let cache = InMemoryBlockCache(capacityBytes: 100)
        let k = key(0)
        await cache.store(Data(repeating: 0, count: 4), for: k)
        await cache.store(Data(repeating: 0, count: 10), for: k)
        #expect(await cache.currentCost() == 10)
    }

    @Test func zeroCapacityStoresNothing() async {
        let cache = InMemoryBlockCache(capacityBytes: 0)
        let k = key(0)
        await cache.store(Data([1, 2]), for: k)
        #expect(await cache.block(for: k) == nil)
        #expect(await cache.currentCost() == 0)
    }
}
