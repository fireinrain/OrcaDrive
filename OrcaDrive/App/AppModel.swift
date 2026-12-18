import AppKit
import ApplicationServices
import CFNetwork
import Domain
import FileProvider
import FileProviderAdapter
import Foundation
import IndexStore
import SecureStorage
import SharedContracts
import TelegramCore

/// Main-actor application model.
///
/// TDLib is owned by the embedded `TelegramAgent` XPC service, never by this
/// process: the app and the File Provider extension both connect to it
/// (AGENTS.md §4.2). This model also owns the Keychain-backed account secrets.
@MainActor
final class AppModel: ObservableObject {
    static let appVersion = "0.1.0"

    enum Phase: Equatable {
        case idle
        case starting
        case waitingPhoneNumber
        case waitingCode
        case waitingPassword
        case ready
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var hasSavedCredentials = false
    @Published private(set) var spaces: [TelegramChat] = []
    @Published private(set) var importedSpace: OrcaSpaceImportSummary?
    @Published private(set) var localSpaces: [SpaceRecord] = []
    @Published private(set) var directoryPath: [DriveItem] = []
    @Published private(set) var currentItems: [DriveItem] = []
    @Published private(set) var isLoadingDirectory = false
    @Published private(set) var candidateSpaceCount = 0
    @Published private(set) var isCreatingSpace = false
    @Published private(set) var spaceCandidates: [OrcaSpaceCandidate] = []
    @Published private(set) var localIndexNeedsReset = false
    @Published private(set) var conflicts: [ConflictRecord] = []
    @Published private(set) var trashedItems: [DriveItem] = []
    @Published private(set) var transfers: [TransferRecord] = []
    @Published private(set) var recoverableOperations: [OperationRecord] = []
    @Published private(set) var transfersPaused = false
    @Published private(set) var statusMessage: String?
    @Published var apiID = ""
    @Published var apiHash = ""
    @Published var phoneNumber = ""
    @Published var code = ""
    @Published var password = ""
    /// Telegram per-file limits depend on account and policy; this is a
    /// user-configurable starting value, never a hardcoded protocol claim.
    @Published var maxPartSizeMiB = 512
    @Published var encryptionEnabled = false
    /// Kept in memory only for this session; never persisted.
    @Published var encryptionPassphrase = ""

    enum ProxyMode: String, CaseIterable, Identifiable {
        case none
        case system
        case socks5
        case http

        var id: String { rawValue }

        var title: String {
            switch self {
            case .none: return "不使用代理"
            case .system: return "自动发现系统代理"
            case .socks5: return "SOCKS5"
            case .http: return "HTTP / HTTPS"
            }
        }
    }

    @Published var proxyMode: ProxyMode = .none {
        didSet { persistProxySettings() }
    }
    @Published var proxyHost = "" {
        didSet { persistProxySettings() }
    }
    @Published var proxyPort = "1080" {
        didSet { persistProxySettings() }
    }
    @Published private(set) var detectedSystemProxy: AgentProxyConfiguration?
    @Published var logLevel: LogLevel = LogSettings.currentLevel() {
        didSet { LogSettings.set(logLevel) }
    }
    @Published private(set) var latencyResult: ProxyLatencyResult?
    @Published private(set) var isTestingLatency = false

    private enum AccountKey {
        static let apiID = "telegram.api-id"
        static let apiHash = "telegram.api-hash"
        static let databaseKey = "telegram.database-key"
    }

    private let keychain: KeychainStore
    private let agent: AgentClient
    private var indexRepository: SQLiteIndexRepository?
    private let indexDatabaseURL: URL
    private let supportDirectory: URL
    private let databaseDirectory: URL
    private let filesDirectory: URL
    private var authorizationPollTask: Task<Void, Never>?
    private var isAgentSessionActive = false
    private var contentService: (any ContentService)?
    private let transferCenter = TransferCenter()
    private let commandServer: CommandQueueServer
    private var transferTask: Task<Void, Never>?

    init() {
        keychain = KeychainStore(configuration: .init(service: "com.fireinrian.orcadrive"))
        agent = AgentClient(serviceName: AgentConstants.serviceName)

        let base =
            (try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )) ?? FileManager.default.temporaryDirectory
        let support = base.appendingPathComponent("OrcaDrive", isDirectory: true)
        // The agent has its own sandbox: TDLib files live in the App Group
        // container shared by app, agent and extension.
        let tdlibRoot =
            SharedContainer.identifier()
            .flatMap { SharedContainer.sharedDirectory(identifier: $0) } ?? support
        let tdlib = tdlibRoot.appendingPathComponent("TDLib", isDirectory: true)
        supportDirectory = support
        databaseDirectory = tdlib.appendingPathComponent("database", isDirectory: true)
        filesDirectory = tdlib.appendingPathComponent("files", isDirectory: true)
        for directory in [support, databaseDirectory, filesDirectory] {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // The File Provider extension reads the same index through the App
        // Group container; fall back to the local container only when the
        // entitlement is unavailable (e.g. unsigned development runs).
        let sharedIndexURL = SharedContainer.identifier().flatMap {
            SharedContainer.indexDatabaseURL(identifier: $0)
        }
        let databaseURL = sharedIndexURL ?? support.appendingPathComponent("app.sqlite")
        indexDatabaseURL = databaseURL
        do {
            indexRepository = try SQLiteIndexRepository(path: databaseURL.path)
        } catch DriveError.localIndexNeedsReset {
            indexRepository = nil
            localIndexNeedsReset = true
        } catch {
            // Any open failure is remedied the same way: rebuild the projection.
            indexRepository = nil
            localIndexNeedsReset = true
        }
        if let sink = try? FileLogSink(configuration: .init(directory: FileLogSink.defaultDirectory())) {
            FileLogSinkRegistry.install(sink)
        }

        // Serves File Provider extension requests forwarded over the App Group.
        let commandsDirectory =
            (SharedContainer.identifier().flatMap { SharedContainer.sharedDirectory(identifier: $0) }
            ?? support).appendingPathComponent("Commands", isDirectory: true)
        let server = CommandQueueServer(
            queue: CommandQueue(configuration: .init(directory: commandsDirectory)),
            executor: AgentClient(serviceName: AgentConstants.serviceName)
        )
        commandServer = server
        Task {
            await server.start()
        }
        Log.info(.appLifecycle, "app launched")

        loadSavedCredentials()
        loadProxySettings()
        refreshSystemProxy()

        // Finder access goes through the agent, which only runs while a
        // session is started: reconnect automatically after launch.
        if hasSavedCredentials {
            Task { await self.connect() }
        }
    }

    // MARK: - Credentials

    func loadSavedCredentials() {
        guard let idData = try? keychain.data(for: AccountKey.apiID),
            let hashData = try? keychain.data(for: AccountKey.apiHash),
            let id = String(data: idData, encoding: .utf8),
            let hash = String(data: hashData, encoding: .utf8)
        else {
            hasSavedCredentials = false
            return
        }
        apiID = id
        apiHash = hash
        hasSavedCredentials = true
    }

    func saveCredentials() {
        let trimmedID = apiID.trimmingCharacters(in: .whitespaces)
        let trimmedHash = apiHash.trimmingCharacters(in: .whitespaces)
        guard let numericID = Int(trimmedID), numericID > 0, !trimmedHash.isEmpty else {
            statusMessage = "API ID 必须是正整数，API Hash 不能为空。"
            return
        }
        do {
            try keychain.set(Data(String(numericID).utf8), for: AccountKey.apiID)
            try keychain.set(Data(trimmedHash.utf8), for: AccountKey.apiHash)
            apiID = String(numericID)
            apiHash = trimmedHash
            hasSavedCredentials = true
            statusMessage = "凭据已保存到钥匙串。"
        } catch {
            statusMessage = "保存凭据失败（钥匙串错误）。"
        }
    }

    // MARK: - Telegram connection

    func connect() async {
        guard hasSavedCredentials,
            let numericID = Int(apiID),
            let databaseKey = databaseEncryptionKey()
        else {
            statusMessage = "请先保存有效的 API ID / API Hash。"
            return
        }

        if proxyMode != .none, resolvedProxy == nil {
            statusMessage = "代理配置无效：请填写主机和 1–65535 的端口。"
            return
        }

        phase = .starting
        statusMessage = nil
        do {
            let response = try await agent.perform(
                AgentRequest(
                    command: .start(
                        AgentStartConfiguration(
                            apiID: numericID,
                            apiHash: apiHash,
                            databaseDirectory: databaseDirectory.path,
                            filesDirectory: filesDirectory.path,
                            databaseEncryptionKey: databaseKey,
                            maxPartSizeBytes: Int64(min(max(maxPartSizeMiB, 1), 1900)) * 1024 * 1024,
                            proxy: resolvedProxy
                        )
                    )
                )
            )
            try Self.ensureOK(response.result)
            isAgentSessionActive = true
            startAuthorizationPolling()
        } catch {
            phase = .idle
            statusMessage = "启动 Telegram 连接失败：\(Self.describe(error))"
        }
    }

    func submitPhoneNumber() async {
        await send(.submitPhoneNumber(phoneNumber), onFailure: "提交手机号失败")
    }

    func submitCode() async {
        await send(.submitCode(code), onFailure: "提交验证码失败")
    }

    func submitPassword() async {
        await send(.submitPassword(password), onFailure: "提交密码失败")
        password = ""
    }

    private func send(_ command: AgentCommand, onFailure prefix: String) async {
        do {
            let response = try await agent.perform(AgentRequest(command: command))
            try Self.ensureOK(response.result)
            statusMessage = nil
            await refreshAuthorizationState()
        } catch {
            statusMessage = "\(prefix)：\(Self.describe(error))"
        }
    }

    func refreshSpaces() async {
        guard phase == .ready else {
            return
        }
        do {
            let discovery = AgentBackedDiscovery(client: agent)
            let candidates = try await OrcaSpaceDiscovery(discovery: discovery).discover(limit: 100)
            spaceCandidates = candidates
            candidateSpaceCount = candidates.count
            Log.info(
                .indexSync,
                "refreshSpaces: chats=\(spaces.count) candidates=\(candidates.count)"
            )
            // The list only shows channels carrying the OrcaDrive index.
            spaces = candidates.map {
                TelegramChat(peer: $0.peer, title: $0.title, isChannel: true)
            }

            // Never auto-merge multiple legacy spaces; the user picks one.
            if candidates.count == 1, let candidate = candidates.first {
                try await importSpace(candidate)
            } else {
                importedSpace = nil
                contentService = nil
                statusMessage =
                    candidates.count > 1
                    ? "发现 \(candidates.count) 个空间候选，请选择要使用的空间。"
                    : nil
            }
        } catch {
            Log.error(.indexSync, "refreshSpaces failed: \(String(describing: error))")
            statusMessage = "读取会话失败：\(Self.describe(error))"
        }
    }

    func selectSpace(_ candidate: OrcaSpaceCandidate) async {
        do {
            try await importSpace(candidate)
            spaceCandidates = []
            candidateSpaceCount = 0
        } catch {
            statusMessage = "导入空间失败：\(Self.describe(error))"
        }
    }

    /// Creates a new private storage channel and registers it as a space.
    func createSpace(title: String) async {
        guard !isCreatingSpace else {
            return
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            statusMessage = "请输入存储空间名称。"
            return
        }

        // Local duplicate check first: never create a remote channel that
        // cannot be registered locally.
        let normalizer = FilenameNormalizer()
        let collisionKey = normalizer.collisionKey(for: trimmed)
        if localSpaces.contains(where: { normalizer.collisionKey(for: $0.title) == collisionKey }) {
            statusMessage = "已存在同名存储空间“\(trimmed)”：请先移除旧空间，或换一个名称。"
            return
        }

        isCreatingSpace = true
        statusMessage = "正在创建存储空间…"
        defer { isCreatingSpace = false }
        do {
            let response = try await agent.perform(AgentRequest(command: .createSpace(title: trimmed)))
            try Self.ensureOK(response.result)
            statusMessage = "存储空间已创建。"
            await refreshSpaces()
        } catch {
            if let driveError = error as? DriveError, driveError == .localIndexNeedsReset {
                localIndexNeedsReset = true
            }
            statusMessage = "创建存储空间失败：\(Self.describe(error))"
        }
    }

    private func importSpace(_ candidate: OrcaSpaceCandidate) async throws {
        guard let indexRepository else {
            throw DriveError.databaseFailure
        }
        let importer = OrcaSpaceImporter(repository: indexRepository)
        let summary = try await importer.importSpace(candidate)
        try await indexRepository.upsert(
            SpaceRecord(
                spaceID: summary.rootItemID,
                rootPeerID: candidate.peer.peerID,
                title: candidate.title,
                marker: OrcaIndexStore.channelMarker,
                remoteRevision: candidate.revision
            )
        )
        contentService = AgentBackedContentService(client: agent)
        Log.info(
            .indexSync, "imported space root=\(summary.rootItemID.rawValue.description) items=\(summary.itemCount)")
        importedSpace = summary
        statusMessage = nil
        await loadLocalSpaces()
        await openRootDirectory()
        await loadConflicts()
    }

    // MARK: - Directory browsing

    func openRootDirectory() async {
        guard let root = importedSpace?.rootItemID else {
            return
        }
        directoryPath = []
        await loadDirectory(root)
    }

    func openDirectory(_ item: DriveItem) async {
        guard item.kind == .directory else {
            return
        }
        directoryPath.append(item)
        await loadDirectory(item.id)
    }

    func goUp() async {
        guard !directoryPath.isEmpty else {
            return
        }
        directoryPath.removeLast()
        if let target = directoryPath.last?.id ?? importedSpace?.rootItemID {
            await loadDirectory(target)
        }
    }

    /// The File Provider only re-enumerates when signalled: SQLite changes
    /// made by the agent are invisible to Finder otherwise.
    private func signalProvider(spaceID: DriveItemID?) async {
        guard let spaceID else {
            return
        }
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(
                rawValue: FileProviderDomainNaming.identifier(for: spaceID)
            ),
            displayName: "OrcaDrive"
        )
        guard let manager = NSFileProviderManager(for: domain) else {
            return
        }
        try? await manager.signalEnumerator(for: .workingSet)
        try? await manager.signalEnumerator(for: .rootContainer)
    }

    private func loadDirectory(_ id: DriveItemID) async {
        guard let indexRepository else {
            return
        }
        isLoadingDirectory = true
        defer { isLoadingDirectory = false }
        do {
            let page = try await indexRepository.children(of: id, limit: 500, after: nil)
            currentItems = page.items
        } catch {
            statusMessage = "读取目录失败：\(Self.describe(error))"
            currentItems = []
        }
    }

    func uploadFile(at url: URL) async {
        guard let contentService, let root = importedSpace?.rootItemID else {
            return
        }
        let directory = directoryPath.last?.id ?? root
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let passphrase = encryptionPassphrase.trimmingCharacters(in: .whitespaces)
        if encryptionEnabled && passphrase.isEmpty {
            statusMessage = "已启用文件加密：请先在“设置”中输入加密密码。"
            return
        }

        await ensureTransferObservation()
        do {
            if encryptionEnabled {
                _ = try await transferCenter.perform(direction: .upload, itemName: url.lastPathComponent) {
                    try await contentService.createEncryptedFile(
                        parentID: directory,
                        name: url.lastPathComponent,
                        sourceURL: url,
                        passphrase: passphrase,
                        contentType: nil
                    )
                }
            } else {
                _ = try await transferCenter.perform(direction: .upload, itemName: url.lastPathComponent) {
                    try await contentService.createFile(
                        parentID: directory, name: url.lastPathComponent, sourceURL: url, contentType: nil
                    )
                }
            }
            await loadDirectory(directory)
            await signalProvider(spaceID: importedSpace?.rootItemID)
        } catch {
            statusMessage = "上传失败：\(Self.describe(error))"
        }
    }

    func deleteItem(_ item: DriveItem) async {
        guard let contentService, let root = importedSpace?.rootItemID else {
            return
        }
        do {
            try await contentService.deleteItem(id: item.id)
            await loadDirectory(directoryPath.last?.id ?? root)
            await loadTrash()
            await signalProvider(spaceID: root)
        } catch {
            statusMessage = "删除失败：\(Self.describe(error))"
        }
    }

    func cancelTransfer(_ record: TransferRecord) async {
        await transferCenter.cancel(id: record.id)
    }

    func toggleTransfersPaused() async {
        let paused = await transferCenter.paused()
        if paused {
            await transferCenter.resume()
        } else {
            await transferCenter.pause()
        }
        transfersPaused = !paused
    }

    private func ensureTransferObservation() async {
        guard transferTask == nil else {
            return
        }
        let stream = await transferCenter.events()
        transferTask = Task { [weak self] in
            for await record in stream {
                guard let self else {
                    return
                }
                self.apply(record)
            }
        }
    }

    private func apply(_ record: TransferRecord) {
        if let index = transfers.firstIndex(where: { $0.id == record.id }) {
            transfers[index] = record
        } else {
            transfers.insert(record, at: 0)
        }
    }

    /// Pulls the remote index, merges it and publishes the result.
    func synchronize() async {
        do {
            let response = try await agent.perform(AgentRequest(command: .syncNow))
            switch response.result {
            case .syncResult(let result):
                Log.info(
                    .indexSync,
                    "sync result revision=\(result.revision) adopted=\(result.adopted) conflicts=\(result.conflicts)"
                )
                statusMessage =
                    "同步完成：revision \(result.revision)，新增 \(result.adopted)，冲突 \(result.conflicts)。"
                await signalProvider(spaceID: importedSpace?.rootItemID)
                await openRootDirectory()
                await loadConflicts()
                await loadRecoveryQueue()
            case .failure(let failure):
                throw failure.driveError
            default:
                throw AgentClientError.malformedResponse
            }
        } catch {
            statusMessage = "同步失败：\(Self.describe(error))"
        }
    }

    /// Runs reconciliation automatically when something needs it: the user
    /// should not have to understand the recovery queue to get unstuck.
    private func autoReconcileIfNeeded() async {
        await loadRecoveryQueue()
        guard !recoverableOperations.isEmpty else {
            return
        }
        await reconcileNow()
    }

    func loadRecoveryQueue() async {
        guard let indexRepository else {
            return
        }
        recoverableOperations = (try? await indexRepository.recoverableOperations()) ?? []
    }

    func reconcileNow() async {
        guard let indexRepository else {
            return
        }
        let service = ReconciliationService(
            journal: indexRepository, parts: indexRepository, probe: AgentBackedProbe(client: agent)
        )
        let results = await service.run()
        await loadRecoveryQueue()
        let committed = results.values.filter { $0 == .committed }.count
        let requeued = results.values.filter { $0 == .requeued }.count
        let unresolved = results.values.filter { $0 == .unresolved }.count
        statusMessage = "对账完成：提交 \(committed)，重新排队 \(requeued)，未解决 \(unresolved)。"
    }

    /// Force-rebuilds the local database and deletes every backup file.
    /// Telegram data is never touched.
    func clearLocalIndex() async {
        await indexRepository?.close()
        indexRepository = nil

        let directory = indexDatabaseURL.deletingLastPathComponent()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: indexDatabaseURL.path + suffix)
        }
        if let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for file in files where file.hasPrefix("app.sqlite.backup-") {
                try? FileManager.default.removeItem(atPath: directory.appendingPathComponent(file).path)
            }
        }

        importedSpace = nil
        contentService = nil
        localSpaces = []
        currentItems = []
        directoryPath = []

        do {
            indexRepository = try SQLiteIndexRepository(path: indexDatabaseURL.path)
            localIndexNeedsReset = false
            statusMessage = "本地索引已清除并重建；所有备份已删除。Telegram 上的数据未受影响。"
        } catch {
            statusMessage = "清除本地索引失败。"
        }
    }

    /// One primary action for a broken local index: back up, rebuild, then
    /// rediscover the space automatically. Telegram keeps the authoritative
    /// index, so nothing is lost (docs/09 §10).
    func repairLocalIndex() async {
        await indexRepository?.close()
        indexRepository = nil

        var backupName: String?
        if FileManager.default.fileExists(atPath: indexDatabaseURL.path) {
            let backup =
                indexDatabaseURL
                .deletingLastPathComponent()
                .appendingPathComponent("app.sqlite.backup-\(ULID.generate().description)")
            if (try? FileManager.default.moveItem(at: indexDatabaseURL, to: backup)) != nil {
                backupName = backup.lastPathComponent
            }
        }
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: indexDatabaseURL.path + suffix)
        }

        do {
            indexRepository = try SQLiteIndexRepository(path: indexDatabaseURL.path)
            localIndexNeedsReset = false
            importedSpace = nil
            contentService = nil
            currentItems = []
            directoryPath = []
            localSpaces = []
            if phase == .ready {
                await refreshSpaces()
            }
            if let backupName {
                statusMessage = "本地索引已修复（旧数据库备份为 \(backupName)）。"
            } else {
                statusMessage = "本地索引已修复。"
            }
        } catch {
            statusMessage = "修复本地索引失败。"
        }
    }

    /// Rebuilds the local projection. Telegram keeps the authoritative index,
    /// so a re-import restores the space (docs/09 §10).
    ///
    /// The unusable database is *backed up*, never deleted: this only runs when
    /// the format is incompatible, so per-space operations are impossible.
    func resetLocalIndex() async {
        await indexRepository?.close()
        indexRepository = nil

        var backupName: String?
        if FileManager.default.fileExists(atPath: indexDatabaseURL.path) {
            let backup =
                indexDatabaseURL
                .deletingLastPathComponent()
                .appendingPathComponent("app.sqlite.backup-\(ULID.generate().description)")
            if (try? FileManager.default.moveItem(at: indexDatabaseURL, to: backup)) != nil {
                backupName = backup.lastPathComponent
            }
        }
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: indexDatabaseURL.path + suffix)
        }

        do {
            indexRepository = try SQLiteIndexRepository(path: indexDatabaseURL.path)
            localIndexNeedsReset = false
            if let backupName {
                statusMessage = "本地索引已重置（旧数据库已备份为 \(backupName)）；Telegram 上的数据未受影响。"
            } else {
                statusMessage = "本地索引已重置；Telegram 上的数据未受影响。"
            }
        } catch {
            statusMessage = "重置本地索引失败。"
        }
    }

    /// One row per peer: what the local database and the remote channel each know.
    struct SpaceComparison: Identifiable, Sendable {
        let id: String
        let title: String
        let local: SpaceRecord?
        let remote: OrcaSpaceCandidate?

        var isConsistent: Bool {
            guard let local, let remote else {
                return false
            }
            return local.remoteRevision == remote.revision
        }

        var detail: String {
            switch (local, remote) {
            case (.some(let local), .some(let remote)):
                if local.remoteRevision == remote.revision {
                    return "本地与远端一致（revision \(remote.revision)）"
                }
                return "revision 不同：本地 \(local.remoteRevision) · 远端 \(remote.revision)（需要同步）"
            case (.some, nil):
                return "仅本地有记录：远端频道未发现（可能已在 Telegram 中删除）"
            case (nil, .some(let remote)):
                return "仅远端有索引：本地尚未导入（远端 revision \(remote.revision)）"
            case (nil, nil):
                return "无数据"
            }
        }
    }

    var spaceComparisons: [SpaceComparison] {
        var byPeer: [Int64: (local: SpaceRecord?, remote: OrcaSpaceCandidate?)] = [:]
        for local in localSpaces {
            byPeer[local.rootPeerID.rawValue, default: (nil, nil)].local = local
        }
        for remote in spaceCandidates {
            byPeer[remote.peer.peerID.rawValue, default: (nil, nil)].remote = remote
        }
        return byPeer.map { peer, pair in
            SpaceComparison(
                id: String(peer),
                title: pair.local?.title ?? pair.remote?.title ?? "未知空间",
                local: pair.local,
                remote: pair.remote
            )
        }
        .sorted { $0.title < $1.title }
    }

    func loadLocalSpaces() async {
        guard let indexRepository else {
            localSpaces = []
            return
        }
        localSpaces = (try? await indexRepository.spaces()) ?? []
    }

    func forgetImportedSpace() async {
        guard let imported = importedSpace,
            let space = localSpaces.first(where: { $0.spaceID == imported.rootItemID })
        else {
            return
        }
        await forgetSpace(space)
    }

    /// Removes one space from the local projection only. Telegram content
    /// (channel, parts, index) is never touched.
    func forgetSpace(_ space: SpaceRecord) async {
        guard let indexRepository else {
            return
        }
        do {
            let items = try await DriveItemTree.collect(
                repository: indexRepository, rootItemID: space.spaceID
            )
            let itemIDs = Set(items.map(\.id))
            for conflict in try await indexRepository.conflicts(includeResolved: true)
            where itemIDs.contains(conflict.itemID) {
                try await indexRepository.remove(id: conflict.conflictID)
            }
            for item in items {
                try await indexRepository.remove(id: item.id)
            }
            try await indexRepository.clearBase(for: space.spaceID)
            try await indexRepository.removeSpace(id: space.spaceID)

            if importedSpace?.rootItemID == space.spaceID {
                importedSpace = nil
                contentService = nil
                currentItems = []
                directoryPath = []
            }
            statusMessage = "已移除本地存储空间记录；Telegram 上的频道和文件未受影响。"
            await loadLocalSpaces()
            await loadConflicts()
            await loadTrash()
        } catch {
            statusMessage = "移除本地空间失败：\(Self.describe(error))"
        }
    }

    func loadTrash() async {
        guard let indexRepository else {
            return
        }
        do {
            trashedItems = try await indexRepository.trashedItems(limit: 200)
        } catch {
            statusMessage = "读取已删除项目失败。"
        }
    }

    func restoreItem(_ item: DriveItem) async {
        guard let contentService, let root = importedSpace?.rootItemID else {
            return
        }
        do {
            _ = try await contentService.restoreItem(id: item.id)
            await loadTrash()
            await loadDirectory(directoryPath.last?.id ?? root)
            await signalProvider(spaceID: root)
        } catch {
            statusMessage = "恢复失败：\(Self.describe(error))"
        }
    }

    func loadConflicts() async {
        guard let indexRepository else {
            return
        }
        do {
            conflicts = try await indexRepository.conflicts(includeResolved: false)
        } catch {
            statusMessage = "读取冲突失败。"
        }
    }

    func resolveConflict(_ conflict: ConflictRecord, as resolution: ConflictRecord.Resolution) async {
        guard let indexRepository else {
            return
        }
        let coordinator = ConflictCoordinator(items: indexRepository, conflicts: indexRepository)
        do {
            try await coordinator.resolve(conflictID: conflict.conflictID, resolution: resolution)
            await loadConflicts()
            await openRootDirectory()
            await synchronize()
        } catch {
            statusMessage = "解决冲突失败：\(Self.describe(error))"
        }
    }

    // MARK: - Proxy

    /// nil means "no proxy"; the agent disables any previously enabled proxy.
    var resolvedProxy: AgentProxyConfiguration? {
        switch proxyMode {
        case .none:
            return nil
        case .system:
            return detectedSystemProxy
        case .socks5:
            return AgentProxyConfiguration(kind: .socks5, host: proxyHost, port: Int(proxyPort) ?? 0)
        case .http:
            return AgentProxyConfiguration(kind: .http, host: proxyHost, port: Int(proxyPort) ?? 0)
        }
    }

    /// Probes Telegram's API host through the currently configured proxy
    /// (or directly when none is selected).
    /// Unwraps the data keys of all encrypted items with the in-session
    /// passphrase and stores them in the shared Keychain for the File Provider
    /// extension. Only an explicit user action triggers this.
    func shareEncryptionKeysForFinder() async {
        guard let indexRepository else {
            return
        }
        let passphrase = encryptionPassphrase.trimmingCharacters(in: .whitespaces)
        guard !passphrase.isEmpty else {
            statusMessage = "请先输入加密密码。"
            return
        }
        guard let sharedStore = SharedKeychain.store() else {
            statusMessage = "共享钥匙串不可用（需要签名权限）。"
            return
        }

        let provider = PassphraseKeyProvider(passphrase: passphrase)
        do {
            let items = try await indexRepository.encryptedItems(limit: 500)
            var keys: [DriveItemID: Data] = [:]
            for item in items {
                guard let descriptor = item.encryption else { continue }
                if let key = try? await provider.dataKey(for: item.id, descriptor: descriptor) {
                    keys[item.id] = key
                }
            }

            var bundle = EncryptionKeyBundle()
            if let existing = try? sharedStore.data(for: SharedKeychain.encryptionKeysAccount),
                let decoded = try? EncryptionKeyBundle.decode(existing)
            {
                bundle = decoded
            }
            bundle = bundle.merging(keys)
            try sharedStore.set(try bundle.encoded(), for: SharedKeychain.encryptionKeysAccount)
            statusMessage = "已为 Finder 解锁 \(bundle.count) 个加密文件。"
        } catch {
            statusMessage = "解锁失败：\(Self.describe(error))"
        }
    }

    func testLatency() async {
        isTestingLatency = true
        defer { isTestingLatency = false }
        if proxyMode == .system {
            refreshSystemProxy()
        }
        latencyResult = await ProxyLatencyProbe().test(proxy: resolvedProxy)
    }

    func refreshSystemProxy() {
        let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:]
        detectedSystemProxy = SystemProxyDetector.proxy(from: settings)
    }

    private func loadProxySettings() {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: "proxy.mode"), let mode = ProxyMode(rawValue: raw) {
            proxyMode = mode
        }
        proxyHost = defaults.string(forKey: "proxy.host") ?? ""
        proxyPort = defaults.string(forKey: "proxy.port") ?? "1080"
    }

    private func persistProxySettings() {
        let defaults = UserDefaults.standard
        defaults.set(proxyMode.rawValue, forKey: "proxy.mode")
        defaults.set(proxyHost, forKey: "proxy.host")
        defaults.set(proxyPort, forKey: "proxy.port")
    }

    func openLogDirectory() {
        let directory = FileLogSinkRegistry.shared?.logDirectory ?? FileLogSink.defaultDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    func exportDiagnostics() async {
        guard let indexRepository else {
            statusMessage = "诊断导出失败：本地索引不可用。"
            return
        }
        do {
            let exporter = DiagnosticsExporter()
            let report = try await exporter.makeReport(
                repository: indexRepository, appVersion: Self.appVersion
            )
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("OrcaDrive-Diagnostics-\(Int(Date().timeIntervalSince1970)).json")
            try exporter.write(report, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            statusMessage = "诊断包已导出（已脱敏）。"
        } catch {
            statusMessage = "诊断导出失败。"
        }
    }

    func disconnect() async {
        authorizationPollTask?.cancel()
        authorizationPollTask = nil
        isAgentSessionActive = false
        _ = try? await agent.perform(AgentRequest(command: .close))
        phase = .idle
        spaces = []
        importedSpace = nil
        candidateSpaceCount = 0
        contentService = nil
    }

    // MARK: - Internals

    /// The agent exposes request/response only, so the app polls the
    /// authorization state while a session is active.
    private func startAuthorizationPolling() {
        authorizationPollTask?.cancel()
        authorizationPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else {
                    return
                }
                await self.refreshAuthorizationState()
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
    }

    private func refreshAuthorizationState() async {
        guard isAgentSessionActive else {
            return
        }
        guard let response = try? await agent.perform(AgentRequest(command: .authorizationState)),
            case .authorizationState(let raw) = response.result
        else {
            return
        }
        applyRawState(raw)
    }

    private func applyRawState(_ raw: String) {
        switch raw {
        case "waitingPhoneNumber":
            phase = .waitingPhoneNumber
        case "waitingCode":
            phase = .waitingCode
        case "waitingPassword":
            phase = .waitingPassword
        case "ready":
            if phase != .ready {
                phase = .ready
                Task { await refreshSpaces() }
                Task { await autoReconcileIfNeeded() }
            }
        case "closed", "closing", "loggingOut":
            phase = .idle
        default:
            if phase != .ready {
                phase = .starting
            }
        }
    }

    private static func ensureOK(_ result: AgentResult) throws {
        switch result {
        case .ok:
            return
        case .failure(let failure):
            throw failure.driveError
        default:
            throw AgentClientError.malformedResponse
        }
    }

    private func databaseEncryptionKey() -> Data? {
        if let existing = try? keychain.data(for: AccountKey.databaseKey), existing.count == 32 {
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return nil
        }
        let data = Data(bytes)
        do {
            try keychain.set(data, for: AccountKey.databaseKey)
        } catch {
            return nil
        }
        return data
    }

    private static func describe(_ error: Error) -> String {
        if let agentError = error as? AgentClientError {
            switch agentError {
            case .invalidProxy:
                return "无法连接 Telegram 服务"
            case .malformedResponse:
                return "响应格式异常"
            case .timedOut:
                return "Telegram 服务没有响应：请稍后重试。"
            }
        }
        if let driveError = error as? DriveError {
            switch driveError {
            case .rateLimited:
                return "请求过于频繁，请稍后再试"
            case .networkUnavailable:
                return "网络不可用"
            case .permissionDenied:
                return "权限不足"
            case .tdlib(let code, let sanitized):
                return "Telegram 错误（代码 \(code)）：\(sanitized)"
            case .localIndexNeedsReset:
                return "本地索引需要重建：请在“设置 → 本地索引”中重置，然后重新创建或导入存储空间。"
            case .corruptIndex:
                return "索引数据损坏：请在“设置 → 本地索引”中重置后重新导入。"
            case .versionConflict:
                return "版本冲突：远端索引已被其他设备更新。请打开“存储空间”查看本地/远端状态，然后重试同步。"
            case .nameConflict:
                return "已存在同名的存储空间：请先在“存储空间”中移除旧的同名空间，或换一个名称。"
            case .operationNotSupported:
                return "该操作暂不支持。"
            case .itemNotFound:
                return "项目不存在（可能已在 Telegram 中删除）：可在“设置 → 本地索引”重置后重新创建存储空间。"
            case .agentUnavailable:
                return "Telegram 服务不可用：请确认 OrcaDrive 正在运行。"
            case .authenticationRequired:
                return "需要重新登录 Telegram。"
            case .operationCancelled:
                return "操作已取消"
            default:
                return "操作失败"
            }
        }
        return "未知错误"
    }
}
