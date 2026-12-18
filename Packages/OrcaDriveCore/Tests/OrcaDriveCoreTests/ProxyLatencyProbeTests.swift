import ApplicationServices
import Foundation
import SharedContracts
import Testing

struct ProxyLatencyProbeTests {
    @Test func proxyDictionaryMapping() throws {
        let http = try #require(AgentProxyConfiguration(kind: .http, host: "proxy.local", port: 8080))
        let dictionary = ProxyLatencyProbe.proxyDictionary(for: http)
        #expect(dictionary["HTTPProxy"] as? String == "proxy.local")
        #expect(dictionary["HTTPPort"] as? Int == 8080)
        #expect(dictionary["HTTPSProxy"] as? String == "proxy.local")

        let socks = try #require(AgentProxyConfiguration(kind: .socks5, host: "127.0.0.1", port: 1080))
        let socksDictionary = ProxyLatencyProbe.proxyDictionary(for: socks)
        #expect(socksDictionary["SOCKSProxy"] as? String == "127.0.0.1")
        #expect(socksDictionary["SOCKSPort"] as? Int == 1080)
        #expect(socksDictionary["HTTPProxy"] == nil)

        #expect(ProxyLatencyProbe.proxyDictionary(for: nil).isEmpty)
    }

    @Test func unreachableEndpointReportsFailure() async {
        let probe = ProxyLatencyProbe(
            url: URL(string: "https://127.0.0.1:1/")!,
            timeout: 3
        )
        let result = await probe.test(proxy: nil)
        #expect(!result.isReachable)
        #expect(result.failure != nil)
    }
}
