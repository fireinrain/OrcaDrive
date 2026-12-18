import Domain
import Foundation
import SharedContracts

/// Serves the App Group command queue by forwarding requests to the agent.
///
/// Runs in the app process (which can reach the XPC agent); the File Provider
/// extension only writes request files and waits for responses.
public actor CommandQueueServer {
    private let queue: CommandQueue
    private let executor: any AgentRequesting
    private let maxConcurrent: Int
    private var task: Task<Void, Never>?
    private var inFlight: Set<ULID> = []

    public init(queue: CommandQueue, executor: any AgentRequesting, maxConcurrent: Int = 4) {
        self.queue = queue
        self.executor = executor
        self.maxConcurrent = max(1, maxConcurrent)
    }

    public func start() {
        guard task == nil else {
            return
        }
        task = Task { [weak self] in
            await self?.run()
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    private func run() async {
        queue.prune(olderThan: 3600)
        Log.info(.xpcAgent, "command queue server started at \(queue.directory.path)")

        while !Task.isCancelled {
            // Requests run concurrently: a slow upload must not block a rename.
            let pending = (try? queue.pendingRequests()) ?? []
            for request in pending where !inFlight.contains(request.id) && inFlight.count < maxConcurrent {
                inFlight.insert(request.id)
                let id = request.id
                let url = request.url
                Task { [weak self] in
                    await self?.process(id: id, url: url)
                }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        Log.info(.xpcAgent, "command queue server stopped")
    }

    private func process(id: ULID, url: URL) async {
        await handle(id: id, url: url)
        queue.finish(id)
        inFlight.remove(id)
    }

    private func handle(id: ULID, url: URL) async {
        guard let data = try? Data(contentsOf: url),
            let request = try? AgentCodec.decodeRequest(data)
        else {
            return
        }
        do {
            let response = try await executor.perform(request, timeout: 3600)
            if case .failure(let failure) = response.result {
                Log.error(.xpcAgent, "agent failure \(failure.code): \(failure.message)")
            }
            try queue.respond(
                to: id,
                with: AgentResponse(requestID: request.id, result: response.result)
            )
        } catch {
            Log.error(.xpcAgent, "command failed: \(String(describing: error))")
            try? queue.respond(
                to: id,
                with: AgentResponse(
                    requestID: request.id,
                    result: .failure(AgentFailure(code: 503, message: "Telegram 服务不可用"))
                )
            )
        }
    }
}
