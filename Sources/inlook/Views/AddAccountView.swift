import SwiftUI
import MyMailCore

/// 添加账号 (spec 002 US4, spec 003 US1): the server is recognised from the address. Google mailboxes
/// (Gmail and Google-hosted school/work domains) sign in on Google's own page; app passwords stay under 高级.
/// A failed login is explained right where the user acts (contracts/ui.md).
struct AddAccountView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var forceMicrosoft = false
    @State private var microsoftMismatch: MicrosoftAuthorization?
    @State private var showMicrosoftSetup = false
    @State private var email = ""
    @State private var password = ""
    @State private var host = ""
    @State private var port = "993"
    @State private var username = ""
    @State private var hostEdited = false
    @State private var showAdvanced = false
    @State private var showHowTo = false
    @State private var verifying = false
    @State private var discovering = false
    @State private var discovered: DiscoveredServer?
    @State private var error: MailError?
    @State private var lookup: Task<Void, Never>?
    /// 高级 › 改用应用专用密码 (FR-217)
    @State private var usePassword = false
    @State private var signingIn = false
    /// The user closed Google's page on a school/work domain: explain a possible admin block (research.md R207).
    @State private var cancelHint = false
    /// Signed in to another account than the one typed (FR-205)
    @State private var mismatch: GoogleAuthorization?

    private var provider: Provider { discovered?.provider ?? Provider.find(id: "custom")! }
    private var isGoogle: Bool { discovered?.provider.id == "gmail" }
    /// Sign in on Google's page instead of typing a password.
    private var useMicrosoft: Bool { forceMicrosoft || discovered?.hostedBy == "Microsoft" || ["outlook", "microsoft365"].contains(provider.id) }
    private var useGoogle: Bool { !useMicrosoft && isGoogle && model.googleSignInAvailable && !usePassword }
    private var domain: String { email.split(separator: "@").last.map(String.init) ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "envelope.badge")
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("添加邮箱账号")).font(.title3.weight(.semibold))
                    Text(useMicrosoft ? L10n.tr("在 Microsoft 页面登录，无需填写邮箱密码。") : useGoogle ? L10n.tr("输入邮箱地址，然后在 Google 页面上登录。") : L10n.tr("输入邮箱地址和密码，服务器会自动识别。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            field(L10n.tr("邮箱地址")) {
                TextField("", text: $email, prompt: Text("name@example.com"))
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.emailAddress)
                    .disabled(signingIn)
                discoveryLine
            }

            if useMicrosoft {
                Text(model.microsoftSignInAvailable ? L10n.tr("将在 Microsoft 页面完成登录，支持个人及学校/公司账号。") : L10n.tr("此版本尚未配置 Microsoft 登录。"))
                    .font(.callout).foregroundStyle(.secondary)
                Button(L10n.tr("Microsoft 登录设置说明")) { showMicrosoftSetup = true }
                    .buttonStyle(.link)
                if let error { ErrorCallout(error: error) }
            } else if useGoogle {
                googleSection
            } else {
                field(provider.passwordLabel) {
                    SecureField("", text: $password)
                        .textFieldStyle(.roundedBorder)
                    if let error { ErrorCallout(error: error) }
                }
            }

            DisclosureGroup(L10n.tr("高级设置"), isExpanded: $showAdvanced) {
                Toggle(L10n.tr("使用 Microsoft 登录（微软托管邮箱）"), isOn: $forceMicrosoft).disabled(signingIn || verifying)
                if isGoogle && model.googleSignInAvailable {
                    Toggle(L10n.tr("改用应用专用密码"), isOn: $usePassword)
                        .disabled(signingIn)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text(L10n.tr("IMAP 服务器")).foregroundStyle(.secondary)
                        TextField("", text: $host, prompt: Text("imap.example.com"))
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: host) { if host != discovered?.host { hostEdited = true } }
                    }
                    GridRow {
                        Text(L10n.tr("端口")).foregroundStyle(.secondary)
                        TextField("", text: $port).textFieldStyle(.roundedBorder).frame(width: 80)
                    }
                    GridRow {
                        Text(L10n.tr("用户名")).foregroundStyle(.secondary)
                        TextField("", text: $username, prompt: Text(L10n.tr("默认与邮箱地址相同"))).textFieldStyle(.roundedBorder)
                    }
                }
                .padding(.top, 8)
            }

            HStack {
                if verifying || signingIn {
                    ProgressView().controlSize(.small)
                    Text(signingIn && !verifying ? L10n.tr("正在等待网页登录…") : L10n.tr("正在验证…")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if signingIn && !verifying {
                    Button(L10n.tr("取消登录")) { if useMicrosoft { model.microsoftSignIn.cancel() } else { model.googleSignIn.cancel() } }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button(L10n.tr("取消")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(verifying)
                }
                if useMicrosoft {
                    Button(L10n.tr("用 Microsoft 登录")) { signInWithMicrosoft() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.microsoftSignInAvailable || signingIn || verifying || !email.contains("@"))
                } else if useGoogle {
                    Button { signInWithGoogle() } label: {
                        Label(L10n.tr("用 Google 登录"), systemImage: "person.badge.key")
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(signingIn || verifying || discovering || !email.contains("@"))
                } else {
                    Button(L10n.tr("添加")) { submit() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(verifying || !email.contains("@") || password.isEmpty || host.isEmpty)
                }
            }
        }
        .alert(L10n.tr("登录的不是这个邮箱"), isPresented: Binding(get: { mismatch != nil }, set: { if !$0 { mismatch = nil } }),
               presenting: mismatch) { auth in
            Button(L10n.tr("添加 \(auth.email)")) { add(auth) }
                .keyboardShortcut(.defaultAction)
            Button(L10n.tr("重新登录")) { signInWithGoogle() }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: { auth in
            Text(L10n.tr("你登录的是 \(auth.email)，不是 \(email.trimmingCharacters(in: .whitespaces))。"))
        }
        .alert(L10n.tr("确认 Microsoft 邮箱"), isPresented: Binding(get: { microsoftMismatch != nil }, set: { if !$0 { microsoftMismatch = nil } }), presenting: microsoftMismatch) { auth in
            Button(L10n.tr("添加 \(auth.email)")) { Task { await finishMicrosoft(auth) } }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: { auth in Text(L10n.tr("实际登录的邮箱是 \(auth.email)，不是 \(email)。是否添加该邮箱？")) }
        .sheet(isPresented: $showMicrosoftSetup) { MicrosoftSetupView() }
        .padding(24)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: email) {
            error = nil
            cancelHint = false
            scheduleLookup()
        }
        .onChange(of: password) { error = nil }
        .onDisappear {
            if signingIn && !verifying { model.googleSignIn.cancel(); model.microsoftSignIn.cancel() }
        }
        .onChange(of: usePassword) { error = nil; cancelHint = false }
    }

    private func signInWithMicrosoft() {
        error = nil; signingIn = true
        let typed = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        Task {
            defer { signingIn = false }
            do {
                guard let auth = try await model.authorizeWithMicrosoft(hint: typed) else { return }
                if auth.email != typed { microsoftMismatch = auth; return }
                await finishMicrosoft(auth)
            } catch { self.error = MailError.from(error, host: "login.microsoftonline.com") }
        }
    }
    private func finishMicrosoft(_ auth: MicrosoftAuthorization) async {
        verifying = true
        defer { verifying = false }
        do { try await model.addMicrosoftAccount(auth); dismiss() }
        catch { self.error = MailError.from(error, host: "outlook.office365.com") }
    }

    /// FR-201: no password field; what will happen, and a calm explanation when something went wrong.
    @ViewBuilder private var googleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(signingIn ? L10n.tr("请在浏览器里完成登录。如果已关闭网页，请点“取消登录”。") : L10n.tr("将在默认浏览器中打开 Google，inlook 不会看到你的密码。"), systemImage: "lock.shield")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if cancelHint {
                Text(L10n.tr("如果 Google 页面显示“访问被阻止”，说明 \(domain) 的管理员不允许 inlook 访问邮件，可以联系学校或公司的 IT 部门。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                ErrorCallout(error: error, alternative: isBlocked(error) ? (L10n.tr("改用应用专用密码"), { usePassword = true; showAdvanced = true }) : nil)
            }
        }
    }

    private func isBlocked(_ e: MailError) -> Bool {
        if case .blockedByAdmin = e { return true }
        return false
    }

    private func signInWithGoogle() {
        error = nil
        cancelHint = false
        signingIn = true
        let typed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { signingIn = false }
            do {
                guard let auth = try await model.authorizeWithGoogle(hint: typed) else {
                    // Closed or declined: back to the form without an error (FR-206).
                    cancelHint = discovered?.hostedBy != nil
                    return
                }
                if Self.canonical(auth.email) != Self.canonical(typed) {
                    mismatch = auth
                    return
                }
                try await addGoogle(auth)
            } catch let e as MailError {
                error = e
            } catch {
                self.error = .googleSignInFailed(error.localizedDescription)
            }
        }
    }

    private func add(_ auth: GoogleAuthorization) {
        Task {
            do { try await addGoogle(auth) } catch let e as MailError { error = e } catch { self.error = .server(error.localizedDescription) }
        }
    }

    private func addGoogle(_ auth: GoogleAuthorization) async throws {
        verifying = true
        defer { verifying = false }
        try await model.addGoogleAccount(auth)
        dismiss()
    }

    private static func canonical(_ email: String) -> String {
        let e = email.lowercased()
        return e.hasSuffix("@googlemail.com") ? String(e.dropLast("googlemail.com".count)) + "gmail.com" : e
    }

    private func field<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            content()
        }
    }

    @ViewBuilder private var discoveryLine: some View {
        if discovering {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L10n.tr("正在识别服务器…"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if let d = discovered {
            HStack(spacing: 6) {
                Image(systemName: d.confident ? "checkmark.circle" : "questionmark.circle")
                    .foregroundStyle(d.confident ? Color.green : Color.orange)
                Text(summary(d)).fixedSize(horizontal: false, vertical: true)
                if !useMicrosoft && !useGoogle && (d.provider.id != "custom" || d.hostedBy != nil) {
                    Button(L10n.tr("怎么获取？")) { showHowTo.toggle() }
                        .buttonStyle(.link)
                        .popover(isPresented: $showHowTo, arrowEdge: .bottom) { howTo(d) }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func summary(_ d: DiscoveredServer) -> String {
        if useMicrosoft { return L10n.tr("Microsoft 托管 · 使用网页登录") }
        guard d.provider.id == "gmail" else { return d.summary }
        if useGoogle { return d.hostedBy.map { L10n.tr("由 \($0) 托管 · 用 Google 账号登录") } ?? L10n.tr("Gmail · 用 Google 账号登录") }
        if !model.googleSignInAvailable { return d.summary + L10n.tr("（此版本未配置 Google 登录）") }
        return d.summary
    }

    private func howTo(_ d: DiscoveredServer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(d.provider.instructions)
            if d.provider.id == "gmail" && d.hostedBy != nil {
                Text(model.googleSignInAvailable
                     ? L10n.tr("学校或公司的 Google 邮箱可能不允许应用专用密码；关掉“改用应用专用密码”即可用 Google 账号直接登录。")
                     : L10n.tr("学校或公司的 Google 邮箱可能不允许应用专用密码。"))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(width: 320, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
    }

    private func scheduleLookup() {
        lookup?.cancel()
        let address = email
        lookup = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, address.contains("@") else { return }
            discovering = true
            let result = await ServerDiscovery.discover(email: address)
            guard !Task.isCancelled else { return }
            discovering = false
            discovered = result
            if let result, !hostEdited {
                host = result.host
                port = String(result.port)
                hostEdited = false
            }
            if let result, !result.confident { showAdvanced = true }
        }
    }

    private func submit() {
        error = nil
        verifying = true
        let providerID = discovered?.provider.id ?? "custom"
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

/// A calm, specific explanation under the password field: what happened, what to do, and the
/// server's own words folded away (research.md R108).
private struct ErrorCallout: View {
    let error: MailError
    /// Another way forward, e.g. 改用应用专用密码 when the admin blocks Google sign-in (contracts/ui.md).
    var alternative: (title: String, action: () -> Void)?
    @State private var showDetail = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(error.userMessage).font(.callout.weight(.medium))
                Text(error.advice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let alternative {
                    Button(alternative.title, action: alternative.action)
                        .buttonStyle(.link)
                        .font(.callout)
                }
                if let detail = error.serverDetail {
                    DisclosureGroup(L10n.tr("详细信息"), isExpanded: $showDetail) {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.25)))
    }
}
