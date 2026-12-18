import Foundation
import SharedContracts
import Testing

struct ProxyConfigurationTests {
    @Test func validatesHostAndPort() {
        #expect(AgentProxyConfiguration(kind: .socks5, host: "127.0.0.1", port: 1080) != nil)
        #expect(AgentProxyConfiguration(kind: .http, host: " ", port: 8080) == nil)
        #expect(AgentProxyConfiguration(kind: .http, host: "proxy.local", port: 0) == nil)
        #expect(AgentProxyConfiguration(kind: .http, host: "proxy.local", port: 65536) == nil)
        #expect(AgentProxyConfiguration(kind: .http, host: "  proxy.local ", port: 8080)?.host == "proxy.local")
    }

    @Test func prefersSocksOverHTTP() {
        let settings: [String: Any] = [
            "SOCKSEnable": 1, "SOCKSPort": 1080, "SOCKSProxy": "127.0.0.1",
            "HTTPEnable": 1, "HTTPPort": 8080, "HTTPProxy": "127.0.0.1",
        ]
        #expect(SystemProxyDetector.proxy(from: settings)?.kind == .socks5)
        #expect(SystemProxyDetector.proxy(from: settings)?.port == 1080)
    }

    @Test func fallsBackToHTTPSThenHTTP() {
        let https: [String: Any] = ["HTTPSEnable": 1, "HTTPSPort": 8443, "HTTPSProxy": "secure.local"]
        #expect(SystemProxyDetector.proxy(from: https)?.kind == .http)
        #expect(SystemProxyDetector.proxy(from: https)?.port == 8443)

        let http: [String: Any] = ["HTTPEnable": 1, "HTTPPort": 8080, "HTTPProxy": "plain.local"]
        #expect(SystemProxyDetector.proxy(from: http)?.port == 8080)
    }

    @Test func disabledOrEmptySettingsYieldNil() {
        #expect(SystemProxyDetector.proxy(from: [:]) == nil)
        let disabled: [String: Any] = ["HTTPEnable": 0, "HTTPPort": 8080, "HTTPProxy": "x"]
        #expect(SystemProxyDetector.proxy(from: disabled) == nil)
    }

    @Test func startConfigurationRoundTripsProxy() throws {
        let proxy = try #require(AgentProxyConfiguration(kind: .socks5, host: "127.0.0.1", port: 1080))
        let configuration = AgentStartConfiguration(
            apiID: 1,
            apiHash: "hash",
            databaseDirectory: "/tmp/db",
            filesDirectory: "/tmp/files",
            databaseEncryptionKey: Data([1, 2, 3]),
            proxy: proxy
        )
        let decoded = try JSONDecoder().decode(
            AgentStartConfiguration.self, from: JSONEncoder().encode(configuration)
        )
        #expect(decoded == configuration)
        #expect(decoded.proxy == proxy)
    }
}
