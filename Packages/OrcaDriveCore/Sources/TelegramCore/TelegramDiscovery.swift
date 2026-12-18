import Domain
import Foundation
// TDLibKit types never leave the runtime actor; see TDLibTelegramTransport.
@preconcurrency import TDLibKit

/// Capabilities needed to discover a legacy space without depending on the
/// concrete TDLib client. `TelegramRuntime` provides the production adapter.
public protocol TelegramDiscovery: Sendable {
    func listChats(limit: Int) async throws -> [TelegramChat]
    func pinnedMessage(in peer: PeerIdentity) async throws -> TelegramMessage?
    func message(peer: PeerIdentity, messageID: RemoteMessageID) async throws -> TelegramMessage?
    func recentMessages(in peer: PeerIdentity, limit: Int) async throws -> [TelegramMessage]
    func downloadDocument(peer: PeerIdentity, messageID: RemoteMessageID, range: ByteRange) async throws -> Data
}

extension TelegramRuntime: RemoteMessageProbing {
    public func exists(peer: PeerIdentity, messageID: RemoteMessageID) async throws -> Bool {
        (try await message(peer: peer, messageID: messageID)) != nil
    }
}

extension TelegramRuntime: TelegramDiscovery {
    public func listChats(limit: Int) async throws -> [TelegramChat] {
        try await chats(limit: limit)
    }

    public func message(peer: PeerIdentity, messageID: RemoteMessageID) async throws -> TelegramMessage? {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }
        do {
            let message = try await client.getMessage(
                chatId: peer.peerID.rawValue,
                messageId: messageID.rawValue
            )
            return Self.mapMessage(message)
        } catch let error as TDLibKit.Error where error.code == 404 {
            return nil
        }
    }

    public func recentMessages(in peer: PeerIdentity, limit: Int) async throws -> [TelegramMessage] {
        try await messages(in: peer, fromMessageID: 0, limit: limit)
    }

    public func downloadDocument(
        peer: PeerIdentity,
        messageID: RemoteMessageID,
        range: ByteRange
    ) async throws -> Data {
        try await downloadRange(DownloadRangeRequest(peer: peer, messageID: messageID, range: range))
    }
}
