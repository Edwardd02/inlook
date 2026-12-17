import SwiftUI
import MyMailCore

/// 设置（⌘,）: 通用、账号、存储、垃圾发件人 (spec 002 FR-112～FR-117, contracts/ui.md).
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("通用", systemImage: "gearshape") }
            AccountsSettings().tabItem { Label("账号", systemImage: "person.crop.circle") }
            StorageSettings().tabItem { Label("存储", systemImage: "internaldrive") }
            SpamSendersSettings().tabItem { Label("垃圾发件人", systemImage: "hand.raised") }
        }
        .frame(width: 560, height: 380)
    }
}

private struct GeneralSettings: View {
    @AppStorage("blockRemoteImages") private var blockRemoteImages = false

    var body: some View {
        Form {
            Section {
                Toggle("默认阻止远程图片", isOn: $blockRemoteImages)
                Text("开启后，邮件中来自网络的图片默认不加载（可防止发件人知道你何时打开了邮件），可以逐封点“显示图片”。邮件中的脚本始终不会运行。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AccountsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var pendingRemoval: Account?
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.accounts.isEmpty {
                ContentUnavailableView("还没有添加邮箱", systemImage: "tray")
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
                                Button("取消登录") { model.googleSignIn.cancel() }
                                    .controlSize(.small)
                            } else if account.auth == .password {
                                Button("改用 Google 登录…") { model.signInAgain(account) }
                                    .controlSize(.small)
                                    .disabled(model.signingIn.contains(account.id))
                            } else if needsSignIn(account) {
                                Button("重新登录…") { model.signInAgain(account) }
                                    .controlSize(.small)
                                    .disabled(model.signingIn.contains(account.id))
                            }
                        }
                        Button("立即收信") { model.refresh(account.id) }
                            .controlSize(.small)
                        Button("删除…", role: .destructive) { pendingRemoval = account }
                            .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }
            Divider()
            HStack {
                Button { adding = true } label: { Label("添加账号…", systemImage: "plus") }
                Spacer()
            }
            .padding(10)
        }
        .sheet(isPresented: $adding) { AddAccountView() }
        .alert("删除账号？", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { account in
            Button("删除账号", role: .destructive) { model.remove(account) }
            Button("取消", role: .cancel) {}
        } message: { account in
            Text("将移除 \(account.email) 的本地邮件、草稿及附件、缓存和钥匙串凭据。只删除本机数据，不影响服务器上的邮件。")
        }
    }

    /// FR-224
    private func signInMethod(_ account: Account) -> String {
        if account.auth == .google { return "Google 登录" }
        return Provider.find(id: account.provider)?.passwordLabel ?? "密码"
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
            Section("本地占用") {
                LabeledContent("邮件数据（正文与索引）", value: bytes(model.storage.databaseBytes))
                LabeledContent("附件与图片缓存", value: bytes(model.storage.cacheBytes))
                LabeledContent("合计", value: bytes(model.storage.total)).fontWeight(.medium)
            }
            Section {
                HStack {
                    Text("缓存是打开过的附件和图片，清理后需要时会重新下载。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清理缓存") { model.clearCache() }
                        .disabled(model.storage.cacheBytes == 0)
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
            Text("这些发件人的邮件会进入“其它”。移除后，他们的邮件回到“主要”。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding([.horizontal, .top], 12)
            if model.spamSenders.isEmpty {
                ContentUnavailableView("没有被标为垃圾的发件人", systemImage: "hand.raised")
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
                        Button("移除") { model.removeSpamSender(sender.address) }
                            .controlSize(.small)
                    }
                }
            }
        }
        .task { await model.loadSpamSenders() }
    }
}
