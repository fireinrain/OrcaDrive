import Foundation
import SharedContracts

/// Accepts XPC connections from the app and its File Provider extension.
final class AgentListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let service = AgentService()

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
