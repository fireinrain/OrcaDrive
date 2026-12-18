import Domain
import Foundation

/// Deterministic in-memory transport used by tests and the main-path skeleton.
///
/// It models the durable contract of the real adapter: a sent document returns
/// a remote locator, ranges are served from that locator, pinned messages are
/// tracked, and deleted messages disappear. It does not model Telegram limits,
/// FloodWait or file reference expiry; those belong to the TDLibKit adapter
/// and its integration tests.
public actor InMemoryTelegramTransport: TelegramTransport {
    private struct LocatorKey: Hashable {
        let peer: PeerIdentity
        let messageID: RemoteMessageID
    }

    private struct StoredDocument {
        let data: Data
        let fileName: String
        let mimeType: String?
        let caption: String?
        let uniqueID: String
        let date: Date
    }

    private var documents: [LocatorKey: StoredDocument] = [:]
    private var pinnedMessages: [PeerIdentity: RemoteMessageID] = [:]
    private var nextMessageID: Int64
    private var downloadRequestCount = 0

    public init(firstMessageID: Int64 = 1) {
        self.nextMessageID = firstMessageID
    }

    public func sendDocument(_ request: SendDocumentRequest) async throws -> SentDocument {
        var buffer = Data()
        if request.byteCount > 0 {
            buffer.reserveCapacity(Int(clamping: request.byteCount))
        }
        for try await chunk in request.contents {
            buffer.append(chunk)
        }
        guard Int64(buffer.count) == request.byteCount else {
            throw DriveError.integrityCheckFailed
        }

        let messageID = RemoteMessageID(rawValue: nextMessageID)
        nextMessageID &+= 1
        let uniqueID = "mem-\(messageID.rawValue)"
        documents[LocatorKey(peer: request.peer, messageID: messageID)] = StoredDocument(
            data: buffer,
            fileName: request.fileName,
            mimeType: request.mimeType,
            caption: request.caption,
            uniqueID: uniqueID,
            date: Date()
        )

        return SentDocument(
            peer: request.peer,
            messageID: messageID,
            byteCount: request.byteCount,
            fileUniqueID: uniqueID
        )
    }

    public func downloadRange(_ request: DownloadRangeRequest) async throws -> Data {
        downloadRequestCount += 1
        let key = LocatorKey(peer: request.peer, messageID: request.messageID)
        guard let document = documents[key] else {
            throw DriveError.remoteObjectNotFound
        }
        try request.range.validate(fileSize: Int64(document.data.count))
        return document.data.subdata(in: Int(request.range.offset)..<Int(request.range.endOffset))
    }

    public func deleteMessage(peer: PeerIdentity, messageID: RemoteMessageID) async throws {
        let key = LocatorKey(peer: peer, messageID: messageID)
        guard documents.removeValue(forKey: key) != nil else {
            throw DriveError.remoteObjectNotFound
        }
        if pinnedMessages[peer] == messageID {
            pinnedMessages[peer] = nil
        }
    }

    public func pinMessage(peer: PeerIdentity, messageID: RemoteMessageID, silently: Bool) async throws {
        guard documents[LocatorKey(peer: peer, messageID: messageID)] != nil else {
            throw DriveError.remoteObjectNotFound
        }
        pinnedMessages[peer] = messageID
    }

    // MARK: - Message queries (test double for TelegramDiscovery)

    public func message(peer: PeerIdentity, messageID: RemoteMessageID) -> TelegramMessage? {
        guard let stored = documents[LocatorKey(peer: peer, messageID: messageID)] else {
            return nil
        }
        return Self.project(peer: peer, messageID: messageID, stored: stored)
    }

    public func recentMessages(in peer: PeerIdentity, limit: Int) -> [TelegramMessage] {
        documents
            .compactMap { key, stored -> TelegramMessage? in
                guard key.peer == peer else {
                    return nil
                }
                return Self.project(peer: peer, messageID: key.messageID, stored: stored)
            }
            .sorted { $0.messageID.rawValue > $1.messageID.rawValue }
            .prefix(max(0, limit))
            .map { $0 }
    }

    public func pinnedMessage(in peer: PeerIdentity) -> TelegramMessage? {
        guard let messageID = pinnedMessages[peer] else {
            return nil
        }
        return message(peer: peer, messageID: messageID)
    }

    public func pinnedMessageID(in peer: PeerIdentity) -> RemoteMessageID? {
        pinnedMessages[peer]
    }

    // MARK: - Test observation

    public func storedByteCount(peer: PeerIdentity, messageID: RemoteMessageID) -> Int? {
        documents[LocatorKey(peer: peer, messageID: messageID)]?.data.count
    }

    public func storedDocumentCount() -> Int {
        documents.count
    }

    public func downloadRequests() -> Int {
        downloadRequestCount
    }

    private static func project(peer: PeerIdentity, messageID: RemoteMessageID, stored: StoredDocument)
        -> TelegramMessage
    {
        TelegramMessage(
            peer: peer,
            messageID: messageID,
            date: stored.date,
            text: stored.caption,
            document: TelegramDocument(
                fileID: Int(truncatingIfNeeded: messageID.rawValue),
                uniqueID: stored.uniqueID,
                fileName: stored.fileName,
                mimeType: stored.mimeType ?? "application/octet-stream",
                size: Int64(stored.data.count)
            )
        )
    }
}
