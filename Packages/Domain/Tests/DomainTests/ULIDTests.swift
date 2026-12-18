import Domain
import Foundation
import Testing

struct ULIDTests {
    @Test func textFormHasCanonicalLengthAndAlphabet() {
        let ulid = ULID.generate()
        let text = ulid.description
        #expect(text.count == 26)
        #expect(text == text.uppercased())
        #expect(!text.contains("I"))
        #expect(!text.contains("L"))
        #expect(!text.contains("O"))
        #expect(!text.contains("U"))
    }

    @Test func parsesKnownVector() throws {
        // Crockford spec example.
        let text = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
        let ulid = try #require(ULID(text))
        #expect(ulid.description == text)
    }

    @Test func rejectsInvalidInput() {
        #expect(ULID("short") == nil)
        #expect(ULID("01ARZ3NDEKTSV4RRFFQ69G5FAU") == nil)  // U is not in the alphabet
        #expect(ULID(String(repeating: "Z", count: 27)) == nil)
    }

    @Test func orderingMatchesTimeAndTextForm() {
        let past = ULID.generate(at: Date(timeIntervalSince1970: 1_000_000))
        let future = ULID.generate(at: Date(timeIntervalSince1970: 2_000_000))
        #expect(past < future)
        #expect(past.description < future.description)
    }

    @Test func lexicographicOrderMatchesValueOrder() {
        var ulids: [ULID] = []
        for index in 0..<50 {
            ulids.append(ULID.generate(at: Date(timeIntervalSince1970: Double(index % 5))))
        }
        let sortedByValue = ulids.sorted()
        let sortedByText = ulids.sorted { $0.description < $1.description }
        #expect(sortedByValue == sortedByText)
    }

    @Test func codableRoundTrip() throws {
        let ulid = ULID.generate()
        let data = try JSONEncoder().encode(ulid)
        #expect(try JSONDecoder().decode(ULID.self, from: data) == ulid)
    }

    @Test func timestampIsPreserved() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000.123)
        let ulid = ULID.generate(at: date)
        let parsed = try #require(ULID(ulid.description))
        #expect(parsed.timestampMilliseconds == ulid.timestampMilliseconds)
        #expect(abs(Double(parsed.timestampMilliseconds) / 1000 - 1_700_000_000.123) < 0.002)
    }
}
