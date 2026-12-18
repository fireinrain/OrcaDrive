import SharedContracts
import XCTest

final class AgentConnectionTests: XCTestCase {
    /// Runtime check that the app can reach the embedded TelegramAgent XPC
    /// service. The extension -> agent path is a separate process boundary and
    /// is still unverified.
    func testAgentRespondsOverXPC() async throws {
        let client = AgentClient(serviceName: AgentConstants.serviceName)
        defer { client.invalidate() }

        let request = AgentRequest(command: .authorizationState)
        let response = try await client.perform(request)

        XCTAssertEqual(response.requestID, request.id)
        guard case .authorizationState(let state) = response.result else {
            XCTFail("Unexpected result: \(response.result)")
            return
        }
        XCTAssertFalse(state.isEmpty)
    }
}
