import Domain
import Foundation

/// Resolves operations left in `needsReconciliation` after an ambiguous
/// failure (docs/02 §9, docs/21 §8).
///
/// For each operation it reads the parts that were confirmed before the
/// failure and probes the remote:
/// - no parts recorded → nothing was sent, safe to requeue;
/// - every part still exists → remote work succeeded, mark committed;
/// - any part missing or probe error → leave untouched for the user.
public struct ReconciliationService: Sendable {
    public enum Resolution: String, Sendable, Hashable {
        case requeued
        case committed
        case unresolved
    }

    private let journal: any OperationJournal
    private let parts: any PendingPartStore
    private let probe: any RemoteMessageProbing

    public init(journal: any OperationJournal, parts: any PendingPartStore, probe: any RemoteMessageProbing) {
        self.journal = journal
        self.parts = parts
        self.probe = probe
    }

    public func run() async -> [OperationID: Resolution] {
        var results: [OperationID: Resolution] = [:]
        guard let pending = try? await journal.recoverableOperations() else {
            return results
        }
        for operation in pending where operation.state == .needsReconciliation {
            results[operation.id] = await reconcile(operation)
        }
        return results
    }

    private func reconcile(_ operation: OperationRecord) async -> Resolution {
        let recorded: [RemotePart]
        do {
            recorded = try await parts.parts(for: operation.id)
        } catch {
            return .unresolved
        }

        if recorded.isEmpty {
            do {
                try await journal.transition(id: operation.id, from: .needsReconciliation, to: .queued)
                return .requeued
            } catch {
                return .unresolved
            }
        }

        for part in recorded {
            do {
                if try await !probe.exists(peer: part.peer, messageID: part.messageID) {
                    return .unresolved
                }
            } catch {
                return .unresolved
            }
        }

        do {
            try await journal.transition(id: operation.id, from: .needsReconciliation, to: .committed)
            try await parts.clearParts(for: operation.id)
            return .committed
        } catch {
            return .unresolved
        }
    }
}
