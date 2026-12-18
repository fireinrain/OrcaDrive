import ApplicationServices
import Domain
import Foundation
import SharedContracts
import SwiftUI

struct SpacesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var newSpaceTitle = ""
    @State private var showingForgetConfirmation = false
    @State private var pendingRemovalSpace: SpaceRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("存储空间")
                .font(.largeTitle.bold())
                .padding(.horizontal, 24)
                .padding(.top, 24)

            if let imported = model.importedSpace {
                GroupBox("已导入空间") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("项目：\(imported.itemCount)")
                        Text("总大小：\(ByteCountFormatter.string(fromByteCount: imported.totalBytes, countStyle: .file))")
                        Text("索引已写入本地数据库，不会修改 Telegram。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .padding(.horizontal, 24)

                HStack {
                    Button("移除本地存储空间", role: .destructive) {
                        showingForgetConfirmation = true
                    }
                    .alert("移除本地存储空间？", isPresented: $showingForgetConfirmation) {
                        Button("移除", role: .destructive) {
                            Task { await model.forgetImportedSpace() }
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("只会删除本地索引记录，Telegram 上的频道和文件不会被删除。")
                    }
                    Spacer()
                }
                .padding(.horizontal, 24)
            }

            GroupBox("本地与远端对照") {
                VStack(alignment: .leading, spacing: 8) {
                    if model.spaceComparisons.isEmpty {
                        Text("还没有任何存储空间。登录后创建或导入一个。")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(model.spaceComparisons) { row in
                            HStack(alignment: .top, spacing: 10) {
                                Image(
                                    systemName: row.isConsistent
                                        ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                                )
                                .foregroundColor(row.isConsistent ? .green : .orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.title)
                                    Text(row.detail)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if row.local != nil, row.remote != nil {
                                    Button("同步") {
                                        Task { await model.synchronize() }
                                    }
                                }
                                if let remote = row.remote, row.local == nil {
                                    Button("导入") {
                                        Task { await model.selectSpace(remote) }
                                    }
                                }
                                if let local = row.local {
                                    Button("移除本地", role: .destructive) {
                                        pendingRemovalSpace = local
                                    }
                                }
                            }
                        }
                    }
                    HStack {
                        Button("刷新状态") {
                            Task {
                                await model.loadLocalSpaces()
                                await model.refreshSpaces()
                            }
                        }
                        .disabled(model.phase != .ready)
                        Button("同步") {
                            Task { await model.synchronize() }
                        }
                        .disabled(model.phase != .ready)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .padding(.horizontal, 24)
            .task {
                await model.loadLocalSpaces()
            }
            .alert(
                "移除本地存储空间？",
                isPresented: Binding(
                    get: { pendingRemovalSpace != nil },
                    set: {
                        if !$0 {
                            pendingRemovalSpace = nil
                        }
                    }
                )
            ) {
                Button("移除", role: .destructive) {
                    if let space = pendingRemovalSpace {
                        Task { await model.forgetSpace(space) }
                    }
                    pendingRemovalSpace = nil
                }
                Button("取消", role: .cancel) {
                    pendingRemovalSpace = nil
                }
            } message: {
                Text("只会删除本地索引记录，Telegram 上的频道和文件不会被删除。")
            }

            if model.localIndexNeedsReset {
                GroupBox("本地索引需要重建") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("本地索引无法打开或需要重建（旧格式、或对应的 Telegram 频道已被删除）。")
                            .font(.callout)
                        Text("Telegram 上的文件不会受影响；重置只会清空本地数据库。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("修复本地索引") {
                            Task { await model.repairLocalIndex() }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .padding(.horizontal, 24)
            }

            if model.importedSpace == nil {
                if model.spaceCandidates.count > 1 {
                    GroupBox("选择要使用的空间") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(model.spaceCandidates, id: \.peer) { candidate in
                                HStack {
                                    Text(candidate.title)
                                    Spacer()
                                    Button("使用此空间") {
                                        Task { await model.selectSpace(candidate) }
                                    }
                                }
                            }
                        }
                        .padding(8)
                    }
                    .padding(.horizontal, 24)
                } else {
                    GroupBox("新建存储空间") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("会在你的 Telegram 账号中创建一个私有频道，并写入初始索引。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            HStack {
                                TextField("空间名称", text: $newSpaceTitle)
                                    .textFieldStyle(RoundedBorderTextFieldStyle())
                                    .disabled(model.isCreatingSpace)
                                Button("创建") {
                                    Task { await model.createSpace(title: newSpaceTitle) }
                                }
                                .disabled(
                                    model.phase != .ready
                                        || model.isCreatingSpace
                                        || newSpaceTitle.trimmingCharacters(in: .whitespaces).isEmpty
                                )
                                if model.isCreatingSpace {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                            if let status = model.statusMessage {
                                Text(status)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(8)
                    }
                    .padding(.horizontal, 24)
                }
            }

            if model.spaces.isEmpty {
                EmptyStateView(
                    title: "尚未发现存储空间",
                    message: "登录 Telegram 后，这里会显示可用的频道与会话；包含 OrcaDrive 索引的频道会作为存储空间出现。",
                    systemImage: "externaldrive.badge.questionmark"
                )
            } else {
                List(model.spaces, id: \.peer) { space in
                    HStack {
                        Image(systemName: space.isChannel ? "megaphone" : "bubble.left.and.bubble.right")
                        VStack(alignment: .leading) {
                            Text(space.title)
                            Text(space.isChannel ? "频道" : "会话")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

struct TransfersView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("传输")
                    .font(.largeTitle.bold())
                Spacer()
                Button(model.transfersPaused ? "恢复传输" : "暂停传输") {
                    Task { await model.toggleTransfersPaused() }
                }
                .disabled(model.transfers.isEmpty)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)

            if model.transfers.isEmpty {
                EmptyStateView(
                    title: "没有传输任务",
                    message: "上传与下载任务会显示在这里，并区分“Telegram 已确认”和“索引已提交”两个阶段。",
                    systemImage: "arrow.up.arrow.down"
                )
            } else {
                List(model.transfers) { record in
                    HStack(spacing: 10) {
                        Image(systemName: icon(for: record.state))
                            .foregroundColor(color(for: record.state))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.itemName)
                                .lineLimit(1)
                            Text(stateLabel(record.state))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            if let action = record.recoveryAction, let hint = recoveryHint(action) {
                                Text(hint)
                                    .font(.caption2)
                                    .foregroundColor(.orange)
                            }
                        }
                        Spacer()
                        Text(record.direction == .upload ? "上传" : "下载")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if record.state == .running || record.state == .queued {
                            Button("取消") {
                                Task { await model.cancelTransfer(record) }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func icon(for state: TransferState) -> String {
        switch state {
        case .queued: return "clock"
        case .running: return "arrow.triangle.2.circlepath"
        case .completed: return "checkmark.circle"
        case .failed: return "xmark.octagon"
        case .cancelled: return "slash.circle"
        }
    }

    private func color(for state: TransferState) -> Color {
        switch state {
        case .queued: return .secondary
        case .running: return .accentColor
        case .completed: return .green
        case .failed: return .red
        case .cancelled: return .secondary
        }
    }

    private func recoveryHint(_ action: RecoveryAction) -> String? {
        switch action {
        case .signInAgain: return "请重新登录 Telegram"
        case .checkChannelPermissions: return "请检查频道权限"
        case .waitAndRetry: return "请稍后重试"
        case .checkNetwork: return "请检查网络连接"
        case .freeDiskSpace: return "请清理磁盘空间"
        case .enterEncryptionPassword: return "请输入文件加密密码"
        case .resolveConflict: return "请在“冲突”页面处理"
        case .retry: return "可以重试"
        case .contactSupport: return "请导出诊断包并联系支持"
        case .none: return nil
        }
    }

    private func stateLabel(_ state: TransferState) -> String {
        switch state {
        case .queued: return "等待中"
        case .running: return "进行中"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }
}

struct ConflictsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("冲突")
                .font(.largeTitle.bold())
                .padding(.horizontal, 24)
                .padding(.top, 24)

            if model.conflicts.isEmpty {
                EmptyStateView(
                    title: "没有冲突",
                    message: "多设备同步发现同一内容被两端修改时，会在这里生成冲突副本，绝不静默覆盖。",
                    systemImage: "exclamationmark.triangle"
                )
            } else {
                List(model.conflicts, id: \.conflictID) { conflict in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(conflict.localItem.name)
                            .font(.headline)
                        Text("冲突字段：\(conflict.fields.joined(separator: ", "))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        HStack(spacing: 8) {
                            Button("保留本地") {
                                Task { await model.resolveConflict(conflict, as: .keepLocal) }
                            }
                            Button("采用远端") {
                                Task { await model.resolveConflict(conflict, as: .keepRemote) }
                            }
                            Button("保留双方") {
                                Task { await model.resolveConflict(conflict, as: .keepBoth) }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .task { await model.loadConflicts() }
    }
}

struct TrashView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("最近删除")
                .font(.largeTitle.bold())
                .padding(.horizontal, 24)
                .padding(.top, 24)

            if model.trashedItems.isEmpty {
                EmptyStateView(
                    title: "没有已删除项目",
                    message: "删除的项目会在这里保留一段时间，可随时恢复。",
                    systemImage: "trash"
                )
            } else {
                List(model.trashedItems) { item in
                    HStack(spacing: 10) {
                        Image(systemName: item.kind == .directory ? "folder" : "doc")
                            .foregroundColor(.secondary)
                        Text(item.name)
                            .lineLimit(1)
                        Spacer()
                        Button("恢复") {
                            Task { await model.restoreItem(item) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .task { await model.loadTrash() }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var domainController: FileProviderDomainController
    @EnvironmentObject private var launchAtLogin: LaunchAtLoginController
    @State private var showingResetConfirmation = false
    @State private var showingClearConfirmation = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("设置")
                    .font(.largeTitle.bold())

                GroupBox("连接") {
                    HStack {
                        Text("当前状态：\(model.phase == .ready ? "已登录" : "未登录")")
                        Spacer()
                        Button("断开连接") {
                            Task { await model.disconnect() }
                        }
                        .disabled(model.phase == .idle)
                    }
                    .padding(8)
                }

                GroupBox("启动") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(
                            "登录时启动 OrcaDrive",
                            isOn: Binding(
                                get: { launchAtLogin.isEnabled },
                                set: { launchAtLogin.setEnabled($0) }
                            )
                        )
                        if let error = launchAtLogin.errorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundColor(.red)
                        }
                    }
                    .padding(8)
                }

                GroupBox("代理") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("代理模式", selection: $model.proxyMode) {
                            ForEach(AppModel.ProxyMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        switch model.proxyMode {
                        case .system:
                            Text(systemProxyDescription)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        case .socks5, .http:
                            HStack {
                                TextField("主机", text: $model.proxyHost)
                                    .textFieldStyle(RoundedBorderTextFieldStyle())
                                TextField("端口", text: $model.proxyPort)
                                    .textFieldStyle(RoundedBorderTextFieldStyle())
                                    .frame(width: 90)
                            }
                        case .none:
                            EmptyView()
                        }
                        HStack(spacing: 8) {
                            Button("延迟测试") {
                                Task { await model.testLatency() }
                            }
                            .disabled(model.isTestingLatency)
                            if model.isTestingLatency {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            if model.proxyMode == .system {
                                Button("重新检测") {
                                    model.refreshSystemProxy()
                                }
                            }
                            if let result = model.latencyResult {
                                Text(latencyDescription(result))
                                    .font(.caption)
                                    .foregroundColor(result.isReachable ? .green : .red)
                            }
                            Spacer()
                        }
                        Text("HTTPS 代理通过 TDLib 的 HTTP CONNECT 隧道实现。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                }

                GroupBox("传输") {
                    HStack {
                        Text("最大分片大小（MiB）")
                        Spacer()
                        Stepper(value: $model.maxPartSizeMiB, in: 1...1900) {
                            Text("\(model.maxPartSizeMiB)")
                                .monospacedDigit()
                        }
                        .frame(width: 190)
                    }
                    .padding(8)
                }

                GroupBox("Finder 集成") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("在 Finder 侧边栏中显示 OrcaDrive 云盘域。")
                            .font(.callout)
                            .foregroundColor(.secondary)
                        HStack {
                            Button("在 Finder 中启用") {
                                guard let imported = model.importedSpace else { return }
                                Task {
                                    await domainController.enable(
                                        spaceID: imported.rootItemID, title: "OrcaDrive"
                                    )
                                }
                            }
                            .disabled(model.importedSpace == nil)

                            Button("停用") {
                                guard let imported = model.importedSpace else { return }
                                Task { await domainController.disable(spaceID: imported.rootItemID) }
                            }
                            .disabled(model.importedSpace == nil)

                            Spacer()
                            Text("\(domainController.domains.count) 个已注册域")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(8)
                }

                GroupBox("本地索引") {
                    VStack(alignment: .leading, spacing: 8) {
                        if model.localIndexNeedsReset {
                            Text("本地索引无法打开或需要重建。点击“修复”会自动备份旧库、重建并重新导入。")
                                .font(.callout)
                                .foregroundColor(.orange)
                        } else {
                            Text("本地索引正常。只有在无法读取时才需要修复，Telegram 上的数据不受影响。")
                                .font(.callout)
                                .foregroundColor(.secondary)
                        }
                        Button("修复本地索引") {
                            Task { await model.repairLocalIndex() }
                        }

                        DisclosureGroup("高级") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("以下操作会丢弃本地索引，无法撤销。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                HStack {
                                    Button("重置（保留一份备份）") {
                                        showingResetConfirmation = true
                                    }
                                    Button("清除（删除所有备份）", role: .destructive) {
                                        showingClearConfirmation = true
                                    }
                                }
                                .alert("清除本地索引？", isPresented: $showingClearConfirmation) {
                                    Button("清除", role: .destructive) {
                                        Task { await model.clearLocalIndex() }
                                    }
                                    Button("取消", role: .cancel) {}
                                } message: {
                                    Text("会强制重建本地数据库并删除所有备份。Telegram 上的频道和文件不会被删除。")
                                }
                                .alert("重置本地索引？", isPresented: $showingResetConfirmation) {
                                    Button("重置", role: .destructive) {
                                        Task { await model.resetLocalIndex() }
                                    }
                                    Button("取消", role: .cancel) {}
                                } message: {
                                    Text("旧数据库会备份到一个 backup 文件；Telegram 上的频道和文件不会被删除。")
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }

                GroupBox("恢复队列") {
                    VStack(alignment: .leading, spacing: 8) {
                        if model.recoverableOperations.isEmpty {
                            Text("没有待恢复的操作。")
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(model.recoverableOperations, id: \.id) { operation in
                                HStack {
                                    Text(operation.kind.rawValue)
                                    Text(operation.state.rawValue)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    Spacer()
                                }
                            }
                        }
                        HStack {
                            Button("刷新") {
                                Task { await model.loadRecoveryQueue() }
                            }
                            Button("立即对账") {
                                Task { await model.reconcileNow() }
                            }
                            .disabled(model.recoverableOperations.isEmpty)
                        }
                    }
                    .padding(8)
                }

                GroupBox("文件加密") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("启用文件加密（新上传使用 v2 AEAD）", isOn: $model.encryptionEnabled)
                        SecureField("加密密码", text: $model.encryptionPassphrase)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                            .disabled(!model.encryptionEnabled)
                        Text("密码只保留在本次会话中，不会写入钥匙串。忘记密码将无法恢复已加密文件。")
                            .font(.caption)
                            .foregroundColor(model.encryptionEnabled ? .orange : .secondary)
                        Button("为 Finder 解锁加密文件") {
                            Task { await model.shareEncryptionKeysForFinder() }
                        }
                        .disabled(model.encryptionPassphrase.isEmpty)
                    }
                    .padding(8)
                }

                GroupBox("安全") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("API Hash 与 TDLib 数据库密钥保存在系统钥匙串。")
                        Text("文件加密默认关闭；启用后密码丢失将无法恢复。")
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                }

                GroupBox("日志与诊断") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("日志等级")
                            Spacer()
                            Picker("", selection: $model.logLevel) {
                                ForEach(LogLevel.allCases, id: \.self) { level in
                                    Text(level.title).tag(level)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 140)
                        }
                        Text("等级越低记录越多；默认“信息”。日志不含文件名、凭据或消息内容。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        HStack {
                            Button("打开日志目录") {
                                model.openLogDirectory()
                            }
                            Button("导出诊断包") {
                                Task { await model.exportDiagnostics() }
                            }
                            Spacer()
                        }
                    }
                    .padding(8)
                }

                GroupBox("关于") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("OrcaDrive \(AppModel.appVersion)")
                        Text("非 Telegram 官方产品。")
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                }
                Spacer()
            }
            .padding(24)
        }
        .task { await model.loadRecoveryQueue() }
    }

    private func latencyDescription(_ result: ProxyLatencyResult) -> String {
        if result.isReachable, let milliseconds = result.milliseconds {
            return "可达 · \(milliseconds) ms"
        }
        switch result.failure {
        case .timeout: return "不可达 · 超时"
        case .cannotConnect: return "不可达 · 无法连接"
        case .dns: return "不可达 · 域名解析失败"
        default: return "不可达"
        }
    }

    private var systemProxyDescription: String {
        guard let proxy = model.detectedSystemProxy else {
            return "未检测到系统代理"
        }
        return "已检测到：\(proxy.kind.rawValue.uppercased()) \(proxy.host):\(proxy.port)"
    }
}
