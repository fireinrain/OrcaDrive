import CryptoKit
import Domain
import Foundation
import OSLog

/// Severity of a log entry, from most to least verbose.
public enum LogLevel: Int, Comparable, CaseIterable, Codable, Sendable {
    case debug = 0
    case info = 1
    case notice = 2
    case error = 3
    case fault = 4

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var title: String {
        switch self {
        case .debug: return "调试"
        case .info: return "信息"
        case .notice: return "注意"
        case .error: return "错误"
        case .fault: return "严重"
        }
    }

    var osLogType: OSLogType {
        switch self {
        case .debug: return .debug
        case .info: return .info
        case .notice: return .default
        case .error: return .error
        case .fault: return .fault
        }
    }
}

/// Runtime-adjustable minimum level, shared by app, extension and agent
/// through the App Group defaults.
public enum LogSettings {
    public static let levelKey = "log.minimumLevel"

    public static func defaults() -> UserDefaults {
        if let identifier = SharedContainer.identifier(),
            let shared = UserDefaults(suiteName: identifier)
        {
            return shared
        }
        return .standard
    }

    public static func currentLevel(in defaults: UserDefaults = LogSettings.defaults()) -> LogLevel {
        guard let raw = defaults.object(forKey: levelKey) as? Int,
            let level = LogLevel(rawValue: raw)
        else {
            return .info
        }
        return level
    }

    public static func set(_ level: LogLevel, in defaults: UserDefaults = LogSettings.defaults()) {
        defaults.set(level.rawValue, forKey: levelKey)
    }
}

/// Fixed OSLog categories (docs/18 §1).
public enum LogCategory: String, CaseIterable, Sendable {
    case appLifecycle = "app.lifecycle"
    case telegramAuth = "telegram.auth"
    case telegramTransport = "telegram.transport"
    case providerEnumeration = "provider.enumeration"
    case providerContent = "provider.content"
    case transferUpload = "transfer.upload"
    case transferDownload = "transfer.download"
    case indexSync = "index.sync"
    case crypto
    case cache
    case xpcAgent = "xpc.agent"
    case database
    case keychain

    var logger: Logger {
        Logger(subsystem: Log.subsystem, category: rawValue)
    }
}

/// Central logging facade: OSLog plus an optional rotating file sink, both
/// filtered by the runtime level.
///
/// Never pass secrets, phone numbers, message text or file contents here.
public enum Log {
    public static let subsystem = "com.fireinrian.orcadrive"

    public static func debug(_ category: LogCategory, _ message: @autoclosure () -> String) {
        write(.debug, category, message())
    }

    public static func info(_ category: LogCategory, _ message: @autoclosure () -> String) {
        write(.info, category, message())
    }

    public static func notice(_ category: LogCategory, _ message: @autoclosure () -> String) {
        write(.notice, category, message())
    }

    public static func error(_ category: LogCategory, _ message: @autoclosure () -> String) {
        write(.error, category, message())
    }

    public static func fault(_ category: LogCategory, _ message: @autoclosure () -> String) {
        write(.fault, category, message())
    }

    public static func write(_ level: LogLevel, _ category: LogCategory, _ message: String) {
        guard level >= LogSettings.currentLevel() else {
            return
        }
        category.logger.log(level: level.osLogType, "\(message)")
        FileLogSinkRegistry.shared?.append(level: level, category: category.rawValue, message: message)
    }
}

/// Values that are safe to put into logs.
public enum LogRedaction {
    /// Short, stable, non-reversible identifier (8 hex chars) for a ULID.
    /// Use it instead of file paths, peer IDs or message IDs.
    public static func opaqueID(_ value: ULID) -> String {
        let digest = SHA256.hash(data: Data(value.description.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// Stable opaque identifier for an integer remote identity.
    public static func opaqueID(_ value: Int64) -> String {
        let digest = SHA256.hash(data: Data(String(value).utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}
