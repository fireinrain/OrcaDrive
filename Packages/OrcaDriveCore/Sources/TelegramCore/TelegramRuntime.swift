import Domain
import Foundation
import SharedContracts
// TDLibKit types stay inside the runtime actor.
@preconcurrency import TDLibKit

/// Hands a non-Sendable legacy object to exactly one dedicated queue.
///
/// Invariant: after the handoff the boxed value is only touched by that queue.
final class UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// Single owner of TDLib inside one process (AGENTS.md §4.2).
///
/// - Exactly one `TDLibClientManager` and one active client per runtime.
/// - Updates are consumed from an `AsyncStream` fed synchronously by TDLibKit's
///   serial update queue, so ordering is preserved.
/// - `closeClients()` is blocking and runs on a dedicated lifecycle queue,
///   never on the main thread.
public actor TelegramRuntime {
    public struct Configuration: Sendable, Equatable {
        public let apiID: Int
        public let apiHash: String
        public let databaseDirectory: String
        public let filesDirectory: String
        public let databaseEncryptionKey: Data
        public let applicationVersion: String
        public let deviceModel: String
        public let systemVersion: String
        public let systemLanguageCode: String

        public init(
            apiID: Int,
            apiHash: String,
            databaseDirectory: String,
            filesDirectory: String,
            databaseEncryptionKey: Data,
            applicationVersion: String = "0.1.0",
            deviceModel: String = "Mac",
            systemVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
            systemLanguageCode: String = "zh-Hans"
        ) {
            self.apiID = apiID
            self.apiHash = apiHash
            self.databaseDirectory = databaseDirectory
            self.filesDirectory = filesDirectory
            self.databaseEncryptionKey = databaseEncryptionKey
            self.applicationVersion = applicationVersion
            self.deviceModel = deviceModel
            self.systemVersion = systemVersion
            self.systemLanguageCode = systemLanguageCode
        }
    }

    /// Domain-level authorization state (docs/04 §5), never raw TDLib JSON.
    public enum State: String, Sendable, Equatable {
        case idle
        case waitingParameters
        case waitingPhoneNumber
        case waitingCode
        case waitingPassword
        case waitingRegistration
        case waitingOtherDeviceConfirmation
        case ready
        case loggingOut
        case closing
        case closed
    }

    public enum TelegramRuntimeError: Swift.Error, Sendable, Equatable {
        case notStarted
        case tdlib(code: Int, message: String)
        case malformedResponse
        case invalidProxy
    }

    public private(set) var state: State = .idle
    public private(set) var lastError: TelegramRuntimeError?

    private let decoder: JSONDecoder
    private let queryEncoder: JSONEncoder
    private var configuration: Configuration?
    private var manager: TDLibClientManager?
    var client: TDLibClient?
    private var updateContinuation: AsyncStream<Data>.Continuation?
    private var updateTask: Task<Void, Never>?
    private var authorizationContinuations: [ULID: AsyncStream<State>.Continuation] = [:]

    // Generated-file uploads, keyed by TDLib conversion string.
    var pendingGenerations: [String: PendingGeneration] = [:]
    var generationTasks: [String: Task<Void, Never>] = [:]
    var generationConversions: [TdInt64: String] = [:]

    private static let lifecycleQueue = DispatchQueue(label: "com.orcadrive.telegram.lifecycle")

    public init() {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = decoder

        // TDLibKit's DTO.make(with:) uses a plain JSONEncoder unless one is
        // injected; TDLib expects snake_case field names.
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        self.queryEncoder = encoder
    }

    // MARK: - Lifecycle

    public func start(configuration: Configuration) {
        guard manager == nil else {
            return
        }
        self.configuration = configuration

        let (updates, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .unbounded)
        updateContinuation = continuation

        let manager = TDLibClientManager()
        self.manager = manager
        let client = manager.createClient { data, _ in
            // Runs synchronously on TDLibKit's serial update queue;
            // yielding here preserves update order.
            continuation.yield(data)
        }
        self.client = client

        updateTask = Task { [weak self] in
            for await data in updates {
                await self?.handle(updateData: data)
            }
        }
    }

    /// Stops new work, persists/closes TDLib, then finishes observers.
    public func close() async {
        guard let manager else {
            return
        }
        Log.info(.telegramAuth, "closing runtime")

        setState(.closing)
        updateContinuation?.finish()
        updateContinuation = nil
        updateTask?.cancel()
        updateTask = nil
        for task in generationTasks.values {
            task.cancel()
        }
        generationTasks.removeAll()
        pendingGenerations.removeAll()
        generationConversions.removeAll()
        client = nil

        let box = UncheckedSendableBox(manager)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Self.lifecycleQueue.async {
                box.value.closeClients()
                continuation.resume()
            }
        }

        self.manager = nil
        setState(.closed)
        for continuation in authorizationContinuations.values {
            continuation.finish()
        }
        authorizationContinuations.removeAll()
    }

    // MARK: - Observation

    public func authorizationEvents() -> AsyncStream<State> {
        let (stream, continuation) = AsyncStream<State>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = ULID.generate()
        authorizationContinuations[id] = continuation
        continuation.yield(state)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    /// Waits until TDLib confirms that an outgoing message was sent.
    ///
    /// Polling `getMessage` avoids a race: the `updateMessageSendSucceeded`
    /// notification may arrive before a waiter is registered.
    public func awaitMessageSent(chatID: Int64, messageID: Int64, timeout: TimeInterval = 600) async throws -> Message {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            try Task.checkCancellation()
            let message = try await getMessage(chatID: chatID, messageID: messageID)
            if message.sendingState == nil {
                return message
            }
            if Date() > deadline {
                throw DriveError.networkUnavailable
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private func getMessage(chatID: Int64, messageID: Int64) async throws -> Message {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }
        do {
            return try await client.getMessage(chatId: chatID, messageId: messageID)
        } catch let error as TDLibKit.Error {
            throw Self.mapTDLibError(error)
        }
    }

    private func removeContinuation(_ id: ULID) {
        authorizationContinuations[id] = nil
    }

    // MARK: - Authorization actions

    public func submitPhoneNumber(_ phoneNumber: String) async throws {
        try await send(dto(SetAuthenticationPhoneNumber(phoneNumber: phoneNumber, settings: nil)))
    }

    public func submitCode(_ code: String) async throws {
        try await send(dto(CheckAuthenticationCode(code: code)))
    }

    public func submitPassword(_ password: String) async throws {
        try await send(dto(CheckAuthenticationPassword(password: password)))
    }

    public func register(firstName: String, lastName: String) async throws {
        try await send(dto(RegisterUser(disableNotification: false, firstName: firstName, lastName: lastName)))
    }

    public func logOut() async throws {
        try await send(dto(LogOut()))
    }

    // MARK: - Update handling

    private func handle(updateData: Data) async {
        guard let update = try? decoder.decode(Update.self, from: updateData) else {
            return
        }
        switch update {
        case .updateAuthorizationState(let payload):
            await applyAuthorizationState(payload.authorizationState)
        case .updateFileGenerationStart(let payload):
            startFileGeneration(payload)
        case .updateFileGenerationStop(let payload):
            stopFileGeneration(payload)

        default:
            break
        }
    }

    private func applyAuthorizationState(_ authorizationState: AuthorizationState) async {
        switch authorizationState {
        case .authorizationStateWaitTdlibParameters:
            setState(.waitingParameters)
            await sendParameters()
        case .authorizationStateWaitPhoneNumber:
            setState(.waitingPhoneNumber)
        case .authorizationStateWaitCode:
            setState(.waitingCode)
        case .authorizationStateWaitPassword:
            setState(.waitingPassword)
        case .authorizationStateWaitRegistration:
            setState(.waitingRegistration)
        case .authorizationStateWaitOtherDeviceConfirmation:
            setState(.waitingOtherDeviceConfirmation)
        case .authorizationStateReady:
            setState(.ready)
        case .authorizationStateLoggingOut:
            setState(.loggingOut)
        case .authorizationStateClosing:
            setState(.closing)
        case .authorizationStateClosed:
            setState(.closed)
            for continuation in authorizationContinuations.values {
                continuation.finish()
            }
            authorizationContinuations.removeAll()
        default:
            break
        }
    }

    private func sendParameters() async {
        guard let configuration else {
            return
        }
        do {
            try await send(
                dto(
                    SetTdlibParameters(
                        apiHash: configuration.apiHash,
                        apiId: configuration.apiID,
                        applicationVersion: configuration.applicationVersion,
                        databaseDirectory: configuration.databaseDirectory,
                        databaseEncryptionKey: configuration.databaseEncryptionKey,
                        deviceModel: configuration.deviceModel,
                        filesDirectory: configuration.filesDirectory,
                        systemLanguageCode: configuration.systemLanguageCode,
                        systemVersion: configuration.systemVersion,
                        useChatInfoDatabase: true,
                        useFileDatabase: true,
                        useMessageDatabase: true,
                        useSecretChats: false,
                        useTestDc: false
                    )
                )
            )
        } catch let error as TelegramRuntimeError {
            lastError = error
        } catch {
            lastError = .malformedResponse
        }
    }

    // MARK: - Internals

    private func dto<T: Codable>(_ payload: T) -> DTO<T> {
        DTO(payload, encoder: queryEncoder)
    }

    private func send(_ query: TdQuery) async throws {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }
        let response = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Data, Swift.Error>) in
            do {
                try client.send(query: query) { data in
                    continuation.resume(returning: data)
                }
            } catch {
                continuation.resume(throwing: error)
            }
        }
        try Self.checkForError(response)
    }

    private static func checkForError(_ data: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TelegramRuntimeError.malformedResponse
        }
        guard object["@type"] as? String == "error" else {
            return
        }
        let code = object["code"] as? Int ?? 0
        let message = object["message"] as? String ?? "unknown"
        throw TelegramRuntimeError.tdlib(code: code, message: message)
    }

    private func setState(_ newState: State) {
        state = newState
        Log.debug(.telegramAuth, "state -> \(newState.rawValue)")
        for continuation in authorizationContinuations.values {
            continuation.yield(newState)
        }
    }
}
