import Domain
import Foundation
import SharedContracts
import Testing

struct StagingAreaTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("staging-\(ULID.generate().description)")
    }

    @Test func stagesFileWithExactSize() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let source = root.appendingPathComponent("source.bin")
        let payload = Data((0..<5000).map { UInt8($0 % 251) })
        try payload.write(to: source)

        let staging = StagingArea(directory: root.appendingPathComponent("staging"), chunkSize: 1024)
        let staged = try staging.stage(fileAt: source)

        #expect(staged.byteCount == Int64(payload.count))
        #expect(try Data(contentsOf: URL(fileURLWithPath: staged.path)) == payload)

        staging.remove(path: staged.path)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func removeRefusesOutsidePaths() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let outside = root.appendingPathComponent("keep.txt")
        try Data([1]).write(to: outside)

        let staging = StagingArea(directory: root.appendingPathComponent("staging"))
        staging.remove(path: outside.path)
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func pathContainment() {
        let root = URL(fileURLWithPath: "/tmp/shared")
        #expect(SharedContainer.isPath("/tmp/shared/a/b", inside: root))
        #expect(!SharedContainer.isPath("/tmp/shared-evil/a", inside: root))
        #expect(!SharedContainer.isPath("/tmp/other", inside: root))
        // Traversal out of the shared directory is rejected after standardization.
        #expect(!SharedContainer.isPath("/tmp/shared/../etc/passwd", inside: root))
    }

    @Test func stagingCommandRoundTrips() throws {
        let request = AgentRequest(
            command: .createFileFromStaging(
                parentID: nil,
                name: "a.bin",
                contentType: "application/octet-stream",
                stagingPath: "/shared/Staging/x.staged",
                byteCount: 10
            )
        )
        #expect(try AgentCodec.decodeRequest(AgentCodec.encodeRequest(request)) == request)
    }
}
