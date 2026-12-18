import Foundation

/// Page of items plus an opaque continuation cursor.
public struct ItemPage: Hashable, Sendable {
    public let items: [DriveItem]
    public let nextCursor: String?

    public init(items: [DriveItem], nextCursor: String? = nil) {
        self.items = items
        self.nextCursor = nextCursor
    }
}

/// Local item projection. Implemented by IndexStore (SQLite); the domain
/// protocol stays storage-agnostic (docs/17 §2).
public protocol DriveItemRepository: Sendable {
    func item(id: DriveItemID) async throws -> DriveItem?
    func children(of parentID: DriveItemID?, limit: Int, after cursor: String?) async throws -> ItemPage
    func upsert(_ item: DriveItem) async throws
    func remove(id: DriveItemID) async throws
}

/// Recently deleted (tombstoned) items, kept for the recovery window.
public protocol TrashRepository: Sendable {
    func trashedItems(limit: Int) async throws -> [DriveItem]
}

/// Durable operation journal with compare-and-set transitions so concurrent
/// writers cannot race a state machine (docs/02 §8, docs/21 §9).
public protocol OperationJournal: Sendable {
    func enqueue(_ operation: OperationRecord) async throws
    func transition(id: OperationID, from expected: OperationState, to next: OperationState) async throws
    func recoverableOperations() async throws -> [OperationRecord]
}
