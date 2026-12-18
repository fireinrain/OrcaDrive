import Domain
import Foundation

/// Stable per-installation device identity, persisted in the shared container.
public enum DeviceIdentity {
    public static let fileName = "device-id"

    /// Reads the ULID from `directory/device-id`, creating it on first use.
    public static func loadOrCreate(in directory: URL) -> DriveDeviceID {
        let url = directory.appendingPathComponent(fileName)
        if let text = try? String(contentsOf: url, encoding: .utf8),
            let ulid = ULID(text.trimmingCharacters(in: .whitespacesAndNewlines))
        {
            return DriveDeviceID(rawValue: ulid)
        }
        let device = DriveDeviceID()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(device.rawValue.description.utf8).write(to: url, options: .atomic)
        return device
    }
}
