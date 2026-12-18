import ApplicationServices
import Domain
import Foundation
import SharedContracts

/// `ContentService` that reaches the Telegram agent over XPC.
///
/// The agent owns the space mapping (root peer, TDLib database, index
/// publication), so no peer or space identifier crosses this boundary.
public struct AgentBackedContentService: ContentService {
    private let client: any AgentRequesting
    private let stagingDirectory: URL?

    /// `stagingDirectory` is a test seam; production uses the App Group.
    public init(client: any AgentRequesting, stagingDirectory: URL? = nil) {
        self.client = client
        self.stagingDirectory = stagingDirectory
    }

    private func resolvedStagingDirectory() throws -> URL {
        if let stagingDirectory {
            return stagingDirectory
        }
        guard let identifier = SharedContainer.identifier(),
            let directory = SharedContainer.stagingDirectory(identifier: identifier)
        else {
            throw DriveError.agentUnavailable
        }
        return directory
    }

    /// Uploads/downloads of large files can run for a long time.
    private static let contentTimeout: TimeInterval = 3600

    public func fetchRange(itemID: DriveItemID, range: ByteRange) async throws -> Data {
        let response = try await client.perform(
            AgentRequest(command: .fetchRange(itemID: itemID, range: range)),
            timeout: Self.contentTimeout
        )
        switch response.result {
        case .data(let data):
            return data
        case .failure(let failure):
            throw failure.driveError
        default:
            throw AgentClientError.malformedResponse
        }
    }

    public func createFile(
        parentID: DriveItemID?,
        name: String,
        contents: Data,
        contentType: String?
    ) async throws -> DriveItem {
        try await performItem(
            .createFile(parentID: parentID, name: name, contents: contents, contentType: contentType),
            timeout: Self.contentTimeout
        )
    }

    public func createFile(
        parentID: DriveItemID?,
        name: String,
        sourceURL: URL,
        contentType: String?
    ) async throws -> DriveItem {
        // Large content stays out of XPC: stage it in the App Group container
        // and send only the path (validated by the agent).
        let staging = StagingArea(directory: try resolvedStagingDirectory())
        let staged = try staging.stage(fileAt: sourceURL)
        do {
            return try await performItem(
                .createFileFromStaging(
                    parentID: parentID,
                    name: name,
                    contentType: contentType,
                    stagingPath: staged.path,
                    byteCount: staged.byteCount
                ),
                timeout: Self.contentTimeout
            )
        } catch {
            staging.remove(path: staged.path)
            throw error
        }
    }

    public func createEncryptedFile(
        parentID: DriveItemID?,
        name: String,
        sourceURL: URL,
        passphrase: String,
        contentType: String?
    ) async throws -> DriveItem {
        let staging = StagingArea(directory: try resolvedStagingDirectory())
        let staged = try staging.stage(fileAt: sourceURL)
        do {
            return try await performItem(
                .createEncryptedFile(
                    parentID: parentID,
                    name: name,
                    contentType: contentType,
                    stagingPath: staged.path,
                    passphrase: passphrase
                ),
                timeout: Self.contentTimeout
            )
        } catch {
            staging.remove(path: staged.path)
            throw error
        }
    }

    public func createDirectory(parentID: DriveItemID?, name: String) async throws -> DriveItem {
        try await performItem(.createDirectory(parentID: parentID, name: name))
    }

    public func replaceContents(id: DriveItemID, contents: Data, contentType: String?) async throws -> DriveItem {
        throw DriveError.operationNotSupported
    }

    public func deleteItem(id: DriveItemID) async throws {
        let response = try await client.perform(AgentRequest(command: .deleteItem(itemID: id)))
        switch response.result {
        case .ok:
            return
        case .failure(let failure):
            throw failure.driveError
        default:
            throw AgentClientError.malformedResponse
        }
    }

    public func restoreItem(id: DriveItemID) async throws -> DriveItem {
        try await performItem(.restoreItem(itemID: id))
    }

    public func renameItem(id: DriveItemID, newName: String) async throws -> DriveItem {
        try await performItem(.renameItem(itemID: id, newName: newName))
    }

    public func moveItem(id: DriveItemID, newParentID: DriveItemID?) async throws -> DriveItem {
        try await performItem(.moveItem(itemID: id, newParentID: newParentID))
    }

    // MARK: - Internals

    private func performItem(_ command: AgentCommand, timeout: TimeInterval? = nil) async throws -> DriveItem {
        let response = try await client.perform(
            AgentRequest(command: command), timeout: timeout ?? AgentClient.defaultTimeout
        )
        switch response.result {
        case .item(let item):
            return item
        case .failure(let failure):
            throw failure.driveError
        default:
            throw AgentClientError.malformedResponse
        }
    }
}
