import Domain
import Foundation
// TDLibKit types are not Sendable. They never leave this actor: every
// public surface below converts to domain value types first.
@preconcurrency import TDLibKit

// MARK: - Domain projections

public struct TelegramChat: Hashable, Sendable {
    /// TDLib chat ID inside one account; it is not a global Telegram identity.
    public let peer: PeerIdentity
    public let title: String
    public let isChannel: Bool

    public init(peer: PeerIdentity, title: String, isChannel: Bool) {
        self.peer = peer
        self.title = title
        self.isChannel = isChannel
    }
}

public struct TelegramDocument: Hashable, Sendable {
    /// TDLib local file ID: transient, never persisted across launches.
    public let fileID: Int
    public let uniqueID: String?
    public let fileName: String
    public let mimeType: String
    public let size: Int64

    public init(fileID: Int, uniqueID: String?, fileName: String, mimeType: String, size: Int64) {
        self.fileID = fileID
        self.uniqueID = uniqueID
        self.fileName = fileName
        self.mimeType = mimeType
        self.size = size
    }
}

public struct TelegramMessage: Hashable, Sendable {
    public let peer: PeerIdentity
    public let messageID: RemoteMessageID
    public let date: Foundation.Date
    public let text: String?
    public let document: TelegramDocument?

    public init(
        peer: PeerIdentity,
        messageID: RemoteMessageID,
        date: Foundation.Date,
        text: String?,
        document: TelegramDocument?
    ) {
        self.peer = peer
        self.messageID = messageID
        self.date = date
        self.text = text
        self.document = document
    }
}

// MARK: - Generated-file upload state

struct PendingGeneration {
    let contents: AsyncThrowingStream<Data, Swift.Error>
    let expectedSize: Int64
    var generationID: TdInt64?
    var error: (any Swift.Error)?
}

// MARK: - TDLib transport

extension TelegramRuntime: TelegramTransport {
    public func sendDocument(_ request: SendDocumentRequest) async throws -> SentDocument {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }

        let conversion = "orcadrive-\(ULID.generate().description)"
        pendingGenerations[conversion] = PendingGeneration(
            contents: request.contents, expectedSize: request.byteCount
        )
        defer {
            pendingGenerations[conversion] = nil
            generationTasks[conversion] = nil
        }

        let inputFile = InputFile.inputFileGenerated(
            InputFileGenerated(
                conversion: conversion,
                expectedSize: request.byteCount,
                originalPath: request.fileName
            )
        )
        let document = InputDocument(
            disableContentTypeDetection: false,
            document: inputFile,
            thumbnail: nil
        )
        let content = InputMessageContent.inputMessageDocument(
            InputMessageDocument(
                caption: request.caption.map { FormattedText(entities: [], text: $0) },
                document: document
            )
        )

        var message: Message
        do {
            message = try await client.sendMessage(
                chatId: request.peer.peerID.rawValue,
                inputMessageContent: content,
                options: nil,
                replyMarkup: nil,
                replyTo: nil,
                topicId: nil
            )
        } catch let error as TDLibKit.Error {
            throw Self.mapTDLibError(error)
        }

        // The generation pump records its own failure before TDLib completes upload.
        if let task = generationTasks[conversion] {
            await task.value
        }
        // `sendMessage` may return before the file upload finishes; pinning or
        // indexing such a message fails. Wait for TDLib's confirmation.
        if message.sendingState != nil {
            message = try await awaitMessageSent(
                chatID: request.peer.peerID.rawValue, messageID: message.id
            )
        }
        if let generationError = pendingGenerations[conversion]?.error {
            if let driveError = generationError as? DriveError {
                throw driveError
            }
            throw DriveError.operationCancelled
        }

        guard let file = Self.documentFile(in: message) else {
            throw DriveError.remoteObjectNotFound
        }
        return SentDocument(
            peer: request.peer,
            messageID: RemoteMessageID(rawValue: message.id),
            byteCount: file.size,
            fileUniqueID: file.remote.uniqueId
        )
    }

    public func downloadRange(_ request: DownloadRangeRequest) async throws -> Data {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }

        let message: Message
        do {
            message = try await client.getMessage(
                chatId: request.peer.peerID.rawValue,
                messageId: request.messageID.rawValue
            )
        } catch let error as TDLibKit.Error {
            throw Self.mapTDLibError(error)
        }
        guard let file = Self.documentFile(in: message) else {
            throw DriveError.remoteObjectNotFound
        }
        try request.range.validate(fileSize: file.size)

        do {
            // synchronous: returns once the requested range is available (or failed).
            _ = try await client.downloadFile(
                fileId: file.id,
                limit: request.range.length,
                offset: request.range.offset,
                priority: 16,
                synchronous: true
            )
            let part = try await client.readFilePart(
                count: request.range.length,
                fileId: file.id,
                offset: request.range.offset
            )
            guard Int64(part.data.count) == request.range.length else {
                throw DriveError.integrityCheckFailed
            }
            return part.data
        } catch let error as TDLibKit.Error {
            throw Self.mapTDLibError(error)
        }
    }

    public func deleteMessage(peer: PeerIdentity, messageID: RemoteMessageID) async throws {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }
        do {
            _ = try await client.deleteMessages(
                chatId: peer.peerID.rawValue,
                messageIds: [messageID.rawValue],
                revoke: true
            )
        } catch let error as TDLibKit.Error {
            throw Self.mapTDLibError(error)
        }
    }

    public func pinMessage(peer: PeerIdentity, messageID: RemoteMessageID, silently: Bool) async throws {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }
        do {
            _ = try await client.pinChatMessage(
                chatId: peer.peerID.rawValue,
                disableNotification: silently,
                messageId: messageID.rawValue,
                onlyForSelf: false
            )
        } catch let error as TDLibKit.Error {
            throw Self.mapTDLibError(error)
        }
    }
}

// MARK: - Discovery

extension TelegramRuntime {
    /// Main chat list, one page. Directory enumeration must stay paged
    /// (AGENTS.md §5).
    public func chats(limit: Int = 100) async throws -> [TelegramChat] {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }
        let page = try await client.getChats(chatList: .chatListMain, limit: limit)
        var result: [TelegramChat] = []
        result.reserveCapacity(page.chatIds.count)
        for chatID in page.chatIds {
            let chat = try await client.getChat(chatId: chatID)
            let isChannel: Bool
            switch chat.type {
            case .chatTypeSupergroup(let info):
                isChannel = info.isChannel
            default:
                isChannel = false
            }
            result.append(
                TelegramChat(
                    peer: PeerIdentity(peerID: RemotePeerID(rawValue: chat.id)),
                    title: chat.title,
                    isChannel: isChannel
                )
            )
        }
        return result
    }

    public func messages(
        in peer: PeerIdentity,
        fromMessageID: Int64 = 0,
        limit: Int = 100
    ) async throws -> [TelegramMessage] {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }
        let history = try await client.getChatHistory(
            chatId: peer.peerID.rawValue,
            fromMessageId: fromMessageID,
            limit: limit,
            offset: 0,
            onlyLocal: false
        )
        return (history.messages ?? []).compactMap(Self.mapMessage)
    }

    /// Pinned message of a chat, if any.
    public func pinnedMessage(in peer: PeerIdentity) async throws -> TelegramMessage? {
        guard let client else {
            throw TelegramRuntimeError.notStarted
        }
        do {
            let message = try await client.getChatPinnedMessage(chatId: peer.peerID.rawValue)
            return Self.mapMessage(message)
        } catch let error as TDLibKit.Error where error.code == 404 {
            return nil
        }
    }
}

// MARK: - Internals

extension TelegramRuntime {
    func startFileGeneration(_ update: UpdateFileGenerationStart) {
        guard var pending = pendingGenerations[update.conversion] else {
            return
        }
        pending.generationID = update.generationId
        pendingGenerations[update.conversion] = pending
        generationConversions[update.generationId] = update.conversion

        generationTasks[update.conversion] = Task { [weak self] in
            await self?.pumpFileGeneration(conversion: update.conversion)
        }
    }

    func stopFileGeneration(_ update: UpdateFileGenerationStop) {
        guard let conversion = generationConversions[update.generationId] else {
            return
        }
        generationTasks[conversion]?.cancel()
        generationTasks[conversion] = nil
        if pendingGenerations[conversion]?.error == nil {
            pendingGenerations[conversion]?.error = DriveError.operationCancelled
        }
    }

    func pumpFileGeneration(conversion: String) async {
        guard let client,
            let pending = pendingGenerations[conversion],
            let generationID = pending.generationID
        else {
            return
        }

        var offset: Int64 = 0
        do {
            for try await chunk in pending.contents {
                try Task.checkCancellation()
                guard !chunk.isEmpty else {
                    continue
                }
                _ = try await client.writeGeneratedFilePart(
                    data: chunk, generationId: generationID, offset: offset
                )
                offset += Int64(chunk.count)
                _ = try await client.setFileGenerationProgress(
                    expectedSize: pending.expectedSize,
                    generationId: generationID,
                    localPrefixSize: offset
                )
            }
            _ = try await client.finishFileGeneration(error: nil, generationId: generationID)
        } catch {
            _ = try? await client.finishFileGeneration(
                error: TDLibKit.Error(code: 1, message: "File generation aborted"),
                generationId: generationID
            )
            pendingGenerations[conversion]?.error = error
        }
        generationConversions[generationID] = nil
    }

    static func documentFile(in message: Message) -> File? {
        guard case .messageDocument(let payload) = message.content else {
            return nil
        }
        return payload.document.document
    }

    static func mapMessage(_ message: Message) -> TelegramMessage? {
        var text: String?
        if case .messageText(let payload) = message.content {
            text = payload.text.text
        }

        var document: TelegramDocument?
        if case .messageDocument(let payload) = message.content {
            let file = payload.document.document
            document = TelegramDocument(
                fileID: file.id,
                uniqueID: file.remote.uniqueId,
                fileName: payload.document.fileName,
                mimeType: payload.document.mimeType,
                size: file.size
            )
        }

        return TelegramMessage(
            peer: PeerIdentity(peerID: RemotePeerID(rawValue: message.chatId)),
            messageID: RemoteMessageID(rawValue: message.id),
            date: Foundation.Date(timeIntervalSince1970: TimeInterval(message.date)),
            text: text,
            document: document
        )
    }

    static func mapTDLibError(_ error: TDLibKit.Error) -> DriveError {
        let message = error.message
        if error.code == 429 || message.contains("FLOOD_WAIT") || message.contains("retry after") {
            return .rateLimited(retryAfter: retrySeconds(from: message))
        }
        if message.contains("FILE_REFERENCE_EXPIRED") {
            return .remoteReferenceExpired
        }
        if message.contains("MESSAGE_ID_INVALID") || message.contains("Message not found") {
            return .remoteObjectNotFound
        }
        if message.contains("CHANNEL_PRIVATE") || message.contains("CHAT_WRITE_FORBIDDEN")
            || message.contains("CHAT_ADMIN_REQUIRED")
        {
            return .permissionDenied
        }
        // Never surface raw TDLib text: it can embed chat titles and user data.
        return .tdlib(code: error.code, sanitizedMessage: "Telegram request failed with code \(error.code)")
    }

    /// Extracts the wait from "FLOOD_WAIT_25" or "Too Many Requests: retry after 25".
    static func retrySeconds(from message: String) -> TimeInterval? {
        let digits = message.split(whereSeparator: { !$0.isNumber })
        return digits.compactMap { TimeInterval(String($0)) }.last
    }
}
