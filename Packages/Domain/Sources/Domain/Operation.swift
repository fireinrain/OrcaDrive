import Foundation

public enum OperationKind: String, Codable, Sendable, CaseIterable {
    case upload
    case download
    case createDirectory
    case rename
    case move
    case delete
    case indexUpdate
}

/// Canonical operation state machine (docs/17 §4 and docs/21 §3).
///
/// Linear happy path:
/// `queued -> preparing -> uploadingParts -> remotePartsConfirmed
///        -> publishingIndex -> remoteCommitted -> committed`
///
/// `committed` means both the remote file messages and the remote index
/// revision are confirmed. It never means "bytes uploaded only".
public enum OperationState: String, Codable, Sendable, CaseIterable {
    case queued
    case preparing
    case uploadingParts
    case remotePartsConfirmed
    case publishingIndex
    case remoteCommitted
    case committed

    case retryableFailed
    case needsReconciliation
    case cancelled
    case permanentFailed
}

extension OperationState {
    public var isTerminal: Bool {
        switch self {
        case .committed, .cancelled, .permanentFailed:
            return true
        default:
            return false
        }
    }

    /// Any non-terminal state may fail, be cancelled, or become ambiguous
    /// (docs/17 §4). The linear path and recovery exits are enumerated below.
    public func canTransition(to next: OperationState) -> Bool {
        guard !isTerminal, self != next else {
            return false
        }

        switch next {
        case .cancelled, .permanentFailed, .retryableFailed, .needsReconciliation:
            return true
        default:
            break
        }

        switch (self, next) {
        case (.queued, .preparing),
            (.preparing, .uploadingParts),
            // Metadata-only operations (e.g. directory creation) skip parts.
            (.preparing, .publishingIndex),
            (.uploadingParts, .remotePartsConfirmed),
            (.remotePartsConfirmed, .publishingIndex),
            (.publishingIndex, .remoteCommitted),
            (.remoteCommitted, .committed),
            (.retryableFailed, .queued),
            (.needsReconciliation, .queued),
            (.needsReconciliation, .committed):
            return true
        default:
            return false
        }
    }
}

/// Durable journal record for a remote-mutating operation (docs/17 §1, docs/21 §2).
public struct OperationRecord: Hashable, Codable, Sendable, Identifiable {
    public let id: OperationID
    public let idempotencyKey: String
    public let kind: OperationKind
    public private(set) var state: OperationState
    public let itemID: DriveItemID?
    public let createdAt: Date
    public private(set) var updatedAt: Date
    public private(set) var retryCount: Int
    public private(set) var lastErrorCode: String?

    public init(
        id: OperationID = OperationID(),
        idempotencyKey: String,
        kind: OperationKind,
        state: OperationState = .queued,
        itemID: DriveItemID? = nil,
        createdAt: Date,
        updatedAt: Date? = nil,
        retryCount: Int = 0,
        lastErrorCode: String? = nil
    ) {
        self.id = id
        self.idempotencyKey = idempotencyKey
        self.kind = kind
        self.state = state
        self.itemID = itemID
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.retryCount = retryCount
        self.lastErrorCode = lastErrorCode
    }

    /// Applies a state transition or throws without mutating the record.
    public mutating func transition(to next: OperationState, at date: Date, errorCode: String? = nil) throws {
        guard state.canTransition(to: next) else {
            throw DriveError.invalidOperationTransition(from: state, to: next)
        }
        state = next
        updatedAt = date
        lastErrorCode = errorCode
        if next == .retryableFailed {
            retryCount += 1
        }
    }
}
