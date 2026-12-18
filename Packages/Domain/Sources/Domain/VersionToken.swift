/// Opaque, monotonic version token.
///
/// Content and metadata versions are separate dimensions and must never be
/// collapsed into one value or into a timestamp (docs/17 §7):
/// - `contentVersion` changes only when file bytes change.
/// - `metadataVersion` changes on rename/move/permission/attribute changes.
public struct VersionToken: Hashable, Codable, Sendable, Comparable {
    public let rawValue: Int64

    public init(rawValue: Int64) {
        self.rawValue = rawValue
    }

    public static func < (lhs: VersionToken, rhs: VersionToken) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Product index revision. Distinct from `NSFileProviderSyncAnchor`,
/// the local SQLite sequence and the TDLib update cursor (docs/09 §4).
public typealias Revision = VersionToken
