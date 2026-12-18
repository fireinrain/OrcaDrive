import Domain
import Foundation
import SQLite3

/// SQLite-backed item projection and operation journal.
///
/// This is the only place allowed to touch the database in production
/// (AGENTS.md §9). Uses the system SQLite3 library; GRDB can replace the
/// low-level layer later without changing the domain protocols.
///
/// Current schema version is tracked in `schema_migrations` and upgraded
/// forward only. All multi-table changes run inside a transaction.
public actor SQLiteIndexRepository: DriveItemRepository, OperationJournal, ChangeLog, SpaceRepository,
    ConflictRepository, TrashRepository, PendingPartStore, SyncBaseStoring
{
    public static let schemaVersion: Int32 = 6

    private var db: OpaquePointer?
    private let path: String

    public init(path: String) throws {
        self.path = path
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle {
                sqlite3_close_v2(handle)
            }
            throw DriveError.databaseFailure
        }
        sqlite3_busy_timeout(handle, 5000)
        do {
            try Self.exec(handle, "PRAGMA journal_mode = WAL;")
            try Self.exec(handle, "PRAGMA foreign_keys = ON;")
            try Self.migrate(handle)
        } catch {
            sqlite3_close_v2(handle)
            throw error
        }
        self.db = handle
    }

    /// Explicitly releases the database handle. Subsequent calls fail with
    /// `DriveError.databaseFailure`.
    ///
    /// There is no `deinit` cleanup: Swift 6 forbids touching the non-Sendable
    /// SQLite handle from a nonisolated `deinit`, so owners must call `close()`.
    public func close() {
        if let db {
            sqlite3_close_v2(db)
        }
        db = nil
    }

    public func currentSchemaVersion() throws -> Int32 {
        try Self.readSchemaVersion(try requireDB())
    }

    // MARK: - DriveItemRepository

    public func item(id: DriveItemID) async throws -> DriveItem? {
        let stmt = try prepare("\(Self.itemColumns) WHERE item_id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, id.rawValue.description)
        guard try step(stmt) else {
            return nil
        }
        var item = try decodeItem(stmt)
        item.remoteParts = try remoteParts(itemID: id)
        return item
    }

    public func children(of parentID: DriveItemID?, limit: Int, after cursor: String?) async throws -> ItemPage {
        guard limit > 0 else {
            throw DriveError.invalidRange
        }
        let parentKey = parentID?.rawValue.description ?? ""

        let stmt: OpaquePointer
        if let cursor {
            let check = try prepare("SELECT 1 FROM items WHERE item_id = ? LIMIT 1;")
            try bind(check, 1, cursor)
            let exists = try step(check)
            sqlite3_finalize(check)
            guard exists else {
                throw DriveError.invalidRange
            }

            stmt = try prepare(
                """
                \(Self.itemColumns)
                WHERE COALESCE(parent_item_id, '') = ?1 AND deleted_at IS NULL
                  AND (
                    normalized_filename > (SELECT normalized_filename FROM items WHERE item_id = ?2)
                    OR (normalized_filename = (SELECT normalized_filename FROM items WHERE item_id = ?2)
                        AND item_id > ?2)
                  )
                ORDER BY normalized_filename, item_id
                LIMIT ?3;
                """
            )
            try bind(stmt, 2, cursor)
            try bind(stmt, 3, Int64(limit))
        } else {
            stmt = try prepare(
                """
                \(Self.itemColumns)
                WHERE COALESCE(parent_item_id, '') = ?1 AND deleted_at IS NULL
                ORDER BY normalized_filename, item_id
                LIMIT ?2;
                """
            )
            try bind(stmt, 2, Int64(limit))
        }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, parentKey)

        var items: [DriveItem] = []
        while try step(stmt) {
            do {
                var item = try decodeItem(stmt)
                item.remoteParts = try remoteParts(itemID: item.id)
                items.append(item)
            } catch {
                continue
            }
        }
        let hasMore = items.count == limit
        return ItemPage(items: items, nextCursor: hasMore ? items.last?.id.rawValue.description : nil)
    }

    public func upsert(_ item: DriveItem) async throws {
        let legacyFields = try JSONEncoder().encode(item.legacyFields)
        let encryption: Data? = try item.encryption.map { try JSONEncoder().encode($0) }
        let collisionKey = FilenameNormalizer().collisionKey(for: item.name)
        let deletedAt: Double? =
            item.status == .tombstoned
            ? (item.modifiedAt ?? item.createdAt ?? Date()).timeIntervalSinceReferenceDate
            : nil

        try withTransaction {
            let stmt = try prepare(
                """
                INSERT INTO items (
                    item_id, parent_item_id, kind, filename, normalized_filename, name_collision_key,
                    mime_type, logical_size, created_at, modified_at, content_version, metadata_version,
                    status, deleted_at, encryption, legacy_fields, content_hash
                ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(item_id) DO UPDATE SET
                    parent_item_id = excluded.parent_item_id,
                    kind = excluded.kind,
                    filename = excluded.filename,
                    normalized_filename = excluded.normalized_filename,
                    name_collision_key = excluded.name_collision_key,
                    mime_type = excluded.mime_type,
                    logical_size = excluded.logical_size,
                    created_at = excluded.created_at,
                    modified_at = excluded.modified_at,
                    content_version = excluded.content_version,
                    metadata_version = excluded.metadata_version,
                    status = excluded.status,
                    deleted_at = excluded.deleted_at,
                    encryption = excluded.encryption,
                    legacy_fields = excluded.legacy_fields,
                    content_hash = excluded.content_hash;
                """
            )
            defer { sqlite3_finalize(stmt) }

            try bind(stmt, 1, item.id.rawValue.description)
            try bind(stmt, 2, item.parentID?.rawValue.description)
            try bind(stmt, 3, item.kind.rawValue)
            try bind(stmt, 4, item.name)
            try bind(stmt, 5, item.normalizedName)
            try bind(stmt, 6, collisionKey)
            try bind(stmt, 7, item.contentType)
            try bind(stmt, 8, item.logicalSize)
            try bind(stmt, 9, item.createdAt?.timeIntervalSinceReferenceDate)
            try bind(stmt, 10, item.modifiedAt?.timeIntervalSinceReferenceDate)
            try bind(stmt, 11, item.contentVersion.rawValue)
            try bind(stmt, 12, item.metadataVersion.rawValue)
            try bind(stmt, 13, item.status.rawValue)
            try bind(stmt, 14, deletedAt)
            try bind(stmt, 15, encryption)
            try bind(stmt, 16, legacyFields)
            try bind(stmt, 17, item.contentHash)
            _ = try step(stmt)

            let deleteParts = try prepare("DELETE FROM remote_parts WHERE item_id = ?;")
            try bind(deleteParts, 1, item.id.rawValue.description)
            _ = try step(deleteParts)
            sqlite3_finalize(deleteParts)

            for part in item.remoteParts {
                try insert(part: part, itemID: item.id)
            }
            try appendChange(itemID: item.id, kind: .upsert)
        }
    }

    public func remove(id: DriveItemID) async throws {
        try withTransaction {
            let stmt = try prepare("DELETE FROM items WHERE item_id = ?;")
            defer { sqlite3_finalize(stmt) }
            try bind(stmt, 1, id.rawValue.description)
            _ = try step(stmt)
            try appendChange(itemID: id, kind: .delete)
        }
    }

    // MARK: - SyncBaseStoring

    public func saveBase(_ snapshot: SyncBaseSnapshot) async throws {
        let stmt = try prepare(
            """
            INSERT INTO sync_base (space_id, revision, payload, saved_at)
            VALUES (?,?,?,?)
            ON CONFLICT(space_id) DO UPDATE SET
                revision = excluded.revision,
                payload = excluded.payload,
                saved_at = excluded.saved_at;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, snapshot.spaceID.rawValue.description)
        try bind(stmt, 2, snapshot.revision.rawValue)
        try bind(stmt, 3, try JSONEncoder().encode(snapshot.items))
        try bind(stmt, 4, snapshot.savedAt.timeIntervalSinceReferenceDate)
        _ = try step(stmt)
    }

    public func base(for spaceID: DriveItemID) async throws -> SyncBaseSnapshot? {
        let stmt = try prepare(
            "SELECT space_id, revision, payload, saved_at FROM sync_base WHERE space_id = ? LIMIT 1;"
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, spaceID.rawValue.description)
        guard try step(stmt), let payload = data(stmt, 2),
            let items = try? JSONDecoder().decode([DriveItem].self, from: payload)
        else {
            return nil
        }
        return SyncBaseSnapshot(
            spaceID: spaceID,
            revision: Revision(rawValue: int64(stmt, 1)),
            items: items,
            savedAt: Date(timeIntervalSinceReferenceDate: double(stmt, 3))
        )
    }

    public func clearBase(for spaceID: DriveItemID) async throws {
        let stmt = try prepare("DELETE FROM sync_base WHERE space_id = ?;")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, spaceID.rawValue.description)
        _ = try step(stmt)
    }

    // MARK: - PendingPartStore

    public func record(_ part: RemotePart, for operationID: OperationID) async throws {
        let stmt = try prepare(
            """
            INSERT INTO operation_parts (
                operation_id, part_index, part_id, logical_offset, logical_size,
                remote_peer_id, remote_message_id, file_unique_id
            ) VALUES (?,?,?,?,?,?,?,?)
            ON CONFLICT(operation_id, part_index) DO UPDATE SET
                part_id = excluded.part_id,
                logical_offset = excluded.logical_offset,
                logical_size = excluded.logical_size,
                remote_peer_id = excluded.remote_peer_id,
                remote_message_id = excluded.remote_message_id,
                file_unique_id = excluded.file_unique_id;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, operationID.rawValue.description)
        try bind(stmt, 2, Int64(part.partIndex))
        try bind(stmt, 3, part.partID.rawValue.description)
        try bind(stmt, 4, part.logicalOffset)
        try bind(stmt, 5, part.logicalSize)
        try bind(stmt, 6, part.peer.peerID.rawValue)
        try bind(stmt, 7, part.messageID.rawValue)
        try bind(stmt, 8, part.fileUniqueID)
        _ = try step(stmt)
    }

    public func parts(for operationID: OperationID) async throws -> [RemotePart] {
        let stmt = try prepare(
            """
            SELECT part_id, part_index, logical_offset, logical_size,
                   remote_peer_id, remote_message_id, file_unique_id
            FROM operation_parts WHERE operation_id = ? ORDER BY part_index;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, operationID.rawValue.description)

        var parts: [RemotePart] = []
        while try step(stmt) {
            guard let partIDString = text(stmt, 0), let partID = ULID(partIDString) else {
                throw DriveError.databaseFailure
            }
            parts.append(
                RemotePart(
                    partID: PartID(rawValue: partID),
                    partIndex: Int(int64(stmt, 1)),
                    logicalOffset: int64(stmt, 2),
                    logicalSize: int64(stmt, 3),
                    peer: PeerIdentity(peerID: RemotePeerID(rawValue: int64(stmt, 4))),
                    messageID: RemoteMessageID(rawValue: int64(stmt, 5)),
                    fileUniqueID: text(stmt, 6)
                )
            )
        }
        return parts
    }

    public func clearParts(for operationID: OperationID) async throws {
        let stmt = try prepare("DELETE FROM operation_parts WHERE operation_id = ?;")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, operationID.rawValue.description)
        _ = try step(stmt)
    }

    /// Items that carry encryption metadata (for key sharing).
    public func encryptedItems(limit: Int) async throws -> [DriveItem] {
        guard limit > 0 else {
            throw DriveError.invalidRange
        }
        let stmt = try prepare(
            """
            \(Self.itemColumns)
            WHERE encryption IS NOT NULL AND deleted_at IS NULL
            ORDER BY item_id
            LIMIT ?;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, Int64(limit))

        var items: [DriveItem] = []
        while try step(stmt) {
            do {
                var item = try decodeItem(stmt)
                item.remoteParts = try remoteParts(itemID: item.id)
                items.append(item)
            } catch {
                continue
            }
        }
        return items
    }

    // MARK: - TrashRepository

    public func trashedItems(limit: Int) async throws -> [DriveItem] {
        guard limit > 0 else {
            throw DriveError.invalidRange
        }
        let stmt = try prepare(
            """
            \(Self.itemColumns)
            WHERE deleted_at IS NOT NULL
            ORDER BY deleted_at DESC, item_id
            LIMIT ?;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, Int64(limit))

        var items: [DriveItem] = []
        while try step(stmt) {
            do {
                var item = try decodeItem(stmt)
                item.remoteParts = try remoteParts(itemID: item.id)
                items.append(item)
            } catch {
                continue
            }
        }
        return items
    }

    // MARK: - OperationJournal

    public func enqueue(_ operation: OperationRecord) async throws {
        let stmt = try prepare(
            """
            INSERT INTO operations (
                operation_id, idempotency_key, kind, state, item_id,
                created_at, updated_at, retry_count, last_error_code
            ) VALUES (?,?,?,?,?,?,?,?,?);
            """
        )
        defer { sqlite3_finalize(stmt) }

        try bind(stmt, 1, operation.id.rawValue.description)
        try bind(stmt, 2, operation.idempotencyKey)
        try bind(stmt, 3, operation.kind.rawValue)
        try bind(stmt, 4, operation.state.rawValue)
        try bind(stmt, 5, operation.itemID?.rawValue.description)
        try bind(stmt, 6, operation.createdAt.timeIntervalSinceReferenceDate)
        try bind(stmt, 7, operation.updatedAt.timeIntervalSinceReferenceDate)
        try bind(stmt, 8, Int64(operation.retryCount))
        try bind(stmt, 9, operation.lastErrorCode)

        do {
            _ = try step(stmt)
        } catch {
            if try idempotencyKeyExists(operation.idempotencyKey) {
                throw DriveError.duplicateIdempotencyKey
            }
            throw error
        }
    }

    public func transition(id: OperationID, from expected: OperationState, to next: OperationState) async throws {
        guard var record = try operation(id: id) else {
            throw DriveError.operationNotFound
        }
        guard record.state == expected else {
            throw DriveError.invalidOperationTransition(from: record.state, to: next)
        }
        try record.transition(to: next, at: Date())

        let stmt = try prepare(
            """
            UPDATE operations
            SET state = ?, updated_at = ?, retry_count = ?, last_error_code = ?
            WHERE operation_id = ? AND state = ?;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, record.state.rawValue)
        try bind(stmt, 2, record.updatedAt.timeIntervalSinceReferenceDate)
        try bind(stmt, 3, Int64(record.retryCount))
        try bind(stmt, 4, record.lastErrorCode)
        try bind(stmt, 5, id.rawValue.description)
        try bind(stmt, 6, expected.rawValue)
        _ = try step(stmt)

        let changed = sqlite3_changes(try requireDB())
        guard changed == 1 else {
            throw DriveError.invalidOperationTransition(from: expected, to: next)
        }
    }

    public func recoverableOperations() async throws -> [OperationRecord] {
        let stmt = try prepare(
            """
            \(Self.operationColumns)
            WHERE state NOT IN ('committed', 'cancelled', 'permanentFailed')
            ORDER BY created_at, operation_id;
            """
        )
        defer { sqlite3_finalize(stmt) }

        var records: [OperationRecord] = []
        while try step(stmt) {
            if let record = try? decodeOperation(stmt) {
                records.append(record)
            }
        }
        return records
    }

    // MARK: - ConflictRepository

    public func upsert(_ conflict: ConflictRecord) async throws {
        let fields = try JSONEncoder().encode(conflict.fields)
        let localItem = try JSONEncoder().encode(conflict.localItem)
        let remoteItem = try JSONEncoder().encode(conflict.remoteItem)

        let stmt = try prepare(
            """
            INSERT INTO conflicts (
                conflict_id, item_id, base_revision, local_revision, remote_revision,
                resolution_state, fields, local_item, remote_item, created_at
            ) VALUES (?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(conflict_id) DO UPDATE SET
                resolution_state = excluded.resolution_state;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, conflict.conflictID.rawValue.description)
        try bind(stmt, 2, conflict.itemID.rawValue.description)
        try bind(stmt, 3, conflict.baseRevision?.rawValue)
        try bind(stmt, 4, conflict.localRevision.rawValue)
        try bind(stmt, 5, conflict.remoteRevision.rawValue)
        try bind(stmt, 6, conflict.resolution.rawValue)
        try bind(stmt, 7, fields)
        try bind(stmt, 8, localItem)
        try bind(stmt, 9, remoteItem)
        try bind(stmt, 10, conflict.createdAt.timeIntervalSinceReferenceDate)
        _ = try step(stmt)
    }

    public func conflicts(includeResolved: Bool) async throws -> [ConflictRecord] {
        let stmt = try prepare(
            """
            SELECT conflict_id, item_id, base_revision, local_revision, remote_revision,
                   resolution_state, fields, local_item, remote_item, created_at
            FROM conflicts
            WHERE (? = 1 OR resolution_state = 'unresolved')
            ORDER BY created_at, conflict_id;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, Int64(includeResolved ? 1 : 0))

        var records: [ConflictRecord] = []
        while try step(stmt) {
            if let record = try? decodeConflict(stmt) {
                records.append(record)
            }
        }
        return records
    }

    public func conflict(id: ConflictID) async throws -> ConflictRecord? {
        let stmt = try prepare(
            """
            SELECT conflict_id, item_id, base_revision, local_revision, remote_revision,
                   resolution_state, fields, local_item, remote_item, created_at
            FROM conflicts WHERE conflict_id = ? LIMIT 1;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, id.rawValue.description)
        guard try step(stmt) else {
            return nil
        }
        return try? decodeConflict(stmt)
    }

    public func remove(id: ConflictID) async throws {
        let stmt = try prepare("DELETE FROM conflicts WHERE conflict_id = ?;")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, id.rawValue.description)
        _ = try step(stmt)
    }

    private func decodeConflict(_ stmt: OpaquePointer) throws -> ConflictRecord {
        guard let conflictIDString = text(stmt, 0), let conflictID = ULID(conflictIDString),
            let itemIDString = text(stmt, 1), let itemID = ULID(itemIDString),
            let resolutionString = text(stmt, 5),
            let resolution = ConflictRecord.Resolution(rawValue: resolutionString),
            let fieldsData = data(stmt, 6),
            let localData = data(stmt, 7),
            let remoteData = data(stmt, 8)
        else {
            throw DriveError.databaseFailure
        }
        let baseRevision: Revision? = int64IsNull(stmt, 2) ? nil : Revision(rawValue: int64(stmt, 2))
        return ConflictRecord(
            conflictID: ConflictID(rawValue: conflictID),
            itemID: DriveItemID(rawValue: itemID),
            baseRevision: baseRevision,
            localRevision: Revision(rawValue: int64(stmt, 3)),
            remoteRevision: Revision(rawValue: int64(stmt, 4)),
            resolution: resolution,
            fields: try JSONDecoder().decode([String].self, from: fieldsData),
            localItem: try JSONDecoder().decode(DriveItem.self, from: localData),
            remoteItem: try JSONDecoder().decode(DriveItem.self, from: remoteData),
            createdAt: Date(timeIntervalSinceReferenceDate: double(stmt, 9))
        )
    }

    // MARK: - SpaceRepository

    public func upsert(_ space: SpaceRecord) async throws {
        let stmt = try prepare(
            """
            INSERT INTO spaces (
                space_id, account_id, root_peer_id, title, marker,
                remote_revision, created_at, updated_at
            ) VALUES (?,?,?,?,?,?,?,?)
            ON CONFLICT(space_id) DO UPDATE SET
                account_id = excluded.account_id,
                root_peer_id = excluded.root_peer_id,
                title = excluded.title,
                marker = excluded.marker,
                remote_revision = excluded.remote_revision,
                updated_at = excluded.updated_at;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, space.spaceID.rawValue.description)
        try bind(stmt, 2, space.accountID?.rawValue.description)
        try bind(stmt, 3, space.rootPeerID.rawValue)
        try bind(stmt, 4, space.title)
        try bind(stmt, 5, space.marker)
        try bind(stmt, 6, space.remoteRevision)
        try bind(stmt, 7, space.createdAt.timeIntervalSinceReferenceDate)
        try bind(stmt, 8, space.updatedAt.timeIntervalSinceReferenceDate)
        _ = try step(stmt)
    }

    public func spaces() async throws -> [SpaceRecord] {
        let stmt = try prepare(
            """
            SELECT space_id, account_id, root_peer_id, title, marker,
                   remote_revision, created_at, updated_at
            FROM spaces ORDER BY created_at, space_id;
            """
        )
        defer { sqlite3_finalize(stmt) }

        var records: [SpaceRecord] = []
        while try step(stmt) {
            if let record = try? decodeSpace(stmt) {
                records.append(record)
            }
        }
        return records
    }

    public func space(id: DriveItemID) async throws -> SpaceRecord? {
        let stmt = try prepare(
            """
            SELECT space_id, account_id, root_peer_id, title, marker,
                   remote_revision, created_at, updated_at
            FROM spaces WHERE space_id = ? LIMIT 1;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, id.rawValue.description)
        guard try step(stmt) else {
            return nil
        }
        return try? decodeSpace(stmt)
    }

    public func removeSpace(id: DriveItemID) async throws {
        let stmt = try prepare("DELETE FROM spaces WHERE space_id = ?;")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, id.rawValue.description)
        _ = try step(stmt)
    }

    private func decodeSpace(_ stmt: OpaquePointer) throws -> SpaceRecord {
        guard let spaceIDString = text(stmt, 0), let spaceID = ULID(spaceIDString),
            let title = text(stmt, 3)
        else {
            throw DriveError.databaseFailure
        }
        let accountID: DriveAccountID? = text(stmt, 1).flatMap { raw in
            ULID(raw).map(DriveAccountID.init(rawValue:))
        }
        return SpaceRecord(
            spaceID: DriveItemID(rawValue: spaceID),
            accountID: accountID,
            rootPeerID: RemotePeerID(rawValue: int64(stmt, 2)),
            title: title,
            marker: text(stmt, 4),
            remoteRevision: int64(stmt, 5),
            createdAt: Date(timeIntervalSinceReferenceDate: double(stmt, 6)),
            updatedAt: Date(timeIntervalSinceReferenceDate: double(stmt, 7))
        )
    }

    // MARK: - ChangeLog

    public func currentChangeSequence() async throws -> Int64 {
        let stmt = try prepare("SELECT COALESCE(MAX(sequence), 0) FROM sync_changes;")
        defer { sqlite3_finalize(stmt) }
        guard try step(stmt) else {
            throw DriveError.databaseFailure
        }
        return int64(stmt, 0)
    }

    public func changes(after sequence: Int64, limit: Int) async throws -> [SyncChange] {
        guard limit > 0 else {
            throw DriveError.invalidRange
        }
        let stmt = try prepare(
            """
            SELECT sequence, item_id, change_kind, applied_at
            FROM sync_changes WHERE sequence > ? ORDER BY sequence LIMIT ?;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, sequence)
        try bind(stmt, 2, Int64(limit))

        var changes: [SyncChange] = []
        while try step(stmt) {
            guard let itemIDString = text(stmt, 1), let itemID = ULID(itemIDString),
                let kindString = text(stmt, 2), let kind = SyncChange.Kind(rawValue: kindString)
            else {
                throw DriveError.databaseFailure
            }
            changes.append(
                SyncChange(
                    sequence: int64(stmt, 0),
                    itemID: DriveItemID(rawValue: itemID),
                    kind: kind,
                    changedAt: Date(timeIntervalSinceReferenceDate: double(stmt, 3))
                )
            )
        }
        return changes
    }

    private func appendChange(itemID: DriveItemID, kind: SyncChange.Kind) throws {
        let stmt = try prepare("INSERT INTO sync_changes (item_id, change_kind, applied_at) VALUES (?,?,?);")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, itemID.rawValue.description)
        try bind(stmt, 2, kind.rawValue)
        try bind(stmt, 3, Date().timeIntervalSinceReferenceDate)
        _ = try step(stmt)
    }

    /// Aggregated operation states for diagnostics (no IDs or payloads).
    public func operationStateCounts() async throws -> [OperationState: Int] {
        let stmt = try prepare("SELECT state, COUNT(*) FROM operations GROUP BY state;")
        defer { sqlite3_finalize(stmt) }
        var counts: [OperationState: Int] = [:]
        while try step(stmt) {
            guard let raw = text(stmt, 0), let state = OperationState(rawValue: raw) else {
                throw DriveError.databaseFailure
            }
            counts[state] = Int(int64(stmt, 1))
        }
        return counts
    }

    // MARK: - Schema

    private static let itemColumns = """
        SELECT item_id, parent_item_id, kind, filename, normalized_filename, mime_type,
               logical_size, created_at, modified_at, content_version, metadata_version,
               status, encryption, legacy_fields, content_hash
        FROM items
        """

    private static let operationColumns = """
        SELECT operation_id, idempotency_key, kind, state, item_id,
               created_at, updated_at, retry_count, last_error_code
        FROM operations
        """

    private static func migrate(_ db: OpaquePointer) throws {
        try exec(
            db,
            "CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);"
        )
        let current = try readSchemaVersion(db)
        if current < 1 {
            try exec(
                db,
                """
                BEGIN IMMEDIATE;
                CREATE TABLE items (
                    item_id TEXT PRIMARY KEY,
                    parent_item_id TEXT,
                    kind TEXT NOT NULL,
                    filename TEXT NOT NULL,
                    normalized_filename TEXT NOT NULL,
                    name_collision_key TEXT NOT NULL,
                    mime_type TEXT,
                    logical_size INTEGER,
                    created_at REAL,
                    modified_at REAL,
                    content_version INTEGER NOT NULL,
                    metadata_version INTEGER NOT NULL,
                    status TEXT NOT NULL,
                    deleted_at REAL,
                    encryption BLOB,
                    legacy_fields BLOB NOT NULL
                );
                CREATE UNIQUE INDEX items_unique_active_name
                    ON items(COALESCE(parent_item_id, ''), name_collision_key)
                    WHERE deleted_at IS NULL;
                CREATE INDEX items_parent ON items(parent_item_id, normalized_filename, item_id);

                CREATE TABLE remote_parts (
                    part_id TEXT PRIMARY KEY,
                    item_id TEXT NOT NULL REFERENCES items(item_id) ON DELETE CASCADE,
                    part_index INTEGER NOT NULL,
                    logical_offset INTEGER NOT NULL,
                    logical_size INTEGER NOT NULL,
                    remote_peer_id INTEGER NOT NULL,
                    remote_message_id INTEGER NOT NULL,
                    file_unique_id TEXT,
                    remote_content_hash BLOB,
                    UNIQUE(item_id, part_index)
                );

                CREATE TABLE operations (
                    operation_id TEXT PRIMARY KEY,
                    idempotency_key TEXT NOT NULL UNIQUE,
                    kind TEXT NOT NULL,
                    state TEXT NOT NULL,
                    item_id TEXT,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    retry_count INTEGER NOT NULL DEFAULT 0,
                    last_error_code TEXT
                );
                CREATE INDEX operations_state ON operations(state);

                CREATE TABLE sync_changes (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                    space_id TEXT,
                    revision TEXT,
                    item_id TEXT,
                    change_kind TEXT,
                    payload BLOB,
                    applied_at REAL
                );

                INSERT INTO schema_migrations(version, applied_at) VALUES (1, julianday('now'));
                COMMIT;
                """
            )
        }
        if current < 2 {
            try exec(
                db,
                """
                BEGIN IMMEDIATE;
                CREATE TABLE IF NOT EXISTS spaces (
                    space_id TEXT PRIMARY KEY,
                    account_id TEXT,
                    root_peer_id INTEGER NOT NULL,
                    title TEXT NOT NULL,
                    marker TEXT,
                    remote_revision INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );
                INSERT INTO schema_migrations(version, applied_at) VALUES (2, julianday('now'));
                COMMIT;
                """
            )
        }
        if current < 6 {
            try exec(
                db,
                """
                BEGIN IMMEDIATE;
                CREATE TABLE IF NOT EXISTS sync_base (
                    space_id TEXT PRIMARY KEY,
                    revision INTEGER NOT NULL,
                    payload BLOB NOT NULL,
                    saved_at REAL NOT NULL
                );
                INSERT INTO schema_migrations(version, applied_at) VALUES (6, julianday('now'));
                COMMIT;
                """
            )
        }
        if current < 5 {
            try exec(
                db,
                """
                BEGIN IMMEDIATE;
                CREATE TABLE IF NOT EXISTS operation_parts (
                    operation_id TEXT NOT NULL,
                    part_index INTEGER NOT NULL,
                    part_id TEXT NOT NULL,
                    logical_offset INTEGER NOT NULL,
                    logical_size INTEGER NOT NULL,
                    remote_peer_id INTEGER NOT NULL,
                    remote_message_id INTEGER NOT NULL,
                    file_unique_id TEXT,
                    PRIMARY KEY (operation_id, part_index)
                );
                INSERT INTO schema_migrations(version, applied_at) VALUES (5, julianday('now'));
                COMMIT;
                """
            )
        }
        if current < 4 {
            try exec(
                db,
                """
                BEGIN IMMEDIATE;
                ALTER TABLE items ADD COLUMN content_hash BLOB;
                INSERT INTO schema_migrations(version, applied_at) VALUES (4, julianday('now'));
                COMMIT;
                """
            )
        }
        if current < 3 {
            try exec(
                db,
                """
                BEGIN IMMEDIATE;
                CREATE TABLE IF NOT EXISTS conflicts (
                    conflict_id TEXT PRIMARY KEY,
                    item_id TEXT NOT NULL,
                    base_revision INTEGER,
                    local_revision INTEGER NOT NULL,
                    remote_revision INTEGER NOT NULL,
                    resolution_state TEXT NOT NULL,
                    fields TEXT NOT NULL,
                    local_item BLOB NOT NULL,
                    remote_item BLOB NOT NULL,
                    created_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS conflicts_item ON conflicts(item_id);
                INSERT INTO schema_migrations(version, applied_at) VALUES (3, julianday('now'));
                COMMIT;
                """
            )
        }
    }

    // Rows written before the ULID format are skipped by the decoders below:
    // one unreadable old record must never make the whole index unusable. The
    // remote index stays authoritative, so nothing is lost.

    private static func readSchemaVersion(_ db: OpaquePointer) throws -> Int32 {
        var stmt: OpaquePointer?
        guard
            sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(version), 0) FROM schema_migrations;", -1, &stmt, nil)
                == SQLITE_OK,
            let stmt
        else {
            throw DriveError.databaseFailure
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw DriveError.databaseFailure
        }
        return sqlite3_column_int(stmt, 0)
    }

    // MARK: - Operations helpers

    private func operation(id: OperationID) throws -> OperationRecord? {
        let stmt = try prepare("\(Self.operationColumns) WHERE operation_id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, id.rawValue.description)
        guard try step(stmt) else {
            return nil
        }
        return try decodeOperation(stmt)
    }

    private func decodeOperation(_ stmt: OpaquePointer) throws -> OperationRecord {
        guard let idString = text(stmt, 0), let id = ULID(idString),
            let kindString = text(stmt, 2), let kind = OperationKind(rawValue: kindString),
            let stateString = text(stmt, 3), let state = OperationState(rawValue: stateString)
        else {
            throw DriveError.databaseFailure
        }
        let itemID: DriveItemID? = text(stmt, 4).flatMap { raw in ULID(raw).map(DriveItemID.init(rawValue:))
        }
        return OperationRecord(
            id: OperationID(rawValue: id),
            idempotencyKey: text(stmt, 1) ?? "",
            kind: kind,
            state: state,
            itemID: itemID,
            createdAt: Date(timeIntervalSinceReferenceDate: double(stmt, 5)),
            updatedAt: Date(timeIntervalSinceReferenceDate: double(stmt, 6)),
            retryCount: Int(int64(stmt, 7)),
            lastErrorCode: text(stmt, 8)
        )
    }

    private func idempotencyKeyExists(_ key: String) throws -> Bool {
        let stmt = try prepare("SELECT 1 FROM operations WHERE idempotency_key = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, key)
        return try step(stmt)
    }

    // MARK: - Item helpers

    private func decodeItem(_ stmt: OpaquePointer) throws -> DriveItem {
        guard let idString = text(stmt, 0), let id = ULID(idString),
            let kindString = text(stmt, 2), let kind = DriveItemKind(rawValue: kindString),
            let name = text(stmt, 3),
            let statusString = text(stmt, 11), let status = ItemSyncStatus(rawValue: statusString),
            let legacyData = data(stmt, 13)
        else {
            throw DriveError.databaseFailure
        }

        let parentID: DriveItemID? = text(stmt, 1).flatMap { raw in
            ULID(raw).map(DriveItemID.init(rawValue:))
        }
        let encryption: EncryptionDescriptor? = try data(stmt, 12).map {
            try JSONDecoder().decode(EncryptionDescriptor.self, from: $0)
        }
        let legacyFields = try JSONDecoder().decode([String: JSONValue].self, from: legacyData)

        return DriveItem(
            id: DriveItemID(rawValue: id),
            parentID: parentID,
            kind: kind,
            name: name,
            normalizedName: text(stmt, 4),
            contentType: text(stmt, 5),
            logicalSize: int64IsNull(stmt, 6) ? nil : int64(stmt, 6),
            createdAt: doubleIsNull(stmt, 7) ? nil : Date(timeIntervalSinceReferenceDate: double(stmt, 7)),
            modifiedAt: doubleIsNull(stmt, 8) ? nil : Date(timeIntervalSinceReferenceDate: double(stmt, 8)),
            contentVersion: VersionToken(rawValue: int64(stmt, 9)),
            metadataVersion: VersionToken(rawValue: int64(stmt, 10)),
            encryption: encryption,
            status: status,
            contentHash: data(stmt, 14),
            legacyFields: legacyFields
        )
    }

    private func insert(part: RemotePart, itemID: DriveItemID) throws {
        let stmt = try prepare(
            """
            INSERT INTO remote_parts (
                part_id, item_id, part_index, logical_offset, logical_size,
                remote_peer_id, remote_message_id, file_unique_id, remote_content_hash
            ) VALUES (?,?,?,?,?,?,?,?,?);
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, part.partID.rawValue.description)
        try bind(stmt, 2, itemID.rawValue.description)
        try bind(stmt, 3, Int64(part.partIndex))
        try bind(stmt, 4, part.logicalOffset)
        try bind(stmt, 5, part.logicalSize)
        try bind(stmt, 6, part.peer.peerID.rawValue)
        try bind(stmt, 7, part.messageID.rawValue)
        try bind(stmt, 8, part.fileUniqueID)
        try bind(stmt, 9, part.remoteContentHash)
        _ = try step(stmt)
    }

    private func remoteParts(itemID: DriveItemID) throws -> [RemotePart] {
        let stmt = try prepare(
            """
            SELECT part_id, part_index, logical_offset, logical_size,
                   remote_peer_id, remote_message_id, file_unique_id, remote_content_hash
            FROM remote_parts WHERE item_id = ? ORDER BY part_index;
            """
        )
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, itemID.rawValue.description)

        var parts: [RemotePart] = []
        while try step(stmt) {
            guard let partIDString = text(stmt, 0), let partID = ULID(partIDString) else {
                throw DriveError.databaseFailure
            }
            parts.append(
                RemotePart(
                    partID: PartID(rawValue: partID),
                    partIndex: Int(int64(stmt, 1)),
                    logicalOffset: int64(stmt, 2),
                    logicalSize: int64(stmt, 3),
                    peer: PeerIdentity(peerID: RemotePeerID(rawValue: int64(stmt, 4))),
                    messageID: RemoteMessageID(rawValue: int64(stmt, 5)),
                    fileUniqueID: text(stmt, 6),
                    remoteContentHash: data(stmt, 7)
                )
            )
        }
        return parts
    }

    // MARK: - Low-level SQLite

    private func requireDB() throws -> OpaquePointer {
        guard let db else {
            throw DriveError.databaseFailure
        }
        return db
    }

    private func exec(_ sql: String) throws {
        try Self.exec(try requireDB(), sql)
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errorMessage) == SQLITE_OK else {
            sqlite3_free(errorMessage)
            throw DriveError.databaseFailure
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(try requireDB(), sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DriveError.databaseFailure
        }
        return stmt
    }

    private func step(_ stmt: OpaquePointer) throws -> Bool {
        switch sqlite3_step(stmt) {
        case SQLITE_ROW:
            return true
        case SQLITE_DONE:
            return false
        default:
            throw DriveError.databaseFailure
        }
    }

    private func withTransaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE;")
        do {
            try body()
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) throws {
        let result: Int32
        if let value {
            result = sqlite3_bind_text(stmt, index, value, -1, Self.transient)
        } else {
            result = sqlite3_bind_null(stmt, index)
        }
        guard result == SQLITE_OK else {
            throw DriveError.databaseFailure
        }
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: Int64?) throws {
        let result = value.map { sqlite3_bind_int64(stmt, index, $0) } ?? sqlite3_bind_null(stmt, index)
        guard result == SQLITE_OK else {
            throw DriveError.databaseFailure
        }
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: Double?) throws {
        let result = value.map { sqlite3_bind_double(stmt, index, $0) } ?? sqlite3_bind_null(stmt, index)
        guard result == SQLITE_OK else {
            throw DriveError.databaseFailure
        }
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: Data?) throws {
        guard let value else {
            guard sqlite3_bind_null(stmt, index) == SQLITE_OK else {
                throw DriveError.databaseFailure
            }
            return
        }
        let result: Int32
        if value.isEmpty {
            result = sqlite3_bind_zeroblob(stmt, index, 0)
        } else {
            result = value.withUnsafeBytes { buffer in
                sqlite3_bind_blob(stmt, index, buffer.baseAddress, Int32(value.count), Self.transient)
            }
        }
        guard result == SQLITE_OK else {
            throw DriveError.databaseFailure
        }
    }

    private func text(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
            let pointer = sqlite3_column_text(stmt, index)
        else {
            return nil
        }
        return String(cString: UnsafeRawPointer(pointer).assumingMemoryBound(to: CChar.self))
    }

    private func int64(_ stmt: OpaquePointer, _ index: Int32) -> Int64 {
        sqlite3_column_int64(stmt, index)
    }

    private func int64IsNull(_ stmt: OpaquePointer, _ index: Int32) -> Bool {
        sqlite3_column_type(stmt, index) == SQLITE_NULL
    }

    private func double(_ stmt: OpaquePointer, _ index: Int32) -> Double {
        sqlite3_column_double(stmt, index)
    }

    private func doubleIsNull(_ stmt: OpaquePointer, _ index: Int32) -> Bool {
        sqlite3_column_type(stmt, index) == SQLITE_NULL
    }

    private func data(_ stmt: OpaquePointer, _ index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count > 0 else {
            return Data()
        }
        guard let pointer = sqlite3_column_blob(stmt, index) else {
            return nil
        }
        return Data(bytes: pointer, count: count)
    }

    /// `SQLITE_TRANSIENT`: SQLite copies bound values before returning.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
