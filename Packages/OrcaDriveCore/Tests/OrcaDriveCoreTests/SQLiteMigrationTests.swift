import Domain
import Foundation
import IndexStore
import SQLite3
import Testing

struct SQLiteMigrationAndSpaceTests {
    private func temporaryPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("orcadrive-migration-\(ULID.generate().description).sqlite")
            .path
    }

    private func cleanup(_ path: String) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }

    /// Creates a database in the exact v1 schema (before `spaces` existed).
    private func createVersion1Database(
        at path: String,
        fileName: String,
        itemID: String = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
    ) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else {
            throw DriveError.databaseFailure
        }
        defer { sqlite3_close_v2(handle) }

        let sql = """
            CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);
            INSERT INTO schema_migrations(version, applied_at) VALUES (1, 0);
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
            CREATE TABLE sync_changes (
                sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                space_id TEXT,
                revision TEXT,
                item_id TEXT,
                change_kind TEXT,
                payload BLOB,
                applied_at REAL
            );
            INSERT INTO items (
                item_id, parent_item_id, kind, filename, normalized_filename, name_collision_key,
                mime_type, logical_size, created_at, modified_at, content_version, metadata_version,
                status, deleted_at, encryption, legacy_fields
            ) VALUES (
                '\(itemID)', NULL, 'file', 'kept.txt', 'kept.txt', 'kept.txt',
                NULL, 3, NULL, NULL, 1, 1,
                'current', NULL, NULL, X'7B7D'
            );
            """
        var errorMessage: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &errorMessage) == SQLITE_OK else {
            sqlite3_free(errorMessage)
            throw DriveError.databaseFailure
        }
    }

    @Test func migratesVersion1DatabaseForwardWithoutDataLoss() async throws {
        let path = temporaryPath()
        defer { cleanup(path) }
        try createVersion1Database(at: path, fileName: "kept.txt")

        let repository = try SQLiteIndexRepository(path: path)
        #expect(try await repository.currentSchemaVersion() == SQLiteIndexRepository.schemaVersion)

        let keptID = DriveItemID(rawValue: ULID("01ARZ3NDEKTSV4RRFFQ69G5FAV")!)
        let kept = try #require(try await repository.item(id: keptID))
        #expect(kept.name == "kept.txt")

        // The new table works after migration.
        #expect(try await repository.spaces().isEmpty)
        await repository.close()
    }

    @Test func preULIDRowsAreSkippedInsteadOfFailingTheDatabase() async throws {
        let path = temporaryPath()
        defer { cleanup(path) }
        try createVersion1Database(
            at: path,
            fileName: "kept.txt",
            itemID: "11111111-1111-1111-1111-111111111111"
        )

        let repository = try SQLiteIndexRepository(path: path)
        // The old row is invisible, but the database stays fully usable.
        let page = try await repository.children(of: nil, limit: 10, after: nil)
        #expect(page.items.isEmpty)

        let space = SpaceRecord(
            spaceID: DriveItemID(), rootPeerID: RemotePeerID(rawValue: 1), title: "New Space"
        )
        try await repository.upsert(space)
        #expect(try await repository.spaces().map(\.title) == ["New Space"])
        await repository.close()
    }

    @Test func spaceRoundTripPersists() async throws {
        let path = temporaryPath()
        defer { cleanup(path) }
        let space = SpaceRecord(
            spaceID: DriveItemID(),
            rootPeerID: RemotePeerID(rawValue: -100123),
            title: "Tele2Drive",
            marker: "#teledisco-v1",
            remoteRevision: 7
        )

        do {
            let repository = try SQLiteIndexRepository(path: path)
            try await repository.upsert(space)
            try await repository.upsert(
                SpaceRecord(
                    spaceID: space.spaceID,
                    rootPeerID: space.rootPeerID,
                    title: "Renamed",
                    remoteRevision: 8
                ))
            await repository.close()
        }

        let reopened = try SQLiteIndexRepository(path: path)
        let loaded = try #require(try await reopened.space(id: space.spaceID))
        #expect(loaded.title == "Renamed")
        #expect(loaded.remoteRevision == 8)
        #expect(try await reopened.spaces().count == 1)
        await reopened.close()
    }
}
