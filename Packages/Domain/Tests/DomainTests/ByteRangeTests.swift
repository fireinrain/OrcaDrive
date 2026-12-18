import Foundation
import Testing

@testable import Domain

struct ByteRangeTests {
    @Test func endOffsetAndValidation() throws {
        let range = try ByteRange(offset: 10, length: 5)
        #expect(range.endOffset == 15)
        try range.validate(fileSize: 15)
        try range.validate(fileSize: 100)
        #expect(throws: DriveError.invalidRange) {
            try range.validate(fileSize: 14)
        }
    }

    @Test func zeroLengthRangeIsAllowed() throws {
        let range = try ByteRange(offset: 7, length: 0)
        #expect(range.isEmpty)
        #expect(range.endOffset == 7)
        try range.validate(fileSize: 7)
    }

    @Test func negativeValuesAreRejected() {
        #expect(throws: DriveError.invalidRange) {
            try ByteRange(offset: -1, length: 1)
        }
        #expect(throws: DriveError.invalidRange) {
            try ByteRange(offset: 0, length: -1)
        }
    }

    @Test func overflowIsRejected() {
        #expect(throws: DriveError.invalidRange) {
            try ByteRange(offset: .max, length: 1)
        }
    }

    @Test func intersection() throws {
        let a = try ByteRange(offset: 0, length: 10)
        let b = try ByteRange(offset: 5, length: 10)
        #expect(try a.intersection(with: b) == ByteRange(offset: 5, length: 5))

        let disjoint = try ByteRange(offset: 20, length: 1)
        #expect(a.intersection(with: disjoint) == nil)

        let touching = try ByteRange(offset: 10, length: 1)
        #expect(a.intersection(with: touching) == nil)
    }

    @Test func codableRoundTrip() throws {
        let range = try ByteRange(offset: 3, length: 9)
        let data = try JSONEncoder().encode(range)
        #expect(try JSONDecoder().decode(ByteRange.self, from: data) == range)
    }

    @Test func decodingNegativeRangeFails() throws {
        let json = Data(#"{"offset":-1,"length":2}"#.utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ByteRange.self, from: json)
        }
    }
}
