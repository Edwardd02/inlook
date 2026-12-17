import SwiftUI
import MyMailCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var pendingRemoval: Account?

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebarSelection) {
            Section {
                Label("全部收件箱", systemImage: "tray.2")
                    .badge(model.unread.total)
                    .tag(SidebarItem.allInboxes)
            }
            ForEach(model.accounts) { account in
                Section {
                    Label("收件箱", systemImage: "tray")
                        .badge(model.unread.byAccount[account.id] ?? 0)
                        .tag(SidebarItem.folder(account.id, .inbox))
                        .contextMenu { actions(account) }
                    Label("已发送", systemImage: "paperplane")
                        .tag(SidebarItem.folder(account.id, .sent))
                        .contextMenu { actions(account) }
                    AccountStatusLine(status: model.statuses[account.id])
                        .selectionDisabled()
                        .contextMenu { actions(account) }
                } header: {
                    Text(account.email).lineLimit(1).truncationMode(.middle)
                        .help(account.email)
                        .contextMenu { actions(account) }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Button { model.showingAddAccount = true } label: {
                    Label("添加账号", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                Menu {
                    Button("清理缓存（\(formatted(model.storage.cacheBytes))）") { model.clearCache() }
                        .disabled(model.storage.cacheBytes == 0)
                } label: {
                    Text("本地占用 \(formatted(model.storage.total))")
                }
                .menuStyle(.borderlessButton)
                .foregroundStyle(.secondary)
                .font(.caption)
                .help("数据库 \(formatted(model.storage.databaseBytes))，附件缓存 \(formatted(model.storage.cacheBytes))")
            }
            .padding(14)
        }
        .alert("删除账号？", isPresented: Binding(get: { pendingRemoval != nil },
                                             set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { account in
            Button("删除账号", role: .destructive) { model.remove(account) }
            Button("取消", role: .cancel) {}
        } message: { account in
            Text("将移除 \(account.email) 的本地邮件、缓存和钥匙串凭据。只删除本机数据，不影响服务器上的邮件。")
        }
        .onChange(of: model.sidebarSelection) { model.sidebarChanged() }
    }

    @ViewBuilder private func actions(_ account: Account) -> some View {
        Button("立即收信") { model.refresh(account.id) }
        Divider()
        Button("删除账号…", role: .destructive) { pendingRemoval = account }
    }

    private func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct AccountStatusLine: View {
    let status: SyncStatus?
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
                    Text("已同步 \(last.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))")
                } else {
                    Text("尚未同步")
                }
            }
            ForEach(FolderRole.allCases, id: \.self) { role in
                if let p = status?.backfill[role], p.total > 0, !p.isComplete {
                    Text("\(role == .inbox ? "收件箱" : "已发送") \(p.synced.formatted()) / \(p.total.formatted())")
                    ProgressView(value: Double(p.synced), total: Double(p.total))
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func errorButton(_ e: MailError, paused: Bool) -> some View {
        let detail = [e.userMessage, e.advice, e.serverDetail].compactMap { $0 }.joined(separator: "\n")
        return Button { showDetails.toggle() } label: {
            Label(e.userMessage, systemImage: paused ? "pause.circle" : "exclamationmark.triangle")
                .lineLimit(2)
                .foregroundStyle(paused ? Color.orange : .red)
        }
        .buttonStyle(.plain)
        .help(detail)
        .popover(isPresented: $showDetails) {
            Text(detail).textSelection(.enabled).frame(width: 260, alignment: .leading).padding()
        }
    }
}
