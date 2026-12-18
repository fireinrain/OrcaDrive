import FileProvider
import Foundation

/// Opaque File Provider sync anchors.
///
/// The anchor encodes a durable local change sequence; it is never a timestamp
/// and only advances after the corresponding changes are in SQLite
/// (docs/06 §6, docs/09 §4).
public enum AnchorCodec {
    private static let prefix = "a1:"

    public static func encode(sequence: Int64) -> NSFileProviderSyncAnchor {
        NSFileProviderSyncAnchor(rawValue: Data("\(prefix)\(sequence)".utf8))
    }

    public static func decode(_ anchor: NSFileProviderSyncAnchor) -> Int64? {
        let string = String(decoding: anchor.rawValue, as: UTF8.self)
        guard string.hasPrefix(prefix) else {
            return nil
        }
        return Int64(string.dropFirst(prefix.count))
    }
}

/// Opaque enumeration page tokens (keyset cursor = last item ID).
public enum PageCodec {
    private static let prefix = "p1:"

    public static func encode(cursor: String) -> NSFileProviderPage {
        NSFileProviderPage(rawValue: Data("\(prefix)\(cursor)".utf8))
    }

    public static func decode(_ page: NSFileProviderPage) -> String? {
        let string = String(decoding: page.rawValue, as: UTF8.self)
        guard string.hasPrefix(prefix) else {
            return nil
        }
        return String(string.dropFirst(prefix.count))
    }
}
