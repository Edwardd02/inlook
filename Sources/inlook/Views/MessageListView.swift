import SwiftUI
import MyMailCore

/// Paged message list for the selected scope (contracts/ui.md 邮件列表).
struct MessageListView: View {
    @Environment(AppModel.self) private var model

    private enum Focus { case search, list }
    @FocusState private var focus: Focus?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ListHeader { searchField }
            Divider()
            ScrollViewReader { proxy in
                messageList
                    .onChange(of: model.displayedKey) {
                        if let first = model.messages.first { proxy.scrollTo(first.id, anchor: .top) }
                    }
                    .focused($focus, equals: .list)
                    .onKeyPress(keys: ["j", "k", "u", .downArrow, .upArrow], phases: [.down, .repeat]) { press in
                        guard focus == .list, press.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
                        let index = model.messages.firstIndex { $0.id == model.selectedMessageID }
                        if press.key == "u" {
                            if let index, press.phase == .down {
                                let item = model.messages[index]
                                model.setSeen(item.id, !item.seen)
                            }
                        } else {
                            let forward = press.key == "j" || press.key == .downArrow
                            let next = index.map { $0 + (forward ? 1 : -1) } ?? 0
                            if model.messages.indices.contains(next) {
                                let id = model.messages[next].id
                                model.selectedMessageID = id
                                proxy.scrollTo(id)
                            }
                        }
                        return .handled
                    }
            }
        }
        .onChange(of: model.category) { model.categoryChanged() }
        .onAppear { focus = .list }
        .onChange(of: model.searchFocusRequest) { focus = .search }
        .onChange(of: model.showingAddAccount) { if !model.showingAddAccount { focus = .list } }
        .navigationTitle(title)
    }

    private var searchField: some View {
        @Bindable var model = model
        return HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(ListStyle.secondary)
            TextField(L10n.tr("搜索发件人、主题、正文"), text: $model.searchText)
                .textFieldStyle(.plain)
                .focused($focus, equals: .search)
                .onExitCommand { clearSearch() }
                .onSubmit { focus = .list }
            if !model.searchText.isEmpty {
                Button { clearSearch() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(ListStyle.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("清空搜索（Esc）"))
            }
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func clearSearch() {
        model.searchText = ""
        focus = .list
    }

    private var messageList: some View {
        @Bindable var model = model
        return List(selection: $model.selectedMessageID) {
            if model.pinnedCount > 0 {
                Section {
                    if !model.pinsCollapsed {
                        ForEach(model.messages.filter { $0.pinnedAt != nil }) { message in row(message) }
                    }
                } header: {
                    Button { model.pinsCollapsed.toggle() } label: {
                        Label(L10n.tr("置顶 · \(model.pinnedCount)"), systemImage: model.pinsCollapsed ? "chevron.right" : "chevron.down")
                    }.buttonStyle(.plain).accessibilityLabel(model.pinsCollapsed ? L10n.tr("展开置顶") : L10n.tr("折叠置顶"))
                }
            }
            ForEach(model.messages.filter { $0.pinnedAt == nil }) { message in row(message) }
            if model.hasMore {
                Button(L10n.tr("加载更多邮件")) { model.loadMore() }.onAppear { model.loadMore() }
            }
        }
        .listStyle(.inset)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let note = model.searchNote, model.isSearching || model.filter.isActive {
                Label(note, systemImage: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(ListStyle.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.bar)
            }
        }
        .overlay { placeholder }
        .onChange(of: model.searchText) {
            model.selectedMessageID = nil
            model.reload(debounce: .milliseconds(80))
        }
        .onChange(of: model.selectedMessageID) {
            if let id = model.selectedMessageID { model.opened(id) }
        }
    }

    /// Loading, empty and failed are three different things (spec 010 FR-1005).
    @ViewBuilder private var placeholder: some View {
        switch model.listPhase {
        case .content: EmptyView()
        case .loading: LoadingNotice()
        case .failed:
            ContentUnavailableView {
                Label(L10n.tr("无法读取本机邮件"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(L10n.tr("邮件仍在本机，请检查磁盘空间后重试。"))
            } actions: {
                Button(L10n.tr("重试")) { model.reload() }
            }
        case .empty:
            if model.filter.isActive {
                ContentUnavailableView {
                    Label(L10n.tr("没有符合条件的邮件"), systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button(L10n.tr("清除筛选")) { model.filter = ListFilter() }
                }
            } else if model.isSearching {
                ContentUnavailableView(L10n.tr("没有找到包含“\(model.searchText)”的邮件"), systemImage: "magnifyingglass")
            } else if model.receivingFirstMail {
                ContentUnavailableView(L10n.tr("正在收信…"), systemImage: "tray.and.arrow.down")
            } else {
                ContentUnavailableView(emptyTitle, systemImage: "tray")
            }
        }
    }

    private func row(_ message: MessageSummary) -> some View {
        MessageRow(message: message, accountLabel: accountLabel(for: message), togglePin: { model.togglePin(message.id) })
            .tag(message.id)
            .onAppear { if message.id == model.messages.last?.id { model.loadMore() } }
            .contextMenu {
                Button(message.pinnedAt == nil ? L10n.tr("置顶") : L10n.tr("取消置顶")) { model.togglePin(message.id) }
                Button(message.seen ? L10n.tr("标为未读") : L10n.tr("标为已读")) { model.setSeen(message.id, !message.seen) }
                if message.folderRole != .sent && message.folderRole != .archive {
                    Divider()
                    Button(model.category == .other || message.folderRole == .junk ? L10n.tr("不是垃圾邮件") : L10n.tr("标为垃圾邮件")) { model.toggleSpam(message.id) }
                }
            }
    }

    private var title: String {
        let suffix = model.showsCategoryPicker && model.category == .other ? L10n.tr(" · 其它") : ""
        switch model.sidebarSelection ?? .allInboxes {
        case .drafts: return L10n.tr("草稿")
        case .aiActivity: return L10n.tr("AI 操作")
        case .allInboxes: return L10n.tr("全部收件箱") + suffix
        case .folder(let id, let role): return (role == .sent ? L10n.tr("已发送") : L10n.tr("收件箱")) + suffix + " · " + (model.account(id)?.email ?? "")
        case .archive(let id): return L10n.tr("存档") + " · " + (model.account(id)?.displayName ?? "")
        case .archiveFolder(let id, let folder):
            let name = model.archives.folders[id]?.first { $0.id == folder }?.name ?? ""
            return name + " · " + (model.account(id)?.displayName ?? "")
        }
    }

    private var emptyTitle: String {
        if model.sidebarSelection?.archiveID != nil { return L10n.tr("这个文件夹里没有邮件") }
        if model.accounts.isEmpty { return L10n.tr("还没有添加邮箱") }
        return model.showsCategoryPicker && model.category == .other ? L10n.tr("“其它”里没有邮件") : L10n.tr("没有邮件")
    }

    /// In the unified inbox, each row names its account (unless there is only one).
    private func accountLabel(for message: MessageSummary) -> String? {
        // Archive results in the unified search say which archive they come from (spec 009 R909).
        if message.folderRole == .archive, model.sidebarSelection == .allInboxes {
            return L10n.tr("存档 · \(model.account(message.accountID)?.displayName ?? "")")
        }
        guard model.sidebarSelection == .allInboxes, model.accounts.count > 1 else { return nil }
        return model.account(message.accountID)?.email
    }
}

/// Appears only when reading takes noticeably long, so quick switches do not flicker.
private struct LoadingNotice: View {
    @State private var visible = false

    var body: some View {
        ProgressView(L10n.tr("正在加载…"))
            .opacity(visible ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(150))
                visible = !Task.isCancelled
            }
    }
}
