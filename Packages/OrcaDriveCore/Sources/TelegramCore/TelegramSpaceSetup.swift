import Domain
import Foundation
// TDLibKit types never leave the runtime actor; see TDLibTelegramTransport.
@preconcurrency import TDLibKit

extension TelegramRuntime {
    /// Creates the private broadcast channel that backs one storage space.
    ///
    /// `about` is written into the channel description; the legacy marker
    /// keeps Tele2Drive compatible.
    public func createStorageChannel(title: String, about: String) async throws -> TelegramChat {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }
        do {
            let chat = try await client.createNewSupergroupChat(
                description: about,
                forImport: false,
                isChannel: true,
                isForum: false,
                location: nil,
                messageAutoDeleteTime: 0,
                title: title
            )
            return TelegramChat(
                peer: PeerIdentity(peerID: RemotePeerID(rawValue: chat.id)),
                title: chat.title,
                isChannel: true
            )
        } catch let error as TDLibKit.Error {
            throw Self.mapTDLibError(error)
        }
    }

    /// Deletes a chat/channel (used to roll back a channel we just created).
    public func deleteChat(peer: PeerIdentity) async throws {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }
        do {
            _ = try await client.deleteChat(chatId: peer.peerID.rawValue)
        } catch let error as TDLibKit.Error {
            throw Self.mapTDLibError(error)
        }
    }
}
