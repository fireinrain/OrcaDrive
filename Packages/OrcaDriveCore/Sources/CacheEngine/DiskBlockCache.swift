import CryptoKit
import Domain
import Foundation

/// Disk-backed LRU block cache.
///
/// Each entry is a data file plus a JSON sidecar with the cache key, size,
/// last access time and SHA-256 checksum. Writes are atomic (same-directory
/// temp file + rename); reads verify the checksum and drop corrupted entries
/// (docs/11 §4–5).
public actor DiskBlockCache: BlockCache {
    private struct Entry: Codable {
        let key: CacheKey
        let fileName: String
        let size: Int
        var lastAccess: Date
        let checksum: Data
    }

    private let directory: URL
    private let capacityBytes: Int
    private let maximumAge: TimeInterval?
    private let now: @Sendable () -> Date
    private var entries: [CacheKey: Entry] = [:]
    private var cost = 0

    /// `maximumAge` enables TTL eviction (checked on read and on eviction).
    /// `now` is injectable so expiry is testable without sleeping.
    public init(
        directory: URL,
        capacityBytes: Int,
        maximumAge: TimeInterval? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.directory = directory
        self.capacityBytes = max(0, capacityBytes)
        self.maximumAge = maximumAge
        self.now = now
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )
        var loaded: [CacheKey: Entry] = [:]
        var loadedCost = 0

        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                let entry = try? JSONDecoder().decode(Entry.self, from: data),
                FileManager.default.fileExists(
                    atPath: directory.appendingPathComponent(entry.fileName).path
                )
            else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            loaded[entry.key] = entry
            loadedCost += entry.size
        }
        // Remove orphan data files whose metadata is gone.
        let knownFileNames = Set(loaded.values.map(\.fileName))
        for file in files where file.pathExtension == "block" {
            if !knownFileNames.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }

        entries = loaded
        cost = loadedCost

        // Initial eviction (no isolated method calls from init).
        while loadedCost > capacityBytes,
            let oldest = loaded.values.min(by: { $0.lastAccess < $1.lastAccess })
        {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(oldest.fileName))
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(oldest.fileName + ".json"))
            loaded[oldest.key] = nil
            loadedCost -= oldest.size
        }
        entries = loaded
        cost = loadedCost
    }

    public func block(for key: CacheKey) async -> Data? {
        guard var entry = entries[key] else {
            return nil
        }
        if isExpired(entry) {
            removeEntry(key)
            return nil
        }
        let url = directory.appendingPathComponent(entry.fileName)
        guard let data = try? Data(contentsOf: url),
            Data(SHA256.hash(data: data)) == entry.checksum
        else {
            removeEntry(key)
            return nil
        }
        entry.lastAccess = now()
        entries[key] = entry
        try? persistMeta(entry)
        return data
    }

    public func store(_ data: Data, for key: CacheKey) async {
        if entries[key] != nil {
            removeEntry(key)
        }
        let fileName = Self.fileName(for: key)
        let url = directory.appendingPathComponent(fileName)
        do {
            try data.write(to: url, options: .atomic)
            let entry = Entry(
                key: key,
                fileName: fileName,
                size: data.count,
                lastAccess: now(),
                checksum: Data(SHA256.hash(data: data))
            )
            try persistMeta(entry)
            entries[key] = entry
            cost += data.count
        } catch {
            try? FileManager.default.removeItem(at: url)
            return
        }
        evictOverCapacity()
    }

    public func evictIfNeeded() async {
        evictOverCapacity()
    }

    public func currentCost() async -> Int {
        cost
    }

    public func entryCount() async -> Int {
        entries.count
    }

    // MARK: - Internals

    private func isExpired(_ entry: Entry) -> Bool {
        guard let maximumAge else {
            return false
        }
        return now().timeIntervalSince(entry.lastAccess) > maximumAge
    }

    private func evictExpired() {
        // Snapshot first: removeEntry mutates `entries`.
        let expiredKeys = entries.filter { isExpired($0.value) }.map(\.key)
        for key in expiredKeys {
            removeEntry(key)
        }
    }

    private func evictOverCapacity() {
        evictExpired()
        while cost > capacityBytes,
            let oldest = entries.values.min(by: { $0.lastAccess < $1.lastAccess })
        {
            removeEntry(oldest.key)
        }
    }

    private func removeEntry(_ key: CacheKey) {
        guard let entry = entries.removeValue(forKey: key) else {
            return
        }
        cost -= entry.size
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(entry.fileName))
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(entry.fileName + ".json"))
    }

    private func persistMeta(_ entry: Entry) throws {
        let data = try JSONEncoder().encode(entry)
        try data.write(
            to: directory.appendingPathComponent(entry.fileName + ".json"),
            options: .atomic
        )
    }

    private static func fileName(for key: CacheKey) -> String {
        let encoded = (try? JSONEncoder().encode(key)) ?? Data()
        let digest = SHA256.hash(data: encoded)
        return digest.map { String(format: "%02x", $0) }.joined() + ".block"
    }
}
