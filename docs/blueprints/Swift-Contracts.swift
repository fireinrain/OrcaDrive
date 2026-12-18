// OrcaDrive — illustrative Swift contract blueprint
// Status: DESIGN SCAFFOLD. Not a complete app and not guaranteed to compile unchanged.
// Adapt signatures to the exact Xcode SDK / TDLibKit release selected by the project.

import Foundation

// MARK: - Domain identifiers

struct DriveItemID: Hashable, Codable, Sendable {
    let rawValue: String
}

struct DriveAccountID: Hashable, Codable, Sendable {
    let rawValue: String
}

struct RemotePeerID: Hashable, Codable, Sendable {
    let rawValue: Int64
}

struct RemoteMessageID: Hashable, Codable, Sendable {
    let rawValue: Int64
}

struct Revision: Hashable, Codable, Sendable, Comparable {
    let rawValue: Int64

    static func < (lhs: Revision, rhs: Revision) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum DriveItemKind: String, Codable, Sendable {
    case file
    case directory
}

struct RemotePartLocator: Codable, Hashable, Sendable {
    let peerID: RemotePeerID
    let messageID: RemoteMessageID
    let remoteFileID: Int64?
    let byteCount: Int64
    let ordinal: Int
}

struct RemoteLocator: Codable, Hashable, Sendable {
    let peerID: RemotePeerID
    let indexMessageID: RemoteMessageID?
    let parts: [RemotePartLocator]
}

struct DriveItem: Codable, Hashable, Sendable, Identifiable {
    let id: DriveItemID
    var parentID: DriveItemID?
    var name: String
    var kind: DriveItemKind
    var byteCount: Int64
    var contentRevision: Revision
    var metadataRevision: Revision
    var modifiedAt: Date
    var mimeType: String?
    var checksumSHA256: String?
    var remoteLocator: RemoteLocator?
    var isEncrypted: Bool

    // Compatibility codec must preserve unrecognized fields during read-modify-write.
    var unknownLegacyFields: [String: Data]
}

struct ByteRange: Hashable, Codable, Sendable {
    let lowerBound: Int64
    let upperBoundExclusive: Int64

    var count: Int64 { max(0, upperBoundExclusive - lowerBound) }

    func validate(fileSize: Int64) throws {
        guard lowerBound >= 0,
            upperBoundExclusive >= lowerBound,
            upperBoundExclusive <= fileSize
        else {
            throw DriveError.invalidRange
        }
    }
}

struct TransferProgress: Sendable, Equatable {
    let operationID: UUID
    let completedBytes: Int64
    let totalBytes: Int64?
    let phase: TransferPhase
}

enum TransferPhase: String, Sendable {
    case preparing
    case encrypting
    case uploading
    case downloading
    case verifying
    case committing
    case completed
}

enum OperationKind: String, Codable, Sendable {
    case upload, download, createDirectory, rename, move, delete
}

enum OperationState: String, Codable, Sendable {
    case queued, running, waitingForNetwork, retryScheduled
    case remoteCommitted, locallyCommitted, needsReconciliation
    case failed, cancelled
}

struct OperationRecord: Codable, Sendable, Identifiable {
    let id: UUID
    let idempotencyKey: String
    let kind: OperationKind
    var state: OperationState
    let itemID: DriveItemID?
    let createdAt: Date
    var retryCount: Int
    var lastErrorCode: String?
}

enum DriveError: Error, Sendable {
    case invalidRange
    case itemNotFound
    case remoteObjectNotFound
    case authenticationRequired
    case permissionDenied
    case rateLimited(retryAfter: Duration?)
    case networkUnavailable
    case insufficientDiskSpace
    case versionConflict
    case integrityCheckFailed
    case unsupportedLegacyFormat
    case operationNeedsReconciliation
    case cancelled
}

// MARK: - Repository contracts

protocol DriveItemRepository: Sendable {
    func item(id: DriveItemID) async throws -> DriveItem?
    func children(of parentID: DriveItemID?, limit: Int, after cursor: String?) async throws -> ItemPage
    func upsert(_ item: DriveItem) async throws
    func remove(id: DriveItemID) async throws
}

struct ItemPage: Sendable {
    let items: [DriveItem]
    let nextCursor: String?
}

protocol OperationJournal: Sendable {
    func enqueue(_ operation: OperationRecord) async throws
    func transition(id: UUID, from expected: OperationState, to next: OperationState) async throws
    func recoverableOperations() async throws -> [OperationRecord]
}

// MARK: - Telegram boundary

struct TelegramChannel: Sendable, Identifiable {
    let id: RemotePeerID
    let title: String
    let isMegagroup: Bool
    let isChannel: Bool
}

struct TelegramFilePart: Sendable {
    let locator: RemotePartLocator
    let contentRange: ByteRange
}

struct GeneratedUploadRequest: Sendable {
    let operationID: UUID
    let source: UploadByteSource
    let fileName: String
    let totalByteCount: Int64
    let mimeType: String?
}

enum UploadByteSource: Sendable {
    case localFile(URL)
    // A future adapter can provide a bounded async byte stream. Do not buffer the whole file.
}

protocol TelegramTransport: Sendable {
    func authorizationState() async throws -> String
    func listCandidateChannels() async throws -> [TelegramChannel]
    func sendGeneratedFile(_ request: GeneratedUploadRequest) async throws -> RemotePartLocator
    func download(
        part: RemotePartLocator,
        range: ByteRange,
        to destination: URL
    ) async throws
    func deleteMessage(peerID: RemotePeerID, messageID: RemoteMessageID) async throws
}

// MARK: - Transfer / crypto / cache boundaries

protocol CryptoProvider: Sendable {
    func encryptLegacyCompatibleIfRequired(
        source: URL,
        fileID: DriveItemID
    ) async throws -> URL

    func decrypt(
        source: URL,
        destination: URL,
        fileID: DriveItemID,
        plaintextRange: ByteRange?
    ) async throws
}

protocol BlockCache: Sendable {
    func cachedBlock(key: String) async throws -> URL?
    func storeBlock(key: String, from source: URL, byteCount: Int64) async throws
    func evictIfNeeded() async throws
}

protocol TransferScheduling: Sendable {
    func upload(_ request: GeneratedUploadRequest) -> AsyncThrowingStream<TransferProgress, Error>
    func download(item: DriveItem, range: ByteRange?) -> AsyncThrowingStream<TransferProgress, Error>
    func cancel(operationID: UUID) async
}

// MARK: - File Provider application boundary

struct ProviderChangePage: Sendable {
    let items: [DriveItem]
    let nextAnchor: Data
    let hasMore: Bool
}

protocol FileProviderUseCases: Sendable {
    func enumerateChildren(parentID: DriveItemID?, pageToken: Data?) async throws -> ProviderChangePage
    func fetchContent(itemID: DriveItemID, version: Revision, requestedRange: ByteRange?) async throws -> URL
    func createFile(parentID: DriveItemID, name: String, stagedContent: URL) async throws -> DriveItem
    func deleteItem(id: DriveItemID, expectedVersion: Revision) async throws
    func renameItem(id: DriveItemID, newName: String, expectedVersion: Revision) async throws -> DriveItem
}

// MARK: - Implementation notes
// 1. Keep TDLib-generated types behind TelegramTransport; never persist them as domain schema.
// 2. The File Provider target must implement the exact protocols and signatures in the chosen SDK.
// 3. Cross-process RPC DTOs need stable Codable versioning; do not pass file handles or mutable
//    non-Sendable TDLib objects across XPC.
// 4. Real upload should use TDLib generated-file requests if the pinned TDLibKit exposes them.
// 5. This scaffold deliberately avoids inventing exact NSFileProvider API signatures.
