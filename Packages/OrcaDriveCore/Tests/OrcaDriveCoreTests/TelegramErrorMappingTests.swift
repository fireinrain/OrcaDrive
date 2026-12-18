import Domain
import TDLibKit
import Testing

@testable import TelegramCore

struct TelegramErrorMappingTests {
    @Test func parsesFloodWaitSeconds() {
        #expect(TelegramRuntime.retrySeconds(from: "FLOOD_WAIT_25") == 25)
        #expect(TelegramRuntime.retrySeconds(from: "Too Many Requests: retry after 30") == 30)
        #expect(TelegramRuntime.retrySeconds(from: "no digits here") == nil)
    }

    @Test func mapsRateLimit() {
        let mapped = TelegramRuntime.mapTDLibError(
            TDLibKit.Error(code: 429, message: "Too Many Requests: retry after 12")
        )
        #expect(mapped == .rateLimited(retryAfter: 12))
    }

    @Test func mapsExpiredFileReference() {
        let mapped = TelegramRuntime.mapTDLibError(
            TDLibKit.Error(code: 400, message: "FILE_REFERENCE_EXPIRED")
        )
        #expect(mapped == .remoteReferenceExpired)
    }

    @Test func mapsMissingMessage() {
        let mapped = TelegramRuntime.mapTDLibError(
            TDLibKit.Error(code: 400, message: "MESSAGE_ID_INVALID")
        )
        #expect(mapped == .remoteObjectNotFound)
    }

    @Test func unknownErrorsNeverLeakRawMessage() {
        let mapped = TelegramRuntime.mapTDLibError(
            TDLibKit.Error(code: 400, message: "Chat \"Secret Project\" not found")
        )
        guard case .tdlib(let code, let sanitized) = mapped else {
            Issue.record("Expected tdlib error")
            return
        }
        #expect(code == 400)
        #expect(!sanitized.contains("Secret Project"))
    }
}
