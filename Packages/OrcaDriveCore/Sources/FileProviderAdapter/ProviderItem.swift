import Domain
import FileProvider
import Foundation
import UniformTypeIdentifiers

/// Bridges a `DriveItem` into the File Provider item model.
///
/// Reports only capabilities the use cases actually implement: reading,
/// directory enumeration and (for live files) deletion. Rename/move are not
/// advertised until `FileUseCase` supports them (docs/06 §5).
public final class ProviderItem: NSObject, NSFileProviderItem {
    public let driveItem: DriveItem

    public init(driveItem: DriveItem) {
        self.driveItem = driveItem
        super.init()
    }

    public var itemIdentifier: NSFileProviderItemIdentifier {
        NSFileProviderItemIdentifier(driveItem.id.rawValue.description)
    }

    public var parentItemIdentifier: NSFileProviderItemIdentifier {
        driveItem.parentID.map { NSFileProviderItemIdentifier($0.rawValue.description) } ?? .rootContainer
    }

    public var filename: String {
        driveItem.name
    }

    public var contentType: UTType {
        if driveItem.kind == .directory {
            return .folder
        }
        if let mimeType = driveItem.contentType, let type = UTType(mimeType: mimeType) {
            return type
        }
        let pathExtension = (driveItem.name as NSString).pathExtension
        if !pathExtension.isEmpty, let type = UTType(filenameExtension: pathExtension) {
            return type
        }
        return .data
    }

    public var documentSize: NSNumber? {
        driveItem.logicalSize.map { NSNumber(value: $0) }
    }

    public var creationDate: Date? {
        driveItem.createdAt
    }

    public var contentModificationDate: Date? {
        driveItem.modifiedAt
    }

    public var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(
            contentVersion: Data("c:\(driveItem.contentVersion.rawValue)".utf8),
            metadataVersion: Data("m:\(driveItem.metadataVersion.rawValue)".utf8)
        )
    }

    public var capabilities: NSFileProviderItemCapabilities {
        if driveItem.kind == .directory {
            var capabilities: NSFileProviderItemCapabilities = [.allowsReading, .allowsContentEnumerating]
            if driveItem.status != .tombstoned {
                capabilities.formUnion([
                    .allowsAddingSubItems, .allowsRenaming, .allowsReparenting, .allowsDeleting,
                ])
            }
            return capabilities
        }
        var capabilities: NSFileProviderItemCapabilities = [.allowsReading, .allowsWriting]
        if driveItem.status != .tombstoned {
            capabilities.formUnion([.allowsDeleting, .allowsRenaming, .allowsReparenting])
        }
        return capabilities
    }

    public var isUploaded: Bool {
        driveItem.status == .current
    }
}

/// Trash root required by the system's replicated domain.
public final class TrashProviderItem: NSObject, NSFileProviderItem {
    public override init() {
        super.init()
    }

    public var itemIdentifier: NSFileProviderItemIdentifier { .trashContainer }
    public var parentItemIdentifier: NSFileProviderItemIdentifier { .rootContainer }
    public var filename: String { "Recently Deleted" }
    public var contentType: UTType { .folder }
    public var capabilities: NSFileProviderItemCapabilities { [.allowsReading, .allowsContentEnumerating] }
    public var documentSize: NSNumber? { 0 }
    // A stable version is required, otherwise the system keeps recreating the item.
    public var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(
            contentVersion: Data("trash-content".utf8),
            metadataVersion: Data("trash-metadata".utf8)
        )
    }
}

/// Synthetic root of one File Provider domain.
public final class RootProviderItem: NSObject, NSFileProviderItem {
    public let displayName: String

    public init(displayName: String) {
        self.displayName = displayName
        super.init()
    }

    public var itemIdentifier: NSFileProviderItemIdentifier { .rootContainer }
    public var parentItemIdentifier: NSFileProviderItemIdentifier { .rootContainer }
    public var filename: String { displayName }
    public var contentType: UTType { .folder }
    public var capabilities: NSFileProviderItemCapabilities { [.allowsReading, .allowsContentEnumerating] }
    public var documentSize: NSNumber? { 0 }
    // A stable version is required, otherwise the system keeps recreating the item.
    public var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(
            contentVersion: Data("root-content".utf8),
            metadataVersion: Data("root-metadata".utf8)
        )
    }
}
