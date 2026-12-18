import Domain
import Foundation
import TelegramCore

/// Downloads a logical byte range by mapping it onto remote parts and
/// fetching each part's remote slice with bounded concurrency.
///
/// Results are assembled in logical order regardless of completion order.
public struct RangeDownloader: Sendable {
    private let transport: any TelegramTransport
    private let mapping: any PartRangeMapping
    private let retryPolicy: RetryPolicy?
    public let maxConcurrentParts: Int

    public init(
        transport: any TelegramTransport,
        mapping: any PartRangeMapping = DefaultPartRangeMapping(),
        maxConcurrentParts: Int = 2,
        retryPolicy: RetryPolicy? = nil
    ) {
        self.transport = transport
        self.mapping = mapping
        self.maxConcurrentParts = maxConcurrentParts
        self.retryPolicy = retryPolicy
    }

    public func download(manifest: PartManifest, range: ByteRange) async throws -> Data {
        let slices = try mapping.slices(for: range, in: manifest)
        guard !slices.isEmpty else {
            guard range.length == 0 else {
                throw DriveError.corruptPartManifest
            }
            return Data()
        }

        // Part IDs are unique by manifest validation.
        let partsByID = Dictionary(uniqueKeysWithValues: manifest.parts.map { ($0.partID, $0) })

        // Validate every slice before touching the network.
        let requests: [(part: RemotePart, range: ByteRange)] = try slices.map { slice in
            guard let part = partsByID[slice.partID] else {
                throw DriveError.corruptPartManifest
            }
            return (part, try ByteRange(offset: slice.remoteOffset, length: slice.length))
        }

        let limit = max(1, maxConcurrentParts)
        var chunks = [Data?](repeating: nil, count: requests.count)

        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var next = 0
            while next < min(limit, requests.count) {
                let index = next
                let request = requests[index]
                let transport = self.transport
                let retryPolicy = self.retryPolicy
                group.addTask {
                    try await Self.fetch(
                        request, index: index, transport: transport, retryPolicy: retryPolicy
                    )
                }
                next += 1
            }
            while let (index, data) = try await group.next() {
                chunks[index] = data
                if next < requests.count {
                    let index = next
                    let request = requests[index]
                    let transport = self.transport
                    let retryPolicy = self.retryPolicy
                    group.addTask {
                        try await Self.fetch(
                            request, index: index, transport: transport, retryPolicy: retryPolicy
                        )
                    }
                    next += 1
                }
            }
        }

        var result = Data()
        result.reserveCapacity(Int(range.length))
        for chunk in chunks {
            guard let chunk else {
                throw DriveError.integrityCheckFailed
            }
            result.append(chunk)
        }
        guard Int64(result.count) == range.length else {
            throw DriveError.integrityCheckFailed
        }
        return result
    }

    private static func fetch(
        _ request: (part: RemotePart, range: ByteRange),
        index: Int,
        transport: any TelegramTransport,
        retryPolicy: RetryPolicy?
    ) async throws -> (Int, Data) {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            do {
                let data = try await transport.downloadRange(
                    DownloadRangeRequest(
                        peer: request.part.peer,
                        messageID: request.part.messageID,
                        range: request.range
                    )
                )
                guard Int64(data.count) == request.range.length else {
                    throw DriveError.integrityCheckFailed
                }
                return (index, data)
            } catch {
                guard let retryPolicy,
                    !(error is CancellationError),
                    case .retry(let delay) = retryPolicy.decision(
                        for: (error as? DriveError) ?? .unknown,
                        attempt: attempt,
                        random: Double.random(in: 0..<1)
                    )
                else {
                    throw error
                }
                try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                attempt += 1
            }
        }
    }
}
