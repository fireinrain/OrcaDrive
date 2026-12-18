import Foundation
import Security

/// App Group shared container between the app, the File Provider extension
/// and the Telegram agent.
///
/// The identifier is injected through Info.plist (`ORCAAppGroupIdentifier`)
/// because macOS requires the Team ID prefix, which is a build-time value.
/// It must match `com.apple.security.application-groups` in every target's
/// entitlements.
public enum SharedContainer {
    public static let infoPlistKey = "ORCAAppGroupIdentifier"

    public static func identifier(bundle: Bundle = .main) -> String? {
        if let configured = bundle.object(forInfoDictionaryKey: infoPlistKey) as? String {
            return configured
        }
        // Authoritative at runtime: the signed App Group entitlement.
        guard let task = SecTaskCreateFromSelf(nil),
            let value = SecTaskCopyValueForEntitlement(
                task, "com.apple.security.application-groups" as CFString, nil
            ),
            let groups = value as? [String]
        else {
            return nil
        }
        return groups.first
    }

    public static func containerURL(identifier: String) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// Shared SQLite database (business index, operation journal, spaces).
    public static func indexDatabaseURL(identifier: String) -> URL? {
        guard let directory = sharedDirectory(identifier: identifier) else {
            return nil
        }
        return directory.appendingPathComponent("app.sqlite")
    }

    /// Staging directory for large payloads handed between processes.
    public static func stagingDirectory(identifier: String) -> URL? {
        guard let directory = sharedDirectory(identifier: identifier) else {
            return nil
        }
        let staging = directory.appendingPathComponent("Staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        return staging
    }

    public static func sharedDirectory(identifier: String) -> URL? {
        guard let container = containerURL(identifier: identifier) else {
            return nil
        }
        let directory = container.appendingPathComponent("Shared", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Guards against arbitrary file reads through a staging path.
    public static func isPathInsideSharedDirectory(_ path: String, identifier: String) -> Bool {
        guard let shared = sharedDirectory(identifier: identifier) else {
            return false
        }
        return isPath(path, inside: shared)
    }

    public static func isPath(_ path: String, inside directory: URL) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        let root = directory.standardizedFileURL.path
        return standardized.hasPrefix(root + "/")
    }
}
