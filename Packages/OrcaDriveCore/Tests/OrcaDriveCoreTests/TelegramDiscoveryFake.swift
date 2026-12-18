import Domain
import Foundation

@testable import TelegramCore

/// Scriptable in-memory `TelegramDiscovery` for tests.
actor FakeTelegramDiscovery: TelegramDiscovery {
    private var chatsList: [TelegramChat] = []
    private var pinned: [PeerIdentity: TelegramMessage] = [:]
    private var messagesByID: [RemoteMessageID: TelegramMessage] = [:]
    private var documents: [RemoteMessageID: Data] = [:]
    private(set) var requestedRanges: [(PeerIdentity, RemoteMessageID, ByteRange)] = []

    func setChats(_ chats: [TelegramChat]) {
        chatsList = chats
    }

    func setPinned(_ message: TelegramMessage?, for peer: PeerIdentity) {
        pinned[peer] = message
    }

    func setMessage(_ message: TelegramMessage) {
        messagesByID[message.messageID] = message
    }

    func setDocument(_ data: Data, for messageID: RemoteMessageID) {
        documents[messageID] = data
    }

    func listChats(limit: Int) async throws -> [TelegramChat] {
        chatsList
    }

    func pinnedMessage(in peer: PeerIdentity) async throws -> TelegramMessage? {
        pinned[peer]
    }

    func message(peer: PeerIdentity, messageID: RemoteMessageID) async throws -> TelegramMessage? {
        messagesByID[messageID]
    }

    func recentMessages(in peer: PeerIdentity, limit: Int) async throws -> [TelegramMessage] {
        messagesByID.values
            .filter { $0.peer == peer }
            .sorted { $0.messageID.rawValue > $1.messageID.rawValue }
            .prefix(max(0, limit))
            .map { $0 }
    }

    func downloadDocument(peer: PeerIdentity, messageID: RemoteMessageID, range: ByteRange) async throws -> Data {
        requestedRanges.append((peer, messageID, range))
        guard let data = documents[messageID] else {
            throw DriveError.remoteObjectNotFound
        }
        try range.validate(fileSize: Int64(data.count))
        return data.subdata(in: Int(range.offset)..<Int(range.endOffset))
    }
}

extension TelegramMessage {
    /// Convenience for tests: a document message with a given file size.
    static func document(
        peer: PeerIdentity,
        messageID: Int64,
        size: Int64,
        fileName: String = "part.bin",
        uniqueID: String? = nil
    ) -> TelegramMessage {
        TelegramMessage(
            peer: peer,
            messageID: RemoteMessageID(rawValue: messageID),
            date: Date(timeIntervalSince1970: 1_700_000_000),
            text: nil,
            document: TelegramDocument(
                fileID: Int(messageID),
                uniqueID: uniqueID ?? "unique-\(messageID)",
                fileName: fileName,
                mimeType: "application/octet-stream",
                size: size
            )
        )
    }
}

/// Adapts the in-memory transport into the discovery protocol, so index
/// publication tests exercise one shared remote state.
struct TransportBackedDiscovery: TelegramDiscovery {
    let transport: InMemoryTelegramTransport
    var chats: [TelegramChat] = []

    func listChats(limit: Int) async throws -> [TelegramChat] {
        chats
    }

    func pinnedMessage(in peer: PeerIdentity) async throws -> TelegramMessage? {
        await transport.pinnedMessage(in: peer)
    }

    func message(peer: PeerIdentity, messageID: RemoteMessageID) async throws -> TelegramMessage? {
        await transport.message(peer: peer, messageID: messageID)
    }

    func recentMessages(in peer: PeerIdentity, limit: Int) async throws -> [TelegramMessage] {
        await transport.recentMessages(in: peer, limit: limit)
    }

    func downloadDocument(peer: PeerIdentity, messageID: RemoteMessageID, range: ByteRange) async throws -> Data {
        try await transport.downloadRange(DownloadRangeRequest(peer: peer, messageID: messageID, range: range))
    }
}
