import ApplicationServices
import Domain
import FileProvider
import Foundation
import IndexStore
import TelegramCore
import Testing
import TransferEngine

@testable import FileProviderAdapter

// MARK: - Test doubles

private struct WaitTimeout: Error {}

private func waitUntil(_ condition: @escaping @Sendable () -> Bool) async throws {
    for _ in 0..<10_000 {
        if condition() {
            return
        }
        await Task.yield()
    }
    throw WaitTimeout()
}

private final class EnumerationObserver: NSObject, NSFileProviderEnumerationObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var storedItems: [NSFileProviderItem] = []
    private var finishedPage: NSFileProviderPage?
    private var storedError: Error?
    private var done = false

    func didEnumerate(_ updatedItems: [NSFileProviderItem]) {
        lock.lock()
        defer { lock.unlock() }
        storedItems.append(contentsOf: updatedItems)
    }

    func finishEnumerating(upTo nextPage: NSFileProviderPage?) {
        lock.lock()
        defer { lock.unlock() }
        finishedPage = nextPage
        done = true
    }

    func finishEnumeratingWithError(_ error: Error) {
        lock.lock()
        defer { lock.unlock() }
        storedError = error
        done = true
    }

    var items: [NSFileProviderItem] {
        lock.lock()
        defer { lock.unlock() }
        return storedItems
    }

    var page: NSFileProviderPage? {
        lock.lock()
        defer { lock.unlock() }
        return finishedPage
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }

    var isDone: Bool {
        lock.lock()
        defer { lock.unlock() }
        return done
    }
}

private final class ChangeObserver: NSObject, NSFileProviderChangeObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var storedUpdated: [NSFileProviderItem] = []
    private var storedDeleted: [NSFileProviderItemIdentifier] = []
    private var storedAnchor: NSFileProviderSyncAnchor?
    private var storedMoreComing = false
    private var storedError: Error?
    private var done = false

    func didUpdate(_ updatedItems: [NSFileProviderItem]) {
        lock.lock()
        defer { lock.unlock() }
        storedUpdated.append(contentsOf: updatedItems)
    }

    func didDeleteItems(withIdentifiers deletedItemIdentifiers: [NSFileProviderItemIdentifier]) {
        lock.lock()
        defer { lock.unlock() }
        storedDeleted.append(contentsOf: deletedItemIdentifiers)
    }

    func finishEnumeratingChanges(upTo anchor: NSFileProviderSyncAnchor, moreComing: Bool) {
        lock.lock()
        defer { lock.unlock() }
        storedAnchor = anchor
        storedMoreComing = moreComing
        done = true
    }

    func finishEnumeratingWithError(_ error: Error) {
        lock.lock()
        defer { lock.unlock() }
        storedError = error
        done = true
    }

    var updated: [NSFileProviderItem] {
        lock.lock()
        defer { lock.unlock() }
        return storedUpdated
    }

    var deleted: [NSFileProviderItemIdentifier] {
        lock.lock()
        defer { lock.unlock() }
        return storedDeleted
    }

    var anchor: NSFileProviderSyncAnchor? {
        lock.lock()
        defer { lock.unlock() }
        return storedAnchor
    }

    var moreComing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedMoreComing
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }

    var isDone: Bool {
        lock.lock()
        defer { lock.unlock() }
        return done
    }
}

// MARK: - Fixtures

private struct Fixture {
    let services: ExtensionServices
    let repository: InMemoryIndexRepository
    let transport: InMemoryTelegramTransport
    let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 777))

    init(partSize: Int64 = 16) async throws {
        let transport = InMemoryTelegramTransport()
        let repository = InMemoryIndexRepository()
        let remoteIndex = InMemoryRemoteIndexStore()
        let rootID = DriveItemID()
        try await repository.upsert(
            DriveItem(
                id: rootID, kind: .directory, name: "Root",
                contentVersion: VersionToken(rawValue: 0), metadataVersion: VersionToken(rawValue: 0)
            )
        )
        let useCase = FileUseCase(
            repository: repository,
            journal: repository,
            remoteIndex: remoteIndex,
            transport: transport,
            planner: try PartPlanner(maxPartSize: partSize),
            rootItemID: rootID,
            rootPeer: PeerIdentity(peerID: RemotePeerID(rawValue: 777)),
            payloadBuilder: OpaqueJSONIndexBuilder()
        )
        self.transport = transport
        self.repository = repository
        self.services = ExtensionServices(
            repository: repository,
            changeLog: repository,
            content: useCase
        )
    }
}

private func makeDomain() -> NSFileProviderDomain {
    NSFileProviderDomain(
        identifier: NSFileProviderDomainIdentifier(rawValue: "test-domain"),
        displayName: "Test Domain"
    )
}

// MARK: - Tests

struct FileProviderEnumerationTests {
    @Test func enumeratesChildrenInPages() async throws {
        let fixture = try await Fixture()
        let parent = DriveItemID()
        for name in ["a.txt", "b.txt", "c.txt"] {
            try await fixture.repository.upsert(
                DriveItem(
                    parentID: parent,
                    kind: .file,
                    name: name,
                    contentVersion: VersionToken(rawValue: 1),
                    metadataVersion: VersionToken(rawValue: 1)
                )
            )
        }

        let enumerator = DirectoryEnumerator(
            containerID: parent, mode: .directory, services: fixture.services, pageSize: 2
        )

        let firstPage = EnumerationObserver()
        enumerator.enumerateItems(for: firstPage, startingAt: NSFileProviderPage(rawValue: Data()))
        try await waitUntil { firstPage.isDone }
        #expect(firstPage.items.count == 2)
        #expect(firstPage.error == nil)
        let nextPage = try #require(firstPage.page)

        let secondPage = EnumerationObserver()
        enumerator.enumerateItems(for: secondPage, startingAt: nextPage)
        try await waitUntil { secondPage.isDone }
        #expect(secondPage.items.count == 1)
        #expect(secondPage.page == nil)
    }

    @Test func workingSetEnumeratesDurableChanges() async throws {
        let fixture = try await Fixture()
        let itemA = DriveItem(
            kind: .file, name: "a.txt",
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        let itemB = DriveItem(
            kind: .file, name: "b.txt",
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        try await fixture.repository.upsert(itemA)
        try await fixture.repository.upsert(itemB)

        var tombstoned = itemA
        tombstoned.status = .tombstoned
        try await fixture.repository.upsert(tombstoned)

        let enumerator = DirectoryEnumerator(
            containerID: nil, mode: .workingSet, services: fixture.services, pageSize: 10
        )
        let observer = ChangeObserver()
        enumerator.enumerateChanges(for: observer, from: AnchorCodec.encode(sequence: 0))
        try await waitUntil { observer.isDone }

        #expect(observer.error == nil)
        // Sequence 1 is the seeded root directory; 2 = A, 3 = B, 4 = A tombstoned.
        #expect(observer.updated.map(\.filename) == ["Root", "b.txt"])
        #expect(observer.deleted.map(\.rawValue) == [itemA.id.rawValue.description])
        #expect(observer.moreComing == false)
        #expect(observer.anchor == AnchorCodec.encode(sequence: 4))
    }

    @Test func changeEnumerationHonorsPageLimit() async throws {
        let fixture = try await Fixture()
        for name in ["a.txt", "b.txt", "c.txt"] {
            try await fixture.repository.upsert(
                DriveItem(
                    kind: .file, name: name,
                    contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
                )
            )
        }

        let enumerator = DirectoryEnumerator(
            containerID: nil, mode: .workingSet, services: fixture.services, pageSize: 2
        )
        let observer = ChangeObserver()
        enumerator.enumerateChanges(for: observer, from: AnchorCodec.encode(sequence: 0))
        try await waitUntil { observer.isDone }

        #expect(observer.updated.count == 2)
        #expect(observer.moreComing == true)
        #expect(observer.anchor == AnchorCodec.encode(sequence: 2))
    }

    @Test func invalidAnchorExpires() async throws {
        let fixture = try await Fixture()
        let enumerator = DirectoryEnumerator(
            containerID: nil, mode: .workingSet, services: fixture.services
        )
        let observer = ChangeObserver()
        enumerator.enumerateChanges(
            for: observer, from: NSFileProviderSyncAnchor(rawValue: Data("bad".utf8))
        )
        try await waitUntil { observer.isDone }
        let error = try #require(observer.error as NSError?)
        #expect(error.domain == NSFileProviderErrorDomain)
        #expect(error.code == NSFileProviderError.syncAnchorExpired.rawValue)
    }
}

struct FileProviderExtensionTests {
    @Test func looksUpRootAndItem() async throws {
        let fixture = try await Fixture()
        let item = DriveItem(
            kind: .file, name: "hello.txt",
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        try await fixture.repository.upsert(item)

        let provider = DriveFileProviderExtension(domain: makeDomain(), services: fixture.services)

        let rootResult = ResultBox<(NSFileProviderItem?, Error?)>()
        _ = provider.item(for: .rootContainer, request: NSFileProviderRequest()) { item, error in
            rootResult.set((item, error))
        }
        try await waitUntil { rootResult.value != nil }
        let root = try #require(rootResult.value?.0)
        #expect(root.itemIdentifier == .rootContainer)

        let itemResult = ResultBox<(NSFileProviderItem?, Error?)>()
        _ = provider.item(
            for: NSFileProviderItemIdentifier(item.id.rawValue.description),
            request: NSFileProviderRequest()
        ) { fetched, error in
            itemResult.set((fetched, error))
        }
        try await waitUntil { itemResult.value != nil }
        #expect(itemResult.value?.0?.filename == "hello.txt")
    }

    @Test func unknownItemReportsNoSuchItem() async throws {
        let fixture = try await Fixture()
        let provider = DriveFileProviderExtension(domain: makeDomain(), services: fixture.services)

        let result = ResultBox<(NSFileProviderItem?, Error?)>()
        _ = provider.item(
            for: NSFileProviderItemIdentifier(DriveItemID().rawValue.description), request: NSFileProviderRequest()
        ) { item, error in
            result.set((item, error))
        }
        try await waitUntil { result.value != nil }
        let error = try #require(result.value?.1 as NSError?)
        #expect(error.code == NSFileProviderError.noSuchItem.rawValue)
    }

    @Test func renamesItemThroughModify() async throws {
        let fixture = try await Fixture()
        let original = DriveItem(
            kind: .file, name: "old.txt", logicalSize: 3,
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        try await fixture.repository.upsert(original)
        let provider = DriveFileProviderExtension(domain: makeDomain(), services: fixture.services)

        var wanted = original
        wanted.name = "new.txt"
        let template = ProviderItem(driveItem: wanted)

        let result = ResultBox<(NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?)>()
        _ = provider.modifyItem(
            template,
            baseVersion: template.itemVersion,
            changedFields: .filename,
            contents: nil,
            options: [],
            request: NSFileProviderRequest()
        ) { item, fields, fetch, error in
            result.set((item, fields, fetch, error))
        }
        try await waitUntil { result.value != nil }

        #expect(result.value?.3 == nil)
        #expect(result.value?.0?.filename == "new.txt")
        let stored = try #require(try await fixture.repository.item(id: original.id))
        #expect(stored.name == "new.txt")
    }

    @Test func createsFileThroughUseCase() async throws {
        let fixture = try await Fixture()
        let provider = DriveFileProviderExtension(domain: makeDomain(), services: fixture.services)

        let source = FileManager.default.temporaryDirectory.appendingPathComponent(ULID.generate().description)
        defer { try? FileManager.default.removeItem(at: source) }
        let bytes = Data((0..<40).map { UInt8($0) })
        try bytes.write(to: source)

        let template = ProviderItem(
            driveItem: DriveItem(
                kind: .file, name: "upload.bin", contentType: "application/octet-stream",
                contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
            )
        )

        let result = ResultBox<(NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?)>()
        _ = provider.createItem(
            basedOn: template,
            fields: [],
            contents: source,
            options: [],
            request: NSFileProviderRequest()
        ) { item, fields, fetch, error in
            result.set((item, fields, fetch, error))
        }
        try await waitUntil { result.value != nil }

        #expect(result.value?.3 == nil)
        let created = try #require(result.value?.0 as? ProviderItem)
        #expect(created.driveItem.remoteParts.count == 3)
        let stored = try #require(try await fixture.repository.item(id: created.driveItem.id))
        #expect(stored.logicalSize == 40)
    }
}

/// Minimal thread-safe once box for callback results.
private final class ResultBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?

    func set(_ value: Value) {
        lock.lock()
        defer { lock.unlock() }
        stored = value
    }

    var value: Value? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
