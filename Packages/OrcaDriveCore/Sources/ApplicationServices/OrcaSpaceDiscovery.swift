import Domain
import Foundation
import TelegramCore

/// Scans one channel for OrcaDrive index records.
struct OrcaIndexScanner: Sendable {
    private let discovery: any TelegramDiscovery
    private let peer: PeerIdentity

    init(discovery: any TelegramDiscovery, peer: PeerIdentity) {
        self.discovery = discovery
        self.peer = peer
    }

    struct Found: Sendable {
        let record: IndexRecord
        let messageID: RemoteMessageID
    }

    /// Newest record by (revision, device ULID), or nil when the channel has
    /// no index. A malformed index document throws instead of being skipped.
    func latestRecord() async throws -> Found? {
        let messages = try await discovery.recentMessages(
            in: peer, limit: OrcaIndexStore.scanLimit
        )
        var found: [Found] = []

        for message in messages {
            guard let document = message.document,
                document.fileName.hasPrefix(OrcaIndexStore.fileNamePrefix)
            else {
                continue
            }
            let data = try await discovery.downloadDocument(
                peer: peer,
                messageID: message.messageID,
                range: try ByteRange(offset: 0, length: document.size)
            )
            do {
                let record = try JSONDecoder().decode(IndexRecord.self, from: data)
                found.append(Found(record: record, messageID: message.messageID))
            } catch {
                throw DriveError.corruptIndex
            }
        }

        return found.max {
            ($0.record.revision, $0.record.deviceID.rawValue)
                < ($1.record.revision, $1.record.deviceID.rawValue)
        }
    }
}

/// One discovered OrcaDrive space.
public struct OrcaSpaceCandidate: Hashable, Sendable {
    public let peer: PeerIdentity
    public let title: String
    public let revision: Int64
    public let snapshot: IndexSnapshot
    public let indexMessageID: RemoteMessageID

    public init(
        peer: PeerIdentity,
        title: String,
        revision: Int64,
        snapshot: IndexSnapshot,
        indexMessageID: RemoteMessageID
    ) {
        self.peer = peer
        self.title = title
        self.revision = revision
        self.snapshot = snapshot
        self.indexMessageID = indexMessageID
    }
}

/// Finds channels that contain an OrcaDrive index.
///
/// The channel title is never used as identity: only the index content counts.
public struct OrcaSpaceDiscovery: Sendable {
    private let discovery: any TelegramDiscovery

    public init(discovery: any TelegramDiscovery) {
        self.discovery = discovery
    }

    public func discover(limit: Int = 100) async throws -> [OrcaSpaceCandidate] {
        let chats = try await discovery.listChats(limit: limit)
        var candidates: [OrcaSpaceCandidate] = []

        for chat in chats where chat.isChannel {
            let scanner = OrcaIndexScanner(discovery: discovery, peer: chat.peer)
            guard let found = try await scanner.latestRecord(),
                let snapshot = try found.record.payload.snapshotValue()
            else {
                continue
            }
            candidates.append(
                OrcaSpaceCandidate(
                    peer: chat.peer,
                    title: chat.title,
                    revision: found.record.revision,
                    snapshot: snapshot,
                    indexMessageID: found.messageID
                )
            )
        }
        return candidates
    }
}
