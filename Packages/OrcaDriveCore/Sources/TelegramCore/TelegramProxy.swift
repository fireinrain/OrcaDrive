import Domain
import Foundation
import SharedContracts
// TDLibKit types stay inside this actor; never returned to callers.
@preconcurrency import TDLibKit

/// Proxy for TDLib network access.
///
/// TDLib's HTTP proxy type also handles HTTPS CONNECT tunnels, so both
/// "http" and "https" user choices map to `.http`.
public struct ProxyConfiguration: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case socks5
        case http
    }

    public let kind: Kind
    public let host: String
    public let port: Int

    public init(kind: Kind, host: String, port: Int) throws {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, (1...65535).contains(port) else {
            throw TelegramRuntime.TelegramRuntimeError.invalidProxy
        }
        self.kind = kind
        self.host = trimmed
        self.port = port
    }

    public init(_ shared: AgentProxyConfiguration) throws {
        try self.init(
            kind: shared.kind == .socks5 ? .socks5 : .http,
            host: shared.host,
            port: shared.port
        )
    }
}

extension TelegramRuntime {
    /// Enables the given proxy, or disables all proxies when `nil`.
    ///
    /// Must be called after `start` (TDLib needs an initialized client) and
    /// before any network-backed authorization step.
    public func configureProxy(_ configuration: ProxyConfiguration?) async throws {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }

        let existing = try await client.getProxies()
        let proxies = existing.proxies ?? []

        if let configuration {
            let type: ProxyType
            switch configuration.kind {
            case .socks5:
                type = .proxyTypeSocks5(ProxyTypeSocks5(password: "", username: ""))
            case .http:
                type = .proxyTypeHttp(ProxyTypeHttp(httpOnly: false, password: "", username: ""))
            }
            let proxy = Proxy(port: configuration.port, server: configuration.host, type: type)

            if let enabled = proxies.first(where: { $0.isEnabled }) {
                _ = try await client.editProxy(
                    comment: "OrcaDrive", enable: true, proxy: proxy, proxyId: enabled.id
                )
            } else {
                _ = try await client.addProxy(comment: "OrcaDrive", enable: true, proxy: proxy)
            }
        } else {
            for proxy in proxies where proxy.isEnabled {
                _ = try await client.editProxy(
                    comment: proxy.comment, enable: false, proxy: proxy.proxy, proxyId: proxy.id
                )
            }
        }
        Log.info(.telegramTransport, "proxy configured: \(configuration != nil)")
    }
}
