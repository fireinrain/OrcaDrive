import Foundation

/// Proxy configuration shared between app and agent.
public struct AgentProxyConfiguration: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case socks5
        case http
    }

    public let kind: Kind
    public let host: String
    public let port: Int

    /// Returns nil for invalid host/port instead of silently ignoring them.
    public init?(kind: Kind, host: String, port: Int) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, (1...65535).contains(port) else {
            return nil
        }
        self.kind = kind
        self.host = trimmed
        self.port = port
    }
}

/// Parses macOS system proxy settings into the shared configuration.
///
/// The dictionary keys mirror `kCFNetworkProxies*`; values are `NSNumber`
/// / `String` from `CFNetworkCopySystemProxySettings()`. Kept pure so it is
/// testable without touching the real system settings.
public enum SystemProxyDetector {
    public static func proxy(from settings: [String: Any]) -> AgentProxyConfiguration? {
        if let enabled = intValue(settings["SOCKSEnable"]), enabled == 1,
            let port = intValue(settings["SOCKSPort"]),
            let host = settings["SOCKSProxy"] as? String
        {
            return AgentProxyConfiguration(kind: .socks5, host: host, port: port)
        }
        for prefix in ["HTTPS", "HTTP"] {
            if let enabled = intValue(settings["\(prefix)Enable"]), enabled == 1,
                let port = intValue(settings["\(prefix)Port"]),
                let host = settings["\(prefix)Proxy"] as? String
            {
                // TDLib's HTTP proxy type also handles HTTPS CONNECT tunnels.
                return AgentProxyConfiguration(kind: .http, host: host, port: port)
            }
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            return number.intValue
        }
        if let int = value as? Int {
            return int
        }
        return nil
    }
}
