import ApplicationServices
import Domain
import Foundation
import IndexStore
import SecureStorage
import SharedContracts
import TelegramCore
import TransferEngine

/// Owns everything that must exist exactly once per process: the TDLib
/// runtime and the shared SQLite index.
actor AgentCore {
    /// XPC payload cap. Whole-file transfers must use FD handoff instead
    /// (docs/17 §5); larger requests are rejected, not truncated.
    static let maximumXPCDataBytes: Int64 = 64 * 1024 * 1024

    private let runtime = TelegramRuntime()

    init() {
        if let sink = try? FileLogSink(configuration: .init(directory: FileLogSink.defaultDirectory())) {
            FileLogSinkRegistry.install(sink)
        }
    }
    private var repository: SQLiteIndexRepository?
    private var useCases: [DriveItemID: FileUseCase] = [:]
    /// Runtime-configured by the client; this is only a fallback.
    private var partSizeBytes: Int64 = 512 * 1024 * 1024

    func execute(_ command: AgentCommand) async -> AgentResult {
        switch command {
        case .start(let configuration):
            if let maxPartSize = configuration.maxPartSizeBytes, maxPartSize > 0 {
                partSizeBytes = maxPartSize
                useCases.removeAll()
            }
            await runtime.start(
                configuration: TelegramRuntime.Configuration(
                    apiID: configuration.apiID,
                    apiHash: configuration.apiHash,
                    databaseDirectory: configuration.databaseDirectory,
                    filesDirectory: configuration.filesDirectory,
                    databaseEncryptionKey: configuration.databaseEncryptionKey
                )
            )
            do {
                let proxy = try configuration.proxy.map { try ProxyConfiguration($0) }
                try await runtime.configureProxy(proxy)
            } catch {
                return .failure(Self.failure(from: error))
            }
            return .ok

        case .close:
            await runtime.close()
            if let repository {
                await repository.close()
            }
            repository = nil
            return .ok

        case .authorizationState:
            return .authorizationState(await runtime.state.rawValue)

        case .submitPhoneNumber(let phoneNumber):
            return await performing { try await runtime.submitPhoneNumber(phoneNumber) }

        case .submitCode(let code):
            return await performing { try await runtime.submitCode(code) }

        case .submitPassword(let password):
            return await performing { try await runtime.submitPassword(password) }

        case .logOut:
            return await performing { try await runtime.logOut() }

        case .listChats(let limit):
            do {
                let chats = try await runtime.chats(limit: limit)
                return .chats(
                    chats.map {
                        AgentChat(peerID: $0.peer.peerID.rawValue, title: $0.title, isChannel: $0.isChannel)
                    }
                )
            } catch {
                return .failure(Self.failure(from: error))
            }

        case .pinnedMessage(let peerID):
            do {
                let message = try await runtime.pinnedMessage(
                    in: PeerIdentity(peerID: RemotePeerID(rawValue: peerID))
                )
                return .pinnedMessage(message.map(Self.agentMessage))
            } catch {
                return .failure(Self.failure(from: error))
            }

        case .createFile(let parentID, let name, let contents, let contentType):
            guard Int64(contents.count) <= Self.maximumXPCDataBytes else {
                return .failure(AgentFailure(code: 413, message: "请求超出 XPC 传输上限"))
            }
            return await performingItem {
                try await singleSpaceUseCase().createFile(
                    parentID: parentID, name: name, contents: contents, contentType: contentType
                )
            }

        case .createFileFromStaging(let parentID, let name, let contentType, let stagingPath, let byteCount):
            do {
                guard let identifier = SharedContainer.identifier(),
                    let stagingDirectory = SharedContainer.stagingDirectory(identifier: identifier),
                    SharedContainer.isPath(stagingPath, inside: stagingDirectory)
                else {
                    throw DriveError.permissionDenied
                }
                let staging = StagingArea(directory: stagingDirectory)
                let useCase = try await singleSpaceUseCase()
                let source = try FileReadSource(url: URL(fileURLWithPath: stagingPath))
                do {
                    let item = try await useCase.createFile(
                        parentID: parentID, name: name, source: source, byteCount: byteCount,
                        contentType: contentType
                    )
                    staging.remove(path: stagingPath)
                    return .item(item)
                } catch {
                    await source.close()
                    staging.remove(path: stagingPath)
                    throw error
                }
            } catch {
                return .failure(Self.failure(from: error))
            }

        case .createEncryptedFile(let parentID, let name, let contentType, let stagingPath, let passphrase):
            do {
                guard let identifier = SharedContainer.identifier(),
                    let stagingDirectory = SharedContainer.stagingDirectory(identifier: identifier),
                    SharedContainer.isPath(stagingPath, inside: stagingDirectory)
                else {
                    throw DriveError.permissionDenied
                }
                let staging = StagingArea(directory: stagingDirectory)
                let useCase = try await singleSpaceUseCase()
                do {
                    let item = try await useCase.createEncryptedFile(
                        parentID: parentID,
                        name: name,
                        sourceURL: URL(fileURLWithPath: stagingPath),
                        passphrase: passphrase,
                        contentType: contentType
                    )
                    staging.remove(path: stagingPath)
                    return .item(item)
                } catch {
                    staging.remove(path: stagingPath)
                    throw error
                }
            } catch {
                return .failure(Self.failure(from: error))
            }

        case .createDirectory(let parentID, let name):
            return await performingItem {
                try await singleSpaceUseCase().createDirectory(parentID: parentID, name: name)
            }

        case .renameItem(let itemID, let newName):
            return await performingItem {
                try await singleSpaceUseCase().renameItem(id: itemID, newName: newName)
            }

        case .moveItem(let itemID, let newParentID):
            return await performingItem {
                try await singleSpaceUseCase().moveItem(id: itemID, newParentID: newParentID)
            }

        case .recentMessages(let peerID, let limit):
            do {
                let messages = try await runtime.messages(
                    in: PeerIdentity(peerID: RemotePeerID(rawValue: peerID)), fromMessageID: 0, limit: limit
                )
                return .messages(messages.map(Self.agentMessage))
            } catch {
                return .failure(Self.failure(from: error))
            }

        case .message(let peerID, let messageID):
            do {
                let message = try await runtime.message(
                    peer: PeerIdentity(peerID: RemotePeerID(rawValue: peerID)),
                    messageID: RemoteMessageID(rawValue: messageID)
                )
                return .message(message.map(Self.agentMessage))
            } catch {
                return .failure(Self.failure(from: error))
            }

        case .createSpace(let title):
            var createdChat: TelegramChat?
            var indexPublishAttempted = false
            do {
                debugStep("createSpace: begin")
                guard let repository = try openRepository() else {
                    throw DriveError.agentUnavailable
                }
                // Check locally BEFORE creating a remote channel, otherwise a
                // name clash leaves an orphan channel in Telegram.
                let roots = try await repository.children(of: nil, limit: 1000, after: nil)
                let normalized = FilenameNormalizer().collisionKey(for: title)
                if roots.items.contains(where: {
                    $0.kind == .directory
                        && FilenameNormalizer().collisionKey(for: $0.name) == normalized
                }) {
                    debugStep("createSpace: name conflict")
                    throw DriveError.nameConflict
                }
                let chat = try await runtime.createStorageChannel(
                    title: title,
                    about: "OrcaDrive storage. Do not delete the messages here. \(OrcaIndexStore.channelMarker)"
                )
                createdChat = chat
                debugStep("createSpace: channel created peer=\(chat.peer.peerID.rawValue)")
                let now = Date()
                let root = DriveItem(
                    kind: .directory,
                    name: chat.title,
                    createdAt: now,
                    modifiedAt: now,
                    contentVersion: VersionToken(rawValue: 1),
                    metadataVersion: VersionToken(rawValue: 1)
                )
                try await repository.upsert(root)
                debugStep("createSpace: root item written \(root.id.rawValue.description)")
                try await repository.upsert(
                    SpaceRecord(
                        spaceID: root.id,
                        rootPeerID: chat.peer.peerID,
                        title: chat.title,
                        marker: OrcaIndexStore.channelMarker,
                        remoteRevision: 1
                    )
                )
                debugStep("createSpace: space record written")
                let store = OrcaIndexStore(
                    peer: chat.peer, discovery: runtime, transport: runtime,
                    deviceID: currentDeviceID()
                )
                let snapshot = IndexSnapshot(revision: 1, items: [root])
                indexPublishAttempted = true
                _ = try await store.publish(
                    RemoteIndexSnapshot(revision: Revision(rawValue: 1), payload: try JSONEncoder().encode(snapshot)),
                    expected: Revision(rawValue: 0)
                )
                debugStep("createSpace: index published")
                return .ok
            } catch {
                debugStep("createSpace: FAILED \(String(describing: error))")
                if let createdChat, indexPublishAttempted {
                    // The index may already exist in the channel: never delete it.
                    return .failure(
                        AgentFailure(
                            code: 409,
                            message: "频道已创建，但索引未确认。请在“存储空间”刷新后重试。\(Self.shortHint(for: error))"
                        )
                    )
                }
                if let createdChat {
                    // Roll back the channel we just created: a local failure
                    // must never leave an orphan in Telegram.
                    if (try? await runtime.deleteChat(peer: createdChat.peer)) != nil {
                        debugStep("createSpace: channel rolled back")
                        return .failure(
                            AgentFailure(
                                code: 500,
                                message: "创建失败，已自动删除刚创建的 Telegram 频道。\(Self.shortHint(for: error))"
                            )
                        )
                    }
                    return .failure(
                        AgentFailure(
                            code: 500,
                            message: "创建失败，且无法自动删除刚创建的频道“\(createdChat.title)”，请在 Telegram 中手动删除。"
                        )
                    )
                }
                return .failure(Self.failure(from: error))
            }

        case .syncNow:
            do {
                guard let repository = try openRepository() else {
                    throw DriveError.agentUnavailable
                }
                let spaces = try await repository.spaces()
                guard spaces.count == 1, let space = spaces.first else {
                    throw spaces.isEmpty ? DriveError.itemNotFound : DriveError.operationNotSupported
                }
                let coordinator = SyncCoordinator(
                    repository: repository,
                    remoteIndex: OrcaIndexStore(
                        peer: PeerIdentity(peerID: space.rootPeerID),
                        discovery: runtime,
                        transport: runtime,
                        deviceID: currentDeviceID()
                    ),
                    conflicts: repository,
                    baseStore: repository
                )
                let outcome = try await coordinator.synchronize(rootItemID: space.spaceID)
                return .syncResult(
                    AgentSyncResult(
                        revision: outcome.publishedRevision.rawValue,
                        adopted: outcome.adopted,
                        conflicts: outcome.conflicts
                    )
                )
            } catch {
                return .failure(Self.failure(from: error))
            }

        case .downloadDocument(let peerID, let messageID, let offset, let length):
            do {
                let range = try ByteRange(offset: offset, length: length)
                let data = try await runtime.downloadDocument(
                    peer: PeerIdentity(peerID: RemotePeerID(rawValue: peerID)),
                    messageID: RemoteMessageID(rawValue: messageID),
                    range: range
                )
                return .data(data)
            } catch {
                return .failure(Self.failure(from: error))
            }

        case .deleteItem(let itemID):
            do {
                try await singleSpaceUseCase().deleteItem(id: itemID)
                return .ok
            } catch {
                return .failure(Self.failure(from: error))
            }

        case .restoreItem(let itemID):
            return await performingItem {
                try await singleSpaceUseCase().restoreItem(id: itemID)
            }

        case .fetchRange(let itemID, let range):
            do {
                guard range.length <= Self.maximumXPCDataBytes else {
                    return .failure(AgentFailure(code: 413, message: "请求范围超出 XPC 传输上限"))
                }
                // Use the use case so encryption is handled (or explicitly
                // refused): never return ciphertext as file content.
                let useCase = try await singleSpaceUseCase()
                let data = try await useCase.fetchRange(itemID: itemID, range: range)
                return .data(data)
            } catch {
                return .failure(Self.failure(from: error))
            }
        }
    }

    // MARK: - Internals

    private func performingItem(_ action: () async throws -> DriveItem) async -> AgentResult {
        do {
            return .item(try await action())
        } catch {
            return .failure(Self.failure(from: error))
        }
    }

    /// The MVP supports exactly one registered space; multiple spaces need an
    /// explicit selection in the request.
    private func singleSpaceUseCase() async throws -> FileUseCase {
        guard let repository = try openRepository() else {
            throw DriveError.agentUnavailable
        }
        let spaces = try await repository.spaces()
        guard spaces.count == 1, let space = spaces.first else {
            throw spaces.isEmpty ? DriveError.itemNotFound : DriveError.operationNotSupported
        }
        if let cached = useCases[space.spaceID] {
            return cached
        }

        let rootPeer = PeerIdentity(peerID: space.rootPeerID)
        let useCase = FileUseCase(
            repository: repository,
            journal: repository,
            remoteIndex: OrcaIndexStore(
                peer: rootPeer,
                discovery: runtime,
                transport: runtime,
                deviceID: currentDeviceID()
            ),
            transport: runtime,
            planner: try PartPlanner(maxPartSize: partSizeBytes),
            rootItemID: space.spaceID,
            rootPeer: rootPeer,
            payloadBuilder: OrcaSnapshotPayloadBuilder(),
            keyProvider: SharedKeychain.store().map {
                SharedKeychainKeyProvider(keychain: $0)
            }
        )
        useCases[space.spaceID] = useCase
        return useCase
    }

    static func agentMessage(_ message: TelegramMessage) -> AgentMessage {
        AgentMessage(
            peerID: message.peer.peerID.rawValue,
            messageID: message.messageID.rawValue,
            text: message.text,
            fileName: message.document?.fileName,
            mimeType: message.document?.mimeType,
            fileSize: message.document?.size,
            date: message.date
        )
    }

    private func performing(_ action: () async throws -> Void) async -> AgentResult {
        do {
            try await action()
            return .ok
        } catch {
            return .failure(Self.failure(from: error))
        }
    }

    /// Step log in the App Group container: agent OSLog is not readable
    /// from a shell, but the shared container is.
    func debugStep(_ message: String) {
        guard let identifier = SharedContainer.identifier(),
            let shared = SharedContainer.sharedDirectory(identifier: identifier)
        else {
            return
        }
        let url = shared.appendingPathComponent("agent-debug.log")
        let line = "\(Date()) \(message)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private func currentDeviceID() -> DriveDeviceID {
        guard let identifier = SharedContainer.identifier(),
            let shared = SharedContainer.sharedDirectory(identifier: identifier)
        else {
            return DriveDeviceID()
        }
        return DeviceIdentity.loadOrCreate(in: shared)
    }

    /// Device/inode of the database file the cached repository belongs to.
    /// The app may clear or replace the index at any time.
    private var repositoryIdentity: String?

    private static func fileIdentity(of url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let inode = attributes[.systemFileNumber] as? NSNumber,
            let device = attributes[.systemNumber] as? NSNumber
        else {
            return nil
        }
        return "\(device)-\(inode)"
    }

    private func openRepository() throws -> SQLiteIndexRepository? {
        guard let identifier = SharedContainer.identifier(),
            let databaseURL = SharedContainer.indexDatabaseURL(identifier: identifier)
        else {
            return nil
        }

        let identity = Self.fileIdentity(of: databaseURL)
        if let repository, identity == repositoryIdentity {
            return repository
        }

        // The file was replaced (index cleared/reset): drop stale state.
        if let stale = repository {
            repository = nil
            useCases.removeAll()
            repositoryIdentity = nil
            Task { await stale.close() }
        }

        let repository = try SQLiteIndexRepository(path: databaseURL.path)
        self.repository = repository
        self.repositoryIdentity = identity
        return repository
    }

    /// Safe, short reason for the rollback message.
    static func shortHint(for error: Error) -> String {
        guard let driveError = error as? DriveError else {
            return ""
        }
        switch driveError {
        case .nameConflict: return "（原因：本地已存在同名存储空间）"
        case .databaseFailure: return "（原因：本地数据库错误）"
        case .agentUnavailable: return "（原因：共享索引不可用）"
        case .versionConflict: return "（原因：索引版本冲突）"
        default: return ""
        }
    }

    /// Only allowlisted TDLib error tokens (or a generic network hint) leave
    /// the agent: raw TDLib text can embed chat titles and user data.
    static func sanitizedTelegramHint(_ raw: String) -> String {
        let allowed = [
            "PHONE_NUMBER_INVALID", "PHONE_NUMBER_BANNED", "PHONE_NUMBER_FLOOD",
            "PHONE_CODE_INVALID", "PHONE_CODE_EXPIRED",
            "PASSWORD_HASH_INVALID", "FLOOD_WAIT",
        ]
        if let token = allowed.first(where: { raw.hasPrefix($0) }) {
            return token
        }
        let lowered = raw.lowercased()
        if lowered.contains("network") || lowered.contains("connection") || lowered.contains("timeout") {
            return "网络不可用"
        }
        return "Telegram 请求失败"
    }

    /// Sanitized descriptions only: never raw TDLib text or user data.
    static func failure(from error: Error) -> AgentFailure {
        if let driveError = error as? DriveError {
            switch driveError {
            case .authenticationRequired:
                return AgentFailure(code: 401, message: "需要重新授权")
            case .permissionDenied:
                return AgentFailure(code: 403, message: "权限不足")
            case .rateLimited:
                return AgentFailure(code: 429, message: "请求过于频繁")
            case .networkUnavailable:
                return AgentFailure(code: 503, message: "网络不可用")
            case .remoteObjectNotFound, .itemNotFound:
                return AgentFailure(code: 404, message: "远端对象不存在")
            case .remoteReferenceExpired:
                return AgentFailure(code: 410, message: "远端引用已过期")
            case .operationCancelled:
                return AgentFailure(code: 499, message: "操作已取消")
            case .tdlib(let code, let message):
                return AgentFailure(code: code, message: Self.sanitizedTelegramHint(message))
            case .databaseFailure:
                return AgentFailure(code: 500, message: "本地数据库错误")
            case .versionConflict:
                return AgentFailure(code: 409, message: "索引版本冲突，请重试")
            case .indexConflict:
                return AgentFailure(code: 409, message: "索引冲突")
            case .itemVersionChanged:
                return AgentFailure(code: 409, message: "项目版本已变化")
            case .operationNeedsReconciliation:
                return AgentFailure(code: 409, message: "操作结果不确定，需要对账")
            case .corruptIndex:
                return AgentFailure(code: 422, message: "索引损坏")
            case .localIndexNeedsReset:
                return AgentFailure(code: 423, message: "本地索引需要重建")
            case .integrityCheckFailed:
                return AgentFailure(code: 422, message: "完整性校验失败")
            case .operationNotSupported:
                return AgentFailure(code: 501, message: "暂不支持该操作")
            case .nameConflict:
                return AgentFailure(code: 409, message: "同名项目已存在")
            case .invalidMove:
                return AgentFailure(code: 400, message: "无效的移动操作")
            case .unknown:
                return AgentFailure(code: 500, message: "未知错误")
            default:
                return AgentFailure(
                    code: 500,
                    message: "操作失败（\(String(describing: type(of: driveError)))）"
                )
            }
        }
        if let runtimeError = error as? TelegramRuntime.TelegramRuntimeError {
            switch runtimeError {
            case .notStarted:
                return AgentFailure(code: 503, message: "连接尚未启动")
            case .tdlib(let code, let message):
                return AgentFailure(code: code, message: Self.sanitizedTelegramHint(message))
            case .malformedResponse:
                return AgentFailure(code: 500, message: "响应格式异常")
            case .invalidProxy:
                return AgentFailure(code: 400, message: "代理配置无效")
            }
        }
        return AgentFailure(code: 500, message: "操作失败")
    }
}
