import Testing

@testable import Domain

struct PartRangeMappingTests {
    private let mapping = DefaultPartRangeMapping()

    /// 3 parts: [0,10) [10,30) [30,35)
    private func manifest() throws -> PartManifest {
        let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 1))
        return try PartManifest(
            logicalSize: 35,
            parts: [
                RemotePart(
                    partIndex: 0, logicalOffset: 0, logicalSize: 10, peer: peer, messageID: RemoteMessageID(rawValue: 1)
                ),
                RemotePart(
                    partIndex: 1, logicalOffset: 10, logicalSize: 20, peer: peer,
                    messageID: RemoteMessageID(rawValue: 2)),
                RemotePart(
                    partIndex: 2, logicalOffset: 30, logicalSize: 5, peer: peer, messageID: RemoteMessageID(rawValue: 3)
                ),
            ]
        )
    }

    @Test func rangeInsideOnePart() throws {
        let slices = try mapping.slices(for: ByteRange(offset: 12, length: 5), in: manifest())
        #expect(slices.count == 1)
        #expect(slices[0].remoteOffset == 2)
        #expect(slices[0].length == 5)
        #expect(slices[0].logicalOffset == 12)
    }

    @Test func rangeAcrossTwoParts() throws {
        let slices = try mapping.slices(for: ByteRange(offset: 8, length: 5), in: manifest())
        #expect(slices.count == 2)
        #expect(slices[0].remoteOffset == 8)
        #expect(slices[0].length == 2)
        #expect(slices[1].remoteOffset == 0)
        #expect(slices[1].length == 3)
        #expect(slices[1].logicalOffset == 10)
    }

    @Test func rangeAcrossAllParts() throws {
        let slices = try mapping.slices(for: ByteRange(offset: 0, length: 35), in: manifest())
        #expect(slices.count == 3)
        #expect(slices.map(\.length) == [10, 20, 5])
    }

    @Test func lastByte() throws {
        let slices = try mapping.slices(for: ByteRange(offset: 34, length: 1), in: manifest())
        #expect(slices.count == 1)
        #expect(slices[0].remoteOffset == 4)
        #expect(slices[0].logicalOffset == 34)
    }

    @Test func zeroLengthRangeProducesNoSlices() throws {
        #expect(try mapping.slices(for: ByteRange(offset: 5, length: 0), in: manifest()).isEmpty)
    }

    @Test func rangeBeyondFileIsRejected() throws {
        #expect(throws: DriveError.invalidRange) {
            try mapping.slices(for: ByteRange(offset: 30, length: 6), in: manifest())
        }
    }

    @Test func exhaustiveRangesAreContiguousAndComplete() throws {
        let manifest = try manifest()
        for start in 0...35 {
            for length in 0...(35 - start) {
                let range = try ByteRange(offset: Int64(start), length: Int64(length))
                let slices = try mapping.slices(for: range, in: manifest)

                var expectedLogical = range.offset
                var total: Int64 = 0
                for slice in slices {
                    #expect(slice.logicalOffset == expectedLogical)
                    #expect(slice.length > 0)
                    expectedLogical += slice.length
                    total += slice.length
                }
                #expect(total == range.length)
                #expect(expectedLogical == range.endOffset)
            }
        }
    }
}
