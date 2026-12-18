import ApplicationServices
import Domain
import Foundation
import SharedContracts
import Testing

@testable import TelegramCore

struct AgentBackedDiscoveryTests {
    private func startStub(
        _ handler: @escaping @Sendable (AgentRequest) -> AgentResult
    ) -> (client: AgentClient, listener: NSXPCListener, delegate: StubListenerDelegate) {
        let listener = NSXPCListener.anonymous()
        let delegate = StubListenerDelegate(
            service: StubAgentService { requestData in
                guard let request = try? AgentCodec.decodeRequest(requestData) else {
                    return Data()
                }
                let result = handler(request)
                let response = AgentResponse(requestID: request.id, result: result)
                return (try? AgentCodec.encodeResponse(response)) ?? Data()
            }
        )
        listener.delegate = delegate
        listener.resume()
        let client = AgentClient(endpoint: listener.endpoint)
        return (client, listener, delegate)
    }

    @Test func mapsAgentResponses() async throws {
        let stub = startStub { request in
            switch request.command {
            case .listChats:
                return .chats([AgentChat(peerID: 12, title: "Space", isChannel: true)])
            case .pinnedMessage:
                return .pinnedMessage(
                    AgentMessage(peerID: 12, messageID: 5, text: "pin", fileName: nil, mimeType: nil, fileSize: nil)
                )
            case .message:
                return .message(nil)
            case .recentMessages:
                return .messages([
                    AgentMessage(
                        peerID: 12,
                        messageID: 6,
                        text: "hi",
                        fileName: "a.bin",
                        mimeType: "application/octet-stream",
                        fileSize: 9,
                        date: Date(timeIntervalSince1970: 100)
                    )
                ])
            case .downloadDocument:
                return .data(Data([1, 2, 3]))
            default:
                return .failure(AgentFailure(code: 500, message: "unexpected"))
            }
        }
        defer {
            stub.client.invalidate()
            stub.listener.invalidate()
        }
        let discovery = AgentBackedDiscovery(client: stub.client)
        let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 12))

        let chats = try await discovery.listChats(limit: 10)
        #expect(chats == [TelegramChat(peer: peer, title: "Space", isChannel: true)])

        let pinned = try await discovery.pinnedMessage(in: peer)
        #expect(pinned?.text == "pin")

        #expect(try await discovery.message(peer: peer, messageID: RemoteMessageID(rawValue: 5)) == nil)

        let recent = try await discovery.recentMessages(in: peer, limit: 10)
        #expect(recent.first?.document?.fileName == "a.bin")
        #expect(recent.first?.document?.size == 9)
        #expect(recent.first?.date == Date(timeIntervalSince1970: 100))

        let data = try await discovery.downloadDocument(
            peer: peer, messageID: RemoteMessageID(rawValue: 6), range: try ByteRange(offset: 0, length: 3)
        )
        #expect(data == Data([1, 2, 3]))

        withExtendedLifetime(stub.delegate) {}
    }

    @Test func failureIsMappedToDomainError() async throws {
        let stub = startStub { _ in
            .failure(AgentFailure(code: 429, message: "请求过于频繁"))
        }
        defer {
            stub.client.invalidate()
            stub.listener.invalidate()
        }
        let discovery = AgentBackedDiscovery(client: stub.client)

        do {
            _ = try await discovery.listChats(limit: 1)
            Issue.record("Expected rateLimited")
        } catch let error as DriveError {
            #expect(error == .rateLimited(retryAfter: nil))
        }

        withExtendedLifetime(stub.delegate) {}
    }
}
