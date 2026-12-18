import Domain
import Foundation
import SharedContracts
import Testing

struct AgentContractsTests {
    @Test func requestResponseCodableRoundTrip() throws {
        let request = AgentRequest(
            command: .start(
                AgentStartConfiguration(
                    apiID: 42,
                    apiHash: "hash",
                    databaseDirectory: "/tmp/db",
                    filesDirectory: "/tmp/files",
                    databaseEncryptionKey: Data([1, 2, 3])
                )
            )
        )
        let decoded = try AgentCodec.decodeRequest(AgentCodec.encodeRequest(request))
        #expect(decoded == request)

        let response = AgentResponse(
            requestID: request.id,
            result: .chats([AgentChat(peerID: -100123, title: "Space", isChannel: true)])
        )
        let decodedResponse = try AgentCodec.decodeResponse(AgentCodec.encodeResponse(response))
        #expect(decodedResponse == response)
    }

    @Test func agentFailuresMapToDomainErrors() {
        #expect(AgentFailure(code: 423, message: "x").driveError == .localIndexNeedsReset)
        #expect(AgentFailure(code: 422, message: "x").driveError == .corruptIndex)
        #expect(AgentFailure(code: 409, message: "x").driveError == .versionConflict)
        #expect(AgentFailure(code: 501, message: "x").driveError == .operationNotSupported)
        #expect(AgentFailure(code: 429, message: "x").driveError == .rateLimited(retryAfter: nil))
        #expect(AgentFailure(code: 401, message: "x").driveError == .authenticationRequired)
        #expect(AgentFailure(code: 503, message: "x").driveError == .agentUnavailable)
        #expect(
            AgentFailure(code: 555, message: "x").driveError
                == .tdlib(code: 555, sanitizedMessage: "x")
        )
    }

    @Test func everyResultVariantRoundTrips() throws {
        let variants: [AgentResult] = [
            .ok,
            .authorizationState("waitingPhoneNumber"),
            .chats([]),
            .pinnedMessage(nil),
            .data(Data([0, 1, 2, 255])),
            .item(
                DriveItem(
                    kind: .file, name: "a.txt", logicalSize: 3,
                    contentVersion: VersionToken(rawValue: 1), metadataVersion: VersionToken(rawValue: 2)
                )
            ),
            .message(
                AgentMessage(peerID: 1, messageID: 2, text: "t", fileName: nil, mimeType: nil, fileSize: nil)
            ),
            .messages([
                AgentMessage(peerID: 1, messageID: 2, text: "t", fileName: "f", mimeType: "m", fileSize: 3)
            ]),
            .pinnedMessage(
                AgentMessage(
                    peerID: 1, messageID: 2, text: "#teledisco-v1",
                    fileName: "index.json", mimeType: "application/json", fileSize: 10
                )
            ),
            .syncResult(AgentSyncResult(revision: 3, adopted: 1, conflicts: 0)),
            .failure(AgentFailure(code: 400, message: "Telegram request failed")),
        ]
        for variant in variants {
            let response = AgentResponse(requestID: ULID.generate(), result: variant)
            #expect(try AgentCodec.decodeResponse(AgentCodec.encodeResponse(response)) == response)
        }
    }

    @Test func anonymousListenerRoundTrip() async throws {
        let listener = NSXPCListener.anonymous()
        let delegate = StubListenerDelegate()
        listener.delegate = delegate
        listener.resume()

        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: TelegramAgentXPCProtocol.self)
        connection.resume()
        defer {
            connection.invalidate()
            listener.invalidate()
        }

        let proxy = try #require(
            connection.remoteObjectProxyWithErrorHandler { _ in } as? TelegramAgentXPCProtocol
        )
        let payload = Data("ping".utf8)
        let reply: Data = try await withCheckedThrowingContinuation { continuation in
            proxy.perform(payload) { response in
                continuation.resume(returning: response)
            }
        }
        #expect(reply == Data("ping-pong".utf8))

        withExtendedLifetime(delegate) {}
    }

    @Test func agentClientRoundTrip() async throws {
        let listener = NSXPCListener.anonymous()
        let delegate = StubListenerDelegate(
            service: StubAgentService { requestData in
                guard let request = try? AgentCodec.decodeRequest(requestData) else {
                    return Data()
                }
                let response = AgentResponse(requestID: request.id, result: .authorizationState("waitingCode"))
                return (try? AgentCodec.encodeResponse(response)) ?? Data()
            }
        )
        listener.delegate = delegate
        listener.resume()

        let client = AgentClient(endpoint: listener.endpoint)
        defer {
            client.invalidate()
            listener.invalidate()
        }

        let request = AgentRequest(command: .authorizationState)
        let response = try await client.perform(request)
        #expect(response.requestID == request.id)
        #expect(response.result == .authorizationState("waitingCode"))

        withExtendedLifetime(delegate) {}
    }
}
