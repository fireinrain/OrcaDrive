import Foundation

/// Universally Unique Lexicographically Sortable Identifier.
///
/// 128 bits: 48-bit millisecond timestamp + 80-bit randomness, rendered as
/// 26 Crockford Base32 characters. Lexicographic order matches time order,
/// which is why it replaces UUID in this project.
public struct ULID: Hashable, Sendable, Comparable, Codable, CustomStringConvertible {
    public static let encodedLength = 26

    /// 48-bit Unix timestamp in milliseconds.
    public let timestampMilliseconds: UInt64
    /// 80 bits of randomness, split for simple hashing/comparison.
    public let randomHigh: UInt16
    public let randomLow: UInt64

    public init(timestampMilliseconds: UInt64, randomHigh: UInt16, randomLow: UInt64) {
        self.timestampMilliseconds = timestampMilliseconds & 0xFFFF_FFFF_FFFF
        self.randomHigh = randomHigh
        self.randomLow = randomLow
    }

    /// Creates a new ULID for the given instant.
    public static func generate(at date: Date = Date()) -> ULID {
        let milliseconds = UInt64(max(0, date.timeIntervalSince1970) * 1000) & 0xFFFF_FFFF_FFFF
        var generator = SystemRandomNumberGenerator()
        let high = UInt16.random(in: .min ... .max, using: &generator)
        let low = UInt64.random(in: .min ... .max, using: &generator)
        return ULID(timestampMilliseconds: milliseconds, randomHigh: high, randomLow: low)
    }

    // MARK: - Text form

    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    public var description: String {
        var bits: [UInt8] = [0, 0]  // two leading padding bits (130 = 2 + 128)
        bits.reserveCapacity(130)
        var value = [UInt8](repeating: 0, count: 16)
        let timestamp = timestampMilliseconds
        value[0] = UInt8((timestamp >> 40) & 0xFF)
        value[1] = UInt8((timestamp >> 32) & 0xFF)
        value[2] = UInt8((timestamp >> 24) & 0xFF)
        value[3] = UInt8((timestamp >> 16) & 0xFF)
        value[4] = UInt8((timestamp >> 8) & 0xFF)
        value[5] = UInt8(timestamp & 0xFF)
        value[6] = UInt8((UInt64(randomHigh) >> 8) & 0xFF)
        value[7] = UInt8(UInt64(randomHigh) & 0xFF)
        for index in 0..<8 {
            value[8 + index] = UInt8((randomLow >> UInt64((7 - index) * 8)) & 0xFF)
        }
        for byte in value {
            for shift in stride(from: 7, through: 0, by: -1) {
                bits.append((byte >> UInt8(shift)) & 1)
            }
        }

        var characters: [Character] = []
        characters.reserveCapacity(Self.encodedLength)
        for charIndex in 0..<Self.encodedLength {
            var index = 0
            for bitIndex in 0..<5 {
                index = (index << 1) | Int(bits[charIndex * 5 + bitIndex])
            }
            characters.append(Self.alphabet[index])
        }
        return String(characters)
    }

    public init?(_ string: String) {
        let characters = Array(string.uppercased())
        guard characters.count == Self.encodedLength else {
            return nil
        }

        var bits: [UInt8] = []
        bits.reserveCapacity(130)
        for character in characters {
            guard let value = Self.decodeCharacter(character) else {
                return nil
            }
            for shift in stride(from: 4, through: 0, by: -1) {
                bits.append((value >> UInt8(shift)) & 1)
            }
        }

        // Drop the two leading padding bits, then read 16 bytes.
        let valueBits = Array(bits.dropFirst(2))
        var bytes = [UInt8](repeating: 0, count: 16)
        for byteIndex in 0..<16 {
            var byte: UInt8 = 0
            for bitIndex in 0..<8 {
                byte = (byte << 1) | valueBits[byteIndex * 8 + bitIndex]
            }
            bytes[byteIndex] = byte
        }

        var timestamp: UInt64 = 0
        for index in 0..<6 {
            timestamp = (timestamp << 8) | UInt64(bytes[index])
        }
        let high = (UInt16(bytes[6]) << 8) | UInt16(bytes[7])
        var low: UInt64 = 0
        for index in 8..<16 {
            low = (low << 8) | UInt64(bytes[index])
        }
        self.init(timestampMilliseconds: timestamp, randomHigh: high, randomLow: low)
    }

    private static func decodeCharacter(_ character: Character) -> UInt8? {
        switch character {
        case "0", "O", "o": return 0
        case "1", "I", "L", "i", "l": return 1
        default:
            guard let index = alphabet.firstIndex(of: character) else {
                return nil
            }
            return UInt8(index)
        }
    }

    // MARK: - Ordering

    public static func < (lhs: ULID, rhs: ULID) -> Bool {
        if lhs.timestampMilliseconds != rhs.timestampMilliseconds {
            return lhs.timestampMilliseconds < rhs.timestampMilliseconds
        }
        if lhs.randomHigh != rhs.randomHigh {
            return lhs.randomHigh < rhs.randomHigh
        }
        return lhs.randomLow < rhs.randomLow
    }

    // MARK: - Codable

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let ulid = ULID(string) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Invalid ULID"
            )
        }
        self = ulid
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}
