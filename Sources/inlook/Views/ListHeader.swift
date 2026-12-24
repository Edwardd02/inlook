import SwiftUI
import MyMailCore

extension AppModel {
    /// The view's own name, without its account.
    var viewName: String {
        switch sidebarSelection ?? .allInboxes {
        case .drafts: return L10n.tr("草稿")
        case .aiActivity: return L10n.tr("AI 操作")
        case .allInboxes: return L10n.tr("全部收件箱")
        case .folder(_, let role): return role == .sent ? L10n.tr("已发送") : L10n.tr("收件箱")
        case .archive: return L10n.tr("存档")
        case .archiveFolder(let id, let folder): return archives.folders[id]?.first { $0.id == folder }?.name ?? L10n.tr("存档")
        }
    }

    /// Whose mail the view shows.
    var viewAccount: String {
        switch sidebarSelection ?? .allInboxes {
        case .folder(let id, _): return account(id)?.email ?? ""
        case .archive(let id), .archiveFolder(let id, _): return account(id)?.displayName ?? ""
        case .drafts, .aiActivity: return ""
        case .allInboxes:
            return accounts.count == 1 ? accounts[0].email : L10n.tr("\(accounts.count) 个账号")
        }
    }

    /// What a search or filter looks through (spec 010 FR-1012).
    var searchScopeText: String {
        var parts: [String]
        if let id = filter.accountID, let chosen = account(id) {
            parts = chosen.isArchive ? [L10n.tr("存档"), chosen.displayName] : [L10n.tr("收件箱"), chosen.email]
            if !chosen.isArchive { parts.append(category == .other ? L10n.tr("其它") : L10n.tr("主要")) }
        } else {
            parts = [viewName, viewAccount].filter { !$0.isEmpty }
            if showsCategoryPicker { parts.append(category == .other ? L10n.tr("其它") : L10n.tr("主要")) }
            if isSearching, scope == .allInboxes, !archiveAccounts.isEmpty { parts.append(L10n.tr("含存档")) }
        }
        return L10n.tr("搜索范围：\(parts.joined(separator: " · "))")
    }
}

/// Account, category, search field, filter and scope above the message list (contracts/ui.md 邮件列表).
struct ListHeader<Field: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder let searchField: Field
    @State private var showingFilter = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(model.viewName).font(.system(size: 15, weight: .semibold))
                Text(model.viewAccount).font(.system(size: 12)).foregroundStyle(ListStyle.secondary)
                    .truncationMode(.middle).help(model.viewAccount)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            if model.showsCategoryPicker {
                Picker(L10n.tr("分类"), selection: $model.category) {
                    Text(label(L10n.tr("主要"), model.unreadCount(for: .primary))).tag(MailCategory.primary)
                    Text(label(L10n.tr("其它"), model.unreadCount(for: .other))).tag(MailCategory.other)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help(L10n.tr("“其它”包含垃圾箱中的邮件，以及你标为垃圾的发件人发来的邮件"))
            }
            HStack(spacing: 6) {
                searchField
                Button { showingFilter.toggle() } label: {
                    Image(systemName: model.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 17))
                        .foregroundStyle(model.filter.isActive ? Color.accentColor : ListStyle.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("筛选：账号、日期、未读、附件"))
                .accessibilityLabel(L10n.tr("筛选"))
                .popover(isPresented: $showingFilter, arrowEdge: .bottom) { FilterPopover() }
            }
            if model.isSearching || model.filter.isActive {
                Text(model.searchScopeText)
                    .font(.system(size: 12)).foregroundStyle(ListStyle.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            if model.filter.isActive { FilterChips() }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ name: String, _ unread: Int) -> String {
        unread > 0 ? "\(name) \(unread)" : name
    }
}

private struct FilterPopover: View {
    @Environment(AppModel.self) private var model
    private enum DateChoice: Hashable { case any, today, week, month, year, custom }

    private var choice: Binding<DateChoice> {
        Binding(get: {
            switch model.filter.dates {
            case nil: .any
            case .today: .today
            case .week: .week
            case .month: .month
            case .year: .year
            case .custom: .custom
            }
        }, set: { new in
            switch new {
            case .any: model.filter.dates = nil
            case .today: model.filter.dates = .today
            case .week: model.filter.dates = .week
            case .month: model.filter.dates = .month
            case .year: model.filter.dates = .year
            case .custom:
                let now = Date.now
                model.filter.dates = .custom(from: Calendar.current.date(byAdding: .month, value: -1, to: now) ?? now, through: now)
            }
        })
    }

    var body: some View {
        @Bindable var model = model
        Form {
            if model.sidebarSelection == .allInboxes || model.sidebarSelection == nil {
                Picker(L10n.tr("账号"), selection: $model.filter.accountID) {
                    Text(L10n.tr("全部账号")).tag(String?.none)
                    ForEach(model.accounts) { Text($0.email).tag(String?.some($0.id)) }
                    if model.category == .primary {
                        ForEach(model.archiveAccounts) { Text(L10n.tr("存档 · \($0.displayName)")).tag(String?.some($0.id)) }
                    }
                }
            }
            Picker(L10n.tr("日期"), selection: choice) {
                Text(L10n.tr("不限")).tag(DateChoice.any)
                Text(L10n.tr("今天")).tag(DateChoice.today)
                Text(L10n.tr("最近 7 天")).tag(DateChoice.week)
                Text(L10n.tr("最近 30 天")).tag(DateChoice.month)
                Text(L10n.tr("今年")).tag(DateChoice.year)
                Text(L10n.tr("自定义…")).tag(DateChoice.custom)
            }
            if case .custom(let from, let through) = model.filter.dates {
                DatePicker(L10n.tr("从"), selection: Binding(get: { from }, set: { model.filter.dates = .custom(from: $0, through: through) }),
                           displayedComponents: .date)
                DatePicker(L10n.tr("到"), selection: Binding(get: { through }, set: { model.filter.dates = .custom(from: from, through: $0) }),
                           displayedComponents: .date)
            }
            Toggle(L10n.tr("只看未读"), isOn: $model.filter.unreadOnly)
            Toggle(L10n.tr("只看有附件"), isOn: $model.filter.attachmentsOnly)
            Button(L10n.tr("清除筛选")) { model.filter = ListFilter() }
                .disabled(!model.filter.isActive)
        }
        .padding(16)
        .frame(width: 320)
    }
}

/// Every active condition stays visible and can be removed on its own (FR-1014).
private struct FilterChips: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        WrapLayout(spacing: 6) {
            if let id = model.filter.accountID {
                chip(model.account(id).map { $0.isArchive ? $0.displayName : $0.email } ?? "") { model.filter.accountID = nil }
            }
            if let dates = model.filter.dates { chip(title(dates)) { model.filter.dates = nil } }
            if model.filter.unreadOnly { chip(L10n.tr("未读")) { model.filter.unreadOnly = false } }
            if model.filter.attachmentsOnly { chip(L10n.tr("有附件")) { model.filter.attachmentsOnly = false } }
            Button(L10n.tr("清除筛选")) { model.filter = ListFilter() }
                .buttonStyle(.link).font(.system(size: 12)).padding(.vertical, 3)
        }
    }

    private func chip(_ text: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 4) {
                Text(text).lineLimit(1).truncationMode(.middle)
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.16), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(L10n.tr("移除条件：\(text)"))
        .accessibilityLabel(L10n.tr("移除条件：\(text)"))
    }

    private func title(_ range: ListFilter.DateRange) -> String {
        switch range {
        case .today: return L10n.tr("今天")
        case .week: return L10n.tr("最近 7 天")
        case .month: return L10n.tr("最近 30 天")
        case .year: return L10n.tr("今年")
        case .custom(let a, let b):
            let style = Date.FormatStyle(date: .numeric, time: .omitted)
            return "\(min(a, b).formatted(style)) – \(max(a, b).formatted(style))"
        }
    }
}

/// Left to right, onto the next line when full, so no condition is scrolled out of sight.
private struct WrapLayout: Layout {
    var spacing: CGFloat

    private func arrange(_ width: CGFloat, _ views: Subviews) -> (size: CGSize, origins: [CGPoint], sizes: [CGSize]) {
        var origins: [CGPoint] = [], sizes: [CGSize] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in views {
            let size = view.sizeThatFits(ProposedViewSize(width: min(width, view.sizeThatFits(.unspecified).width), height: nil))
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            origins.append(CGPoint(x: x, y: y))
            sizes.append(size)
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + line), origins, sizes)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(bounds.width, subviews)
        for (i, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + layout.origins[i].x, y: bounds.minY + layout.origins[i].y),
                       proposal: ProposedViewSize(layout.sizes[i]))
        }
    }
}
