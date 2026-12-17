import Foundation
import Observation
import MyMailCore

enum SidebarItem: Hashable {
    case allInboxes
    case folder(String, FolderRole)

    var scope: Scope {
        switch self {
        case .allInboxes: return .allInboxes
        case .folder(let id, let role): return .folder(id, role)
        }
    }
}

/// UI state. Talks to the core only through `MailService` (contracts/core-api.md).
@MainActor
@Observable
final class AppModel {
    let service: MailService?
    var startupError: String?

    var accounts: [Account] = []
    var sidebarSelection: SidebarItem? = .allInboxes
    var messages: [MessageSummary] = []
    var hasMore = false
    var searchText = ""
    var searchNote: String?
    private(set) var displayedQuery = ""
    var selectedMessageID: Int64?
    var statuses: [String: SyncStatus] = [:]
    var unread = UnreadCounts()
    var storage = StorageUsage(databaseBytes: 0, cacheBytes: 0)
    var showingAddAccount = false
    var searchFocusRequest = 0
    private var syncReload: Task<Void, Never>?
    private var storageTask: Task<Void, Never>?

    private var reloadTask: Task<Void, Never>?
    private var loadingMore = false
    static let pageSize = 200

    init() {
        let fm = FileManager.default
        var support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MyMail", isDirectory: true)
        var caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MyMail", isDirectory: true)
        // For development and demos: run against another data folder (see README).
        if let dir = ProcessInfo.processInfo.environment["MYMAIL_DATA_DIR"], !dir.isEmpty {
            support = URL(fileURLWithPath: dir, isDirectory: true)
            caches = support.appendingPathComponent("Cache", isDirectory: true)
        }
        do {
            service = try MailService(directory: support, cacheDirectory: caches)
        } catch {
            service = nil
            startupError = "无法打开本地邮件数据库：\(error.localizedDescription)"
        }
    }

    var scope: Scope { (sidebarSelection ?? .allInboxes).scope }

    var isSyncing: Bool {
        statuses.values.contains { if case .syncing = $0.state { return true } else { return false } }
    }

    func account(_ id: String) -> Account? { accounts.first { $0.id == id } }

    // MARK: Lifecycle

    /// Shows cached mail at once, then starts syncing and listens for events.
    func start() async {
        guard let service else { return }
        accounts = await service.accounts()
        if accounts.isEmpty { showingAddAccount = true }
        reload()
        updateStorage()
        await service.startAutoRefresh()
        await service.refresh()
        for await event in service.events {
            handle(event)
        }
    }

    private func handle(_ event: MailEvent) {
        switch event {
        case .status(let id, let s):
            statuses[id] = s
            if case .syncing = s.state {} else { updateStorage() }
        case .backfillProgress(let id, let role, let synced, let total):
            var s = statuses[id] ?? SyncStatus()
            s.backfill[role] = BackfillProgress(synced: synced, total: total)
            statuses[id] = s
        case .messagesChanged:
            // Throttle instead of restarting a debounce on every body batch.
            if syncReload == nil {
                syncReload = Task {
                    try? await Task.sleep(for: .milliseconds(200))
                    syncReload = nil
                    reload()
                }
            }
            updateStorage()
        case .accountsChanged:
            Task { await reloadAccounts() }
        }
    }

    func reloadAccounts() async {
        guard let service else { return }
        accounts = await service.accounts()
        statuses = statuses.filter { account($0.key) != nil }
        if case .folder(let id, _) = sidebarSelection, account(id) == nil { sidebarSelection = .allInboxes }
        reload()
        updateStorage()
    }

    // MARK: List

    /// Reloads the current page(s), keeping how far the user has scrolled.
    func reload(debounce: Duration = .zero) {
        reloadTask?.cancel()
        let scope = self.scope
        let query = searchText
        let limit = query == displayedQuery ? max(Self.pageSize, messages.count) : Self.pageSize
        reloadTask = Task {
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
                if Task.isCancelled { return }
            }
            guard let service else { return }
            let page = await service.messages(in: scope, matching: query, page: PageRequest(offset: 0, limit: limit))
            let counts = await service.unreadCounts()
            if Task.isCancelled { return }
            if let id = selectedMessageID, !page.items.contains(where: { $0.id == id }) {
                selectedMessageID = nil
            }
            displayedQuery = query
            messages = page.items
            hasMore = page.hasMore
            searchNote = page.searchNote
            unread = counts
        }
    }

    func loadMore() {
        guard searchText == displayedQuery, hasMore, !loadingMore, let service else { return }
        loadingMore = true
        let scope = self.scope, query = searchText, offset = messages.count
        Task {
            let page = await service.messages(in: scope, matching: query, page: PageRequest(offset: offset, limit: Self.pageSize))
            if scope == self.scope && query == searchText && offset == messages.count {
                let existing = Set(messages.map(\.id))
                messages += page.items.filter { !existing.contains($0.id) }
                hasMore = page.hasMore
            }
            loadingMore = false
        }
    }

    func sidebarChanged() {
        messages = []
        selectedMessageID = nil
        reload()
    }

    // MARK: Actions

    func refresh(_ id: String? = nil) {
        guard let service else { return }
        Task { await service.refresh(id) }
    }

    func updateStorage() {
        guard let service, storageTask == nil else { return }
        storageTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            storage = await service.storageUsage()
            storageTask = nil
        }
    }

    func clearCache() {
        Task {
            await service?.clearCache()
            updateStorage()
        }
    }

    func remove(_ account: Account) {
        Task {
            await service?.removeAccount(account.id)
            await reloadAccounts()
        }
    }

    /// Opening a message marks it read (FR-024).
    func opened(_ id: Int64) {
        guard let i = messages.firstIndex(where: { $0.id == id }), !messages[i].seen else { return }
        setSeen(id, true)
    }

    func setSeen(_ id: Int64, _ seen: Bool) {
        if let i = messages.firstIndex(where: { $0.id == id }) {
            if messages[i].seen != seen && messages[i].folderRole == .inbox {
                unread.total += seen ? -1 : 1
                unread.byAccount[messages[i].accountID, default: 0] += seen ? -1 : 1
            }
            messages[i].seen = seen
        }
        guard let service else { return }
        Task { await service.setSeen(id, seen) }
    }

    func addAccount(_ draft: AccountDraft, password: String) async throws {
        guard let service else { return }
        let account = try await service.addAccount(draft, password: password)
        accounts = await service.accounts()
        sidebarSelection = .allInboxes
        statuses[account.id] = await service.status(account.id)
        reload()
    }
}
