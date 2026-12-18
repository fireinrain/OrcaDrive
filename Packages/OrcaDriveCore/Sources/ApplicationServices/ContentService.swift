import Domain
import Foundation

/// Content operations the File Provider extension needs from the core.
///
/// Implemented directly by `FileUseCase` in-process, or over XPC by the
/// extension when it talks to the Telegram agent.
public protocol ContentService: Sendable {
    func fetchRange(itemID: DriveItemID, range: ByteRange) async throws -> Data
    func createFile(
        parentID: DriveItemID?,
        name: String,
        contents: Data,
        contentType: String?
    ) async throws -> DriveItem
    func createFile(
        parentID: DriveItemID?,
        name: String,
        sourceURL: URL,
        contentType: String?
    ) async throws -> DriveItem
    func createEncryptedFile(
        parentID: DriveItemID?,
        name: String,
        sourceURL: URL,
        passphrase: String,
        contentType: String?
    ) async throws -> DriveItem
    func createDirectory(parentID: DriveItemID?, name: String) async throws -> DriveItem
    func replaceContents(id: DriveItemID, contents: Data, contentType: String?) async throws -> DriveItem
    func deleteItem(id: DriveItemID) async throws
    func restoreItem(id: DriveItemID) async throws -> DriveItem
    func renameItem(id: DriveItemID, newName: String) async throws -> DriveItem
    func moveItem(id: DriveItemID, newParentID: DriveItemID?) async throws -> DriveItem
}

extension FileUseCase: ContentService {
    // Explicit witness: the implementation has a defaulted `chunkSize`
    // parameter, which prevents automatic witness matching.
    public func createEncryptedFile(
        parentID: DriveItemID?,
        name: String,
        sourceURL: URL,
        passphrase: String,
        contentType: String?
    ) async throws -> DriveItem {
        try await createEncryptedFile(
            parentID: parentID,
            name: name,
            sourceURL: sourceURL,
            passphrase: passphrase,
            contentType: contentType,
            chunkSize: 1024 * 1024
        )
    }
}
