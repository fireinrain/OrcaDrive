import CryptoKit
import Domain
import Foundation
import TelegramCore

/// Bounded file reader shared by streaming uploads.
///
/// Reads are pull-based: the transport consumes one chunk at a time, so only
/// one `chunkSize` buffer is alive regardless of file size.
public actor FileReadSource {
    private let handle: FileHandle

    public init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
    }

    func read(upToCount count: Int) throws -> Data? {
        try handle.read(upToCount: count)
    }

    public func close() {
        try? handle.close()
    }
}

public struct StreamingUploadResult: Sendable {
    public let parts: [RemotePart]
    public let contentHash: Data
}

/// Incremental SHA-256 over the bytes that actually go to Telegram.
public actor StreamingHasher {
    private var hasher = SHA256()

    public init() {}

    func update(_ data: Data) {
        hasher.update(data: data)
    }

    func finalize() -> Data {
        Data(hasher.finalize())
    }
}

/// Uploads a file part by part without buffering the whole file.
public struct StreamingPartUploader: Sendable {
    private let transport: any TelegramTransport
    private let chunkSize: Int

    public init(transport: any TelegramTransport, chunkSize: Int = 256 * 1024) {
        self.transport = transport
        self.chunkSize = max(1, chunkSize)
    }

    public func upload(
        source: FileReadSource,
        byteCount: Int64,
        peer: PeerIdentity,
        fileName: String,
        mimeType: String? = nil,
        planner: PartPlanner,
        progress: (@Sendable (Int64) -> Void)? = nil,
        onPartUploaded: (@Sendable (RemotePart) async throws -> Void)? = nil
    ) async throws -> StreamingUploadResult {
        let ranges = try planner.plan(logicalSize: byteCount)
        let hasher = StreamingHasher()
        var parts: [RemotePart] = []
        parts.reserveCapacity(ranges.count)

        do {
            for (index, range) in ranges.enumerated() {
                let reader = PartStreamReader(
                    source: source, remaining: range.length, chunkSize: chunkSize, hasher: hasher
                )
                // Pull-based stream: the transport's generator asks for the
                // next chunk only when it is ready to write it.
                let contents = AsyncThrowingStream<Data, Error>(unfolding: {
                    try await reader.next()
                })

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
                progress?(range.endOffset)
            }
        } catch {
            await source.close()
            throw error
        }
        return StreamingUploadResult(parts: parts, contentHash: await hasher.finalize())
    }

    /// Uploads an arbitrary byte stream. The stream is consumed lazily through
    /// a bounded channel, so memory stays capped regardless of file size.
    public func upload(
        stream: AsyncThrowingStream<Data, Error>,
        byteCount: Int64,
        peer: PeerIdentity,
        fileName: String,
        mimeType: String? = nil,
        planner: PartPlanner,
        progress: (@Sendable (Int64) -> Void)? = nil,
        onPartUploaded: (@Sendable (RemotePart) async throws -> Void)? = nil
    ) async throws -> [RemotePart] {
        let ranges = try planner.plan(logicalSize: byteCount)
        let channel = ByteChannel(capacity: 4)
        let cursor = PartCursor(channel: channel)

        let producer = Task { @Sendable in
            do {
                for try await piece in stream {
                    await channel.send(piece)
                }
                await channel.finish()
            } catch {
                await channel.fail(error)
            }
        }
        defer { producer.cancel() }

        var parts: [RemotePart] = []
        parts.reserveCapacity(ranges.count)
        for (index, range) in ranges.enumerated() {
            await cursor.beginPart(range.length)
            let contents = AsyncThrowingStream<Data, Error>(unfolding: {
                try await cursor.next()
            })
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
            progress?(range.endOffset)
        }
        try await cursor.finish()
        producer.cancel()
        return parts
    }
}

/// Pulls exactly one part's bytes from the shared source.
actor PartStreamReader {
    private let source: FileReadSource
    private var remaining: Int64
    private let chunkSize: Int
    private let hasher: StreamingHasher

    init(source: FileReadSource, remaining: Int64, chunkSize: Int, hasher: StreamingHasher) {
        self.source = source
        self.remaining = remaining
        self.chunkSize = chunkSize
        self.hasher = hasher
    }

    func next() async throws -> Data? {
        try Task.checkCancellation()
        guard remaining > 0 else {
            return nil
        }
        let wanted = Int(min(Int64(chunkSize), remaining))
        guard let data = try await source.read(upToCount: wanted), !data.isEmpty else {
            // Source ended before the declared size: never pad or truncate silently.
            throw DriveError.corruptIndex
        }
        remaining -= Int64(data.count)
        await hasher.update(data)
        return data
    }
}

/// Bounded single-producer/single-consumer channel with backpressure.
actor ByteChannel {
    private let capacity: Int
    private var queue: [Data] = []
    private var consumerWaiter: CheckedContinuation<Data?, Error>?
    private var producerWaiter: CheckedContinuation<Void, Never>?
    private var finished = false
    private var failure: (any Error)?

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    func send(_ data: Data) async {
        while queue.count >= capacity {
            await withCheckedContinuation { producerWaiter = $0 }
        }
        queue.append(data)
        drain()
    }

    func finish() {
        finished = true
        drain()
    }

    func fail(_ error: any Error) {
        failure = error
        finished = true
        drain()
    }

    func next() async throws -> Data? {
        if !queue.isEmpty {
            let item = queue.removeFirst()
            if let producer = producerWaiter {
                producerWaiter = nil
                producer.resume()
            }
            return item
        }
        if let failure {
            throw failure
        }
        if finished {
            return nil
        }
        return try await withCheckedThrowingContinuation { continuation in
            consumerWaiter = continuation
        }
    }

    private func drain() {
        guard let waiter = consumerWaiter else {
            return
        }
        if !queue.isEmpty {
            consumerWaiter = nil
            waiter.resume(returning: queue.removeFirst())
            if let producer = producerWaiter {
                producerWaiter = nil
                producer.resume()
            }
        } else if let failure {
            consumerWaiter = nil
            waiter.resume(throwing: failure)
        } else if finished {
            consumerWaiter = nil
            waiter.resume(returning: nil)
        }
    }
}

/// Hands out exactly one part's bytes from the channel.
actor PartCursor {
    private let channel: ByteChannel
    private var pending = Data()
    private var partRemaining: Int64 = 0

    init(channel: ByteChannel) {
        self.channel = channel
    }

    func beginPart(_ length: Int64) {
        partRemaining = length
    }

    func next() async throws -> Data? {
        try Task.checkCancellation()
        guard partRemaining > 0 else {
            return nil
        }
        if pending.isEmpty {
            guard let item = try await channel.next() else {
                throw DriveError.corruptIndex
            }
            pending = item
        }
        let take = Int(min(Int64(pending.count), partRemaining))
        let chunk = Data(pending.prefix(take))
        pending = Data(pending.dropFirst(take))
        partRemaining -= Int64(take)
        return chunk
    }

    func finish() async throws {
        guard pending.isEmpty, partRemaining == 0 else {
            throw DriveError.corruptIndex
        }
        if let extra = try await channel.next(), !extra.isEmpty {
            throw DriveError.corruptIndex
        }
    }
}
