import SwiftUI
import MyMailCore

struct MicrosoftSetupView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("配置 Microsoft 登录")).font(.title2)
            Text(L10n.tr("在 Microsoft Entra 注册支持“任何组织目录中的账号和个人 Microsoft 账号”的公共客户端，在“添加平台”选择 iOS/macOS，Bundle ID 填 local.inlook.app。"))
            Text(L10n.tr("回调：msauth.local.inlook.app://auth")).textSelection(.enabled)
            Text(L10n.tr("添加 Exchange Online 的委托权限 IMAP.AccessAsUser.All、SMTP.Send，以及登录身份与 offline_access 权限。无需客户端密钥。组织可能要求管理员同意。"))
            Text(L10n.tr("将客户端 ID 写入项目 Config/microsoft-oauth.env 中的 MICROSOFT_CLIENT_ID，再重新构建应用。详细步骤见项目 specs/006-microsoft-login/microsoft-setup.md。"))
                .textSelection(.enabled)
            Link(L10n.tr("打开 Microsoft Entra"), destination: URL(string: "https://entra.microsoft.com/")!)
            HStack { Spacer(); Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(24).frame(width: 520)
    }
}

struct ComposeAccountSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let account: Account
    @State private var signature = ""
    @State private var host = ""
    @State private var port = "587"
    @State private var security = SMTPSecurity.startTLS
    @State private var username = ""
    @State private var reusePassword = false
    @State private var password = ""
    @State private var copy = SentCopyPolicy.unknown
    @State private var busy = false
    @State private var notice: String?
    @State private var confirmHost = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("写信设置 · \(account.email)")).font(.headline).padding([.horizontal, .top])
            Form {
                Section(L10n.tr("纯文本签名")) {
                    TextEditor(text: $signature).font(.body).frame(height: 80)
                    Text(L10n.tr("每个账号一份。新邮件、回复和转发自动插入；现有草稿保持原样。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(L10n.tr("保存签名")) {
                        Task {
                            do { try await model.service?.setSignature(signature, accountID: account.id); notice = L10n.tr("签名已保存") }
                            catch { notice = error.localizedDescription }
                        }
                    }
                }
                if account.auth == .password {
                    Section(L10n.tr("自定义发件服务器")) {
                        TextField(L10n.tr("服务器"), text: $host, prompt: Text("smtp.example.com"))
                        TextField(L10n.tr("端口"), text: $port)
                        Picker(L10n.tr("安全连接"), selection: $security) {
                            Text(L10n.tr("STARTTLS（通常 587）")).tag(SMTPSecurity.startTLS)
                            Text(L10n.tr("TLS（通常 465）")).tag(SMTPSecurity.tls)
                        }
                        TextField(L10n.tr("发件用户名"), text: $username)
                        Toggle(L10n.tr("使用本账号的收信密码 / 授权码"), isOn: $reusePassword)
                        if !reusePassword {
                            SecureField(L10n.tr("发件密码 / 授权码"), text: $password, prompt: Text(L10n.tr("同一服务器可留空沿用已保存凭据")))
                        }
                        Picker(L10n.tr("已发送副本"), selection: $copy) {
                            Text(L10n.tr("尚不确定（先核对）")).tag(SentCopyPolicy.unknown)
                            Text(L10n.tr("服务商自动保存")).tag(SentCopyPolicy.automatic)
                            Text(L10n.tr("由 inlook 保存")).tag(SentCopyPolicy.append)
                        }
                        HStack {
                            Button(L10n.tr("验证并保存")) {
                                if host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != account.smtp?.host && reusePassword { confirmHost = true }
                                else { saveSMTP() }
                            }
                            if busy { ProgressView().controlSize(.small) }
                        }
                        Text(L10n.tr("验证只检查安全连接和认证，不发送邮件。配置失败会保留原设置。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(L10n.tr("发件服务使用此账号的官方登录授权；不向自定义主机提供登录令牌。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .disabled(busy)
            if let notice { Text(notice).font(.callout).textSelection(.enabled).padding(.horizontal) }
            HStack { Spacer(); Button(L10n.tr("完成")) { dismiss() }.disabled(busy) }.padding()
        }
        .frame(width: 600, height: account.auth == .password ? 660 : 330)
        .task {
            username = account.username
            if let s = account.smtp {
                host = s.host; port = String(s.port); security = s.security; username = s.username
                reusePassword = s.useAccountPassword; copy = s.copy
            }
            do { signature = try await model.service?.signature(accountID: account.id) ?? "" }
            catch { notice = L10n.tr("无法读取签名：\(error.localizedDescription)") }
        }
        .alert(L10n.tr("向此发件服务器使用账号凭据？"), isPresented: $confirmHost) {
            Button(L10n.tr("验证并保存")) { saveSMTP() }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: { Text(L10n.tr("将使用 \(account.email) 的收信凭据连接 \(host)。请确认这是服务商提供的发件主机。")) }
    }
    private func saveSMTP() {
        busy = true; notice = nil
        Task {
            defer { busy = false }
            do {
                let settings = SMTPSettings(host: host, port: Int(port) ?? 0, security: security, username: username, useAccountPassword: reusePassword, copy: copy)
                try await model.service?.verifyAndSaveSMTP(settings, password: password, accountID: account.id)
                password = ""
                await model.reloadAccounts()
                notice = L10n.tr("安全连接和发件认证通过，设置已保存；尚未发送邮件。")
            } catch { notice = error.localizedDescription }
        }
    }
}
