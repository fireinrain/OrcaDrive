import ApplicationServices
import Domain
import Foundation
import SharedContracts
import Testing

/// Returns a canned result and records the commands it saw.
private actor StubExecutor: AgentRequesting {
    private let result: AgentResult
    private(set) var seen: [AgentCommand] = []

    init(result: AgentResult) {
        self.result = result
    }

    func perform(_ request: AgentRequest, timeout: TimeInterval) async throws -> AgentResponse {
        seen.append(request.command)
        return AgentResponse(requestID: request.id, result: result)
    }
}

/// Blocks the first request until released.
private actor GatedExecutor: AgentRequesting {
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var started = 0

    func perform(_ request: AgentRequest, timeout: TimeInterval) async throws -> AgentResponse {
        started += 1
        if started == 1 {
            await withCheckedContinuation { continuation in
                gate = continuation
            }
        }
        return AgentResponse(requestID: request.id, result: .ok)
    }

    func release() {
        gate?.resume()
        gate = nil
    }
}

struct CommandQueueTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(ULID.generate().description)")
    }

    @Test func requestResponseRoundTrip() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let client = CommandQueue(
            configuration: .init(directory: directory, pollInterval: 0.01, responseTimeout: 5)
        )
        let server = CommandQueue(configuration: .init(directory: directory))
        let request = AgentRequest(command: .authorizationState)

        let pending = Task { try await client.send(request) }

        var entry: (id: ULID, url: URL)?
        for _ in 0..<200 {
            entry = try server.pendingRequests().first
            if entry != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let first = try #require(entry)
        let decoded = try AgentCodec.decodeRequest(Data(contentsOf: first.url))
        #expect(decoded.id == first.id)

        try server.respond(
            to: first.id,
            with: AgentResponse(requestID: decoded.id, result: .authorizationState("waitingCode"))
        )
        server.finish(first.id)

        let response = try await pending.value
        #expect(response.requestID == decoded.id)
        #expect(response.result == .authorizationState("waitingCode"))
    }

    @Test func timesOutWithoutResponseAndCleansUp() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let client = CommandQueue(
            configuration: .init(directory: directory, pollInterval: 0.01, responseTimeout: 0.2)
        )
        do {
            _ = try await client.send(AgentRequest(command: .authorizationState))
            Issue.record("Expected timedOut")
        } catch let error as CommandQueue.QueueError {
            #expect(error == .timedOut)
        }
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(remaining.isEmpty)
    }

    @Test func pendingRequestsSortByULID() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = CommandQueue(configuration: .init(directory: directory))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let older = ULID.generate(at: Date(timeIntervalSince1970: 100))
        let newer = ULID.generate(at: Date(timeIntervalSince1970: 200))
        try Data().write(to: CommandQueue.requestURL(directory: directory, id: newer))
        try Data().write(to: CommandQueue.requestURL(directory: directory, id: older))

        #expect(try queue.pendingRequests().map(\.id) == [older, newer])
    }

    @Test func prunesOnlyStaleFiles() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = CommandQueue(configuration: .init(directory: directory))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let stale = directory.appendingPathComponent("stale.request.json")
        let fresh = directory.appendingPathComponent("fresh.request.json")
        try Data().write(to: stale)
        try Data().write(to: fresh)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: stale.path
        )

        queue.prune(olderThan: 3600)

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
    }

    @Test func serverProcessesRequestsConcurrently() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let queue = CommandQueue(
            configuration: .init(directory: directory, pollInterval: 0.01, responseTimeout: 10)
        )
        let executor = GatedExecutor()
        let server = CommandQueueServer(queue: queue, executor: executor)
        await server.start()

        let slow = Task { try await queue.send(AgentRequest(command: .close)) }

        var waited = 0
        while await executor.started == 0 && waited < 300 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waited += 1
        }

        // The second request must complete while the first is still gated.
        let fast = Task { try await queue.send(AgentRequest(command: .authorizationState)) }
        let fastResponse = try await fast.value
        #expect(fastResponse.result == .ok)

        await executor.release()
        _ = try await slow.value
        await server.stop()
    }

    @Test func serverForwardsToExecutorAndReplies() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let queue = CommandQueue(
            configuration: .init(directory: directory, pollInterval: 0.01, responseTimeout: 5)
        )
        let executor = StubExecutor(result: .authorizationState("ready"))
        let server = CommandQueueServer(queue: queue, executor: executor)
        await server.start()

        let response = try await queue.send(AgentRequest(command: .authorizationState))
        #expect(response.result == .authorizationState("ready"))
        #expect(await executor.seen.count == 1)

        await server.stop()
    }
}
