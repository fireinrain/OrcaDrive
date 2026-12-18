import Domain
import Foundation

/// Cache identity. Must include the remote content version: keying by item ID
/// alone would serve stale bytes after an update (docs/11 §3).
public struct CacheKey: Hashable, Codable, Sendable {
    public let accountID: DriveAccountID
    public let itemID: DriveItemID
    public let contentVersion: VersionToken
    public let partID: PartID
    public let blockOffset: Int64
    public let blockLength: Int64
    public let cryptoFormatVersion: Int

    public init(
        accountID: DriveAccountID,
        itemID: DriveItemID,
        contentVersion: VersionToken,
        partID: PartID,
        blockOffset: Int64,
        blockLength: Int64,
        cryptoFormatVersion: Int
    ) {
        self.accountID = accountID
        self.itemID = itemID
        self.contentVersion = contentVersion
        self.partID = partID
        self.blockOffset = blockOffset
        self.blockLength = blockLength
        self.cryptoFormatVersion = cryptoFormatVersion
    }
}

public protocol BlockCache: Sendable {
    func block(for key: CacheKey) async -> Data?
    func store(_ data: Data, for key: CacheKey) async
    func evictIfNeeded() async
    func currentCost() async -> Int
}

/// Bounded LRU cache for re-downloadable range blocks.
///
/// Only a skeleton: quota configuration, persistence of `lastAccessedAt`
/// across launches, and preview-cache tiers are later phases (docs/11 §4–5).
public actor InMemoryBlockCache: BlockCache {
    private let capacityBytes: Int
    private var storage: [CacheKey: Data] = [:]
    /// Recency order, oldest first.
    private var recency: [CacheKey] = []
    private var cost = 0

    public init(capacityBytes: Int) {
        self.capacityBytes = max(0, capacityBytes)
    }

    public func block(for key: CacheKey) async -> Data? {
        guard let data = storage[key] else {
            return nil
        }
        touch(key)
        return data
    }

    public func store(_ data: Data, for key: CacheKey) async {
        if let previous = storage[key] {
            cost -= previous.count
            recency.removeAll { $0 == key }
        }
        storage[key] = data
        recency.append(key)
        cost += data.count
        evictOverCapacity()
    }

    public func evictIfNeeded() async {
        evictOverCapacity()
    }

    public func currentCost() async -> Int {
        cost
    }

    // MARK: - Internals

    private func touch(_ key: CacheKey) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }

    private func evictOverCapacity() {
        while cost > capacityBytes, let oldest = recency.first {
            recency.removeFirst()
            if let evicted = storage.removeValue(forKey: oldest) {
                cost -= evicted.count
            }
        }
    }
}
