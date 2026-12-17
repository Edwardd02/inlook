import SwiftUI
import MyMailCore

/// contracts/ui.md「添加账号」: provider first, auto-detected from the address, with Chinese instructions.
struct AddAccountView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var providerID = "gmail"
    @State private var email = ""
    @State private var password = ""
    @State private var host = "imap.gmail.com"
    @State private var port = "993"
    @State private var username = ""
    @State private var showAdvanced = false
    @State private var verifying = false
    @State private var error: MailError?

    private var provider: Provider { Provider.find(id: providerID) ?? Provider.all[0] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加邮箱账号").font(.title2.bold())

            Form {
                Picker("邮箱类型", selection: $providerID) {
                    ForEach(Provider.all) { Text($0.name).tag($0.id) }
                }
                TextField("邮箱地址", text: $email, prompt: Text("name@example.com"))
                SecureField(provider.passwordLabel, text: $password)
                DisclosureGroup("高级设置", isExpanded: $showAdvanced) {
                    TextField("IMAP 服务器", text: $host, prompt: Text("imap.example.com"))
                    TextField("端口", text: $port)
                    TextField("用户名", text: $username, prompt: Text("默认与邮箱地址相同"))
                }
            }
            .formStyle(.grouped)
            .disabled(verifying)

            Label {
                Text(provider.instructions).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "info.circle")
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            if let error {
                VStack(alignment: .leading, spacing: 4) {
                    Text(error.userMessage).bold()
                    Text(error.advice).fixedSize(horizontal: false, vertical: true)
                    if let detail = error.serverDetail {
                        Text("服务器原话：\(detail)").font(.caption).textSelection(.enabled)
                    }
                }
                .foregroundStyle(.red)
            }

            HStack {
                if verifying { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(verifying)
                Button(verifying ? "正在验证…" : "验证并添加") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(verifying || email.isEmpty || password.isEmpty || host.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onChange(of: providerID) {
            host = provider.host
            port = String(provider.port)
            showAdvanced = providerID == "custom"
        }
        .onChange(of: email) {
            if let guessed = Provider.guess(forEmail: email), guessed.id != providerID {
                providerID = guessed.id
            }
        }
    }

    private func submit() {
        error = nil
        verifying = true
        // Google shows app passwords in groups of four; the spaces are not part of the password.
        let secret = providerID == "gmail" ? password.replacingOccurrences(of: " ", with: "") : password
        let draft = AccountDraft(email: email, providerID: providerID, host: host, port: Int(port) ?? 0, username: username)
        Task {
            defer { verifying = false }
            do {
                try await model.addAccount(draft, password: secret)
                dismiss()
            } catch let e as MailError {
                error = e
            } catch {
                self.error = .server(error.localizedDescription)
            }
        }
    }
}
