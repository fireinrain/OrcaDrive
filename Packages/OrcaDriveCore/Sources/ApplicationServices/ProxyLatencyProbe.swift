import Foundation
import SharedContracts

public enum ProxyLatencyFailure: String, Sendable, Equatable {
    case timeout
    case cannotConnect
    case dns
    case other
}

public struct ProxyLatencyResult: Sendable, Equatable {
    public let isReachable: Bool
    public let milliseconds: Int?
    public let failure: ProxyLatencyFailure?

    public init(isReachable: Bool, milliseconds: Int?, failure: ProxyLatencyFailure?) {
        self.isReachable = isReachable
        self.milliseconds = milliseconds
        self.failure = failure
    }
}

/// Measures reachability and latency of Telegram's API host, using the
/// configured proxy (or a direct connection when none is configured).
public struct ProxyLatencyProbe: Sendable {
    public let url: URL
    public let timeout: TimeInterval

    public init(
        url: URL = URL(string: "https://api.telegram.org/")!,
        timeout: TimeInterval = 8
    ) {
        self.url = url
        self.timeout = timeout
    }

    public func test(proxy: AgentProxyConfiguration?) async -> ProxyLatencyResult {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = Self.proxyDictionary(for: proxy)

        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = timeout

        let started = Date()
        do {
            let (_, response) = try await session.data(for: request)
            guard response is HTTPURLResponse else {
                return ProxyLatencyResult(isReachable: false, milliseconds: nil, failure: .other)
            }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            return ProxyLatencyResult(isReachable: true, milliseconds: elapsed, failure: nil)
        } catch {
            let failure: ProxyLatencyFailure
            if let urlError = error as? URLError {
                switch urlError.code {
                case .timedOut:
                    failure = .timeout
                case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost:
                    failure = .cannotConnect
                case .dnsLookupFailed:
                    failure = .dns
                default:
                    failure = .other
                }
            } else {
                failure = .other
            }
            return ProxyLatencyResult(isReachable: false, milliseconds: nil, failure: failure)
        }
    }

    /// CFNetwork proxy dictionary used by URLSession.
    public static func proxyDictionary(for proxy: AgentProxyConfiguration?) -> [String: Any] {
        guard let proxy else {
            return [:]
        }
        switch proxy.kind {
        case .http:
            // Covers plain HTTP and HTTPS CONNECT tunnels.
            return [
                "HTTPEnable": 1,
                "HTTPProxy": proxy.host,
                "HTTPPort": proxy.port,
                "HTTPSEnable": 1,
                "HTTPSProxy": proxy.host,
                "HTTPSPort": proxy.port,
            ]
        case .socks5:
            return [
                "SOCKSEnable": 1,
                "SOCKSProxy": proxy.host,
                "SOCKSPort": proxy.port,
            ]
        }
    }
}
