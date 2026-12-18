import Domain
import FileProvider
import FileProviderAdapter
import Foundation
import SharedContracts
import Testing

struct AgentBackedContentTests {
    @Test func mapsAgentResponsesToContentServiceResults() async throws {
        let listener = NSXPCListener.anonymous()
        let delegate = StubListenerDelegate(
            service: StubAgentService { requestData in
                guard let request = try? AgentCodec.decodeRequest(requestData) else {
                    return Data()
                }
                let result: AgentResult
                switch request.command {
                case .fetchRange:
                    result = .data(Data([9, 8, 7]))
                case .createFile, .createDirectory, .renameItem, .moveItem, .restoreItem,
                    .createFileFromStaging, .createEncryptedFile:
                    result = .item(
                        DriveItem(
                            kind: .file, name: "returned.txt", logicalSize: 3,
                            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 2)
                        )
                    )
                case .deleteItem:
                    result = .ok
                default:
                    result = .failure(AgentFailure(code: 500, message: "unexpected command"))
                }
                let response = AgentResponse(requestID: request.id, result: result)
                return (try? AgentCodec.encodeResponse(response)) ?? Data()
            }
        )
        listener.delegate = delegate
        listener.resume()

        let client = AgentClient(endpoint: listener.endpoint)
        defer {
            client.invalidate()
            listener.invalidate()
        }
        let service = AgentBackedContentService(client: client)

        let range = try ByteRange(offset: 0, length: 3)
        #expect(try await service.fetchRange(itemID: DriveItemID(), range: range) == Data([9, 8, 7]))

        let directory = try await service.createDirectory(parentID: nil, name: "x")
        #expect(directory.name == "returned.txt")

        let renamed = try await service.renameItem(id: directory.id, newName: "y")
        #expect(renamed.name == "returned.txt")

        let moved = try await service.moveItem(id: directory.id, newParentID: nil)
        #expect(moved.name == "returned.txt")

        let created = try await service.createFile(
            parentID: nil, name: "f.bin", contents: Data([1]), contentType: nil
        )
        #expect(created.name == "returned.txt")

        try await service.deleteItem(id: created.id)

        // Staged (URL-based) uploads through an injected staging directory.
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(ULID.generate().description)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let stagedService = AgentBackedContentService(client: client, stagingDirectory: staging)

        let source = FileManager.default.temporaryDirectory.appendingPathComponent(ULID.generate().description)
        try Data([1, 2, 3]).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let stagedPlain = try await stagedService.createFile(
            parentID: nil, name: "p.bin", sourceURL: source, contentType: nil
        )
        #expect(stagedPlain.name == "returned.txt")

        let stagedEncrypted = try await stagedService.createEncryptedFile(
            parentID: nil, name: "e.bin", sourceURL: source, passphrase: "test", contentType: nil
        )
        #expect(stagedEncrypted.name == "returned.txt")

        let restored = try await service.restoreItem(id: stagedEncrypted.id)
        #expect(restored.name == "returned.txt")

        withExtendedLifetime(delegate) {}
    }
}
