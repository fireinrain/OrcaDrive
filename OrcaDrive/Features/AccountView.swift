import SwiftUI

struct AccountView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("账户")
                    .font(.largeTitle.bold())

                GroupBox("Telegram API 凭据") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("在 my.telegram.org 使用你自己的账号申请 API ID 与 API Hash。")
                            .font(.callout)
                            .foregroundColor(.secondary)
                        TextField("API ID", text: $model.apiID)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                        SecureField("API Hash", text: $model.apiHash)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                        HStack {
                            Button("保存凭据") {
                                model.saveCredentials()
                            }
                            Button("连接 Telegram") {
                                Task { await model.connect() }
                            }
                            .disabled(!model.hasSavedCredentials)
                        }
                    }
                    .padding(8)
                }

                GroupBox("授权状态") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(stateDescription)
                        authorizationControls
                    }
                    .padding(8)
                }

                if let status = model.statusMessage {
                    Text(status)
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(24)
        }
    }

    private var stateDescription: String {
        switch model.phase {
        case .idle: return "未连接"
        case .starting: return "正在初始化 TDLib…"
        case .waitingPhoneNumber: return "请输入手机号（含国家码）。"
        case .waitingCode: return "请输入 Telegram 发送的验证码。"
        case .waitingPassword: return "该账号启用了两步验证，请输入密码。"
        case .ready: return "已登录。"
        }
    }

    @ViewBuilder
    private var authorizationControls: some View {
        switch model.phase {
        case .waitingPhoneNumber:
            TextField("+86 138…", text: $model.phoneNumber)
                .textFieldStyle(RoundedBorderTextFieldStyle())
            Button("提交手机号") {
                Task { await model.submitPhoneNumber() }
            }
        case .waitingCode:
            TextField("验证码", text: $model.code)
                .textFieldStyle(RoundedBorderTextFieldStyle())
            Button("提交验证码") {
                Task { await model.submitCode() }
            }
        case .waitingPassword:
            SecureField("两步验证密码", text: $model.password)
                .textFieldStyle(RoundedBorderTextFieldStyle())
            Button("提交密码") {
                Task { await model.submitPassword() }
            }
        case .ready:
            HStack {
                Button("刷新会话") {
                    Task { await model.refreshSpaces() }
                }
                Button("断开连接") {
                    Task { await model.disconnect() }
                }
            }
        case .idle, .starting:
            EmptyView()
        }
    }
}
