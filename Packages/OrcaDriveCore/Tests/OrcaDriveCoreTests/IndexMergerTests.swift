import Domain
import Foundation
import SyncEngine
import Testing

struct IndexMergerTests {
    private let merger = IndexMerger()
    private let id = DriveItemID()

    private func item(
        name: String,
        parent: DriveItemID? = nil,
        contentVersion: Int64 = 1,
        status: ItemSyncStatus = .current
    ) -> DriveItem {
        DriveItem(
            id: id,
            parentID: parent,
            kind: .file,
            name: name,
            contentVersion: VersionToken(rawValue: contentVersion),
            metadataVersion: VersionToken(rawValue: contentVersion),
            status: status
        )
    }

    @Test func localOnlyChangeIsKept() {
        let base = item(name: "a.txt")
        let local = item(name: "renamed.txt")
        let outcome = merger.merge(base: base, local: local, remote: base)
        guard case .merged(let merged) = outcome else {
            Issue.record("Expected merged outcome")
            return
        }
        #expect(merged.name == "renamed.txt")
    }

    @Test func remoteOnlyChangeIsAdopted() {
        let base = item(name: "a.txt")
        let remote = item(name: "remote.txt")
        let outcome = merger.merge(base: base, local: base, remote: remote)
        guard case .merged(let merged) = outcome else {
            Issue.record("Expected merged outcome")
            return
        }
        #expect(merged.name == "remote.txt")
    }

    @Test func independentChangesAreBothMerged() {
        let base = item(name: "a.txt")
        let local = item(name: "a.txt", parent: DriveItemID())
        let remote = item(name: "remote.txt")
        let outcome = merger.merge(base: base, local: local, remote: remote)
        guard case .merged(let merged) = outcome else {
            Issue.record("Expected merged outcome")
            return
        }
        #expect(merged.name == "remote.txt")
        #expect(merged.parentID == local.parentID)
    }

    @Test func identicalChangesMerge() {
        let base = item(name: "a.txt")
        let changed = item(name: "same.txt")
        let outcome = merger.merge(base: base, local: changed, remote: changed)
        guard case .merged(let merged) = outcome else {
            Issue.record("Expected merged outcome")
            return
        }
        #expect(merged.name == "same.txt")
    }

    @Test func conflictingRenameIsReportedNotOverwritten() {
        let base = item(name: "a.txt")
        let local = item(name: "local.txt")
        let remote = item(name: "remote.txt")
        let outcome = merger.merge(base: base, local: local, remote: remote)
        guard case .conflict(let conflict) = outcome else {
            Issue.record("Expected conflict outcome")
            return
        }
        #expect(conflict.fields == ["name"])
        #expect(conflict.local.name == "local.txt")
        #expect(conflict.remote.name == "remote.txt")
    }

    @Test func deleteVersusUnchangedDeletes() {
        let base = item(name: "a.txt")
        let local = item(name: "a.txt", status: .tombstoned)
        let outcome = merger.merge(base: base, local: local, remote: base)
        guard case .merged(let merged) = outcome else {
            Issue.record("Expected merged outcome")
            return
        }
        #expect(merged.status == .tombstoned)
    }

    @Test func deleteVersusModifyIsAConflict() {
        let base = item(name: "a.txt")
        let local = item(name: "a.txt", status: .tombstoned)
        let remote = item(name: "edited.txt")
        let outcome = merger.merge(base: base, local: local, remote: remote)
        guard case .conflict(let conflict) = outcome else {
            Issue.record("Expected conflict outcome")
            return
        }
        #expect(conflict.fields.contains("status"))
    }
}
