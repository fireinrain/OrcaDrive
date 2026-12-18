import Domain
import Foundation
import TelegramCore

/// Uploads an in-memory payload as one or more Telegram document parts.
///
/// Skeleton limitation: source data is a `Data` buffer. Production uploads
/// must stream from a `FileHandle`/generated-file source with bounded buffering
/// (docs/08 §4); this type exists to exercise the durable part contract.
public struct PartUploader: Sendable {
    private let transport: any TelegramTransport

    public init(transport: any TelegramTransport) {
        self.transport = transport
    }

    public func upload(
        _ data: Data,
        peer: PeerIdentity,
        fileName: String,
        mimeType: String? = nil,
        planner: PartPlanner,
        onPartUploaded: (@Sendable (RemotePart) async throws -> Void)? = nil
    ) async throws -> [RemotePart] {
        let ranges = try planner.plan(logicalSize: Int64(data.count))
        var parts: [RemotePart] = []
        parts.reserveCapacity(ranges.count)

        for (index, range) in ranges.enumerated() {
            let slice = try DataSlicing.slice(data, range: range)
            let contents = AsyncThrowingStream<Data, Error> { continuation in
                continuation.yield(slice)
                continuation.finish()
            }

            let sent = try await transport.sendDocument(
                SendDocumentRequest(
                    peer: peer,
                    fileName: fileName,
                    mimeType: mimeType,
                    byteCount: range.length,
                    contents: contents
                )
            )
            guard sent.byteCount == range.length else {
                throw DriveError.integrityCheckFailed
            }

            let part = RemotePart(
                partIndex: index,
                logicalOffset: range.offset,
                logicalSize: range.length,
                peer: sent.peer,
                messageID: sent.messageID,
                fileUniqueID: sent.fileUniqueID
            )
            parts.append(part)
            try await onPartUploaded?(part)
        }
        return parts
    }
}
