import Domain

/// Stable File Provider domain identifier for a space.
///
/// Derived from the space ULID only: no phone numbers, usernames or titles.
public enum FileProviderDomainNaming {
    public static func identifier(for spaceID: DriveItemID) -> String {
        "space-\(spaceID.rawValue.description.lowercased())"
    }
}
