import Domain
import FileProvider
import Foundation
import Testing
import UniformTypeIdentifiers

@testable import FileProviderAdapter

struct FileProviderItemTests {
    private func driveItem(
        kind: DriveItemKind = .file,
        name: String = "report.pdf",
        mimeType: String? = "application/pdf",
        size: Int64? = 42,
        status: ItemSyncStatus = .current
    ) -> DriveItem {
        DriveItem(
            kind: kind,
            name: name,
            contentType: mimeType,
            logicalSize: size,
            contentVersion: VersionToken(rawValue: 1),
            metadataVersion: VersionToken(rawValue: 2),
            status: status
        )
    }

    @Test func mapsIdentifiersAndMetadata() {
        let drive = driveItem()
        let item = ProviderItem(driveItem: drive)

        #expect(item.itemIdentifier.rawValue == drive.id.rawValue.description)
        #expect(item.parentItemIdentifier == .rootContainer)
        #expect(item.filename == "report.pdf")
        #expect(item.documentSize == 42)
        #expect(item.contentType == .pdf)
        #expect(item.capabilities.contains(.allowsReading))
        #expect(item.capabilities.contains(.allowsDeleting))
    }

    @Test func usesChildParentIdentifier() {
        let parent = DriveItemID()
        let item = ProviderItem(
            driveItem: DriveItem(
                parentID: parent,
                kind: .file,
                name: "a.txt",
                contentVersion: VersionToken(rawValue: 1),
                metadataVersion: VersionToken(rawValue: 2)
            )
        )
        #expect(item.parentItemIdentifier.rawValue == parent.rawValue.description)
    }

    @Test func contentAndMetadataVersionsDiffer() {
        let item = ProviderItem(driveItem: driveItem())
        #expect(item.itemVersion.contentVersion != item.itemVersion.metadataVersion)
    }

    @Test func directoryMapsToFolderAndEnumeratingCapability() {
        let item = ProviderItem(driveItem: driveItem(kind: .directory, name: "Folder", mimeType: nil, size: nil))
        #expect(item.contentType == .folder)
        #expect(item.capabilities.contains(.allowsContentEnumerating))
    }

    @Test func tombstonedItemIsNotDeletable() {
        let item = ProviderItem(driveItem: driveItem(status: .tombstoned))
        #expect(!item.capabilities.contains(.allowsDeleting))
    }

    @Test func rootItemIsItsOwnParent() {
        let root = RootProviderItem(displayName: "OrcaDrive")
        #expect(root.itemIdentifier == .rootContainer)
        #expect(root.parentItemIdentifier == .rootContainer)
        #expect(root.contentType == .folder)
    }
}

struct SyncAnchorCodecTests {
    @Test func anchorRoundTrip() {
        let encoded = AnchorCodec.encode(sequence: 42)
        #expect(AnchorCodec.decode(encoded) == 42)
    }

    @Test func invalidAnchorsAreRejected() {
        #expect(AnchorCodec.decode(NSFileProviderSyncAnchor(rawValue: Data("garbage".utf8))) == nil)
        #expect(AnchorCodec.decode(NSFileProviderSyncAnchor(rawValue: Data("a1:not-a-number".utf8))) == nil)
    }

    @Test func pageRoundTrip() {
        let encoded = PageCodec.encode(cursor: "some-item")
        #expect(PageCodec.decode(encoded) == "some-item")
        #expect(PageCodec.decode(NSFileProviderPage(rawValue: Data("other".utf8))) == nil)
    }
}
