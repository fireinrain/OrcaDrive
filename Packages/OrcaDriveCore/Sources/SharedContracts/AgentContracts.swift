import Domain
import Foundation

/// XPC boundary between the app / File Provider extension and the Telegram
/// agent.
///
/// Rules (docs/17 §5):
/// - only Foundation value types cross the boundary, encoded as `Data`;
/// - no TDLib object, `NSProgress`, `FileHandle` or SQLite connection is ever
///   sent over XPC;
/// - every request carries an ID, and responses echo it.
@objc public protocol TelegramAgentXPCProtocol {
    /// Encoded `AgentRequest` in, encoded `AgentResponse` out.
    func perform(_ request: Data, withReply reply: @escaping (Data) -> Void)
}

// MARK: - Request / response envelopes

public struct AgentRequest: Codable, Sendable, Hashable {
    public let id: ULID
    public let command: AgentCommand

    public init(id: ULID = ULID.generate(), command: AgentCommand) {
        self.id = id
        self.command = command
    }

    // Encoding goes through JSONValue: compiler-synthesized Codable for the
    // large command/result enums crashes at runtime in debug builds.
    public func encode(to encoder: Encoder) throws {
        try AgentJSON.request(self).encode(to: encoder)
    }

    public init(from decoder: Decoder) throws {
        self = try AgentJSON.decodeRequest(JSONValue(from: decoder))
    }
}

public enum AgentCommand: Sendable, Hashable {
    case start(AgentStartConfiguration)
    case close
    case authorizationState
    case submitPhoneNumber(String)
    case submitCode(String)
    case submitPassword(String)
    case logOut
    case listChats(limit: Int)
    case pinnedMessage(peerID: Int64)
    case fetchRange(itemID: DriveItemID, range: ByteRange)
    case createFile(parentID: DriveItemID?, name: String, contents: Data, contentType: String?)
    case createFileFromStaging(
        parentID: DriveItemID?, name: String, contentType: String?, stagingPath: String, byteCount: Int64
    )
    /// The passphrase is a user secret: never log it, never persist it.
    case createEncryptedFile(
        parentID: DriveItemID?, name: String, contentType: String?, stagingPath: String, passphrase: String
    )
    case createDirectory(parentID: DriveItemID?, name: String)
    case renameItem(itemID: DriveItemID, newName: String)
    case moveItem(itemID: DriveItemID, newParentID: DriveItemID?)
    case deleteItem(itemID: DriveItemID)
    case restoreItem(itemID: DriveItemID)
    case recentMessages(peerID: Int64, limit: Int)
    case message(peerID: Int64, messageID: Int64)
    case downloadDocument(peerID: Int64, messageID: Int64, offset: Int64, length: Int64)
    /// Creates the private channel, registers the space and publishes an
    /// initial legacy index.
    case createSpace(title: String)
    case syncNow
}

public struct AgentStartConfiguration: Codable, Sendable, Hashable {
    public let apiID: Int
    public let apiHash: String
    public let databaseDirectory: String
    public let filesDirectory: String
    public let databaseEncryptionKey: Data
    /// Runtime-configured part size; never a hardcoded Telegram limit.
    public let maxPartSizeBytes: Int64?
    /// Optional proxy for users who cannot reach Telegram directly.
    public let proxy: AgentProxyConfiguration?

    public init(
        apiID: Int,
        apiHash: String,
        databaseDirectory: String,
        filesDirectory: String,
        databaseEncryptionKey: Data,
        maxPartSizeBytes: Int64? = nil,
        proxy: AgentProxyConfiguration? = nil
    ) {
        self.apiID = apiID
        self.apiHash = apiHash
        self.databaseDirectory = databaseDirectory
        self.filesDirectory = filesDirectory
        self.databaseEncryptionKey = databaseEncryptionKey
        self.maxPartSizeBytes = maxPartSizeBytes
        self.proxy = proxy
    }
}

public struct AgentResponse: Codable, Sendable, Hashable {
    public let requestID: ULID
    public let result: AgentResult

    public init(requestID: ULID, result: AgentResult) {
        self.requestID = requestID
        self.result = result
    }

    public func encode(to encoder: Encoder) throws {
        try AgentJSON.response(self).encode(to: encoder)
    }

    public init(from decoder: Decoder) throws {
        self = try AgentJSON.decodeResponse(JSONValue(from: decoder))
    }
}

public enum AgentResult: Sendable, Hashable {
    case ok
    case authorizationState(String)
    case chats([AgentChat])
    case pinnedMessage(AgentMessage?)
    case data(Data)
    case item(DriveItem)
    case message(AgentMessage?)
    case messages([AgentMessage])
    case syncResult(AgentSyncResult)
    case failure(AgentFailure)
}

public enum AgentConstants {
    /// XPC service name; the service is embedded in the app bundle.
    public static let serviceName = "com.fireinrian.orcadrive.TelegramAgent"
}

public struct AgentSyncResult: Codable, Sendable, Hashable {
    public let revision: Int64
    public let adopted: Int
    public let conflicts: Int

    public init(revision: Int64, adopted: Int, conflicts: Int) {
        self.revision = revision
        self.adopted = adopted
        self.conflicts = conflicts
    }
}

public struct AgentFailure: Codable, Sendable, Hashable {
    public let code: Int
    /// Already sanitized: no TDLib raw text, phone numbers or file content.
    public let message: String

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }
}

extension AgentFailure {
    /// Maps the sanitized failure onto the domain error model.
    public var driveError: DriveError {
        switch code {
        case 400: return .invalidRange
        case 401: return .authenticationRequired
        case 403: return .permissionDenied
        case 404: return .itemNotFound
        case 409: return .versionConflict
        case 410: return .remoteReferenceExpired
        case 413: return .insufficientDiskSpace
        case 422: return .corruptIndex
        case 423: return .localIndexNeedsReset
        case 429: return .rateLimited(retryAfter: nil)
        case 499: return .operationCancelled
        case 501: return .operationNotSupported
        case 503: return .agentUnavailable
        default: return .tdlib(code: code, sanitizedMessage: message)
        }
    }
}

public struct AgentChat: Codable, Sendable, Hashable {
    public let peerID: Int64
    public let title: String
    public let isChannel: Bool

    public init(peerID: Int64, title: String, isChannel: Bool) {
        self.peerID = peerID
        self.title = title
        self.isChannel = isChannel
    }
}

public struct AgentMessage: Codable, Sendable, Hashable {
    public let peerID: Int64
    public let messageID: Int64
    public let text: String?
    public let fileName: String?
    public let mimeType: String?
    public let fileSize: Int64?
    public let date: Date?

    public init(
        peerID: Int64,
        messageID: Int64,
        text: String?,
        fileName: String?,
        mimeType: String?,
        fileSize: Int64?,
        date: Date? = nil
    ) {
        self.peerID = peerID
        self.messageID = messageID
        self.text = text
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.date = date
    }
}

// MARK: - Codec

public enum AgentCodec {
    public static func encodeRequest(_ request: AgentRequest) throws -> Data {
        try JSONEncoder().encode(request)
    }

    public static func decodeRequest(_ data: Data) throws -> AgentRequest {
        try JSONDecoder().decode(AgentRequest.self, from: data)
    }

    public static func encodeResponse(_ response: AgentResponse) throws -> Data {
        try JSONEncoder().encode(response)
    }

    public static func decodeResponse(_ data: Data) throws -> AgentResponse {
        try JSONDecoder().decode(AgentResponse.self, from: data)
    }
}
