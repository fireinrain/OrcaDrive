import Foundation

public enum AgentClientError: Swift.Error, Sendable, Equatable {
    case invalidProxy
    case malformedResponse
    case timedOut
}

/// Client half of the XPC contract.
///
/// Deliberately thin: it only marshals versioned DTOs and never exposes
/// TDLib objects. NSXPCConnection is documented as thread-safe, hence the
/// `@unchecked Sendable` with no additional mutable state.
public final class AgentClient: @unchecked Sendable {
    /// Default reply timeout. Without it a stuck agent would freeze the UI.
    public static let defaultTimeout: TimeInterval = 60

    private let connection: NSXPCConnection

    /// Production connection to the embedded XPC service.
    public convenience init(serviceName: String) {
        self.init(connection: NSXPCConnection(serviceName: serviceName))
    }

    /// Test connection to an anonymous listener endpoint.
    public convenience init(endpoint: NSXPCListenerEndpoint) {
        self.init(connection: NSXPCConnection(listenerEndpoint: endpoint))
    }

    private init(connection: NSXPCConnection) {
        self.connection = connection
        connection.remoteObjectInterface = NSXPCInterface(with: TelegramAgentXPCProtocol.self)
        connection.resume()
    }

    public func invalidate() {
        connection.invalidate()
    }

    /// Sends one request and waits for its reply (or the timeout).
    public func perform(_ request: AgentRequest, timeout: TimeInterval = defaultTimeout) async throws -> AgentResponse {
        let requestData = try AgentCodec.encodeRequest(request)
        let box = ReplyBox()

        let responseData: Data = try await withCheckedThrowingContinuation { continuation in
            box.install(continuation)

            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                box.resume(.failure(error))
            }
            guard let agent = proxy as? TelegramAgentXPCProtocol else {
                box.resume(.failure(AgentClientError.invalidProxy))
                return
            }
            agent.perform(requestData) { data in
                box.resume(.success(data))
            }

            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                box.resume(.failure(AgentClientError.timedOut))
            }
        }

        do {
            return try AgentCodec.decodeResponse(responseData)
        } catch {
            throw AgentClientError.malformedResponse
        }
    }
}

/// Resumes a continuation exactly once: the XPC reply, the error handler and
/// the timeout may all fire, but only the first one wins.
private final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?

    func install(_ continuation: CheckedContinuation<Data, Error>) {
        lock.lock()
        defer { lock.unlock() }
        self.continuation = continuation
    }

    func resume(_ result: Result<Data, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}
