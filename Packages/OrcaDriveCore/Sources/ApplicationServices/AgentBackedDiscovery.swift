import Domain
import Foundation
import SharedContracts
import TelegramCore

/// `RemoteMessageProbing` over the XPC agent.
public struct AgentBackedProbe: RemoteMessageProbing {
    private let client: any AgentRequesting

    public init(client: any AgentRequesting) {
        self.client = client
    }

    public func exists(peer: PeerIdentity, messageID: RemoteMessageID) async throws -> Bool {
        let response = try await client.perform(
            AgentRequest(command: .message(peerID: peer.peerID.rawValue, messageID: messageID.rawValue))
        )
        switch response.result {
        case .message(let message):
            return message != nil
        case .failure(let failure):
            throw failure.driveError
        default:
            throw AgentClientError.malformedResponse
        }
    }
}

/// `TelegramDiscovery` over the XPC agent.
///
/// The app/extension never open TDLib directly; the agent is the single owner.
public struct AgentBackedDiscovery: TelegramDiscovery {
    private let client: any AgentRequesting

    public init(client: any AgentRequesting) {
        self.client = client
    }

    public func listChats(limit: Int) async throws -> [TelegramChat] {
        let response = try await client.perform(AgentRequest(command: .listChats(limit: limit)))
        guard case .chats(let chats) = response.result else {
            throw Self.error(from: response.result)
        }
        return chats.map {
            TelegramChat(
                peer: PeerIdentity(peerID: RemotePeerID(rawValue: $0.peerID)),
                title: $0.title,
                isChannel: $0.isChannel
            )
        }
    }

    public func pinnedMessage(in peer: PeerIdentity) async throws -> TelegramMessage? {
        let response = try await client.perform(
            AgentRequest(command: .pinnedMessage(peerID: peer.peerID.rawValue))
        )
        switch response.result {
        case .pinnedMessage(let message), .message(let message):
            return message.map(Self.project)
        default:
            throw Self.error(from: response.result)
        }
    }

    public func message(peer: PeerIdentity, messageID: RemoteMessageID) async throws -> TelegramMessage? {
        let response = try await client.perform(
            AgentRequest(command: .message(peerID: peer.peerID.rawValue, messageID: messageID.rawValue))
        )
        switch response.result {
        case .message(let message):
            return message.map(Self.project)
        default:
            throw Self.error(from: response.result)
        }
    }

    public func recentMessages(in peer: PeerIdentity, limit: Int) async throws -> [TelegramMessage] {
        let response = try await client.perform(
            AgentRequest(command: .recentMessages(peerID: peer.peerID.rawValue, limit: limit))
        )
        guard case .messages(let messages) = response.result else {
            throw Self.error(from: response.result)
        }
        return messages.map(Self.project)
    }

    public func downloadDocument(
        peer: PeerIdentity,
        messageID: RemoteMessageID,
        range: ByteRange
    ) async throws -> Data {
        let response = try await client.perform(
            AgentRequest(
                command: .downloadDocument(
                    peerID: peer.peerID.rawValue,
                    messageID: messageID.rawValue,
                    offset: range.offset,
                    length: range.length
                )
            )
        )
        guard case .data(let data) = response.result else {
            throw Self.error(from: response.result)
        }
        return data
    }

    // MARK: - Mapping

    private static func project(_ message: AgentMessage) -> TelegramMessage {
        TelegramMessage(
            peer: PeerIdentity(peerID: RemotePeerID(rawValue: message.peerID)),
            messageID: RemoteMessageID(rawValue: message.messageID),
            date: message.date ?? Date(timeIntervalSince1970: 0),
            text: message.text,
            document: message.fileName.flatMap { fileName in
                guard let size = message.fileSize else {
                    return nil
                }
                return TelegramDocument(
                    // TDLib local file IDs are transient; the agent resolves by message locator.
                    fileID: 0,
                    uniqueID: nil,
                    fileName: fileName,
                    mimeType: message.mimeType ?? "application/octet-stream",
                    size: size
                )
            }
        )
    }

    private static func error(from result: AgentResult) -> Error {
        if case .failure(let failure) = result {
            return failure.driveError
        }
        return AgentClientError.malformedResponse
    }
}
