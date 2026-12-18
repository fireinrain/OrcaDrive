import Domain
import Foundation

/// Actor-backed item projection and operation journal.
///
/// This is the in-memory implementation used by the skeleton and tests.
/// Production persistence is SQLite/GRDB inside this module (AGENTS.md §9,
/// docs/09 §2); no other module may touch the database directly.
public actor InMemoryIndexRepository: DriveItemRepository, OperationJournal, ChangeLog, SpaceRepository,
    ConflictRepository, TrashRepository, PendingPartStore, SyncBaseStoring
{
    private var items: [DriveItemID: DriveItem] = [:]
    private var operations: [OperationID: OperationRecord] = [:]
    private var idempotencyKeys: Set<String> = []
    private var changeLog: [SyncChange] = []
    private var nextChangeSequence: Int64 = 1
    private var spacesByID: [DriveItemID: SpaceRecord] = [:]
    private var conflictsByID: [ConflictID: ConflictRecord] = [:]
    private var pendingPartsByOperation: [OperationID: [RemotePart]] = [:]
    private var syncBases: [DriveItemID: SyncBaseSnapshot] = [:]

    public init() {}

    // MARK: - DriveItemRepository

    public func item(id: DriveItemID) async throws -> DriveItem? {
        items[id]
    }

    public func children(of parentID: DriveItemID?, limit: Int, after cursor: String?) async throws -> ItemPage {
        guard limit > 0 else {
            throw DriveError.invalidRange
        }

        let all = items.values
            .filter { $0.parentID == parentID && $0.status != .tombstoned }
            .sorted { lhs, rhs in
                if lhs.normalizedName != rhs.normalizedName {
                    return lhs.normalizedName < rhs.normalizedName
                }
                return lhs.id.rawValue.description < rhs.id.rawValue.description
            }

        let startIndex: Int
        if let cursor {
            guard let index = all.firstIndex(where: { $0.id.rawValue.description == cursor }) else {
                throw DriveError.invalidRange
            }
            startIndex = index + 1
        } else {
            startIndex = 0
        }

        let endIndex = min(all.count, startIndex + limit)
        let page = Array(all[startIndex..<endIndex])
        let hasMore = endIndex < all.count
        return ItemPage(items: page, nextCursor: hasMore ? page.last?.id.rawValue.description : nil)
    }

    public func upsert(_ item: DriveItem) async throws {
        items[item.id] = item
        appendChange(itemID: item.id, kind: .upsert)
    }

    public func remove(id: DriveItemID) async throws {
        items[id] = nil
        appendChange(itemID: id, kind: .delete)
    }

    // MARK: - SpaceRepository

    public func upsert(_ space: SpaceRecord) async throws {
        spacesByID[space.spaceID] = space
    }

    public func spaces() async throws -> [SpaceRecord] {
        spacesByID.values.sorted {
            if $0.createdAt != $1.createdAt {
                return $0.createdAt < $1.createdAt
            }
            return $0.spaceID.rawValue.description < $1.spaceID.rawValue.description
        }
    }

    public func space(id: DriveItemID) async throws -> SpaceRecord? {
        spacesByID[id]
    }

    public func removeSpace(id: DriveItemID) async throws {
        spacesByID[id] = nil
    }

    // MARK: - SyncBaseStoring

    public func saveBase(_ snapshot: SyncBaseSnapshot) async throws {
        syncBases[snapshot.spaceID] = snapshot
    }

    public func base(for spaceID: DriveItemID) async throws -> SyncBaseSnapshot? {
        syncBases[spaceID]
    }

    public func clearBase(for spaceID: DriveItemID) async throws {
        syncBases[spaceID] = nil
    }

    // MARK: - PendingPartStore

    public func record(_ part: RemotePart, for operationID: OperationID) async throws {
        var parts = pendingPartsByOperation[operationID] ?? []
        if let index = parts.firstIndex(where: { $0.partIndex == part.partIndex }) {
            parts[index] = part
        } else {
            parts.append(part)
            parts.sort { $0.partIndex < $1.partIndex }
        }
        pendingPartsByOperation[operationID] = parts
    }

    public func parts(for operationID: OperationID) async throws -> [RemotePart] {
        pendingPartsByOperation[operationID] ?? []
    }

    public func clearParts(for operationID: OperationID) async throws {
        pendingPartsByOperation[operationID] = nil
    }

    // MARK: - TrashRepository

    public func trashedItems(limit: Int) async throws -> [DriveItem] {
        guard limit > 0 else {
            throw DriveError.invalidRange
        }
        return items.values
            .filter { $0.status == .tombstoned }
            .sorted { ($0.modifiedAt ?? .distantPast) > ($1.modifiedAt ?? .distantPast) }
            .prefix(limit)
            .map { $0 }
    }

    // MARK: - ConflictRepository

    public func upsert(_ conflict: ConflictRecord) async throws {
        conflictsByID[conflict.conflictID] = conflict
    }

    public func conflicts(includeResolved: Bool) async throws -> [ConflictRecord] {
        conflictsByID.values
            .filter { includeResolved || $0.resolution == .unresolved }
            .sorted { $0.createdAt < $1.createdAt }
    }

    public func conflict(id: ConflictID) async throws -> ConflictRecord? {
        conflictsByID[id]
    }

    public func remove(id: ConflictID) async throws {
        conflictsByID[id] = nil
    }

    // MARK: - ChangeLog

    public func currentChangeSequence() async throws -> Int64 {
        nextChangeSequence - 1
    }

    public func changes(after sequence: Int64, limit: Int) async throws -> [SyncChange] {
        guard limit > 0 else {
            throw DriveError.invalidRange
        }
        return changeLog.filter { $0.sequence > sequence }.prefix(limit).map { $0 }
    }

    private func appendChange(itemID: DriveItemID, kind: SyncChange.Kind) {
        changeLog.append(
            SyncChange(sequence: nextChangeSequence, itemID: itemID, kind: kind, changedAt: Date())
        )
        nextChangeSequence &+= 1
    }

    // MARK: - OperationJournal

    public func enqueue(_ operation: OperationRecord) async throws {
        guard idempotencyKeys.insert(operation.idempotencyKey).inserted else {
            throw DriveError.duplicateIdempotencyKey
        }
        operations[operation.id] = operation
    }

    public func transition(id: OperationID, from expected: OperationState, to next: OperationState) async throws {
        guard var record = operations[id] else {
            throw DriveError.operationNotFound
        }
        guard record.state == expected else {
            throw DriveError.invalidOperationTransition(from: record.state, to: next)
        }
        try record.transition(to: next, at: Date())
        operations[id] = record
    }

    public func recoverableOperations() async throws -> [OperationRecord] {
        operations.values
            .filter { !$0.state.isTerminal }
            .sorted { $0.createdAt < $1.createdAt }
    }
}
