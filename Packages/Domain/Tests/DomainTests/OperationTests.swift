import Foundation
import Testing

@testable import Domain

struct OperationTests {
    @Test func happyPathTransitions() {
        let states: [OperationState] = [
            .queued, .preparing, .uploadingParts, .remotePartsConfirmed,
            .publishingIndex, .remoteCommitted, .committed,
        ]
        for (from, to) in zip(states, states.dropFirst()) {
            #expect(from.canTransition(to: to), "\(from) -> \(to) should be allowed")
        }
    }

    @Test func terminalStatesHaveNoExits() {
        for terminal in [OperationState.committed, .cancelled, .permanentFailed] {
            #expect(terminal.isTerminal)
            for next in OperationState.allCases {
                #expect(!terminal.canTransition(to: next))
            }
        }
    }

    @Test func everyNonTerminalStateCanFailOrBeCancelled() {
        for state in OperationState.allCases where !state.isTerminal {
            for next in [OperationState.retryableFailed, .needsReconciliation, .cancelled, .permanentFailed]
            where next != state {
                #expect(state.canTransition(to: next), "\(state) -> \(next) should be allowed")
            }
        }
    }

    @Test func skippingStatesIsRejected() {
        #expect(!OperationState.queued.canTransition(to: .committed))
        #expect(!OperationState.queued.canTransition(to: .publishingIndex))
        #expect(!OperationState.remotePartsConfirmed.canTransition(to: .remoteCommitted))
    }

    @Test func metadataOnlyOperationsCanSkipParts() {
        // Directory creation has no parts: preparing -> publishingIndex is allowed.
        #expect(OperationState.preparing.canTransition(to: .publishingIndex))
    }

    @Test func selfTransitionIsRejected() {
        #expect(!OperationState.queued.canTransition(to: .queued))
        #expect(!OperationState.retryableFailed.canTransition(to: .retryableFailed))
    }

    @Test func retryGoesBackToQueue() {
        #expect(OperationState.retryableFailed.canTransition(to: .queued))
        #expect(OperationState.needsReconciliation.canTransition(to: .queued))
        #expect(OperationState.needsReconciliation.canTransition(to: .committed))
    }

    @Test func recordTransitionMutatesOnlyOnSuccess() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var record = OperationRecord(
            idempotencyKey: "upload-item-1-v1",
            kind: .upload,
            createdAt: now
        )
        try record.transition(to: .preparing, at: now)
        #expect(record.state == .preparing)

        let before = record
        #expect(throws: DriveError.invalidOperationTransition(from: .preparing, to: .committed)) {
            try record.transition(to: .committed, at: now)
        }
        #expect(record == before)
    }

    @Test func retryCountIncrementsOnRetryableFailure() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var record = OperationRecord(idempotencyKey: "k", kind: .download, createdAt: now)
        try record.transition(to: .preparing, at: now)
        try record.transition(to: .retryableFailed, at: now, errorCode: "network")
        #expect(record.retryCount == 1)
        #expect(record.lastErrorCode == "network")
    }
}
