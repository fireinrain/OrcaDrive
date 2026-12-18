import Foundation
import Testing

@testable import Domain

struct JSONValueTests {
    @Test func decodesEveryJSONKind() throws {
        let json = Data(
            #"""
            {
              "null": null,
              "bool": true,
              "int": 42,
              "double": 1.5,
              "string": "héllo",
              "array": [1, "two", false],
              "object": {"nested": {"deep": null}}
            }
            """#.utf8)

        let value = try JSONDecoder().decode(JSONValue.self, from: json)
        #expect(value["null"] == .null)
        #expect(value["bool"] == .bool(true))
        #expect(value["int"] == .integer(42))
        #expect(value["double"] == .double(1.5))
        #expect(value["string"] == .string("héllo"))
        #expect(value["array"]?[1] == .string("two"))
        #expect(value["object"]?["nested"]?["deep"] == .null)
    }

    @Test func unknownFieldRoundTrip() throws {
        // Simulates a legacy index object with fields this app does not know.
        let original = Data(
            #"""
            {"known":"value","future_field":{"a":[1,2,{"b":null}]},"numeric":9007199254740993}
            """#.utf8)

        let decoded = try JSONDecoder().decode([String: JSONValue].self, from: original)
        let reencoded = try JSONEncoder().encode(decoded)
        let redecoded = try JSONDecoder().decode([String: JSONValue].self, from: reencoded)

        #expect(redecoded == decoded)
        #expect(redecoded["numeric"] == .integer(9_007_199_254_740_993))
    }
}
