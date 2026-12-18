import Testing

@testable import Domain

struct FilenameNormalizerTests {
    private let normalizer = FilenameNormalizer()

    @Test func nfcNormalization() {
        let decomposed = "e\u{0301}.txt"  // e + combining acute
        #expect(normalizer.normalizedDisplayName(decomposed) == "é.txt")
    }

    @Test func collisionKeyIgnoresNormalizationForm() {
        #expect(normalizer.collisionKey(for: "e\u{0301}.txt") == normalizer.collisionKey(for: "é.txt"))
    }

    @Test func collisionKeyIgnoresCase() {
        #expect(normalizer.collisionKey(for: "Report.PDF") == normalizer.collisionKey(for: "report.pdf"))
    }

    @Test func slashAndColonAreMappedExplicitly() {
        #expect(normalizer.sanitizedComponent("a/b") == "a:b")
        #expect(normalizer.sanitizedComponent("a:b") == "a：b")
        #expect(normalizer.sanitizedComponent("a/b:c") == "a:b：c")
    }

    @Test func controlCharactersAreReplacedNotDropped() {
        let sanitized = normalizer.sanitizedComponent("a\u{0000}b\u{001F}c")
        #expect(sanitized == "a\u{FFFD}b\u{FFFD}c")
    }

    @Test func reservedNamesFallBack() {
        #expect(normalizer.sanitizedComponent("") == FilenameNormalizer.fallbackName)
        #expect(normalizer.sanitizedComponent(".") == FilenameNormalizer.fallbackName)
        #expect(normalizer.sanitizedComponent("..") == FilenameNormalizer.fallbackName)
    }

    @Test func longNamesAreTruncatedWithinByteLimit() {
        let longBase = String(repeating: "数据", count: 200)  // 1200 UTF-8 bytes
        let sanitized = normalizer.sanitizedComponent(longBase + ".bin")
        #expect(sanitized.utf8.count <= FilenameNormalizer.maxComponentUTF8Bytes)
        // The last extension is kept; compound extensions are not special-cased.
        #expect(sanitized.hasSuffix(".bin"))

        // Truncation is stable for the same input.
        #expect(normalizer.sanitizedComponent(longBase + ".bin") == sanitized)
    }

    @Test func uniqueNameAddsCounterSuffix() {
        let existing: Set<String> = [normalizer.collisionKey(for: "photo.jpg")]
        let first = normalizer.uniqueName(for: "photo.jpg", existingCollisionKeys: existing)
        #expect(first == "photo (2).jpg")

        let second = normalizer.uniqueName(
            for: "photo.jpg",
            existingCollisionKeys: existing.union([normalizer.collisionKey(for: first)])
        )
        #expect(second == "photo (3).jpg")
    }

    @Test func uniqueNameRespectsCaseInsensitiveCollisions() {
        let existing: Set<String> = [normalizer.collisionKey(for: "Notes.TXT")]
        #expect(normalizer.uniqueName(for: "notes.txt", existingCollisionKeys: existing) == "notes (2).txt")
    }
}
