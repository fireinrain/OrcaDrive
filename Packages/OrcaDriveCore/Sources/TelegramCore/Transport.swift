import Domain
import Foundation

/// Boundary between business code and Telegram.
///
/// The production adapter is a TDLibKit-backed `TelegramRuntime` (single
/// `TDLibClientManager`, single receive thread). This protocol deliberately
/// exposes only domain value types so no TDLib generated type leaks upward
/// (AGENTS.md §4.1, docs/04 §3).
public protocol TelegramTransport: Sendable {
    func sendDocument(_ request: SendDocumentRequest) async throws -> SentDocument
    func downloadRange(_ request: DownloadRangeRequest) async throws -> Data
    func deleteMessage(peer: PeerIdentity, messageID: RemoteMessageID) async throws
    func pinMessage(peer: PeerIdentity, messageID: RemoteMessageID, silently: Bool) async throws
}

public struct SendDocumentRequest: Sendable {
    public let peer: PeerIdentity
    public let fileName: String
    public let mimeType: String?
    public let byteCount: Int64
    /// Optional caption; index messages put the space marker here so they can
    /// be found with Telegram search.
    public let caption: String?
    /// Bounded stream of document bytes; production uploads must not buffer
    /// the whole file (docs/08 §4).
    public let contents: AsyncThrowingStream<Data, Error>

    public init(
        peer: PeerIdentity,
        fileName: String,
        mimeType: String?,
        byteCount: Int64,
        caption: String? = nil,
        contents: AsyncThrowingStream<Data, Error>
    ) {
        self.peer = peer
        self.fileName = fileName
        self.mimeType = mimeType
        self.byteCount = byteCount
        self.caption = caption
        self.contents = contents
    }
}

public struct SentDocument: Hashable, Sendable {
    public let peer: PeerIdentity
    public let messageID: RemoteMessageID
    public let byteCount: Int64
    public let fileUniqueID: String?

    public init(peer: PeerIdentity, messageID: RemoteMessageID, byteCount: Int64, fileUniqueID: String?) {
        self.peer = peer
        self.messageID = messageID
        self.byteCount = byteCount
        self.fileUniqueID = fileUniqueID
    }
}

public struct DownloadRangeRequest: Hashable, Sendable {
    public let peer: PeerIdentity
    public let messageID: RemoteMessageID
    public let range: ByteRange

    public init(peer: PeerIdentity, messageID: RemoteMessageID, range: ByteRange) {
        self.peer = peer
        self.messageID = messageID
        self.range = range
    }
}
