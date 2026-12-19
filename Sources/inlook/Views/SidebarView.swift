import SwiftUI
import MyMailCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var pendingRemoval: Account?

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebarSelection) {
            Section {
                Label(L10n.tr("全部收件箱"), systemImage: "tray.2")
                    .badge(model.unread.total)
                    .tag(SidebarItem.allInboxes)
                Label(L10n.tr("草稿"), systemImage: "doc.text")
                    .badge(model.drafts.count)
                    .tag(SidebarItem.drafts)
                // Shown once AI access has been turned on (spec 008 contracts/ui.md).
                if model.ai.settings.everEnabled || !model.ai.activity.isEmpty {
                    Label(L10n.tr("AI 操作"), systemImage: "sparkles")
                        .badge(model.sidebarSelection == .aiActivity ? 0 : model.ai.newActivity)
                        .tag(SidebarItem.aiActivity)
                }
            }
            ForEach(model.accounts) { account in
                Section {
                    Label(L10n.tr("收件箱"), systemImage: "tray")
                        .badge(model.unread.byAccount[account.id] ?? 0)
                        .tag(SidebarItem.folder(account.id, .inbox))
                        .contextMenu { actions(account) }
                    Label(L10n.tr("已发送"), systemImage: "paperplane")
                        .tag(SidebarItem.folder(account.id, .sent))
                        .contextMenu { actions(account) }
                    AccountStatusLine(status: model.statuses[account.id], account: account)
                        .selectionDisabled()
                        .contextMenu { actions(account) }
                } header: {
                    Text(account.email).lineLimit(1).truncationMode(.middle)
                        .help(account.email)
                        .contextMenu { actions(account) }
                }
            }
            ArchiveSidebarSection()
        }
        .listStyle(.sidebar)
        .dropDestination(for: URL.self) { urls, _ in
            model.archives.prepare(urls)
            return true
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    Button { model.showingAddAccount = true } label: {
                        Label(L10n.tr("添加账号"), systemImage: "plus")
                    }
                    Button { ArchiveImportPanel.choose { model.archives.prepare($0) } } label: {
                        Label(L10n.tr("导入存档"), systemImage: "archivebox")
                    }
                    .help(L10n.tr("导入 .olm、.mbox 或 .eml 邮件存档（⇧⌘I）"))
                }
                .buttonStyle(.borderless)
            }
            .padding(14)
        }
        .alert(L10n.tr("删除账号？"), isPresented: Binding(get: { pendingRemoval != nil },
                                             set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { account in
            Button(L10n.tr("删除账号"), role: .destructive) { model.remove(account) }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: { account in
            Text(L10n.tr("将移除 \(account.email) 的本地邮件、草稿及附件、缓存和钥匙串凭据。只删除本机数据，不影响服务器上的邮件。"))
        }
        .onChange(of: model.sidebarSelection) { model.sidebarChanged() }
    }

    @ViewBuilder private func actions(_ account: Account) -> some View {
        Button(L10n.tr("立即收信")) { model.refresh(account.id) }
        Divider()
        Button(L10n.tr("删除账号…"), role: .destructive) { pendingRemoval = account }
    }

    private func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct AccountStatusLine: View {
    @Environment(AppModel.self) private var model
    let status: SyncStatus?
    var account: Account?
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            switch status?.state {
            case .syncing(let text)?:
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(text)
                }
            case .failed(let e)?: errorButton(e, paused: false)
            case .paused(let e)?: errorButton(e, paused: true)
            default:
                if let last = status?.lastSuccess {
                    Text(L10n.tr("已同步 \(last.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))"))
                } else {
                    Text(L10n.tr("尚未同步"))
                }
            }
            ForEach([FolderRole.inbox, .sent], id: \.self) { role in
                if let p = status?.backfill[role], p.total > 0, !p.isComplete {
                    Text("\(role == .inbox ? L10n.tr("收件箱") : L10n.tr("已发送")) \(p.synced.formatted()) / \(p.total.formatted())")
                    ProgressView(value: Double(p.synced), total: Double(p.total))
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    /// Google sign-in problems get a short label and a 重新登录 button (contracts/ui.md 侧边栏).
    private func googleLabel(_ e: MailError) -> (title: String, action: String)? {
        switch e {
        case .microsoftReauth: (L10n.tr("需要重新登录"), L10n.tr("重新登录"))
        case .microsoftAccessDenied: (L10n.tr("Microsoft 访问受限"), L10n.tr("重新登录"))
        case .reauthRequired: (L10n.tr("需要重新登录"), L10n.tr("重新登录"))
        case .blockedByAdmin: (L10n.tr("被管理员拦截"), L10n.tr("重新尝试登录"))
        case .googleScopeMissing: (L10n.tr("缺少邮件权限"), L10n.tr("重新登录"))
        default: nil
        }
    }

    private func errorButton(_ e: MailError, paused: Bool) -> some View {
        let detail = [e.userMessage, e.advice, e.serverDetail].compactMap { $0 }.joined(separator: "\n")
        let google = googleLabel(e)
        let canSignIn = google != nil && (account?.auth == .microsoft ? model.microsoftSignInAvailable : model.googleSignInAvailable) && account != nil
        return Button { showDetails.toggle() } label: {
            Label(google?.title ?? e.userMessage, systemImage: paused ? "pause.circle" : google != nil ? "person.crop.circle.badge.exclamationmark" : "exclamationmark.triangle")
                .lineLimit(2)
                .foregroundStyle(paused || google != nil ? Color.orange : .red)
        }
        .buttonStyle(.plain)
        .help(detail)
        .popover(isPresented: $showDetails) {
            VStack(alignment: .leading, spacing: 10) {
                Text(e.userMessage).font(.callout.weight(.medium))
                Text(e.advice).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let server = e.serverDetail {
                    DisclosureGroup(L10n.tr("详细信息")) {
                        Text(server).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                }
                if canSignIn, let account, let google {
                    HStack {
                        Spacer()
                        if model.waitingForMicrosoftAccountID == account.id {
                            Button(L10n.tr("取消登录")) { model.microsoftSignIn.cancel() }
                        } else if model.waitingForGoogleAccountID == account.id {
                            Button(L10n.tr("取消登录")) { model.googleSignIn.cancel() }
                        } else {
                            Button(google.action) {
                                showDetails = false
                                model.signInAgain(account)
                            }
                            .keyboardShortcut(.defaultAction)
                            .disabled(model.signingIn.contains(account.id))
                        }
                    }
                }
            }
            .textSelection(.enabled)
            .frame(width: 280, alignment: .leading)
            .padding()
        }
    }
}
