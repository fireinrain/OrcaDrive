import Domain
import FileProvider
import Foundation
import IndexStore
import SharedContracts

/// Bridges legacy Objective-C callbacks into Swift concurrency.
///
/// Invariant: the boxed callback is invoked exactly once by the single task
/// that owns it. The box itself carries no mutable state.
final class CallbackBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// Enumerator for a container we expose but do not populate yet (trash).
public final class EmptyEnumerator: NSObject, NSFileProviderEnumerator {
    public override init() {
        super.init()
    }

    public func invalidate() {}

    public func enumerateItems(
        for observer: NSFileProviderEnumerationObserver,
        startingAt page: NSFileProviderPage
    ) {
        observer.didEnumerate([])
        observer.finishEnumerating(upTo: nil)
    }

    public func enumerateChanges(
        for observer: NSFileProviderChangeObserver,
        from anchor: NSFileProviderSyncAnchor
    ) {
        observer.finishEnumeratingChanges(upTo: anchor, moreComing: false)
    }

    public func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(nil)
    }
}

/// Enumerator for one directory container or for the working set.
///
/// Directories page through the index projection. The working set enumerates
/// durable change-log entries; anchors only advance over persisted changes.
public final class DirectoryEnumerator: NSObject, NSFileProviderEnumerator {
    public enum Mode: Sendable {
        case directory
        case workingSet
    }

    private let containerID: DriveItemID?
    private let mode: Mode
    private let services: ExtensionServices
    private let pageSize: Int

    public init(containerID: DriveItemID?, mode: Mode, services: ExtensionServices, pageSize: Int = 200) {
        self.containerID = containerID
        self.mode = mode
        self.services = services
        self.pageSize = pageSize
        super.init()
    }

    public func invalidate() {
        // Stateless: in-flight tasks finish on their own; no cached state to drop.
    }

    public func enumerateItems(
        for observer: NSFileProviderEnumerationObserver,
        startingAt page: NSFileProviderPage
    ) {
        let box = CallbackBox(observer)
        let services = services
        let containerID = containerID
        let mode = mode
        let pageSize = pageSize
        let cursor = PageCodec.decode(page)

        Task {
            do {
                guard mode == .directory else {
                    // Working set content is delivered through changes.
                    box.value.didEnumerate([])
                    box.value.finishEnumerating(upTo: nil)
                    return
                }
                let result = try await services.repository.children(
                    of: containerID, limit: pageSize, after: cursor
                )
                Log.debug(
                    .providerEnumeration,
                    "enumerated \(result.items.count) items, more: \(result.nextCursor != nil)"
                )
                box.value.didEnumerate(result.items.map { ProviderItem(driveItem: $0) })
                box.value.finishEnumerating(upTo: result.nextCursor.map(PageCodec.encode(cursor:)))
            } catch {
                Log.error(
                    .providerEnumeration,
                    "enumerateItems failed: \(String(describing: error))"
                )
                box.value.finishEnumeratingWithError(ProviderErrorMapping.map(error))
            }
        }
    }

    public func enumerateChanges(
        for observer: NSFileProviderChangeObserver,
        from anchor: NSFileProviderSyncAnchor
    ) {
        let box = CallbackBox(observer)
        let services = services
        let pageSize = pageSize

        Task {
            do {
                guard let anchorSequence = AnchorCodec.decode(anchor) else {
                    box.value.finishEnumeratingWithError(ProviderErrorMapping.providerError(.syncAnchorExpired))
                    return
                }
                let currentSequence = try await services.changeLog.currentChangeSequence()
                guard anchorSequence <= currentSequence else {
                    box.value.finishEnumeratingWithError(ProviderErrorMapping.providerError(.syncAnchorExpired))
                    return
                }

                let changes = try await services.changeLog.changes(after: anchorSequence, limit: pageSize)
                var updatedItems: [NSFileProviderItem] = []
                var deletedIdentifiers: [NSFileProviderItemIdentifier] = []

                // Collapse repeated changes of one item, keeping the last one:
                // resolving against current state must not report the same item twice.
                var latestByItem: [DriveItemID: SyncChange] = [:]
                var itemOrder: [DriveItemID] = []
                for change in changes {
                    if latestByItem.updateValue(change, forKey: change.itemID) == nil {
                        itemOrder.append(change.itemID)
                    }
                }

                for itemID in itemOrder {
                    guard let change = latestByItem[itemID] else {
                        continue
                    }
                    switch change.kind {
                    case .delete:
                        deletedIdentifiers.append(
                            NSFileProviderItemIdentifier(change.itemID.rawValue.description)
                        )
                    case .upsert:
                        if let item = try await services.repository.item(id: change.itemID),
                            item.status != .tombstoned
                        {
                            updatedItems.append(ProviderItem(driveItem: item))
                        } else {
                            // Tombstoned or physically removed: the system sees a deletion.
                            deletedIdentifiers.append(
                                NSFileProviderItemIdentifier(change.itemID.rawValue.description)
                            )
                        }
                    }
                }

                if !updatedItems.isEmpty {
                    box.value.didUpdate(updatedItems)
                }
                if !deletedIdentifiers.isEmpty {
                    box.value.didDeleteItems(withIdentifiers: deletedIdentifiers)
                }

                let lastSequence = changes.last?.sequence ?? anchorSequence
                box.value.finishEnumeratingChanges(
                    upTo: AnchorCodec.encode(sequence: lastSequence),
                    moreComing: lastSequence < currentSequence
                )
            } catch {
                Log.error(
                    .providerEnumeration,
                    "enumerateChanges failed: \(String(describing: error))"
                )
                box.value.finishEnumeratingWithError(ProviderErrorMapping.map(error))
            }
        }
    }

    public func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        guard mode == .workingSet else {
            completionHandler(nil)
            return
        }
        let box = CallbackBox(completionHandler)
        let services = services
        Task {
            do {
                let sequence = try await services.changeLog.currentChangeSequence()
                box.value(AnchorCodec.encode(sequence: sequence))
            } catch {
                box.value(nil)
            }
        }
    }
}
