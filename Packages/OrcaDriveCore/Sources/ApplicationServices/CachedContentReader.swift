import CacheEngine
import Domain
import Foundation
import TelegramCore

/// Range reader backed by a version-aware block cache.
///
/// Cache keys include the item content version, part and block geometry, so a
/// content update can never serve stale bytes (docs/11 §3). Blocks are cached
/// as stored remotely (ciphertext when the file is encrypted) and only whole,
/// length-validated blocks are cached.
public struct CachedContentReader: Sendable {
    private let repository: any DriveItemRepository
    private let transport: any TelegramTransport
    private let cache: any BlockCache
    private let accountID: DriveAccountID
    private let blockSize: Int64
    private let cryptoFormatVersion: Int32

    public init(
        repository: any DriveItemRepository,
        transport: any TelegramTransport,
        cache: any BlockCache,
        accountID: DriveAccountID,
        blockSize: Int64 = 1024 * 1024,
        cryptoFormatVersion: Int32 = 0
    ) throws {
        guard blockSize > 0 else {
            throw DriveError.invalidRange
        }
        self.repository = repository
        self.transport = transport
        self.cache = cache
        self.accountID = accountID
        self.blockSize = blockSize
        self.cryptoFormatVersion = cryptoFormatVersion
    }

    public func read(itemID: DriveItemID, range: ByteRange) async throws -> Data {
        guard let item = try await repository.item(id: itemID) else {
            throw DriveError.itemNotFound
        }
        let manifest = try PartManifest(logicalSize: item.logicalSize ?? 0, parts: item.remoteParts)
        let slices = try DefaultPartRangeMapping().slices(for: range, in: manifest)
        let partsByID = Dictionary(uniqueKeysWithValues: manifest.parts.map { ($0.partID, $0) })

        var result = Data()
        result.reserveCapacity(Int(range.length))

        for slice in slices {
            guard let part = partsByID[slice.partID] else {
                throw DriveError.corruptPartManifest
            }
            var partOffset = slice.remoteOffset
            var remaining = slice.length

            while remaining > 0 {
                let blockStart = (partOffset / blockSize) * blockSize
                let blockLength = min(blockSize, part.logicalSize - blockStart)
                guard blockLength > 0 else {
                    throw DriveError.corruptPartManifest
                }

                let key = CacheKey(
                    accountID: accountID,
                    itemID: item.id,
                    contentVersion: item.contentVersion,
                    partID: part.partID,
                    blockOffset: blockStart,
                    blockLength: blockLength,
                    cryptoFormatVersion: Int(cryptoFormatVersion)
                )

                let blockData: Data
                if let cached = await cache.block(for: key) {
                    blockData = cached
                } else {
                    let remoteRange = try ByteRange(offset: blockStart, length: blockLength)
                    let downloaded = try await transport.downloadRange(
                        DownloadRangeRequest(
                            peer: part.peer, messageID: part.messageID, range: remoteRange
                        )
                    )
                    guard Int64(downloaded.count) == blockLength else {
                        throw DriveError.integrityCheckFailed
                    }
                    await cache.store(downloaded, for: key)
                    blockData = downloaded
                }

                guard Int64(blockData.count) == blockLength else {
                    throw DriveError.integrityCheckFailed
                }
                let within = partOffset - blockStart
                let take = min(remaining, blockLength - within)
                guard take > 0 else {
                    throw DriveError.corruptPartManifest
                }
                result.append(blockData.subdata(in: Int(within)..<Int(within + take)))
                partOffset += take
                remaining -= take
            }
        }

        guard Int64(result.count) == range.length else {
            throw DriveError.integrityCheckFailed
        }
        return result
    }
}
