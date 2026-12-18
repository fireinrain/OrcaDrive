import ApplicationServices
import Domain
import FileProvider
import Foundation
import IndexStore
import SharedContracts
import UniformTypeIdentifiers

/// Principal class of the File Provider extension.
///
/// The system instantiates this class from the appex Info.plist with no
/// arguments beyond the domain. Services are injected through
/// `ExtensionServiceRegistry` by the appex process at startup.
///
/// Every asynchronous callback path boxes the legacy completion handler and
/// runs on a structured `Task`; no TDLib or database object crosses the
/// callback boundary.
open class DriveFileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    private let domain: NSFileProviderDomain
    private let services: ExtensionServices?
    private let startupError: DriveError?

    public required init(domain: NSFileProviderDomain) {
        var services: ExtensionServices?
        var startupError: DriveError?
        do {
            services = try ExtensionServiceRegistry.shared.make()
        } catch let error as DriveError {
            startupError = error
        } catch {
            startupError = .unknown
        }
        self.domain = domain
        self.services = services
        self.startupError = startupError
        super.init()
    }

    /// Test seam; production instances come from the system.
    init(domain: NSFileProviderDomain, services: ExtensionServices?) {
        self.domain = domain
        self.services = services
        self.startupError = nil
        super.init()
    }

    /// Distinguishes startup failures instead of always reporting
    /// "not authenticated".
    private func startupProviderError() -> Error {
        switch startupError {
        case .databaseFailure:
            return ProviderErrorMapping.providerError(.noSuchItem)
        case .agentUnavailable:
            return ProviderErrorMapping.providerError(.serverUnreachable)
        default:
            return ProviderErrorMapping.providerError(.notAuthenticated)
        }
    }

    public func invalidate() {
        // Nothing is retained beyond the injected services.
    }

    // MARK: - Item metadata

    public func item(
        for identifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        guard let services else {
            completionHandler(nil, startupProviderError())
            return progress
        }

        let box = CallbackBox(completionHandler)
        let repository = services.repository
        let rootDisplayName = domain.displayName
        Log.debug(.providerEnumeration, "item(for:) \(identifier.rawValue)")

        let task = Task {
            do {
                if identifier == .rootContainer {
                    box.value(RootProviderItem(displayName: rootDisplayName), nil)
                    return
                }
                if identifier == .trashContainer {
                    box.value(TrashProviderItem(), nil)
                    return
                }
                guard identifier != .workingSet,
                    let uuid = ULID(identifier.rawValue)
                else {
                    throw ProviderErrorMapping.providerError(.noSuchItem)
                }
                guard let driveItem = try await repository.item(id: DriveItemID(rawValue: uuid)) else {
                    throw ProviderErrorMapping.providerError(.noSuchItem)
                }
                box.value(ProviderItem(driveItem: driveItem), nil)
            } catch {
                Log.error(
                    .providerEnumeration,
                    "item(for:) failed: \(String(describing: error))"
                )
                box.value(nil, ProviderErrorMapping.map(error))
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    // MARK: - Content

    public func fetchContents(
        for itemIdentifier: NSFileProviderItemIdentifier,
        version requestedVersion: NSFileProviderItemVersion?,
        request: NSFileProviderRequest,
        completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        Log.info(.providerContent, "fetchContents \(itemIdentifier.rawValue)")
        guard let services else {
            Log.error(.providerContent, "fetchContents: services unavailable")
            completionHandler(nil, nil, startupProviderError())
            return progress
        }
        guard let manager = NSFileProviderManager(for: domain),
            let temporaryDirectory = try? manager.temporaryDirectoryURL()
        else {
            completionHandler(nil, nil, ProviderErrorMapping.providerError(.serverUnreachable))
            return progress
        }

        let box = CallbackBox(completionHandler)
        let repository = services.repository
        let content = services.content

        let task = Task {
            do {
                guard let uuid = ULID(itemIdentifier.rawValue) else {
                    throw ProviderErrorMapping.providerError(.noSuchItem)
                }
                let itemID = DriveItemID(rawValue: uuid)
                guard let stored = try await repository.item(id: itemID) else {
                    throw ProviderErrorMapping.providerError(.noSuchItem)
                }
                let size = stored.logicalSize ?? 0
                let data = try await content.fetchRange(
                    itemID: itemID, range: try ByteRange(offset: 0, length: size)
                )
                let destination = temporaryDirectory.appendingPathComponent(ULID.generate().description)
                try data.write(to: destination, options: .atomic)
                box.value(destination, ProviderItem(driveItem: stored), nil)
            } catch {
                Log.error(.providerContent, "fetchContents failed: \(String(describing: error))")
                box.value(nil, nil, ProviderErrorMapping.map(error))
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    // MARK: - Mutations

    public func createItem(
        basedOn itemTemplate: NSFileProviderItem,
        fields: NSFileProviderItemFields,
        contents newContents: URL?,
        options: NSFileProviderCreateItemOptions,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        Log.info(.providerContent, "createItem \(itemTemplate.filename)")
        guard let services else {
            Log.error(.providerContent, "createItem: services unavailable")
            completionHandler(nil, [], false, startupProviderError())
            return progress
        }

        let parentID: DriveItemID?
        if itemTemplate.parentItemIdentifier == .rootContainer {
            parentID = nil
        } else if let uuid = ULID(itemTemplate.parentItemIdentifier.rawValue) {
            parentID = DriveItemID(rawValue: uuid)
        } else {
            completionHandler(nil, [], false, ProviderErrorMapping.providerError(.noSuchItem))
            return progress
        }

        let box = CallbackBox(completionHandler)
        let content = services.content
        let name = itemTemplate.filename
        let contentType = itemTemplate.contentType
        let isDirectory = contentType?.conforms(to: .folder) ?? false
        let mimeType = contentType?.preferredMIMEType

        let task = Task {
            do {
                if isDirectory {
                    let item = try await content.createDirectory(parentID: parentID, name: name)
                    box.value(ProviderItem(driveItem: item), [], false, nil)
                    return
                }
                guard let newContents else {
                    throw NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError)
                }
                let item = try await content.createFile(
                    parentID: parentID, name: name, sourceURL: newContents, contentType: mimeType
                )
                box.value(ProviderItem(driveItem: item), [], false, nil)
            } catch {
                Log.error(.providerContent, "createItem failed: \(String(describing: error))")
                box.value(nil, [], false, ProviderErrorMapping.map(error))
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    public func modifyItem(
        _ item: NSFileProviderItem,
        baseVersion version: NSFileProviderItemVersion,
        changedFields: NSFileProviderItemFields,
        contents newContents: URL?,
        options: NSFileProviderModifyItemOptions,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        Log.info(.providerContent, "modifyItem \(item.itemIdentifier.rawValue) fields=\(changedFields.rawValue)")
        guard let services else {
            Log.error(.providerContent, "modifyItem: services unavailable")
            completionHandler(nil, changedFields, false, startupProviderError())
            return progress
        }
        guard let uuid = ULID(item.itemIdentifier.rawValue) else {
            completionHandler(nil, changedFields, false, ProviderErrorMapping.providerError(.noSuchItem))
            return progress
        }

        let wantsRename = changedFields.contains(.filename)
        let wantsMove = changedFields.contains(.parentItemIdentifier)
        let wantsContent = changedFields.contains(.contents) || newContents != nil
        guard wantsRename || wantsMove || wantsContent else {
            completionHandler(item, [], false, nil)
            return progress
        }

        let newParentID: DriveItemID?
        if item.parentItemIdentifier == .rootContainer {
            newParentID = nil
        } else if let parentUUID = ULID(item.parentItemIdentifier.rawValue) {
            newParentID = DriveItemID(rawValue: parentUUID)
        } else {
            completionHandler(nil, changedFields, false, ProviderErrorMapping.providerError(.noSuchItem))
            return progress
        }

        let box = CallbackBox(completionHandler)
        let content = services.content
        let itemID = DriveItemID(rawValue: uuid)
        let newName = item.filename
        let contentType = item.contentType?.preferredMIMEType
        let sourceURL = newContents

        let task = Task {
            do {
                var updated: DriveItem?
                if wantsRename {
                    updated = try await content.renameItem(id: itemID, newName: newName)
                }
                if wantsMove {
                    updated = try await content.moveItem(id: itemID, newParentID: newParentID)
                }
                if wantsContent, let sourceURL {
                    // Skeleton: bounded streaming replaces this read later.
                    let data = try Data(contentsOf: sourceURL)
                    updated = try await content.replaceContents(
                        id: itemID, contents: data, contentType: contentType
                    )
                }
                guard let updated else {
                    throw DriveError.operationNotSupported
                }
                box.value(ProviderItem(driveItem: updated), [], false, nil)
            } catch {
                Log.error(.providerContent, "modifyItem failed: \(String(describing: error))")
                box.value(nil, changedFields, false, ProviderErrorMapping.map(error))
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    public func deleteItem(
        identifier: NSFileProviderItemIdentifier,
        baseVersion version: NSFileProviderItemVersion,
        options: NSFileProviderDeleteItemOptions,
        request: NSFileProviderRequest,
        completionHandler: @escaping (Error?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        Log.info(.providerContent, "deleteItem \(identifier.rawValue)")
        guard let services else {
            Log.error(.providerContent, "deleteItem: services unavailable")
            completionHandler(startupProviderError())
            return progress
        }
        guard let uuid = ULID(identifier.rawValue) else {
            completionHandler(ProviderErrorMapping.providerError(.noSuchItem))
            return progress
        }

        let box = CallbackBox(completionHandler)
        let content = services.content
        let itemID = DriveItemID(rawValue: uuid)

        let task = Task {
            do {
                // TODO: recursive deletes must enumerate descendants first.
                try await content.deleteItem(id: itemID)
                box.value(nil)
            } catch {
                Log.error(.providerContent, "deleteItem failed: \(String(describing: error))")
                box.value(ProviderErrorMapping.map(error))
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    // MARK: - Enumeration

    public func enumerator(
        for containerItemIdentifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest
    ) throws -> NSFileProviderEnumerator {
        guard let services else {
            throw startupProviderError()
        }
        Log.debug(.providerEnumeration, "enumerator(for:) \(containerItemIdentifier.rawValue)")
        if containerItemIdentifier == .workingSet {
            return DirectoryEnumerator(containerID: nil, mode: .workingSet, services: services)
        }
        if containerItemIdentifier == .trashContainer {
            return EmptyEnumerator()
        }
        if containerItemIdentifier == .rootContainer {
            return DirectoryEnumerator(containerID: nil, mode: .directory, services: services)
        }
        guard let uuid = ULID(containerItemIdentifier.rawValue) else {
            throw ProviderErrorMapping.providerError(.noSuchItem)
        }
        return DirectoryEnumerator(
            containerID: DriveItemID(rawValue: uuid), mode: .directory, services: services
        )
    }
}

// MARK: - Partial content fetching (macOS 12.3+, verified in the target SDK)

@available(macOS 12.3, *)
extension DriveFileProviderExtension: NSFileProviderPartialContentFetching {
    public func fetchPartialContents(
        for itemIdentifier: NSFileProviderItemIdentifier,
        version requestedVersion: NSFileProviderItemVersion,
        request: NSFileProviderRequest,
        minimalRange: NSRange,
        aligningTo alignment: Int,
        options: NSFileProviderFetchContentsOptions,
        completionHandler: @escaping (URL?, NSFileProviderItem?, NSRange, NSFileProviderMaterializationFlags, Error?) ->
            Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        guard let services else {
            completionHandler(
                nil, nil, NSRange(location: 0, length: 0), [], startupProviderError())
            return progress
        }
        guard let manager = NSFileProviderManager(for: domain),
            let temporaryDirectory = try? manager.temporaryDirectoryURL()
        else {
            completionHandler(
                nil, nil, NSRange(location: 0, length: 0), [], ProviderErrorMapping.providerError(.serverUnreachable))
            return progress
        }

        let box = CallbackBox(completionHandler)
        let repository = services.repository
        let content = services.content
        let requestedStart = minimalRange.location
        let requestedLength = minimalRange.length
        let alignmentValue = alignment

        let task = Task {
            do {
                guard requestedStart >= 0, requestedLength >= 0,
                    let rangeStart = Int64(exactly: requestedStart),
                    let rangeLength = Int64(exactly: requestedLength),
                    rangeStart <= Int64.max - rangeLength,
                    let uuid = ULID(itemIdentifier.rawValue)
                else {
                    throw ProviderErrorMapping.providerError(.noSuchItem)
                }
                let itemID = DriveItemID(rawValue: uuid)
                guard let stored = try await repository.item(id: itemID) else {
                    throw ProviderErrorMapping.providerError(.noSuchItem)
                }
                let fileSize = stored.logicalSize ?? 0
                let rangeEnd = rangeStart + rangeLength
                guard rangeEnd <= fileSize else {
                    throw ProviderErrorMapping.providerError(.versionNoLongerAvailable)
                }

                let align = max(0, Int64(alignmentValue))
                let alignedStart = align > 0 ? (rangeStart / align) * align : rangeStart
                var alignedEnd = align > 0 ? rangeEnd : rangeEnd
                if align > 0 {
                    let (rounded, overflow) = rangeEnd.addingReportingOverflow(align - 1)
                    alignedEnd = overflow ? fileSize : min(fileSize, ((rounded) / align) * align)
                }
                alignedEnd = min(alignedEnd, fileSize)
                guard alignedStart <= rangeStart, alignedEnd >= rangeEnd else {
                    throw ProviderErrorMapping.providerError(.versionNoLongerAvailable)
                }

                let byteRange = try ByteRange(offset: alignedStart, length: alignedEnd - alignedStart)
                let data = try await content.fetchRange(itemID: itemID, range: byteRange)

                let destination = temporaryDirectory.appendingPathComponent(ULID.generate().description)
                guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                    throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError)
                }
                let handle = try FileHandle(forWritingTo: destination)
                do {
                    try handle.truncate(atOffset: UInt64(fileSize))
                    try handle.seek(toOffset: UInt64(alignedStart))
                    try handle.write(contentsOf: data)
                    try handle.close()
                } catch {
                    try? handle.close()
                    throw error
                }

                box.value(
                    destination,
                    ProviderItem(driveItem: stored),
                    NSRange(location: Int(alignedStart), length: Int(alignedEnd - alignedStart)),
                    [],
                    nil
                )
            } catch {
                box.value(nil, nil, NSRange(location: 0, length: 0), [], ProviderErrorMapping.map(error))
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }
}
