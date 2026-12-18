import Foundation
import Testing

@testable import Domain

struct DriveItemTests {
    @Test func legacyFieldsSurviveCodableRoundTrip() throws {
        let legacy: [String: JSONValue] = [
            "old_id": .integer(123),
            "extra": .object(["nested": .array([.bool(true), .string("x")])]),
        ]
        let item = DriveItem(
            kind: .file,
            name: "报告.pdf",
            logicalSize: 1024,
            contentVersion: VersionToken(rawValue: 1),
            metadataVersion: VersionToken(rawValue: 2),
            legacyFields: legacy
        )

        let data = try JSONEncoder().encode(item)
        let decoded = try JSONDecoder().decode(DriveItem.self, from: data)
        #expect(decoded.legacyFields == legacy)
        #expect(decoded.normalizedName == "报告.pdf")
        #expect(decoded.contentVersion == VersionToken(rawValue: 1))
        #expect(decoded.metadataVersion == VersionToken(rawValue: 2))
    }

    @Test func contentAndMetadataVersionsAreIndependent() {
        let item = DriveItem(
            kind: .file,
            name: "a.txt",
            contentVersion: VersionToken(rawValue: 10),
            metadataVersion: VersionToken(rawValue: 3)
        )
        #expect(item.contentVersion != item.metadataVersion)
    }
}
