import AppKit
import Foundation
import Observation
import MyMailCore

enum SidebarItem: Hashable {
    case allInboxes, drafts
    /// AI 操作记录 (spec 008 contracts/ui.md).
    case aiActivity
    case folder(String, FolderRole)
    /// A whole archive, or one of its folders (spec 009 contracts/ui.md §4).
    case archive(String)
    case archiveFolder(String, Int64)

    var scope: Scope {
        switch self {
        case .allInboxes, .drafts, .aiActivity: return .allInboxes
        case .folder(let id, let role): return .folder(id, role)
        case .archive(let id): return .archive(id)
        case .archiveFolder(let id, let folder): return .archiveFolder(id, folder)
        }
    }

    /// The archive this item belongs to, if any.
    var archiveID: String? {
        switch self {
        case .archive(let id), .archiveFolder(let id, _): return id
        default: return nil
        }
    }
}

/// 主要 / 其它 (spec 002 FR-104).
enum MailCategory: Hashable { case primary, other }

/// UI state. Talks to the core only through `MailService` (contracts/core-api.md).
@MainActor
@Observable
final class AppModel {
    let service: MailService?
    var startupError: String?

    /// Mail accounts (IMAP); archives are kept apart in `archiveAccounts` (spec 009).
    var accounts: [Account] = []
    var archiveAccounts: [Account] = []
    var sidebarSelection: SidebarItem? = .allInboxes
    var category: MailCategory = .primary
    /// Number of messages waiting for the “全部标为已读” confirmation; nil when no confirmation is shown.
    var markAllReadCount: Int?
    var spamSenders: [SpamSender] = []
    var messages: [MessageSummary] = []
    var hasMore = false
    var pinnedCount = 0
    var pinsCollapsed = UserDefaults.standard.bool(forKey: "pinsCollapsed") {
        didSet {
            UserDefaults.standard.set(pinsCollapsed, forKey: "pinsCollapsed")
            if pinsCollapsed != oldValue { resetList(); reload() }
        }
    }
    let attention = AttentionController()
    let ai = AIAccessController()
    let archives = ArchiveController()
    var openMainWindow: (() -> Void)?
    private var started = false
    private var eventTask: Task<Void, Never>?
    var searchText = ""
    var searchNote: String?
    /// Conditions besides the keywords (spec 010 FR-1013). Not kept across launches.
    var filter = ListFilter() {
        didSet {
            guard filter != oldValue else { return }
            selectedMessageID = nil
            reload()
        }
    }
    /// Which list `messages` is; differs from `listKey` while the current one is still being read.
    private(set) var displayedKey: ListKey?
    private var listFailed = false
    var selectedMessageID: Int64? {
        didSet {
            if selectedMessageID != oldValue { leaveReply() }
        }
    }
    var drafts: [DraftSummary] = []
    var editors: [UUID: ComposeModel] = [:]
    var inlineEditor: ComposeModel?
    var composeNotice: String?
    var preparingReply: Int64?
    var openComposer: ((UUID) -> Void)?
    var draftSelection: UUID?
    /// Discarded in this run and still recoverable, oldest first (spec 010 FR-1009).
    var discardedDrafts: [DiscardedDraft] = []
    /// The batch shown in the AI activity detail column.
    var aiBatchSelection: Int64?
    var draftRequest = 0
    var statuses: [String: SyncStatus] = [:]
    var unread = UnreadCounts() { didSet { attention.updateBadge(unread.total) } }
    var storage = StorageUsage(databaseBytes: 0, cacheBytes: 0)
    var showingAddAccount = false
    var searchFocusRequest = 0
    private var syncReload: Task<Void, Never>?
    private var storageTask: Task<Void, Never>?

    private var reloadTask: Task<Void, Never>?
    private var loadingKey: ListKey?
    private var reloadAgain = false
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
            startupError = L10n.tr("无法打开本地邮件数据库：\(error.localizedDescription)")
        }
        // AI clients may start inlook in the background (spec 008 R804): listen without waiting for a window.
        if let service {
            Task { [ai] in await ai.start(service: service) }
        }
    }

    /// For tests: a given service, no AI socket.
    init(service: MailService) { self.service = service }

    var listKey: ListKey {
        ListKey(scope: scope, query: searchText, filter: filter.resolved(), pinsCollapsed: pinsCollapsed)
    }

    var listPhase: ListPhase {
        ListPhase.of(current: listKey, displayed: displayedKey, count: messages.count + pinnedCount, failed: listFailed)
    }

    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    /// An account in view is getting its first mail (FR-1007).
    var receivingFirstMail: Bool {
        let ids: [String]
        switch sidebarSelection ?? .allInboxes {
        case .folder(let id, _): ids = [id]
        case .allInboxes: ids = accounts.map(\.id)
        default: ids = []
        }
        return ids.contains { id in
            guard let s = statuses[id], s.lastSuccess == nil, case .syncing = s.state else { return false }
            return true
        }
    }

    var scope: Scope {
        let item = sidebarSelection ?? .allInboxes
        guard category == .other else { return item.scope }
        switch item {
        case .allInboxes, .drafts, .aiActivity: return .other(nil)
        case .folder(let id, .inbox): return .other(id)
        case .folder, .archive, .archiveFolder: return item.scope
        }
    }

    /// The 主要/其它 switch applies to inbox views only, never to 已发送 (FR-104).
    var showsCategoryPicker: Bool {
        if case .folder(_, .sent)? = sidebarSelection { return false }
        if sidebarSelection?.archiveID != nil { return false }
        return true
    }

    func unreadCount(for category: MailCategory) -> Int {
        switch sidebarSelection ?? .allInboxes {
        case .drafts, .aiActivity, .archive, .archiveFolder: return 0
        case .allInboxes: return category == .primary ? unread.total : unread.other
        case .folder(let id, _): return (category == .primary ? unread.byAccount[id] : unread.otherByAccount[id]) ?? 0
        }
    }

    var selectedMessage: MessageSummary? { messages.first { $0.id == selectedMessageID } }

    var isSyncing: Bool {
        statuses.values.contains { if case .syncing = $0.state { return true } else { return false } }
    }

    func account(_ id: String) -> Account? { accounts.first { $0.id == id } ?? archiveAccounts.first { $0.id == id } }

    /// Splits what the service lists into mail accounts and archives.
    func apply(_ all: [Account]) {
        accounts = all.filter { !$0.isArchive }
        archiveAccounts = all.filter(\.isArchive)
    }

    // MARK: Lifecycle

    /// Shows cached mail at once, then starts syncing and listens for events.
    func start() async {
        guard let service, !started else { return }
        started = true
        attention.open = { [weak self] account, target in self?.openNotification(account, target: target) }
        apply(await service.accounts())
        if accounts.isEmpty && archiveAccounts.isEmpty { showingAddAccount = true }
        reload()
        updateStorage()
        await loadSpamSenders()
        await loadDrafts()
        await attention.start(service: service)
        await archives.start(service: service)
        await service.startAutoRefresh()
        await service.refresh()
        eventTask = Task { [weak self] in
            for await event in service.events { self?.handle(event) }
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
        case .draftsChanged:
            Task { await loadDrafts() }
        case .aiActivityChanged:
            ai.activityChanged()
        case .archiveImportChanged(let status):
            archives.importChanged(status)
        }
    }

    func reloadAccounts() async {
        guard let service else { return }
        apply(await service.accounts())
        discardedDrafts.removeAll { account($0.accountID) == nil }
        if let id = filter.accountID, account(id) == nil { filter.accountID = nil }
        statuses = statuses.filter { account($0.key) != nil }
        await attention.reconcileAccounts(Set(accounts.map(\.id)))
        if case .folder(let id, _) = sidebarSelection, account(id) == nil { sidebarSelection = .allInboxes }
        if let id = sidebarSelection?.archiveID, account(id) == nil { sidebarSelection = .allInboxes }
        await archives.reload()
        reload()
        updateStorage()
    }

    // MARK: List

    /// Forgets the shown list when the view changes; until the next one is read the list is “loading”, not empty.
    private func resetList() {
        messages = []
        pinnedCount = 0
        hasMore = false
        displayedKey = nil
    }

    private func cancelReload() {
        reloadTask?.cancel()
        loadingKey = nil
        reloadAgain = false
    }

    /// Reloads the current page(s), keeping how far the user has scrolled. Asking again for the list that is already
    /// being read runs one more pass afterwards instead of starting over, so frequent sync events cannot starve it (FR-1006).
    func reload(debounce: Duration = .zero) {
        guard let service else { return }
        let key = listKey
        if loadingKey == key { reloadAgain = true; return }
        cancelReload()
        loadingKey = key
        reloadTask = Task {
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
                if Task.isCancelled { return }
            }
            repeat {
                reloadAgain = false
                let limit = key == displayedKey ? max(Self.pageSize, messages.count) : Self.pageSize
                let page = await service.messages(in: key.scope, matching: key.query, page: PageRequest(offset: 0, limit: limit),
                                                  excludingPinned: key.pinsCollapsed, filter: key.filter, keeping: selectedMessageID)
                if Task.isCancelled { return }
                show(page, for: key)
                let counts = await service.unreadCounts()
                if Task.isCancelled { return }
                unread = counts
            } while reloadAgain
            loadingKey = nil
        }
    }

    private func show(_ page: MessagePage, for key: ListKey) {
        listFailed = page.failed
        // A failed refresh keeps what is already on screen.
        if page.failed, key == displayedKey, !messages.isEmpty { return }
        if sidebarSelection != .drafts, let id = selectedMessageID, !page.items.contains(where: { $0.id == id }) {
            selectedMessageID = nil
        }
        messages = page.items
        hasMore = page.hasMore
        pinnedCount = page.pinnedCount
        searchNote = page.searchNote
        displayedKey = key
    }

    func loadMore() {
        let key = listKey
        guard key == displayedKey, hasMore, !loadingMore, let service else { return }
        loadingMore = true
        let offset = messages.count
        Task {
            let page = await service.messages(in: key.scope, matching: key.query, page: PageRequest(offset: offset, limit: Self.pageSize),
                                              excludingPinned: key.pinsCollapsed, filter: key.filter, keeping: selectedMessageID)
            if key == displayedKey && key == listKey && offset == messages.count && !page.failed {
                let existing = Set(messages.map(\.id))
                messages += page.items.filter { !existing.contains($0.id) }
                hasMore = page.hasMore
            }
            loadingMore = false
        }
    }

    func sidebarChanged() {
        draftSelection = nil
        aiBatchSelection = nil
        if sidebarSelection == .drafts { Task { await loadDrafts() } }
        if sidebarSelection == .aiActivity { ai.markViewed() }
        selectedMessageID = nil
        // One account's folder needs no account condition; the others stay (FR-1013).
        switch sidebarSelection {
        case .folder, .archive, .archiveFolder: filter.accountID = nil
        default: break
        }
        resetList()
        reload()
    }

    func categoryChanged() {
        selectedMessageID = nil
        // Archives have no 其它.
        if category == .other, let id = filter.accountID, account(id)?.isArchive == true { filter.accountID = nil }
        resetList()
        reload()
    }

    func togglePin(_ id: Int64) {
        guard let service, let message = messages.first(where: { $0.id == id }) else { return }
        Task {
            do { try await service.setPinned(id, message.pinnedAt == nil); reload() }
            catch { composeNotice = L10n.tr("置顶未保存，请检查本机存储后重试。") }
        }
    }

    func openNotification(_ accountID: String, target: MailNotificationTarget?) {
        guard let service else { return }
        Task {
            guard await flushDrafts() else { return }
            NSApp.activate()
            openMainWindow?()
            await reloadAccounts()
            guard account(accountID) != nil else {
                sidebarSelection = .allInboxes; composeNotice = L10n.tr("通知对应的账号已移除。"); reload(); return
            }
            sidebarSelection = .folder(accountID, .inbox)
            category = .primary; searchText = ""; filter = ListFilter(); selectedMessageID = nil
            cancelReload()
            var page = await service.messages(in: scope, matching: "", page: PageRequest(), excludingPinned: pinsCollapsed)
            if let target, let selected = try? await service.notificationMessage(target) {
                if selected.pinnedAt != nil { pinsCollapsed = false }
                // Read pages until the target is reachable; target identity is checked by UIDVALIDITY/UID.
                page = await service.messages(in: scope, matching: "", page: PageRequest(), excludingPinned: pinsCollapsed)
                var found = page.items
                while !found.contains(where: { $0.id == selected.id }), page.hasMore {
                    page = await service.messages(in: scope, matching: "", page: PageRequest(offset: found.count), excludingPinned: pinsCollapsed)
                    found += page.items
                }
                cancelReload()
                messages = found; pinnedCount = page.pinnedCount; hasMore = page.hasMore
                if found.contains(where: { $0.id == selected.id }) { selectedMessageID = selected.id }
                else { composeNotice = L10n.tr("通知对应的邮件已不在主要收件箱中。") }
            } else {
                messages = page.items; pinnedCount = page.pinnedCount; hasMore = page.hasMore
                if target != nil { composeNotice = L10n.tr("通知对应的邮件已不存在，已打开收件箱。") }
            }
            listFailed = page.failed
            displayedKey = listKey
        }
    }

    // MARK: Mark all read (spec 002 US1)

    /// Counts the unread messages in the current view and asks for confirmation (FR-102).
    func requestMarkAllRead() {
        guard let service else { return }
        let key = listKey
        Task {
            let n = await service.unreadIDs(in: key.scope, matching: key.query, filter: key.filter).count
            if n > 0 { markAllReadCount = n }
        }
    }

    func confirmMarkAllRead() {
        markAllReadCount = nil
        guard let service else { return }
        let key = listKey
        for i in messages.indices { messages[i].seen = true }
        Task {
            await service.markAllRead(in: key.scope, matching: key.query, filter: key.filter)
            reload()
        }
    }

    /// Whether the current view has anything unread (disables the command otherwise).
    var canMarkAllRead: Bool {
        if sidebarSelection == .drafts { return false }
        if filter.isActive { return hasMore || messages.contains { !$0.seen } }
        if case .folder(_, .sent)? = sidebarSelection { return messages.contains { !$0.seen } }
        if sidebarSelection?.archiveID != nil { return messages.contains { !$0.seen } }
        return unreadCount(for: category) > 0 || messages.contains { !$0.seen }
    }

    // MARK: Spam (spec 002 US2)

    /// 标为垃圾邮件 in 主要, 不是垃圾邮件 in 其它.
    func toggleSpam(_ id: Int64) {
        guard let service, let message = messages.first(where: { $0.id == id }) else { return }
        let inOther = category == .other || message.folderRole == .junk
        if selectedMessageID == id { selectedMessageID = nil }
        messages.removeAll { $0.id == id || (!inOther && $0.fromAddress.lowercased() == message.fromAddress.lowercased()) }
        Task {
            if inOther { try? await service.markNotSpam(id) } else { try? await service.markSpam(id) }
            await loadSpamSenders()
            reload()
        }
    }

    func loadSpamSenders() async {
        guard let service else { return }
        spamSenders = await service.spamSenders()
    }

    func removeSpamSender(_ address: String) {
        guard let service else { return }
        Task {
            await service.removeSpamSender(address)
            await loadSpamSenders()
            reload()
        }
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
            guard await flushDrafts() else { return }
            await service?.removeAccount(account.id)
            await reloadAccounts()
            if self.account(account.id) == nil {
                for editor in Array(editors.values) where editor.draft.accountID == account.id {
                    editor.finish()
                }
                await loadDrafts()
            }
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
        await added(account)
    }

    func added(_ account: Account) async {
        guard let service else { return }
        apply(await service.accounts())
        sidebarSelection = .allInboxes
        statuses[account.id] = await service.status(account.id)
        reload()
    }

    // MARK: Google sign-in (spec 003)

    let microsoftSignIn = MicrosoftSignIn()
    var waitingForMicrosoftAccountID: String?
    let googleSignIn = SystemGoogleSignIn()
    private(set) var waitingForGoogleAccountID: String?

    /// Whether this build has a Google sign-in client (FR-222).
    var googleSignInAvailable: Bool { service?.googleSignInAvailable ?? false }

    /// Opens Google's page with the address filled in and exchanges the result. nil = the user closed it (FR-206).
    func authorizeWithGoogle(hint: String, accountID: String? = nil) async throws -> GoogleAuthorization? {
        guard !googleSignIn.isActive else { return nil }
        guard let service, let config = service.googleConfig else { throw MailError.reauthRequired(.clientChanged, detail: L10n.tr("此版本的 inlook 没有配置 Google 登录")) }
        let request = GoogleAuthRequest(config: config, loginHint: hint)
        let result: URL?
        do {
            waitingForGoogleAccountID = accountID
            defer { waitingForGoogleAccountID = nil }
            result = try await googleSignIn.authorize(request)
        }
        guard let callback = result,
              let code = try request.authorizationCode(from: callback) else { return nil }
        NSApp.activate()
        return try await service.completeGoogleSignIn(code: code, request: request)
    }

    func addGoogleAccount(_ authorization: GoogleAuthorization) async throws {
        guard let service else { return }
        let account = try await service.addGoogleAccount(authorization)
        await added(account)
    }

    /// Accounts currently going through “重新登录” / “改用 Google 登录”.
    var signingIn: Set<String> = []

    /// Sign in again (FR-213), or move an app-password Gmail account to Google sign-in (FR-219).
    func signInAgain(_ account: Account) {
        if account.host.lowercased() == "outlook.office365.com" { signInMicrosoftAgain(account); return }
        guard !signingIn.contains(account.id), let service else { return }
        signingIn.insert(account.id)
        Task {
            defer { signingIn.remove(account.id) }
            do {
                guard let authorization = try await authorizeWithGoogle(hint: account.email, accountID: account.id) else { return }
                try await service.reauthorize(account.id, with: authorization)
                await reloadAccounts()
            } catch let e as MailError {
                Self.present(e)
            } catch {
                Self.present(.googleSignInFailed(error.localizedDescription))
            }
        }
    }

    /// A one-off explanation for failures outside the add-account form.
    static func present(_ error: MailError) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = error.userMessage
        alert.informativeText = [error.advice, error.serverDetail.map { L10n.tr("详细信息：\($0)") }].compactMap { $0 }.joined(separator: "\n\n")
        alert.runModal()
    }
}
