import AppKit
import SwiftUI

/// Menu bar entry point: status, quick refresh and quit.
struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Text(statusText)
            .font(.caption)
            .foregroundColor(.secondary)

        Divider()

        Button("打开主窗口") {
            NSApplication.shared.activate(ignoringOtherApps: true)
            NSApplication.shared.windows.first?.makeKeyAndOrderFront(nil)
        }
        Button("刷新") {
            Task { await model.refreshSpaces() }
        }
        .disabled(model.phase != .ready)

        Divider()

        Button("退出 OrcaDrive") {
            NSApplication.shared.terminate(nil)
        }
    }

    private var statusText: String {
        switch model.phase {
        case .idle: return "未连接"
        case .starting: return "正在启动…"
        case .waitingPhoneNumber: return "等待手机号"
        case .waitingCode: return "等待验证码"
        case .waitingPassword: return "等待两步验证密码"
        case .ready: return "已登录"
        }
    }
}
