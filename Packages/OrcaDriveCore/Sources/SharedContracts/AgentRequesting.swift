import Foundation

/// Anything that can execute an agent request: the XPC client in normal runs,
/// the App Group command queue when the extension cannot reach the XPC service.
public protocol AgentRequesting: Sendable {
    func perform(_ request: AgentRequest, timeout: TimeInterval) async throws -> AgentResponse
}

extension AgentClient: AgentRequesting {}

extension AgentRequesting {
    /// Default timeout for callers that don't care about the exact value.
    public func perform(_ request: AgentRequest) async throws -> AgentResponse {
        try await perform(request, timeout: AgentClient.defaultTimeout)
    }
}

/// Client side of the App Group command queue.
public struct CommandQueueAgentClient: AgentRequesting {
    private let queue: CommandQueue

    public init(queue: CommandQueue) {
        self.queue = queue
    }

    public func perform(_ request: AgentRequest, timeout: TimeInterval) async throws -> AgentResponse {
        try await queue.send(request)
    }
}
