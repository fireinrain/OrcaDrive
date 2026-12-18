import Foundation
import SharedContracts

/// Exported stub used by the XPC contract tests.
final class StubAgentService: NSObject, TelegramAgentXPCProtocol, @unchecked Sendable {
    let handler: @Sendable (Data) -> Data

    init(handler: @escaping @Sendable (Data) -> Data = { $0 + Data("-pong".utf8) }) {
        self.handler = handler
    }

    func perform(_ request: Data, withReply reply: @escaping (Data) -> Void) {
        reply(handler(request))
    }
}

/// Accepts one anonymous listener connection and exports the stub.
final class StubListenerDelegate: NSObject, NSXPCListenerDelegate {
    let service: StubAgentService

    init(service: StubAgentService = StubAgentService()) {
        self.service = service
    }

    func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: TelegramAgentXPCProtocol.self)
        newConnection.exportedObject = service
        newConnection.resume()
        return true
    }
}
