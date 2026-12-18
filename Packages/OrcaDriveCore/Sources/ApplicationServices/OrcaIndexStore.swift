import Domain
import Foundation
import IndexStore
import TelegramCore

/// Remote index storage for the OrcaDrive protocol (ADR-007).
///
/// Index records are uploaded as document messages named
/// `orca-index.<revision>.<device>.json` and the newest one is pinned.
/// Publication is compare-and-publish with a read-back verification.
public struct OrcaIndexStore: RemoteIndexStore {
    /// Prefix of index document messages.
    public static let fileNamePrefix = "orca-index."
    /// Marker written into the storage channel description.
    public static let channelMarker = "#orcadrive_v1"
    /// How many recent messages are scanned for index records.
    public static let scanLimit = 100

    private let peer: PeerIdentity
    private let discovery: any TelegramDiscovery
    private let transport: any TelegramTransport
    private let deviceID: DriveDeviceID

    public init(
        peer: PeerIdentity,
        discovery: any TelegramDiscovery,
        transport: any TelegramTransport,
        deviceID: DriveDeviceID
    ) {
        self.peer = peer
        self.discovery = discovery
        self.transport = transport
        self.deviceID = deviceID
    }

    public static func fileName(revision: Int64, deviceID: DriveDeviceID) -> String {
        String(format: "%@%012lld.%@.json", fileNamePrefix, revision, deviceID.rawValue.description)
    }

    public func fetchCurrentIndex() async throws -> RemoteIndexSnapshot {
        guard let record = try await latestRecord() else {
            throw DriveError.itemNotFound
        }
        guard let snapshot = try record.payload.snapshotValue() else {
            throw DriveError.operationNotSupported
        }
        return RemoteIndexSnapshot(
            revision: Revision(rawValue: record.revision),
            payload: try JSONEncoder().encode(snapshot)
        )
    }

    /// Latest record plus its snapshot, or nil when the space has no index.
    public func loadState() async throws -> (record: IndexRecord, snapshot: IndexSnapshot)? {
        guard let record = try await latestRecord(), let snapshot = try record.payload.snapshotValue() else {
            return nil
        }
        return (record, snapshot)
    }

    public func publish(_ candidate: RemoteIndexSnapshot, expected: Revision) async throws -> Revision {
        let current = try? await latestRecord()
        guard (current?.revision ?? 0) == expected.rawValue else {
            throw DriveError.versionConflict
        }

        let snapshot = try JSONDecoder().decode(IndexSnapshot.self, from: candidate.payload)
        let revision = expected.rawValue + 1
        let record = IndexRecord(
            deviceID: deviceID,
            deviceSequence: (current?.deviceSequence ?? 0) + 1,
            baseRevision: expected.rawValue,
            revision: revision,
            previousHash: try current?.contentHash(),
            payload: try .snapshot(
                IndexSnapshot(revision: revision, items: snapshot.items, tombstones: snapshot.tombstones)
            )
        )
        try record.validate(previous: current)

        let data = try JSONEncoder().encode(record)
        let contents = AsyncThrowingStream<Data, Error> { continuation in
            continuation.yield(data)
            continuation.finish()
        }
        let sent = try await transport.sendDocument(
            SendDocumentRequest(
                peer: peer,
                fileName: Self.fileName(revision: revision, deviceID: deviceID),
                mimeType: "application/json",
                byteCount: Int64(data.count),
                caption: "\(Self.channelMarker)_index_rev_\(revision)",
                contents: contents
            )
        )
        try await Self.retryPin {
            try await transport.pinMessage(peer: peer, messageID: sent.messageID, silently: true)
        }

        let verified = try await latestRecord()
        guard verified?.revision == revision else {
            throw DriveError.operationNeedsReconciliation
        }
        return Revision(rawValue: revision)
    }

    /// Pinning is idempotent and can be slow right after an upload
    /// (the chat's request chain is still busy), so transient errors retry.
    static func retryPin(
        attempts: Int = 3,
        _ operation: () async throws -> Void
    ) async throws {
        var attempt = 1
        while true {
            do {
                try await operation()
                return
            } catch let error as DriveError where attempt < attempts && Self.isTransient(error) {
                let delay = [0.5, 1.5][min(attempt - 1, 1)]
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                attempt += 1
            }
        }
    }

    static func isTransient(_ error: DriveError) -> Bool {
        switch error {
        case .networkUnavailable, .rateLimited, .agentUnavailable, .providerUnavailable, .unknown, .tdlib:
            return true
        default:
            return false
        }
    }

    // MARK: - Internals

    private func latestRecord() async throws -> IndexRecord? {
        try await OrcaIndexScanner(discovery: discovery, peer: peer).latestRecord()?.record
    }

}
