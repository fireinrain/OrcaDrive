import Testing

@testable import Domain

struct PartManifestTests {
    private func part(
        _ index: Int,
        offset: Int64,
        size: Int64,
        messageID: Int64? = nil
    ) -> RemotePart {
        RemotePart(
            partIndex: index,
            logicalOffset: offset,
            logicalSize: size,
            peer: PeerIdentity(peerID: RemotePeerID(rawValue: 42)),
            messageID: RemoteMessageID(rawValue: messageID ?? Int64(index + 1))
        )
    }

    @Test func validContiguousManifest() throws {
        let manifest = try PartManifest(
            logicalSize: 30,
            parts: [part(0, offset: 0, size: 10), part(1, offset: 10, size: 20)]
        )
        #expect(manifest.parts.count == 2)
        #expect(manifest.logicalSize == 30)
    }

    @Test func gapIsRejected() {
        #expect(throws: DriveError.invalidPartManifest) {
            try PartManifest(
                logicalSize: 30,
                parts: [part(0, offset: 0, size: 10), part(1, offset: 12, size: 18)]
            )
        }
    }

    @Test func overlapIsRejected() {
        #expect(throws: DriveError.invalidPartManifest) {
            try PartManifest(
                logicalSize: 30,
                parts: [part(0, offset: 0, size: 20), part(1, offset: 10, size: 20)]
            )
        }
    }

    @Test func totalSizeMismatchIsRejected() {
        #expect(throws: DriveError.invalidPartManifest) {
            try PartManifest(
                logicalSize: 100,
                parts: [part(0, offset: 0, size: 30)]
            )
        }
    }

    @Test func outOfOrderIndexIsRejected() {
        #expect(throws: DriveError.invalidPartManifest) {
            try PartManifest(
                logicalSize: 20,
                parts: [part(1, offset: 0, size: 10), part(0, offset: 10, size: 10)]
            )
        }
    }

    @Test func duplicateLocatorIsRejected() {
        #expect(throws: DriveError.invalidPartManifest) {
            try PartManifest(
                logicalSize: 20,
                parts: [part(0, offset: 0, size: 10, messageID: 7), part(1, offset: 10, size: 10, messageID: 7)]
            )
        }
    }

    @Test func duplicatePartIDIsRejected() {
        let sharedID = PartID()
        let a = RemotePart(
            partID: sharedID, partIndex: 0, logicalOffset: 0, logicalSize: 10,
            peer: PeerIdentity(peerID: RemotePeerID(rawValue: 1)), messageID: RemoteMessageID(rawValue: 1))
        let b = RemotePart(
            partID: sharedID, partIndex: 1, logicalOffset: 10, logicalSize: 10,
            peer: PeerIdentity(peerID: RemotePeerID(rawValue: 1)), messageID: RemoteMessageID(rawValue: 2))
        #expect(throws: DriveError.invalidPartManifest) {
            try PartManifest(logicalSize: 20, parts: [a, b])
        }
    }

    @Test func emptyFileRepresentations() throws {
        // Documented special case, pending legacy source audit.
        _ = try PartManifest(logicalSize: 0, parts: [])
        _ = try PartManifest(logicalSize: 0, parts: [part(0, offset: 0, size: 0)])

        #expect(throws: DriveError.invalidPartManifest) {
            try PartManifest(logicalSize: 0, parts: [part(0, offset: 0, size: 1)])
        }
        #expect(throws: DriveError.invalidPartManifest) {
            try PartManifest(logicalSize: 0, parts: [part(0, offset: 0, size: 0), part(1, offset: 0, size: 0)])
        }
    }

    @Test func zeroSizePartInNonEmptyFileIsRejected() {
        #expect(throws: DriveError.invalidPartManifest) {
            try PartManifest(logicalSize: 10, parts: [part(0, offset: 0, size: 10), part(1, offset: 10, size: 0)])
        }
    }

    @Test func offsetOverflowIsRejected() {
        #expect(throws: DriveError.invalidPartManifest) {
            try PartManifest(
                logicalSize: .max,
                parts: [part(0, offset: .max - 1, size: 2)]
            )
        }
    }
}
