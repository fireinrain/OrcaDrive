import Domain
import Foundation

/// Opaque remote index snapshot.
///
/// `payload` is intentionally uninterpreted here: the real wire format is the
/// legacy Tele2Drive JSON, which must not be invented before the source audit
/// (AGENTS.md §7, docs/05 §2).
public struct RemoteIndexSnapshot: Hashable, Sendable {
    public let revision: Revision
    public let payload: Data

    public init(revision: Revision, payload: Data) {
        self.revision = revision
        self.payload = payload
    }
}

/// Remote index publication boundary (docs/17 §2).
public protocol RemoteIndexStore: Sendable {
    func fetchCurrentIndex() async throws -> RemoteIndexSnapshot
    func publish(_ candidate: RemoteIndexSnapshot, expected: Revision) async throws -> Revision
}

/// In-memory stand-in for the pinned-message index.
///
/// It enforces the compare-and-publish contract (stale writers are rejected)
/// but stores an opaque payload; it is not a Tele2Drive protocol implementation.
public actor InMemoryRemoteIndexStore: RemoteIndexStore {
    private var snapshot: RemoteIndexSnapshot

    public init(initialRevision: Revision = Revision(rawValue: 0)) {
        self.snapshot = RemoteIndexSnapshot(revision: initialRevision, payload: Data())
    }

    public func fetchCurrentIndex() async throws -> RemoteIndexSnapshot {
        snapshot
    }

    public func publish(_ candidate: RemoteIndexSnapshot, expected: Revision) async throws -> Revision {
        guard snapshot.revision == expected, candidate.revision > expected else {
            throw DriveError.versionConflict
        }
        snapshot = candidate
        return candidate.revision
    }
}
