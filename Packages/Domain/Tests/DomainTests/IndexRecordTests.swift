import Domain
import Foundation
import Testing

struct IndexRecordTests {
    private func makeRecord(
        capabilities: Set<String> = [],
        baseRevision: Int64 = 0,
        revision: Int64 = 1,
        previousHash: Data? = nil,
        payload: IndexPayload = .init(type: "futureType", body: .object(["a": .integer(1)])),
        extensionFields: [String: JSONValue] = [:]
    ) -> IndexRecord {
        IndexRecord(
            capabilities: capabilities,
            deviceID: DriveDeviceID(),
            deviceSequence: 1,
            baseRevision: baseRevision,
            revision: revision,
            previousHash: previousHash,
            payload: payload,
            extensionFields: extensionFields
        )
    }

    @Test func roundTripsWithUnknownExtensionsAndPayloads() throws {
        let record = makeRecord(
            capabilities: ["parts-v2", "future-cap"],
            extensionFields: ["future": .array([.string("x")])]
        )
        let decoded = try JSONDecoder().decode(IndexRecord.self, from: JSONEncoder().encode(record))

        #expect(decoded == record)
        #expect(decoded.payload.type == "futureType")
        #expect(decoded.extensionFields["future"] == .array([.string("x")]))
        #expect(decoded.capabilities.contains("future-cap"))
    }

    @Test func rejectsForeignMagic() {
        let json = Data(
            #"""
            {"magic":"NOPE","protocol":1,"schema":1,"minReader":1,"capabilities":[],
             "device":"01ARZ3NDEKTSV4RRFFQ69G5FAV","deviceSeq":1,"baseRevision":0,"revision":1,
             "payload":{"type":"remove","itemID":"01ARZ3NDEKTSV4RRFFQ69G5FAV"},"ext":{}}
            """#.utf8
        )
        #expect(throws: IndexProtocolError.invalidMagic) {
            _ = try JSONDecoder().decode(IndexRecord.self, from: json)
        }
    }

    @Test func validatesProtocolAndReaderVersions() throws {
        var record = makeRecord()
        try record.validate(previous: nil)

        record.minReader = 99
        #expect(throws: IndexProtocolError.readerTooOld(minReader: 99)) {
            try record.validate(previous: nil)
        }

        record.minReader = 1
        record.messageProtocol = 99
        #expect(throws: IndexProtocolError.unsupportedProtocol(99)) {
            try record.validate(previous: nil)
        }
    }

    @Test func rejectsInvalidRevisions() {
        #expect(throws: IndexProtocolError.invalidRevision) {
            try makeRecord(baseRevision: 5, revision: 5).validate(previous: nil)
        }
        #expect(throws: IndexProtocolError.invalidBaseRevision) {
            try makeRecord(baseRevision: 3, revision: 4).validate(previous: nil)
        }
    }

    @Test func hashChainLinksRecords() throws {
        let first = makeRecord(baseRevision: 0, revision: 1)
        let second = makeRecord(baseRevision: 1, revision: 2, previousHash: try first.contentHash())
        try second.validate(previous: first)

        // A modified predecessor no longer matches the recorded hash.
        var tamperedFirst = first
        tamperedFirst.extensionFields = ["x": .integer(1)]
        #expect(throws: IndexProtocolError.hashMismatch) {
            try second.validate(previous: tamperedFirst)
        }

        var wrongChain = second
        wrongChain.previousHash = Data([9, 9])
        #expect(throws: IndexProtocolError.hashMismatch) {
            try wrongChain.validate(previous: first)
        }
    }

    @Test func rejectsStaleBaseRevision() throws {
        let first = makeRecord(baseRevision: 0, revision: 5)
        let stale = makeRecord(baseRevision: 4, revision: 6, previousHash: try first.contentHash())
        #expect(throws: IndexProtocolError.invalidBaseRevision) {
            try stale.validate(previous: first)
        }
    }

    @Test func capabilityOrderDoesNotAffectTheHash() throws {
        let device = DriveDeviceID()
        func record(_ capabilities: Set<String>) -> IndexRecord {
            IndexRecord(
                capabilities: capabilities,
                deviceID: device,
                deviceSequence: 1,
                baseRevision: 0,
                revision: 1,
                payload: IndexPayload(type: "futureType", body: .object(["a": .integer(1)]))
            )
        }
        // Same device/payload/header except capability order: hashes must match.
        #expect(try record(["a", "b"]).contentHash() == record(["b", "a"]).contentHash())
    }

    @Test func itemPayloadRoundTrips() throws {
        let item = DriveItem(
            kind: .file,
            name: "报告.pdf",
            logicalSize: 1024,
            contentVersion: VersionToken(rawValue: 1),
            metadataVersion: VersionToken(rawValue: 2)
        )
        let payload = try IndexPayload.put(item)
        #expect(payload.type == "put")
        #expect(try payload.item() == item)
        #expect(try payload.removedItemID() == nil)
    }

    @Test func removePayloadRoundTrips() throws {
        let id = DriveItemID()
        let payload = IndexPayload.remove(id)
        #expect(try payload.removedItemID() == id)
        #expect(try payload.item() == nil)
    }

    @Test func snapshotPayloadRoundTrips() throws {
        let snapshot = IndexSnapshot(
            revision: 7,
            items: [
                DriveItem(
                    kind: .directory, name: "docs",
                    contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 1)
                )
            ],
            tombstones: [DriveItemID()]
        )
        let payload = try IndexPayload.snapshot(snapshot)
        #expect(try payload.snapshotValue() == snapshot)
    }
}
