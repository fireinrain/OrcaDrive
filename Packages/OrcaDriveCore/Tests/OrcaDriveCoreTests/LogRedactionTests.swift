import Domain
import Foundation
import SharedContracts
import Testing

struct LogRedactionTests {
    @Test func opaqueIDIsStableShortAndNonReversible() {
        let uuid = ULID.generate()
        let first = LogRedaction.opaqueID(uuid)
        #expect(first == LogRedaction.opaqueID(uuid))
        #expect(first.count == 8)
        #expect(!first.contains(uuid.description))
        #expect(first != LogRedaction.opaqueID(ULID.generate()))
    }

    @Test func integerIdentitiesAreAlsoOpaque() {
        let value: Int64 = -1_001_234_567_890
        let opaque = LogRedaction.opaqueID(value)
        #expect(opaque.count == 8)
        #expect(!opaque.contains("1001234567890"))
        #expect(opaque == LogRedaction.opaqueID(value))
        #expect(opaque != LogRedaction.opaqueID(value + 1))
    }
}
