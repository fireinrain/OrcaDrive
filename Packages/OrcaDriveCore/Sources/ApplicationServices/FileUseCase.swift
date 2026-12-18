import CacheEngine
import CryptoEngine
import Domain
import Foundation
import IndexStore
import SharedContracts
import TelegramCore
import TransferEngine

/// Main-path skeleton: Finder-facing use cases over the domain core.
///
/// This actor is the intended facade for the File Provider extension and the
/// main app. It orchestrates the durable operation journal, part transfer and
/// remote index publication. The remote index payload here is an opaque
/// test-double encoding, not the Tele2Drive legacy schema.
public actor FileUseCase {
    private let repository: any DriveItemRepository
    private let journal: any OperationJournal
    private let remoteIndex: any RemoteIndexStore
    private let transport: any TelegramTransport
    private let uploader: PartUploader
    private let streamingUploader: StreamingPartUploader
    private let cache: (any BlockCache)?
    private let cacheAccountID: DriveAccountID
    private let cacheBlockSize: Int64
    private let keyProvider: (any ContentKeyProviding)?
    private let pendingParts: (any PendingPartStore)?
    private let downloader: RangeDownloader
    private let normalizer: FilenameNormalizer
    private let planner: PartPlanner
    private let rootItemID: DriveItemID
    private let rootPeer: PeerIdentity
    private let payloadBuilder: any RemoteIndexPayloadBuilder

    /// Seeded from wall-clock milliseconds so versions stay monotonic across
    /// process restarts (File Provider only needs them to change).
    private var nextVersion: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    private var publishedItems: [DriveItemID: DriveItem] = [:]

    public init(
        repository: any DriveItemRepository,
        journal: any OperationJournal,
        remoteIndex: any RemoteIndexStore,
        transport: any TelegramTransport,
        planner: PartPlanner,
        rootItemID: DriveItemID,
        rootPeer: PeerIdentity,
        payloadBuilder: any RemoteIndexPayloadBuilder,
        normalizer: FilenameNormalizer = FilenameNormalizer(),
        mapping: any PartRangeMapping = DefaultPartRangeMapping(),
        cache: (any BlockCache)? = nil,
        cacheAccountID: DriveAccountID = DriveAccountID(),
        cacheBlockSize: Int64 = 1024 * 1024,
        keyProvider: (any ContentKeyProviding)? = nil,
        pendingParts: (any PendingPartStore)? = nil
    ) {
        self.repository = repository
        self.journal = journal
        self.remoteIndex = remoteIndex
        self.transport = transport
        self.uploader = PartUploader(transport: transport)
        self.streamingUploader = StreamingPartUploader(transport: transport)
        self.cache = cache
        self.cacheAccountID = cacheAccountID
        self.cacheBlockSize = cacheBlockSize
        self.keyProvider = keyProvider
        self.pendingParts = pendingParts
        self.downloader = RangeDownloader(transport: transport, mapping: mapping)
        self.normalizer = normalizer
        self.planner = planner
        self.rootItemID = rootItemID
        self.rootPeer = rootPeer
        self.payloadBuilder = payloadBuilder
    }

    /// Persists each confirmed part so a crash can be reconciled later.
    private func partSink(operationID: OperationID) -> @Sendable (RemotePart) async throws -> Void {
        let store = pendingParts
        return { part in
            try await store?.record(part, for: operationID)
        }
    }

    // MARK: - Browse

    public func item(id: DriveItemID) async throws -> DriveItem? {
        try await repository.item(id: id)
    }

    public func listChildren(
        of parentID: DriveItemID?,
        limit: Int = 100,
        after cursor: String? = nil
    ) async throws -> ItemPage {
        try await repository.children(of: parentID, limit: limit, after: cursor)
    }

    // MARK: - Upload

    /// Uploads all parts, publishes the index revision and only then commits
    /// locally (docs/04 §10, docs/21 §3).
    public func createFile(
        parentID: DriveItemID? = nil,
        name: String,
        contents: Data,
        contentType: String? = nil
    ) async throws -> DriveItem {
        try Task.checkCancellation()
        let sanitized = normalizer.sanitizedComponent(name)
        try await ensureNameAvailable(sanitized, parentID: parentID, excluding: nil)
        let operation = OperationRecord(
            idempotencyKey: "upload:\(rootPeer.peerID.rawValue):\(ULID.generate().description)",
            kind: .upload,
            createdAt: Date()
        )
        try await journal.enqueue(operation)
        try await journal.transition(id: operation.id, from: .queued, to: .preparing)
        Log.info(
            .transferUpload,
            "upload started op=\(LogRedaction.opaqueID(operation.id.rawValue)) bytes=\(contents.count)"
        )

        let logicalSize = Int64(contents.count)
        _ = try planner.plan(logicalSize: logicalSize)

        try await journal.transition(id: operation.id, from: .preparing, to: .uploadingParts)
        let parts: [RemotePart]
        do {
            parts = try await uploader.upload(
                contents, peer: rootPeer, fileName: sanitized, mimeType: contentType, planner: planner,
                onPartUploaded: partSink(operationID: operation.id)
            )
        } catch {
            // Remote state is unknown: some parts may already exist. Never
            // blind-retry; let reconciliation decide (docs/21 §7).
            try? await journal.transition(id: operation.id, from: .uploadingParts, to: .needsReconciliation)
            throw error
        }
        try await journal.transition(id: operation.id, from: .uploadingParts, to: .remotePartsConfirmed)

        let manifest = try PartManifest(logicalSize: logicalSize, parts: parts)
        let now = Date()
        let item = DriveItem(
            parentID: parentID,
            kind: .file,
            name: sanitized,
            contentType: contentType,
            logicalSize: logicalSize,
            createdAt: now,
            modifiedAt: now,
            contentVersion: allocateVersion(),
            metadataVersion: allocateVersion(),
            remoteParts: manifest.parts,
            status: .current,
            contentHash: ContentHash.sha256(of: contents)
        )

        try await journal.transition(id: operation.id, from: .remotePartsConfirmed, to: .publishingIndex)
        try await publishIndex(including: item)
        try await journal.transition(id: operation.id, from: .publishingIndex, to: .remoteCommitted)

        try await repository.upsert(item)
        try await journal.transition(id: operation.id, from: .remoteCommitted, to: .committed)
        try? await pendingParts?.clearParts(for: operation.id)
        return item
    }

    /// Streams a file from disk without buffering it entirely.
    public func createFile(
        parentID: DriveItemID? = nil,
        name: String,
        sourceURL: URL,
        contentType: String? = nil
    ) async throws -> DriveItem {
        let attributes = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        guard let sizeNumber = attributes[.size] as? NSNumber, sizeNumber.int64Value >= 0 else {
            throw DriveError.invalidRange
        }
        let source = try FileReadSource(url: sourceURL)
        return try await createFile(
            parentID: parentID,
            name: name,
            source: source,
            byteCount: sizeNumber.int64Value,
            contentType: contentType
        )
    }

    /// Streams an already-open source (e.g. a staging file handed over by the
    /// agent) without loading it into memory.
    public func createFile(
        parentID: DriveItemID? = nil,
        name: String,
        source: FileReadSource,
        byteCount: Int64,
        contentType: String? = nil
    ) async throws -> DriveItem {
        try Task.checkCancellation()
        let sanitized = normalizer.sanitizedComponent(name)
        try await ensureNameAvailable(sanitized, parentID: parentID, excluding: nil)
        let logicalSize = byteCount

        let operation = OperationRecord(
            idempotencyKey: "upload:\(rootPeer.peerID.rawValue):\(ULID.generate().description)",
            kind: .upload,
            createdAt: Date()
        )
        try await journal.enqueue(operation)
        try await journal.transition(id: operation.id, from: .queued, to: .preparing)
        _ = try planner.plan(logicalSize: logicalSize)

        try await journal.transition(id: operation.id, from: .preparing, to: .uploadingParts)
        let uploaded: StreamingUploadResult
        do {
            uploaded = try await streamingUploader.upload(
                source: source,
                byteCount: logicalSize,
                peer: rootPeer,
                fileName: sanitized,
                mimeType: contentType,
                planner: planner,
                onPartUploaded: partSink(operationID: operation.id)
            )
        } catch {
            await source.close()
            try? await journal.transition(id: operation.id, from: .uploadingParts, to: .needsReconciliation)
            throw error
        }
        await source.close()
        try await journal.transition(id: operation.id, from: .uploadingParts, to: .remotePartsConfirmed)

        // A cancel after remote parts exist must not publish the index:
        // the operation stays recoverable instead.
        try Task.checkCancellation()

        let manifest = try PartManifest(logicalSize: logicalSize, parts: uploaded.parts)
        let now = Date()
        let item = DriveItem(
            parentID: parentID,
            kind: .file,
            name: sanitized,
            contentType: contentType,
            logicalSize: manifest.logicalSize,
            createdAt: now,
            modifiedAt: now,
            contentVersion: allocateVersion(),
            metadataVersion: allocateVersion(),
            remoteParts: manifest.parts,
            status: .current,
            contentHash: uploaded.contentHash
        )

        try await journal.transition(id: operation.id, from: .remotePartsConfirmed, to: .publishingIndex)
        try await publishIndex(including: item)
        try await journal.transition(id: operation.id, from: .publishingIndex, to: .remoteCommitted)
        try await repository.upsert(item)
        try await journal.transition(id: operation.id, from: .remoteCommitted, to: .committed)
        try? await pendingParts?.clearParts(for: operation.id)
        return item
    }

    /// Creates a directory: index-only operation, no remote parts.
    public func createDirectory(
        parentID: DriveItemID? = nil,
        name: String
    ) async throws -> DriveItem {
        let sanitized = normalizer.sanitizedComponent(name)
        try await ensureNameAvailable(sanitized, parentID: parentID, excluding: nil)
        let operation = OperationRecord(
            idempotencyKey: "mkdir:\(ULID.generate().description)",
            kind: .createDirectory,
            createdAt: Date()
        )
        try await journal.enqueue(operation)
        try await journal.transition(id: operation.id, from: .queued, to: .preparing)

        let now = Date()
        let item = DriveItem(
            parentID: parentID,
            kind: .directory,
            name: sanitized,
            createdAt: now,
            modifiedAt: now,
            contentVersion: allocateVersion(),
            metadataVersion: allocateVersion(),
            status: .current
        )

        try await journal.transition(id: operation.id, from: .preparing, to: .publishingIndex)
        try await publishIndex(including: item)
        try await journal.transition(id: operation.id, from: .publishingIndex, to: .remoteCommitted)

        try await repository.upsert(item)
        try await journal.transition(id: operation.id, from: .remoteCommitted, to: .committed)
        try? await pendingParts?.clearParts(for: operation.id)
        return item
    }

    /// Encrypts a file with v2 AEAD and uploads the ciphertext.
    ///
    /// `DriveItem.logicalSize` stays the plaintext size; `remoteParts`
    /// describe the ciphertext layout (ADR-005).
    public func createEncryptedFile(
        parentID: DriveItemID? = nil,
        name: String,
        sourceURL: URL,
        passphrase: String,
        contentType: String? = nil,
        chunkSize: Int = 1024 * 1024
    ) async throws -> DriveItem {
        try Task.checkCancellation()
        let sanitized = normalizer.sanitizedComponent(name)
        try await ensureNameAvailable(sanitized, parentID: parentID, excluding: nil)

        let attributes = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        guard let sizeNumber = attributes[.size] as? NSNumber, sizeNumber.int64Value >= 0 else {
            throw DriveError.invalidRange
        }
        let plaintextSize = sizeNumber.int64Value

        let dataKey = try KeyEnvelope.generateDataEncryptionKey()
        let envelope = try KeyEnvelope.wrap(key: dataKey, passphrase: passphrase)
        let envelopeData = try JSONEncoder().encode(envelope)

        let operation = OperationRecord(
            idempotencyKey: "encrypt-upload:\(rootPeer.peerID.rawValue):\(ULID.generate().description)",
            kind: .upload,
            createdAt: Date()
        )
        try await journal.enqueue(operation)
        try await journal.transition(id: operation.id, from: .queued, to: .preparing)

        try await journal.transition(id: operation.id, from: .preparing, to: .uploadingParts)
        let source = try FileReadSource(url: sourceURL)
        let uploaded: StreamingUploadResult
        do {
            uploaded = try await EncryptedPartUploader(transport: transport).upload(
                source: source,
                plaintextSize: plaintextSize,
                peer: rootPeer,
                fileName: sanitized,
                mimeType: contentType,
                chunkSize: chunkSize,
                dataKey: dataKey,
                keyEnvelope: envelope,
                planner: planner,
                onPartUploaded: partSink(operationID: operation.id)
            )
        } catch {
            await source.close()
            try? await journal.transition(id: operation.id, from: .uploadingParts, to: .needsReconciliation)
            throw error
        }
        await source.close()
        try await journal.transition(id: operation.id, from: .uploadingParts, to: .remotePartsConfirmed)

        let ciphertextSize = uploaded.parts.reduce(Int64(0)) { $0 + $1.logicalSize }
        let manifest = try PartManifest(logicalSize: ciphertextSize, parts: uploaded.parts)
        let now = Date()
        let item = DriveItem(
            parentID: parentID,
            kind: .file,
            name: sanitized,
            contentType: contentType,
            logicalSize: plaintextSize,
            createdAt: now,
            modifiedAt: now,
            contentVersion: allocateVersion(),
            metadataVersion: allocateVersion(),
            remoteParts: manifest.parts,
            encryption: EncryptionDescriptor(
                format: .v2AEAD,
                formatVersion: Int(V2FileFormat.version),
                wrappedKeyEnvelope: envelopeData
            ),
            status: .current,
            contentHash: uploaded.contentHash
        )

        try Task.checkCancellation()
        try await journal.transition(id: operation.id, from: .remotePartsConfirmed, to: .publishingIndex)
        try await publishIndex(including: item)
        try await journal.transition(id: operation.id, from: .publishingIndex, to: .remoteCommitted)
        try await repository.upsert(item)
        try await journal.transition(id: operation.id, from: .remoteCommitted, to: .committed)
        try? await pendingParts?.clearParts(for: operation.id)
        return item
    }

    /// Replaces a file's content: uploads new parts and publishes a new
    /// content version. Old part messages are intentionally left in place
    /// until an explicit cleanup pass (never delete without a recovery
    /// strategy, AGENTS.md §2).
    public func replaceContents(
        id: DriveItemID,
        contents: Data,
        contentType: String? = nil
    ) async throws -> DriveItem {
        guard var item = try await repository.item(id: id), item.kind == .file else {
            throw DriveError.itemNotFound
        }

        let operation = OperationRecord(
            idempotencyKey: "replace:\(id.rawValue.description):\(ULID.generate().description)",
            kind: .upload,
            itemID: id,
            createdAt: Date()
        )
        try await journal.enqueue(operation)
        try await journal.transition(id: operation.id, from: .queued, to: .preparing)
        Log.info(
            .transferUpload,
            "upload started op=\(LogRedaction.opaqueID(operation.id.rawValue)) bytes=\(contents.count)"
        )

        let logicalSize = Int64(contents.count)
        _ = try planner.plan(logicalSize: logicalSize)

        try await journal.transition(id: operation.id, from: .preparing, to: .uploadingParts)
        let parts: [RemotePart]
        do {
            parts = try await uploader.upload(
                contents,
                peer: rootPeer,
                fileName: item.name,
                mimeType: contentType ?? item.contentType,
                planner: planner,
                onPartUploaded: partSink(operationID: operation.id)
            )
        } catch {
            try? await journal.transition(id: operation.id, from: .uploadingParts, to: .needsReconciliation)
            throw error
        }
        try await journal.transition(id: operation.id, from: .uploadingParts, to: .remotePartsConfirmed)

        let manifest = try PartManifest(logicalSize: logicalSize, parts: parts)
        item.remoteParts = manifest.parts
        item.logicalSize = manifest.logicalSize
        item.contentType = contentType ?? item.contentType
        item.contentVersion = allocateVersion()
        item.contentHash = ContentHash.sha256(of: contents)
        item.modifiedAt = Date()

        try await journal.transition(id: operation.id, from: .remotePartsConfirmed, to: .publishingIndex)
        try await publishIndex(including: item)
        try await journal.transition(id: operation.id, from: .publishingIndex, to: .remoteCommitted)
        try await repository.upsert(item)
        try await journal.transition(id: operation.id, from: .remoteCommitted, to: .committed)
        try? await pendingParts?.clearParts(for: operation.id)
        return item
    }

    // MARK: - Metadata changes

    /// Renames an item. Metadata-only: no content is re-uploaded
    /// (docs/06 §10), but the new path is published in the index.
    public func renameItem(id: DriveItemID, newName: String) async throws -> DriveItem {
        guard var item = try await repository.item(id: id) else {
            throw DriveError.itemNotFound
        }
        let sanitized = normalizer.sanitizedComponent(newName)
        guard sanitized != item.name else {
            return item
        }
        try await ensureNameAvailable(sanitized, parentID: item.parentID, excluding: id)

        let operation = OperationRecord(
            idempotencyKey: "rename:\(id.rawValue.description):\(ULID.generate().description)",
            kind: .rename,
            itemID: id,
            createdAt: Date()
        )
        try await journal.enqueue(operation)
        try await journal.transition(id: operation.id, from: .queued, to: .preparing)

        item.name = sanitized
        item.normalizedName = sanitized.precomposedStringWithCanonicalMapping
        item.metadataVersion = allocateVersion()

        try await journal.transition(id: operation.id, from: .preparing, to: .publishingIndex)
        try await publishIndex(including: item)
        try await journal.transition(id: operation.id, from: .publishingIndex, to: .remoteCommitted)
        try await repository.upsert(item)
        try await journal.transition(id: operation.id, from: .remoteCommitted, to: .committed)
        try? await pendingParts?.clearParts(for: operation.id)
        return item
    }

    /// Moves an item to another directory (or root). Rejects cycles and name
    /// collisions instead of letting SQLite constraints surface late.
    public func moveItem(id: DriveItemID, newParentID: DriveItemID?) async throws -> DriveItem {
        guard var item = try await repository.item(id: id) else {
            throw DriveError.itemNotFound
        }
        guard item.parentID != newParentID else {
            return item
        }
        if let newParentID {
            guard let parent = try await repository.item(id: newParentID), parent.kind == .directory else {
                throw DriveError.itemNotFound
            }
            try await ensureNotDescendant(itemID: id, candidateParentID: newParentID)
        }
        try await ensureNameAvailable(item.name, parentID: newParentID, excluding: id)

        let operation = OperationRecord(
            idempotencyKey: "move:\(id.rawValue.description):\(ULID.generate().description)",
            kind: .move,
            itemID: id,
            createdAt: Date()
        )
        try await journal.enqueue(operation)
        try await journal.transition(id: operation.id, from: .queued, to: .preparing)

        item.parentID = newParentID
        item.metadataVersion = allocateVersion()

        try await journal.transition(id: operation.id, from: .preparing, to: .publishingIndex)
        try await publishIndex(including: item)
        try await journal.transition(id: operation.id, from: .publishingIndex, to: .remoteCommitted)
        try await repository.upsert(item)
        try await journal.transition(id: operation.id, from: .remoteCommitted, to: .committed)
        try? await pendingParts?.clearParts(for: operation.id)
        return item
    }

    private func ensureNameAvailable(_ name: String, parentID: DriveItemID?, excluding id: DriveItemID?) async throws {
        let normalizer = self.normalizer
        let page = try await repository.children(of: parentID, limit: 1000, after: nil)
        let collisionKey = normalizer.collisionKey(for: name)
        if page.items.contains(where: {
            normalizer.collisionKey(for: $0.name) == collisionKey && $0.id != id
        }) {
            throw DriveError.nameConflict
        }
    }

    private func ensureNotDescendant(itemID: DriveItemID, candidateParentID: DriveItemID) async throws {
        var current: DriveItemID? = candidateParentID
        var steps = 0
        while let cursor = current {
            if cursor == itemID {
                throw DriveError.invalidMove
            }
            steps += 1
            guard steps <= 10_000 else {
                throw DriveError.corruptIndex
            }
            current = try await repository.item(id: cursor)?.parentID
        }
    }

    // MARK: - Download

    public func fetchRange(itemID: DriveItemID, range: ByteRange) async throws -> Data {
        guard let item = try await repository.item(id: itemID), item.status != .tombstoned else {
            throw DriveError.itemNotFound
        }

        // CTR-encrypted content is not supported: never return ciphertext as
        // if it were the file.
        if item.remoteParts.contains(where: { $0.ctrEncryptionIV != nil }) {
            throw DriveError.unsupportedFormat
        }

        if item.encryption?.format == .v2AEAD {
            return try await fetchEncryptedRange(item: item, range: range)
        }

        let manifest = try PartManifest(logicalSize: item.logicalSize ?? 0, parts: item.remoteParts)

        let data: Data
        if let cache {
            let reader = try CachedContentReader(
                repository: repository,
                transport: transport,
                cache: cache,
                accountID: cacheAccountID,
                blockSize: cacheBlockSize,
                cryptoFormatVersion: Int32(item.encryption?.formatVersion ?? 0)
            )
            data = try await reader.read(itemID: itemID, range: range)
        } else {
            data = try await downloader.download(manifest: manifest, range: range)
        }

        // Whole-file reads can be checked against the stored plaintext hash;
        // partial ranges cannot claim whole-file integrity (docs/08 §10).
        if range.offset == 0, range.length == manifest.logicalSize, let expected = item.contentHash {
            guard ContentHash.sha256(of: data) == expected else {
                throw DriveError.integrityCheckFailed
            }
        }
        return data
    }

    /// v2 encrypted file: parts describe the ciphertext layout, so the
    /// plaintext range is mapped by `V2EncryptedRangeReader` after fetching
    /// whole authenticated chunks.
    private func fetchEncryptedRange(item: DriveItem, range: ByteRange) async throws -> Data {
        guard let keyProvider, let descriptor = item.encryption else {
            throw DriveError.operationNotSupported
        }
        let keyData = try await keyProvider.dataKey(for: item.id, descriptor: descriptor)
        let ciphertextSize = item.remoteParts.reduce(Int64(0)) { $0 + $1.logicalSize }
        let manifest = try PartManifest(logicalSize: ciphertextSize, parts: item.remoteParts)
        let downloader = self.downloader
        let reader = V2EncryptedRangeReader(
            fetch: { cipherRange in
                try await downloader.download(manifest: manifest, range: cipherRange)
            },
            dataKey: keyData
        )
        return try await reader.readPlaintext(range: range)
    }

    // MARK: - Delete

    /// Soft delete. The remote part cleanup happens after the recovery window,
    /// so the queued operation is intentionally left recoverable.
    public func deleteItem(id: DriveItemID) async throws {
        guard var item = try await repository.item(id: id) else {
            throw DriveError.itemNotFound
        }
        guard item.status != .tombstoned else {
            return
        }

        let operation = OperationRecord(
            idempotencyKey: "delete:\(id.rawValue.description):\(ULID.generate().description)",
            kind: .delete,
            itemID: id,
            createdAt: Date()
        )
        try await journal.enqueue(operation)

        item.status = .tombstoned
        item.metadataVersion = allocateVersion()
        try await repository.upsert(item)
    }

    // MARK: - Internals

    /// Restores a tombstoned item within the recovery window.
    public func restoreItem(id: DriveItemID) async throws -> DriveItem {
        guard var item = try await repository.item(id: id), item.status == .tombstoned else {
            throw DriveError.itemNotFound
        }
        try await ensureNameAvailable(item.name, parentID: item.parentID, excluding: id)

        let operation = OperationRecord(
            idempotencyKey: "restore:\(id.rawValue.description):\(ULID.generate().description)",
            kind: .indexUpdate,
            itemID: id,
            createdAt: Date()
        )
        try await journal.enqueue(operation)
        try await journal.transition(id: operation.id, from: .queued, to: .preparing)

        item.status = .current
        item.metadataVersion = allocateVersion()

        try await journal.transition(id: operation.id, from: .preparing, to: .publishingIndex)
        try await publishIndex(including: item)
        try await journal.transition(id: operation.id, from: .publishingIndex, to: .remoteCommitted)
        try await repository.upsert(item)
        try await journal.transition(id: operation.id, from: .remoteCommitted, to: .committed)
        try? await pendingParts?.clearParts(for: operation.id)
        return item
    }

    private func publishIndex(including item: DriveItem) async throws {
        publishedItems[item.id] = item

        let current: RemoteIndexSnapshot
        do {
            current = try await remoteIndex.fetchCurrentIndex()
        } catch let error as DriveError where error == .itemNotFound {
            current = RemoteIndexSnapshot(revision: Revision(rawValue: 0), payload: Data())
        }

        let revision = Revision(rawValue: current.revision.rawValue &+ 1)
        let snapshot = try payloadBuilder.makeSnapshot(
            revision: revision, base: current, items: try await collectItems())
        _ = try await remoteIndex.publish(snapshot, expected: current.revision)
    }

    /// Whole tree under the space root, merged with items not yet persisted
    /// (the item being published). Pagination is capped for the skeleton.
    private func collectItems() async throws -> [DriveItem] {
        var byID: [DriveItemID: DriveItem] = [:]
        if let root = try await repository.item(id: rootItemID) {
            byID[root.id] = root
        }
        var queue: [DriveItemID] = [rootItemID]
        var visited: Set<DriveItemID> = [rootItemID]
        while !queue.isEmpty {
            let parent = queue.removeFirst()
            let page = try await repository.children(of: parent, limit: 1000, after: nil)
            for child in page.items {
                guard visited.insert(child.id).inserted else {
                    throw DriveError.corruptIndex
                }
                byID[child.id] = child
                if child.kind == .directory {
                    queue.append(child.id)
                }
            }
        }
        for (id, item) in publishedItems {
            byID[id] = item
        }
        return Array(byID.values)
    }

    private func allocateVersion() -> VersionToken {
        let version = VersionToken(rawValue: nextVersion)
        nextVersion &+= 1
        return version
    }
}
