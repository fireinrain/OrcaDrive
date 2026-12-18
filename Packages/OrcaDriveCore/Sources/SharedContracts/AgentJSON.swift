import Domain
import Foundation

/// Manual JSON projection for the agent protocol.
///
/// Built on `JSONValue` (a small enum with a hand-written `Codable`) instead of
/// synthesized conformances for the large `AgentCommand` / `AgentResult`
/// enums, whose compiler-generated `Codable` crashes at runtime in debug
/// builds. Nested payloads are carried as base64 JSON strings.
enum AgentJSON {
    enum CodingError: Swift.Error {
        case missingField
        case unknownType
        case invalidPayload
    }

    // MARK: - Payload helpers

    static func payload<T: Encodable>(_ value: T) throws -> JSONValue {
        .string(try JSONEncoder().encode(value).base64EncodedString())
    }

    static func payload<T: Encodable>(_ value: T?) throws -> JSONValue {
        guard let value else {
            return .null
        }
        return try payload(value)
    }

    static func decodePayload<T: Decodable>(_ type: T.Type, from value: JSONValue?) throws -> T {
        guard case .string(let base64)? = value,
            let data = Data(base64Encoded: base64)
        else {
            throw CodingError.missingField
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func decodePayload<T: Decodable>(_ type: T.Type, from value: JSONValue?) throws -> T? {
        if value == nil || value == .null {
            return nil
        }
        // Explicit T result type selects the non-optional overload; without it
        // this would recurse into itself.
        let decoded: T = try decodePayload(type, from: value)
        return decoded
    }

    static func string(_ value: JSONValue?) throws -> String {
        guard case .string(let string)? = value else {
            throw CodingError.missingField
        }
        return string
    }

    static func int64(_ value: JSONValue?) throws -> Int64 {
        guard case .integer(let number)? = value else {
            throw CodingError.missingField
        }
        return number
    }

    static func int(_ value: JSONValue?) throws -> Int {
        Int(try int64(value))
    }

    static func data(_ value: JSONValue?) throws -> Data {
        guard case .string(let base64)? = value, let data = Data(base64Encoded: base64) else {
            throw CodingError.missingField
        }
        return data
    }

    // MARK: - Command

    static func command(_ command: AgentCommand) throws -> JSONValue {
        var object: [String: JSONValue] = [:]
        switch command {
        case .start(let configuration):
            object["type"] = .string("start")
            object["start"] = try payload(configuration)
        case .close:
            object["type"] = .string("close")
        case .authorizationState:
            object["type"] = .string("authorizationState")
        case .submitPhoneNumber(let value):
            object["type"] = .string("submitPhoneNumber")
            object["value"] = .string(value)
        case .submitCode(let value):
            object["type"] = .string("submitCode")
            object["value"] = .string(value)
        case .submitPassword(let value):
            object["type"] = .string("submitPassword")
            object["value"] = .string(value)
        case .logOut:
            object["type"] = .string("logOut")
        case .listChats(let limit):
            object["type"] = .string("listChats")
            object["limit"] = .integer(Int64(limit))
        case .pinnedMessage(let peerID):
            object["type"] = .string("pinnedMessage")
            object["peerID"] = .integer(peerID)
        case .fetchRange(let itemID, let range):
            object["type"] = .string("fetchRange")
            object["itemID"] = try payload(itemID)
            object["range"] = try payload(range)
        case .createFile(let parentID, let name, let contents, let contentType):
            object["type"] = .string("createFile")
            object["parentID"] = try payload(parentID)
            object["name"] = .string(name)
            object["contents"] = .string(contents.base64EncodedString())
            object["contentType"] = try payload(contentType)
        case .createFileFromStaging(let parentID, let name, let contentType, let stagingPath, let byteCount):
            object["type"] = .string("createFileFromStaging")
            object["parentID"] = try payload(parentID)
            object["name"] = .string(name)
            object["contentType"] = try payload(contentType)
            object["stagingPath"] = .string(stagingPath)
            object["byteCount"] = .integer(byteCount)
        case .createEncryptedFile(let parentID, let name, let contentType, let stagingPath, let passphrase):
            object["type"] = .string("createEncryptedFile")
            object["parentID"] = try payload(parentID)
            object["name"] = .string(name)
            object["contentType"] = try payload(contentType)
            object["stagingPath"] = .string(stagingPath)
            object["passphrase"] = .string(passphrase)
        case .createDirectory(let parentID, let name):
            object["type"] = .string("createDirectory")
            object["parentID"] = try payload(parentID)
            object["name"] = .string(name)
        case .renameItem(let itemID, let newName):
            object["type"] = .string("renameItem")
            object["itemID"] = try payload(itemID)
            object["newName"] = .string(newName)
        case .moveItem(let itemID, let newParentID):
            object["type"] = .string("moveItem")
            object["itemID"] = try payload(itemID)
            object["newParentID"] = try payload(newParentID)
        case .deleteItem(let itemID):
            object["type"] = .string("deleteItem")
            object["itemID"] = try payload(itemID)
        case .restoreItem(let itemID):
            object["type"] = .string("restoreItem")
            object["itemID"] = try payload(itemID)
        case .recentMessages(let peerID, let limit):
            object["type"] = .string("recentMessages")
            object["peerID"] = .integer(peerID)
            object["limit"] = .integer(Int64(limit))
        case .message(let peerID, let messageID):
            object["type"] = .string("message")
            object["peerID"] = .integer(peerID)
            object["messageID"] = .integer(messageID)
        case .createSpace(let title):
            object["type"] = .string("createSpace")
            object["title"] = .string(title)
        case .syncNow:
            object["type"] = .string("syncNow")
        case .downloadDocument(let peerID, let messageID, let offset, let length):
            object["type"] = .string("downloadDocument")
            object["peerID"] = .integer(peerID)
            object["messageID"] = .integer(messageID)
            object["offset"] = .integer(offset)
            object["length"] = .integer(length)
        }
        return .object(object)
    }

    static func decodeCommand(_ value: JSONValue) throws -> AgentCommand {
        guard case .object(let object) = value else {
            throw CodingError.invalidPayload
        }
        switch try string(object["type"]) {
        case "start":
            return .start(try decodePayload(AgentStartConfiguration.self, from: object["start"]))
        case "close":
            return .close
        case "authorizationState":
            return .authorizationState
        case "submitPhoneNumber":
            return .submitPhoneNumber(try string(object["value"]))
        case "submitCode":
            return .submitCode(try string(object["value"]))
        case "submitPassword":
            return .submitPassword(try string(object["value"]))
        case "logOut":
            return .logOut
        case "listChats":
            return .listChats(limit: try int(object["limit"]))
        case "pinnedMessage":
            return .pinnedMessage(peerID: try int64(object["peerID"]))
        case "fetchRange":
            return .fetchRange(
                itemID: try decodePayload(DriveItemID.self, from: object["itemID"]),
                range: try decodePayload(ByteRange.self, from: object["range"])
            )
        case "createFile":
            return .createFile(
                parentID: try decodePayload(DriveItemID.self, from: object["parentID"]),
                name: try string(object["name"]),
                contents: try data(object["contents"]),
                contentType: try decodePayload(String.self, from: object["contentType"])
            )
        case "createFileFromStaging":
            return .createFileFromStaging(
                parentID: try decodePayload(DriveItemID.self, from: object["parentID"]),
                name: try string(object["name"]),
                contentType: try decodePayload(String.self, from: object["contentType"]),
                stagingPath: try string(object["stagingPath"]),
                byteCount: try int64(object["byteCount"])
            )
        case "createEncryptedFile":
            return .createEncryptedFile(
                parentID: try decodePayload(DriveItemID.self, from: object["parentID"]),
                name: try string(object["name"]),
                contentType: try decodePayload(String.self, from: object["contentType"]),
                stagingPath: try string(object["stagingPath"]),
                passphrase: try string(object["passphrase"])
            )
        case "createDirectory":
            return .createDirectory(
                parentID: try decodePayload(DriveItemID.self, from: object["parentID"]),
                name: try string(object["name"])
            )
        case "renameItem":
            return .renameItem(
                itemID: try decodePayload(DriveItemID.self, from: object["itemID"]),
                newName: try string(object["newName"])
            )
        case "moveItem":
            return .moveItem(
                itemID: try decodePayload(DriveItemID.self, from: object["itemID"]),
                newParentID: try decodePayload(DriveItemID.self, from: object["newParentID"])
            )
        case "deleteItem":
            return .deleteItem(itemID: try decodePayload(DriveItemID.self, from: object["itemID"]))
        case "restoreItem":
            return .restoreItem(itemID: try decodePayload(DriveItemID.self, from: object["itemID"]))
        case "recentMessages":
            return .recentMessages(peerID: try int64(object["peerID"]), limit: try int(object["limit"]))
        case "message":
            return .message(peerID: try int64(object["peerID"]), messageID: try int64(object["messageID"]))
        case "createSpace":
            return .createSpace(title: try string(object["title"]))
        case "syncNow":
            return .syncNow
        case "downloadDocument":
            return .downloadDocument(
                peerID: try int64(object["peerID"]),
                messageID: try int64(object["messageID"]),
                offset: try int64(object["offset"]),
                length: try int64(object["length"])
            )
        default:
            throw CodingError.unknownType
        }
    }

    // MARK: - Result

    static func result(_ result: AgentResult) throws -> JSONValue {
        var object: [String: JSONValue] = [:]
        switch result {
        case .ok:
            object["type"] = .string("ok")
        case .authorizationState(let state):
            object["type"] = .string("authorizationState")
            object["state"] = .string(state)
        case .chats(let chats):
            object["type"] = .string("chats")
            object["chats"] = try payload(chats)
        case .pinnedMessage(let message):
            object["type"] = .string("pinnedMessage")
            object["message"] = try payload(message)
        case .message(let message):
            object["type"] = .string("message")
            object["message"] = try payload(message)
        case .messages(let messages):
            object["type"] = .string("messages")
            object["messages"] = try payload(messages)
        case .syncResult(let result):
            object["type"] = .string("syncResult")
            object["sync"] = try payload(result)
        case .data(let data):
            object["type"] = .string("data")
            object["data"] = .string(data.base64EncodedString())
        case .item(let item):
            object["type"] = .string("item")
            object["item"] = try payload(item)
        case .failure(let failure):
            object["type"] = .string("failure")
            object["failure"] = try payload(failure)
        }
        return .object(object)
    }

    static func decodeResult(_ value: JSONValue) throws -> AgentResult {
        guard case .object(let object) = value else {
            throw CodingError.invalidPayload
        }
        switch try string(object["type"]) {
        case "ok":
            return .ok
        case "authorizationState":
            return .authorizationState(try string(object["state"]))
        case "chats":
            return .chats(try decodePayload([AgentChat].self, from: object["chats"]))
        case "pinnedMessage":
            return .pinnedMessage(try decodePayload(AgentMessage.self, from: object["message"]))
        case "message":
            return .message(try decodePayload(AgentMessage.self, from: object["message"]))
        case "messages":
            return .messages(try decodePayload([AgentMessage].self, from: object["messages"]))
        case "syncResult":
            return .syncResult(try decodePayload(AgentSyncResult.self, from: object["sync"]))
        case "data":
            return .data(try data(object["data"]))
        case "item":
            return .item(try decodePayload(DriveItem.self, from: object["item"]))
        case "failure":
            return .failure(try decodePayload(AgentFailure.self, from: object["failure"]))
        default:
            throw CodingError.unknownType
        }
    }

    // MARK: - Envelopes

    static func request(_ request: AgentRequest) throws -> JSONValue {
        .object([
            "id": .string(request.id.description),
            "command": try command(request.command),
        ])
    }

    static func decodeRequest(_ value: JSONValue) throws -> AgentRequest {
        guard case .object(let object) = value,
            let id = ULID(try string(object["id"])),
            let commandValue = object["command"]
        else {
            throw CodingError.invalidPayload
        }
        return AgentRequest(id: id, command: try decodeCommand(commandValue))
    }

    static func response(_ response: AgentResponse) throws -> JSONValue {
        .object([
            "requestID": .string(response.requestID.description),
            "result": try result(response.result),
        ])
    }

    static func decodeResponse(_ value: JSONValue) throws -> AgentResponse {
        guard case .object(let object) = value,
            let requestID = ULID(try string(object["requestID"])),
            let resultValue = object["result"]
        else {
            throw CodingError.invalidPayload
        }
        return AgentResponse(requestID: requestID, result: try decodeResult(resultValue))
    }
}
