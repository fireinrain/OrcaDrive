import Domain
import Foundation
import SharedContracts

/// Bridges the non-Sendable XPC reply block into a `Task`.
///
/// Invariant: the block is thread-safe (NSXPC guarantees) and invoked exactly
/// once; the lock makes the handoff explicit instead of relying on that.
private final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var reply: ((Data) -> Void)?

    init(_ reply: @escaping (Data) -> Void) {
        self.reply = reply
    }

    func call(_ data: Data) {
        lock.lock()
        let callback = reply
        reply = nil
        lock.unlock()
        callback?(data)
    }
}

/// XPC face of the Telegram agent. All state lives in `AgentCore`.
final class AgentService: NSObject, TelegramAgentXPCProtocol {
    private let core = AgentCore()

    func perform(_ request: Data, withReply reply: @escaping (Data) -> Void) {
        let decoded: AgentRequest
        do {
            decoded = try AgentCodec.decodeRequest(request)
        } catch {
            reply(
                Self.encode(
                    requestID: ULID.generate(), result: .failure(AgentFailure(code: 400, message: "Malformed request")))
            )
            return
        }

        let box = ReplyBox(reply)
        let core = core
        Task { @Sendable in
            let result = await core.execute(decoded.command)
            box.call(Self.encode(requestID: decoded.id, result: result))
        }
    }

    private static func encode(requestID: ULID, result: AgentResult) -> Data {
        let response = AgentResponse(requestID: requestID, result: result)
        return (try? AgentCodec.encodeResponse(response)) ?? Data()
    }
}
