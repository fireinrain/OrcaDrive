import Domain
import Foundation
import TDLibKit
import TelegramCore
import Testing

/// Exercises the real TDLib client locally (no Telegram account needed):
/// TDLib initializes its database and reaches the phone-number state.
///
/// Gated like other risky integration tests: `RUN_TDLIB_INTEGRATION=1`.
struct TelegramRuntimeIntegrationTests {
    @Test func decodesAuthorizationStateUpdate() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = Data(
            #"{"@type":"updateAuthorizationState","authorization_state":{"@type":"authorizationStateWaitPhoneNumber"}}"#
                .utf8
        )
        let update = try decoder.decode(Update.self, from: json)
        guard case .updateAuthorizationState(let payload) = update else {
            Issue.record("Expected updateAuthorizationState")
            return
        }
        #expect(payload.authorizationState == .authorizationStateWaitPhoneNumber)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUN_TDLIB_INTEGRATION"] == "1"))
    func runtimeReachesPhoneNumberState() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tdlib-integration-\(ULID.generate().description)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime = TelegramRuntime()
        let events = await runtime.authorizationEvents()
        await runtime.start(
            configuration: TelegramRuntime.Configuration(
                apiID: 1_234_567,
                apiHash: "0123456789abcdef0123456789abcdef",
                databaseDirectory: root.appendingPathComponent("db").path,
                filesDirectory: root.appendingPathComponent("files").path,
                databaseEncryptionKey: Data(repeating: 7, count: 32)
            )
        )

        let consume = Task { () -> Bool in
            for await state in events {
                if state == .waitingPhoneNumber {
                    return true
                }
                if state == .closed {
                    return false
                }
            }
            return false
        }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            consume.cancel()
        }
        let reachedPhoneNumber = await consume.value
        timeout.cancel()

        if reachedPhoneNumber {
            // The proxy API is exercised against the real TDLib client. No
            // network is required to add/edit proxies.
            try await runtime.configureProxy(
                try ProxyConfiguration(kind: .socks5, host: "127.0.0.1", port: 1080)
            )
            try await runtime.configureProxy(
                try ProxyConfiguration(kind: .http, host: "127.0.0.1", port: 8080)
            )
            try await runtime.configureProxy(nil)
        }

        await runtime.close()
        #expect(reachedPhoneNumber)
    }
}
