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
            if model.showsCategoryPicker {
                Picker("分类", selection: $model.category) {
                    Text(label("主要", model.unreadCount(for: .primary))).tag(MailCategory.primary)
                    Text(label("其它", model.unreadCount(for: .other))).tag(MailCategory.other)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .help("“其它”包含垃圾箱中的邮件，以及你标为垃圾的发件人发来的邮件")
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索发件人、主题、正文", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .search)
                    .onExitCommand { clearSearch() }
                    .onSubmit { focus = .list }
                if !model.searchText.isEmpty {
                    Button { clearSearch() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索（Esc）")
                }
            }
            .padding(8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .padding(10)
            Divider()
            ScrollViewReader { proxy in
                messageList
                    .onChange(of: model.displayedQuery) {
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

    private func clearSearch() {
        model.searchText = ""
        focus = .list
    }

    private var messageList: some View {
        @Bindable var model = model
        return List(selection: $model.selectedMessageID) {
            ForEach(model.messages) { message in
                MessageRow(message: message, accountLabel: accountLabel(for: message))
                    .tag(message.id)
                    .onAppear {
                        if message.id == model.messages.last?.id { model.loadMore() }
                    }
                    .contextMenu {
                        Button(message.seen ? "标为未读" : "标为已读") { model.setSeen(message.id, !message.seen) }
                        if message.folderRole != .sent {
                            Divider()
                            if model.category == .other || message.folderRole == .junk {
                                Button("不是垃圾邮件") { model.toggleSpam(message.id) }
                            } else {
                                Button("标为垃圾邮件") { model.toggleSpam(message.id) }
                            }
                        }
                    }
            }
        }
        .listStyle(.inset)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let note = model.searchNote, !model.searchText.isEmpty {
                Label(note, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.bar)
            }
        }
        .overlay {
            if model.messages.isEmpty {
                if model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView(emptyTitle, systemImage: "tray")
                } else {
                    ContentUnavailableView("没有找到包含“\(model.searchText)”的邮件", systemImage: "magnifyingglass")
                }
            }
        }
        .onChange(of: model.searchText) {
            model.selectedMessageID = nil
            model.reload(debounce: .milliseconds(80))
        }
        .onChange(of: model.selectedMessageID) {
            if let id = model.selectedMessageID { model.opened(id) }
        }
    }

    private func label(_ name: String, _ unread: Int) -> String {
        unread > 0 ? "\(name) \(unread)" : name
    }

    private var title: String {
        let suffix = model.showsCategoryPicker && model.category == .other ? " · 其它" : ""
        switch model.sidebarSelection ?? .allInboxes {
        case .drafts: return "草稿"
        case .allInboxes: return "全部收件箱" + suffix
        case .folder(let id, let role): return (role == .sent ? "已发送" : "收件箱") + suffix + " · " + (model.account(id)?.email ?? "")
        }
    }

    private var emptyTitle: String {
        if model.accounts.isEmpty { return "还没有添加邮箱" }
        return model.showsCategoryPicker && model.category == .other ? "“其它”里没有邮件" : "没有邮件"
    }

    /// In the unified inbox, each row names its account (unless there is only one).
    private func accountLabel(for message: MessageSummary) -> String? {
        guard model.sidebarSelection == .allInboxes, model.accounts.count > 1 else { return nil }
        return model.account(message.accountID)?.email
    }
}
