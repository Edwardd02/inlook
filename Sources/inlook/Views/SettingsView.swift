import SwiftUI
import MyMailCore

/// 设置（⌘,）: 通用、账号、存储、垃圾发件人 (spec 002 FR-112～FR-117, contracts/ui.md).
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label(L10n.tr("通用"), systemImage: "gearshape") }
            AccountsSettings().tabItem { Label(L10n.tr("账号"), systemImage: "person.crop.circle") }
            StorageSettings().tabItem { Label(L10n.tr("存储"), systemImage: "internaldrive") }
            SpamSendersSettings().tabItem { Label(L10n.tr("垃圾发件人"), systemImage: "hand.raised") }
            AISettingsView().tabItem { Label(L10n.tr("AI 访问"), systemImage: "sparkles") }
        }
        .frame(width: 740, height: 560)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("blockRemoteImages") private var blockRemoteImages = false
    @AppStorage(L10n.preferenceKey) private var interfaceLanguage = "system"

    var body: some View {
        Form {
            Section {
                Picker(L10n.tr("界面语言"), selection: $interfaceLanguage) {
                    Text(L10n.tr("跟随系统")).tag("system")
                    Text(verbatim: "简体中文").tag("zh-Hans")
                    Text(verbatim: "English").tag("en")
                    Text(verbatim: "日本語").tag("ja")
                }
                Text(L10n.tr("更改语言后，请退出并重新打开 inlook。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section(L10n.tr("新邮件提醒")) {
                Toggle(L10n.tr("Dock 显示未读数"), isOn: Binding(get: { model.attention.dockEnabled }, set: { model.attention.setDock($0) }))
                Toggle(L10n.tr("新邮件系统通知"), isOn: Binding(get: { model.attention.notificationsEnabled }, set: { enabled in Task { await model.attention.setNotifications(enabled) } }))
                    .disabled(model.attention.requestingPermission)
                Text(model.attention.permissionDescription).font(.callout).foregroundStyle(.secondary)
                if let error = model.attention.error { Text(error).font(.callout).foregroundStyle(.red) }
                Button(L10n.tr("打开系统通知设置")) { model.attention.openSystemSettings() }
            }
            Section {
                Toggle(L10n.tr("默认阻止远程图片"), isOn: $blockRemoteImages)
                Text(L10n.tr("开启后，邮件中来自网络的图片默认不加载（可防止发件人知道你何时打开了邮件），可以逐封点“显示图片”。邮件中的脚本始终不会运行。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onChange(of: interfaceLanguage) { _, language in L10n.selectLanguage(language) }
    }
}

private struct AccountsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var pendingRemoval: Account?
    @State private var adding = false
    @State private var editing: Account?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.accounts.isEmpty {
                ContentUnavailableView(L10n.tr("还没有添加邮箱"), systemImage: "tray")
            } else {
                List(model.accounts) { account in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(account.email).fontWeight(.medium)
                            Text("\(account.host) · \(signInMethod(account))").font(.caption).foregroundStyle(.secondary)
                            AccountStatusLine(status: model.statuses[account.id], account: account)
                        }
                        Spacer()
                        if model.googleSignInAvailable && account.provider == "gmail" {
                            if model.waitingForGoogleAccountID == account.id {
                                Button(L10n.tr("取消登录")) { model.googleSignIn.cancel() }
                                    .controlSize(.small)
                            } else if account.auth == .password {
                                Button(L10n.tr("改用 Google 登录…")) { model.signInAgain(account) }
                                    .controlSize(.small)
                                    .disabled(model.signingIn.contains(account.id))
                            } else if needsSignIn(account) {
                                Button(L10n.tr("重新登录…")) { model.signInAgain(account) }
                                    .controlSize(.small)
                                    .disabled(model.signingIn.contains(account.id))
                            }
                        }
                        if account.host.lowercased() == "outlook.office365.com" {
                            if model.waitingForMicrosoftAccountID == account.id {
                                Button(L10n.tr("取消登录")) { model.microsoftSignIn.cancel() }.controlSize(.small)
                            } else {
                                Button(account.auth == .microsoft ? L10n.tr("重新登录…") : L10n.tr("改用 Microsoft 登录…")) { model.signInAgain(account) }
                                    .controlSize(.small).disabled(!model.microsoftSignInAvailable || model.signingIn.contains(account.id))
                            }
                        }
                        Button(L10n.tr("写信设置…")) { editing = account }.controlSize(.small)
                        Button(L10n.tr("立即收信")) { model.refresh(account.id) }
                            .controlSize(.small)
                        Button(L10n.tr("删除…"), role: .destructive) { pendingRemoval = account }
                            .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }
            Divider()
            HStack {
                Button { adding = true } label: { Label(L10n.tr("添加账号…"), systemImage: "plus") }
                Spacer()
            }
            .padding(10)
        }
        .sheet(item: $editing) { account in ComposeAccountSettings(account: account) }
        .sheet(isPresented: $adding) { AddAccountView() }
        .alert(L10n.tr("删除账号？"), isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { account in
            Button(L10n.tr("删除账号"), role: .destructive) { model.remove(account) }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: { account in
            Text(L10n.tr("将移除 \(account.email) 的本地邮件、草稿及附件、缓存和钥匙串凭据。只删除本机数据，不影响服务器上的邮件。"))
        }
    }

    /// FR-224
    private func signInMethod(_ account: Account) -> String {
        if account.auth == .microsoft { return L10n.tr("Microsoft 登录") }
        if account.auth == .google { return L10n.tr("Google 登录") }
        return Provider.find(id: account.provider)?.passwordLabel ?? L10n.tr("密码")
    }

    private func needsSignIn(_ account: Account) -> Bool {
        if case .failed(let e) = model.statuses[account.id]?.state { return e.needsUserAction }
        return false
    }
}

private struct StorageSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section(L10n.tr("本地占用")) {
                LabeledContent(L10n.tr("邮件数据（正文与索引）"), value: bytes(model.storage.databaseBytes))
                LabeledContent(L10n.tr("附件与图片缓存"), value: bytes(model.storage.cacheBytes))
                LabeledContent(L10n.tr("合计"), value: bytes(model.storage.total)).fontWeight(.medium)
            }
            Section {
                HStack {
                    Text(L10n.tr("缓存是打开过的附件和图片，清理后需要时会重新下载。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("清理缓存")) { model.clearCache() }
                        .disabled(model.storage.cacheBytes == 0)
                }
            }
            // Archives are kept, not cached: clearing the cache never touches them (spec 009 contracts/ui.md §7).
            // Importing lives here too, out of the way: it is a rare, one-off task.
            Section {
                if !model.storage.archives.isEmpty {
                    ForEach(model.storage.archives) { archive in
                        LabeledContent {
                            Text(bytes(archive.bytes))
                        } label: {
                            Text(archive.name)
                            Text(L10n.tr("\(archive.messageCount.formatted()) 封邮件")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    Text(L10n.tr("把旧邮箱导出的 .olm、.mbox 或 .eml 导入为只读存档。"))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("导入邮件存档…")) {
                        ArchiveImportPanel.choose { urls in
                            // The confirmation sheet belongs to the mail window.
                            model.openMainWindow?()
                            model.archives.prepare(urls)
                        }
                    }
                }
            } header: {
                Text(L10n.tr("存档"))
            } footer: {
                if !model.storage.archives.isEmpty {
                    Text(L10n.tr("存档是你导入的历史邮件，只保存在这台 Mac 上，不是缓存，清理缓存不会删除它们。要释放空间，请在侧边栏右键存档选择“删除存档…”。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.updateStorage() }
    }

    private func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}

private struct SpamSendersSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("这些发件人的邮件会进入“其它”。移除后，他们的邮件回到“主要”。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding([.horizontal, .top], 12)
            if model.spamSenders.isEmpty {
                ContentUnavailableView(L10n.tr("没有被标为垃圾的发件人"), systemImage: "hand.raised")
            } else {
                List(model.spamSenders) { sender in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sender.address)
                            Text(sender.addedAt.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L10n.tr("移除")) { model.removeSpamSender(sender.address) }
                            .controlSize(.small)
                    }
                }
            }
        }
        .task { await model.loadSpamSenders() }
    }
}
