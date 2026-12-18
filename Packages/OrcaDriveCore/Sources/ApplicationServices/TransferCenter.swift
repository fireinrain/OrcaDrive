import Domain
import Foundation

public enum TransferDirection: String, Codable, Sendable {
    case upload
    case download
}

public enum TransferState: String, Codable, Sendable {
    case queued
    case running
    case completed
    case failed
    case cancelled
}

/// One transfer entry as shown in the UI.
public struct TransferRecord: Identifiable, Hashable, Sendable {
    public let id: ULID
    public let direction: TransferDirection
    public let itemName: String
    public var state: TransferState
    public let createdAt: Date
    public var updatedAt: Date
    /// Suggested next step when the transfer failed.
    public var recoveryAction: RecoveryAction?

    public init(
        id: ULID = ULID.generate(),
        direction: TransferDirection,
        itemName: String,
        state: TransferState,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        recoveryAction: RecoveryAction? = nil
    ) {
        self.id = id
        self.direction = direction
        self.itemName = itemName
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.recoveryAction = recoveryAction
    }
}

/// Observable transfer journal for the UI.
///
/// Records are value snapshots streamed to subscribers; the actor is the single
/// writer, so the UI never races state updates (docs/12 §5).
public actor TransferCenter {
    private let historyLimit: Int
    private var records: [ULID: TransferRecord] = [:]
    private var order: [ULID] = []
    private var continuations: [ULID: AsyncStream<TransferRecord>.Continuation] = [:]
    private var running: [ULID: Task<DriveItem, Swift.Error>] = [:]
    private var isPaused = false
    private var pauseWaiters: [ULID: CheckedContinuation<Void, Swift.Error>] = [:]
    private var cancelledWaiters: Set<ULID> = []

    public init(historyLimit: Int = 200) {
        self.historyLimit = max(1, historyLimit)
    }

    public func events() -> AsyncStream<TransferRecord> {
        let (stream, continuation) = AsyncStream<TransferRecord>.makeStream(
            bufferingPolicy: .bufferingNewest(64)
        )
        let id = ULID.generate()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    /// Newest first, for direct display in the UI.
    public func snapshot() -> [TransferRecord] {
        order.reversed().compactMap { records[$0] }
    }

    /// Stops scheduling: queued transfers wait until `resume()`. Running
    /// transfers are not interrupted (they finish or are cancelled explicitly).
    public func pause() {
        isPaused = true
    }

    public func resume() {
        isPaused = false
        let waiters = pauseWaiters
        pauseWaiters.removeAll()
        for waiter in waiters.values {
            waiter.resume()
        }
    }

    public func paused() -> Bool {
        isPaused
    }

    /// Runs one transfer and records queued → running → completed/failed/cancelled.
    ///
    /// The work runs in a handle-registered task so `cancel(id:)` (from the UI)
    /// can stop it even while it is waiting for a paused queue; the handle is
    /// awaited by this call, so its lifetime stays bounded by the transfer.
    @discardableResult
    public func perform(
        direction: TransferDirection,
        itemName: String,
        work: @escaping @Sendable () async throws -> DriveItem
    ) async throws -> DriveItem {
        var record = TransferRecord(direction: direction, itemName: itemName, state: .queued)
        store(record)
        let recordID = record.id

        let task = Task { () throws -> DriveItem in
            try await self.waitUntilResumed()
            self.markRunning(recordID)
            return try await work()
        }
        running[recordID] = task
        defer { running[recordID] = nil }

        do {
            let item = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            record.state = .completed
            record.updatedAt = Date()
            store(record)
            return item
        } catch is CancellationError {
            record.state = .cancelled
            record.updatedAt = Date()
            store(record)
            throw CancellationError()
        } catch {
            record.state = .failed
            record.updatedAt = Date()
            record.recoveryAction = (error as? DriveError).map { ErrorRecovery.guidance(for: $0).action }
            store(record)
            throw error
        }
    }

    /// Requests cancellation of a transfer; it stops at the next
    /// cancellation checkpoint of the underlying work.
    public func cancel(id: ULID) {
        running[id]?.cancel()
    }

    private func markRunning(_ id: ULID) {
        guard var record = records[id] else {
            return
        }
        record.state = .running
        record.updatedAt = Date()
        store(record)
    }

    private func waitUntilResumed() async throws {
        guard isPaused else {
            return
        }
        let waiterID = ULID.generate()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Swift.Error>) in
                if Task.isCancelled || cancelledWaiters.remove(waiterID) != nil {
                    continuation.resume(throwing: CancellationError())
                } else {
                    pauseWaiters[waiterID] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterID) }
        }
    }

    private func cancelWaiter(_ id: ULID) {
        if let waiter = pauseWaiters.removeValue(forKey: id) {
            waiter.resume(throwing: CancellationError())
        } else {
            cancelledWaiters.insert(id)
        }
    }

    // MARK: - Internals

    private func store(_ record: TransferRecord) {
        if records[record.id] == nil {
            order.append(record.id)
        }
        records[record.id] = record
        for continuation in continuations.values {
            continuation.yield(record)
        }
        prune()
    }

    private func prune() {
        guard order.count > historyLimit else {
            return
        }
        var removable = order.filter {
            guard let record = records[$0] else { return true }
            return record.state == .completed || record.state == .failed || record.state == .cancelled
        }
        while order.count > historyLimit, !removable.isEmpty {
            let id = removable.removeFirst()
            records[id] = nil
            order.removeAll { $0 == id }
        }
    }

    private func removeContinuation(_ id: ULID) {
        continuations[id] = nil
    }
}
