import ApplicationServices
import Domain
import Foundation
import IndexStore
import Testing

struct DiagnosticsExporterTests {
    private func temporaryPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("orcadrive-diag-\(ULID.generate().description).sqlite")
            .path
    }

    @Test func reportContainsOnlySanitizedAggregates() async throws {
        let path = temporaryPath()
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }

        let repository = try SQLiteIndexRepository(path: path)
        try await repository.upsert(
            SpaceRecord(
                spaceID: DriveItemID(),
                rootPeerID: RemotePeerID(rawValue: -100123),
                title: "Secret Space Name",
                remoteRevision: 9
            )
        )
        try await repository.upsert(
            SpaceRecord(
                spaceID: DriveItemID(),
                rootPeerID: RemotePeerID(rawValue: -100456),
                title: "Another",
                remoteRevision: 3
            )
        )
        try await repository.enqueue(
            OperationRecord(idempotencyKey: "diag-\(ULID.generate().description)", kind: .upload, createdAt: Date())
        )

        let exporter = DiagnosticsExporter()
        let report = try await exporter.makeReport(repository: repository, appVersion: "0.1.0")

        #expect(report.schemaVersion == SQLiteIndexRepository.schemaVersion)
        #expect(report.spaceCount == 2)
        #expect(report.spaceRevisions == [3, 9])
        #expect(report.operationCounts == ["queued": 1])
        #expect(!report.architecture.isEmpty)

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("diag-\(ULID.generate().description).json")
        defer { try? FileManager.default.removeItem(at: output) }
        try exporter.write(report, to: output)

        let text = try String(contentsOf: output, encoding: .utf8)
        // No space titles, peer IDs, paths or file names.
        #expect(!text.contains("Secret Space Name"))
        #expect(!text.contains("-100123"))
        #expect(!text.contains(path))
        #expect(text.contains("\"spaceCount\""))

        await repository.close()
    }
}
