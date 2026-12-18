import Foundation

/// Filename handling for a macOS File Provider volume.
///
/// The system volume is case-insensitive and normalizes Unicode by default,
/// so comparisons must use `collisionKey(for:)`, never raw `String ==`
/// (AGENTS.md §5, docs/01 §2.3).
///
/// Sanitizing policy is explicit and documented, never silent deletion:
/// - `U+002F` `/` → `:` (Finder's own display convention),
/// - `U+003A` `:` → `U+FF1A` `：` so the two stay distinguishable,
/// - control characters (`U+0000`–`U+001F`, `U+007F`) → `U+FFFD`,
/// - names that are empty, `.` or `..` fall back to `Untitled`,
/// - components longer than 255 UTF-8 bytes are truncated with a stable
///   `~<hash>` suffix while keeping a short extension.
public struct FilenameNormalizer: Sendable {
    public static let maxComponentUTF8Bytes = 255
    public static let fallbackName = "Untitled"

    public init() {}

    /// Canonical Unicode form for display and storage (NFC).
    public func normalizedDisplayName(_ raw: String) -> String {
        raw.precomposedStringWithCanonicalMapping
    }

    /// Key used to detect collisions on a case/normalization-insensitive volume.
    public func collisionKey(for name: String) -> String {
        normalizedDisplayName(name).folding(options: .caseInsensitive, locale: nil)
    }

    /// Explicit, tested mapping from an arbitrary legacy filename to one
    /// legal path component.
    public func sanitizedComponent(_ raw: String) -> String {
        let normalized = normalizedDisplayName(raw)

        var mapped = ""
        mapped.reserveCapacity(normalized.count)
        for scalar in normalized.unicodeScalars {
            switch scalar.value {
            case 0x3A:  // ':' -> fullwidth colon
                mapped.unicodeScalars.append("\u{FF1A}")
            case 0x2F:  // '/' -> ':'
                mapped.append(":")
            case 0x00...0x1F, 0x7F:
                mapped.append("\u{FFFD}")
            default:
                mapped.unicodeScalars.append(scalar)
            }
        }

        if mapped.isEmpty || mapped == "." || mapped == ".." {
            mapped = Self.fallbackName
        }

        return truncatedToComponentLimit(mapped)
    }

    /// Returns a name that does not collide with `existingCollisionKeys`,
    /// using Finder-style `name (2).ext` suffixes.
    public func uniqueName(for desired: String, existingCollisionKeys: Set<String>) -> String {
        let sanitized = sanitizedComponent(desired)
        guard existingCollisionKeys.contains(collisionKey(for: sanitized)) else {
            return sanitized
        }

        let (base, suffix) = splitExtension(sanitized)
        for counter in 2...9999 {
            let candidate = truncatedToComponentLimit("\(base) (\(counter))\(suffix)")
            if !existingCollisionKeys.contains(collisionKey(for: candidate)) {
                return candidate
            }
        }

        // Deterministic last resort; never loops forever.
        return truncatedToComponentLimit("\(base) (~\(Self.stableHashSuffix(desired)))\(suffix)")
    }

    // MARK: - Internals

    private func truncatedToComponentLimit(_ name: String) -> String {
        guard name.utf8.count > Self.maxComponentUTF8Bytes else {
            return name
        }

        let (base, suffix) = splitExtension(name)
        let hashSuffix = "~\(Self.stableHashSuffix(name))"
        let reserved = suffix.utf8.count + hashSuffix.utf8.count
        let budget = max(0, Self.maxComponentUTF8Bytes - reserved)
        return prefix(base, maxUTF8Bytes: budget) + hashSuffix + suffix
    }

    private func splitExtension(_ name: String) -> (base: String, suffix: String) {
        guard let dot = name.lastIndex(of: "."),
            dot != name.startIndex,
            name.index(after: dot) != name.endIndex
        else {
            return (name, "")
        }
        let suffix = String(name[dot...])
        guard suffix.utf8.count <= 32 else {
            return (name, "")
        }
        return (String(name[..<dot]), suffix)
    }

    /// Longest prefix that fits the byte budget, cut on Character boundaries.
    private func prefix(_ value: String, maxUTF8Bytes: Int) -> String {
        var result = ""
        var used = 0
        for character in value {
            let cost = String(character).utf8.count
            guard used + cost <= maxUTF8Bytes else {
                break
            }
            result.append(character)
            used += cost
        }
        return result
    }

    /// FNV-1a 64-bit, rendered as 8 hex digits. Stable across runs and devices;
    /// used only for readability/uniqueness, not for security.
    static func stableHashSuffix(_ value: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%08x", UInt32(truncatingIfNeeded: hash))
    }
}
