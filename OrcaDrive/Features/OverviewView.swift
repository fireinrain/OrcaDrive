import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var domainController: FileProviderDomainController
    @Binding var selection: SidebarSection?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("概览")
                    .font(.largeTitle.bold())

                Text("健康检查")
                    .font(.title3.bold())
                VStack(spacing: 0) {
                    healthRow(
                        title: "Telegram 账户",
                        detail: accountDescription,
                        healthy: model.phase == .ready,
                        actionTitle: model.phase == .ready ? nil : "去登录",
                        action: { selection = .account }
                    )
                    Divider()
                    healthRow(
                        title: "存储空间",
                        detail: model.importedSpace == nil ? "尚未导入或创建" : "已就绪",
                        healthy: model.importedSpace != nil,
                        actionTitle: model.importedSpace == nil ? "去设置" : nil,
                        action: { selection = .spaces }
                    )
                    Divider()
                    healthRow(
                        title: "Finder 集成",
                        detail: domainController.domains.isEmpty ? "尚未启用" : "已启用",
                        healthy: !domainController.domains.isEmpty,
                        actionTitle: domainController.domains.isEmpty ? "去启用" : nil,
                        action: { selection = .settings }
                    )
                    Divider()
                    healthRow(
                        title: "本地索引",
                        detail: model.localIndexNeedsReset ? "需要修复" : "正常",
                        healthy: !model.localIndexNeedsReset,
                        actionTitle: model.localIndexNeedsReset ? "修复" : nil,
                        action: { Task { await model.repairLocalIndex() } }
                    )
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                StatusCard(
                    title: "Telegram 账户",
                    value: accountDescription,
                    systemImage: "person.crop.circle"
                )
                StatusCard(
                    title: "存储空间",
                    value: model.spaces.isEmpty ? "尚未发现存储空间" : "\(model.spaces.count) 个存储空间",
                    systemImage: "externaldrive"
                )
                StatusCard(
                    title: "文件 Provider",
                    value: providerDescription,
                    systemImage: "folder.badge.gearshape"
                )

                BackupWarning()
                Spacer()
            }
            .padding(24)
        }
        .task { await domainController.refresh() }
    }

    private var providerDescription: String {
        if let error = domainController.lastError {
            return error
        }
        if domainController.domains.isEmpty {
            return "尚未在 Finder 中注册"
        }
        return "已注册 \(domainController.domains.count) 个域"
    }

    private func healthRow(
        title: String,
        detail: String,
        healthy: Bool,
        actionTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: healthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(healthy ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle) {
                    action()
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
    }

    private var accountDescription: String {
        if !model.hasSavedCredentials {
            return "未配置 API 凭据"
        }
        switch model.phase {
        case .idle: return "已保存凭据，未连接"
        case .starting: return "正在启动…"
        case .waitingPhoneNumber: return "等待手机号"
        case .waitingCode: return "等待验证码"
        case .waitingPassword: return "等待两步验证密码"
        case .ready: return "已登录"
        }
    }
}
