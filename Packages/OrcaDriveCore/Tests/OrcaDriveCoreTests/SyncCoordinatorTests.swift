import ApplicationServices
import Domain
import Foundation
import IndexStore
import Testing

@testable import TelegramCore

struct SyncCoordinatorTests {
    private let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 100))

    private struct Device {
        let repository: InMemoryIndexRepository
        let store: OrcaIndexStore
        let coordinator: SyncCoordinator
        let rootID: DriveItemID
    }

    private func makeDevice(
        transport: InMemoryTelegramTransport,
        rootID: DriveItemID
    ) async throws -> Device {
        let repository = InMemoryIndexRepository()
        let store = OrcaIndexStore(
            peer: peer,
            discovery: TransportBackedDiscovery(transport: transport),
            transport: transport,
            deviceID: DriveDeviceID()
        )
        let coordinator = SyncCoordinator(
            repository: repository, remoteIndex: store, conflicts: repository, baseStore: repository
        )
        let root = DriveItem(
            id: rootID, kind: .directory, name: "Root",
            contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
        )
        try await repository.upsert(root)
        return Device(repository: repository, store: store, coordinator: coordinator, rootID: rootID)
    }

    private func file(
        id: DriveItemID = DriveItemID(),
        parent: DriveItemID,
        name: String,
        contentVersion: Int64 = 1
    ) -> DriveItem {
        DriveItem(
            id: id, parentID: parent, kind: .file, name: name,
            contentVersion: VersionToken(rawValue: contentVersion),
            metadataVersion: VersionToken(rawValue: contentVersion)
        )
    }

    @Test func remoteItemsAreAdopted() async throws {
        let transport = InMemoryTelegramTransport()
        let rootID = DriveItemID()
        let deviceA = try await makeDevice(transport: transport, rootID: rootID)
        let deviceB = try await makeDevice(transport: transport, rootID: rootID)

        let item = file(parent: deviceA.rootID, name: "from-a.txt")
        try await deviceA.repository.upsert(item)
        _ = try await deviceA.coordinator.synchronize(rootItemID: deviceA.rootID)

        let outcome = try await deviceB.coordinator.synchronize(rootItemID: deviceB.rootID)
        #expect(outcome.adopted == 1)
        #expect(try await deviceB.repository.item(id: item.id)?.name == "from-a.txt")
    }

    @Test func noChangeDoesNotPublishANewRevision() async throws {
        let transport = InMemoryTelegramTransport()
        let device = try await makeDevice(transport: transport, rootID: DriveItemID())

        // First sync publishes the local root.
        let first = try await device.coordinator.synchronize(rootItemID: device.rootID)
        #expect(first.published)

        // Second sync has nothing to do.
        let second = try await device.coordinator.synchronize(rootItemID: device.rootID)
        #expect(!second.published)
        #expect(second.publishedRevision == first.publishedRevision)
    }

    @Test func baseEnablesAutomaticMergeOfIndependentEdits() async throws {
        let transport = InMemoryTelegramTransport()
        let rootID = DriveItemID()
        let deviceA = try await makeDevice(transport: transport, rootID: rootID)
        let deviceB = try await makeDevice(transport: transport, rootID: rootID)

        let shared = file(parent: rootID, name: "shared.txt")
        try await deviceA.repository.upsert(shared)
        let first = try await deviceA.coordinator.synchronize(rootItemID: rootID)

        // B adopts the item and stores the same base revision.
        _ = try await deviceB.coordinator.synchronize(rootItemID: rootID)
        #expect(try await deviceB.repository.base(for: rootID)?.revision == first.publishedRevision)

        // A renames; B only reads the change.
        var localA = try #require(try await deviceA.repository.item(id: shared.id))
        localA.name = "renamed-by-a.txt"
        try await deviceA.repository.upsert(localA)
        _ = try await deviceA.coordinator.synchronize(rootItemID: rootID)

        let outcome = try await deviceB.coordinator.synchronize(rootItemID: rootID)
        #expect(outcome.conflicts == 0)
        #expect(try await deviceB.repository.item(id: shared.id)?.name == "renamed-by-a.txt")
    }

    @Test func concurrentEditsBecomeConflictsNotOverwrites() async throws {
        let transport = InMemoryTelegramTransport()
        let rootID = DriveItemID()
        let deviceA = try await makeDevice(transport: transport, rootID: rootID)
        let deviceB = try await makeDevice(transport: transport, rootID: rootID)

        let shared = file(parent: deviceA.rootID, name: "shared.txt")
        try await deviceA.repository.upsert(shared)
        _ = try await deviceA.coordinator.synchronize(rootItemID: deviceA.rootID)

        // B adopts it, then both devices rename it differently.
        _ = try await deviceB.coordinator.synchronize(rootItemID: deviceB.rootID)
        var localB = try #require(try await deviceB.repository.item(id: shared.id))
        localB.name = "from-b.txt"
        try await deviceB.repository.upsert(localB)
        _ = try await deviceB.coordinator.synchronize(rootItemID: deviceB.rootID)

        var localA = try #require(try await deviceA.repository.item(id: shared.id))
        localA.name = "from-a.txt"
        try await deviceA.repository.upsert(localA)
        let outcome = try await deviceA.coordinator.synchronize(rootItemID: deviceA.rootID)

        #expect(outcome.conflicts == 1)
        // Local value is kept; nothing was silently overwritten.
        #expect(try await deviceA.repository.item(id: shared.id)?.name == "from-a.txt")
        let pending = try await deviceA.repository.conflicts(includeResolved: false)
        #expect(pending.count == 1)
    }
}
