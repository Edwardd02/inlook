import Foundation

// MARK: - Value types (contracts/core-api.md)

public enum FolderRole: String, Sendable, Codable, Hashable, CaseIterable {
    case inbox, sent, junk
    /// A folder of an imported archive (spec 009); never synced, never part of 主要/其它.
    case archive

    /// The roles of a mail server's folders that inlook syncs.
    public static let synced: [FolderRole] = [.inbox, .sent, .junk]
}

public enum Scope: Hashable, Sendable {
    /// “主要” across all accounts.
    case allInboxes
    /// One folder; `.inbox` means that account's “主要”.
    case folder(String, FolderRole)
    /// “其它”: junk folders plus inbox mail from spam senders; nil = all accounts (data-model.md 视图分类).
    case other(String?)
    /// Every folder of one archive (spec 009 data-model.md 范围).
    case archive(String)
    /// One archive folder, without its subfolders.
    case archiveFolder(String, Int64)
}

/// A sender the user marked as spam (data-model.md SpamSender).
public struct SpamSender: Identifiable, Hashable, Sendable {
    public var address: String
    public var addedAt: Date
    public var id: String { address }
    public init(address: String, addedAt: Date) {
        self.address = address
        self.addedAt = addedAt
    }
}

public struct PageRequest: Sendable, Equatable {
    public var offset: Int
    public var limit: Int
    public init(offset: Int = 0, limit: Int = 200) {
        self.offset = offset
        self.limit = limit
    }
}

public struct MessageSummary: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var accountID: String
    public var folderRole: FolderRole
    public var date: Date
    public var fromName: String
    public var fromAddress: String
    public var toDisplay: String
    public var subject: String
    public var snippet: String
    public var seen: Bool
    public var hasAttachments: Bool
    public var pinnedAt: Date? = nil

    public var senderDisplay: String { fromName.isEmpty ? fromAddress : fromName }
}

public struct MessagePage: Sendable {
    public var items: [MessageSummary]
    public var hasMore: Bool
    public var searchNote: String?
    public var pinnedCount: Int = 0
    /// The local database could not be read; `items` being empty then says nothing (spec 010 FR-1005).
    public var failed = false
}

public struct AttachmentInfo: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var filename: String
    public var mimeType: String
    /// Decoded size estimate in bytes (base64 parts are about 3/4 of their encoded size).
    public var approximateSize: Int
}

public struct MessageDetail: Sendable {
    public var summary: MessageSummary
    public var to: String
    public var cc: String
    /// HTML with `cid:` images resolved; CSP is injected by the reader.
    public var html: String?
    public var text: String?
    public var attachments: [AttachmentInfo]
    public var hasRemoteContent: Bool
    public var isPartial: Bool
    /// Archive mail only (spec 009): the archive's name, and whether the date shown is a guess.
    public var archiveName: String? = nil
    public var dateUncertain = false
}

public struct UnreadCounts: Sendable, Equatable {
    /// “主要” (inbox mail not from spam senders).
    public var total: Int
    public var byAccount: [String: Int]
    /// “其它”.
    public var other: Int
    public var otherByAccount: [String: Int]
    public init(total: Int = 0, byAccount: [String: Int] = [:], other: Int = 0, otherByAccount: [String: Int] = [:]) {
        self.total = total
        self.byAccount = byAccount
        self.other = other
        self.otherByAccount = otherByAccount
    }
}

public struct StorageUsage: Sendable, Equatable {
    public var databaseBytes: Int64
    public var cacheBytes: Int64
    /// Each archive's originals plus its share of the database (spec 009 data-model.md 存储用量).
    public var archives: [ArchiveUsage] = []
    /// Database and cache plus the archives' original files (their database share is already in `databaseBytes`).
    public var total: Int64 { databaseBytes + cacheBytes + archives.reduce(0) { $0 + $1.originalBytes } }
    public init(databaseBytes: Int64, cacheBytes: Int64, archives: [ArchiveUsage] = []) {
        self.databaseBytes = databaseBytes
        self.cacheBytes = cacheBytes
        self.archives = archives
    }
}

public struct ArchiveUsage: Sendable, Equatable, Identifiable {
    public var accountID: String
    public var name: String
    public var messageCount: Int
    public var originalBytes: Int64
    public var databaseBytes: Int64
    public var bytes: Int64 { originalBytes + databaseBytes }
    public var id: String { accountID }
}

public struct BackfillProgress: Sendable, Equatable {
    public var synced: Int
    public var total: Int
    public var isComplete: Bool { total > 0 && synced >= total }
    public init(synced: Int, total: Int) {
        self.synced = synced
        self.total = total
    }
}

/// data-model.md SyncStatus (in memory only).
public struct SyncStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case idle
        case syncing(String)
        case paused(MailError)
        case failed(MailError)
    }

    public var state: State = .idle
    public var lastSuccess: Date?
    public var backfill: [FolderRole: BackfillProgress] = [:]
    public var reception = L10n.tr("定时检查")

    public init(state: State = .idle, lastSuccess: Date? = nil) {
        self.state = state
        self.lastSuccess = lastSuccess
    }
}

public enum MailEvent: Sendable {
    case status(String, SyncStatus)
    case messagesChanged(String)
    case backfillProgress(String, FolderRole, synced: Int, total: Int)
    case accountsChanged
    /// The AI activity log changed (spec 008): a batch was added, finished or undone.
    case aiActivityChanged
    /// Drafts were added or changed outside the editor (an AI draft, spec 008).
    case draftsChanged
    /// An archive import job advanced, finished or stopped (spec 009).
    case archiveImportChanged(ArchiveImportStatus)
}

/// Everything the service needs from the outside world; tests substitute fakes.
public struct MailEnvironment: Sendable {
    var submitter: (any MailSubmitting)?
    public var transportFactory: TransportFactory
    public var credentials: any CredentialStore
    /// Free space on the volume holding the given directory.
    public var availableDiskBytes: @Sendable (URL) -> Int64
    public var pollInterval: Duration
    public var fullReconcileInterval: TimeInterval
    public var commandTimeout: Duration
    public var interactiveIdleTimeout: Duration
    public var now: @Sendable () -> Date
    /// Google sign-in (spec 003): token endpoint access, Keychain grants, and the configured client (nil = hidden).
    public var http: any HTTPClient
    public var googleGrants: any GoogleGrantStore
    public var microsoftConfig: MicrosoftOAuthConfig? = nil
    public var googleConfig: GoogleOAuthConfig?

    public init(transportFactory: @escaping TransportFactory,
                credentials: any CredentialStore,
                availableDiskBytes: @escaping @Sendable (URL) -> Int64 = MailEnvironment.systemAvailableBytes,
                pollInterval: Duration = .seconds(180),
                fullReconcileInterval: TimeInterval = 3600,
                commandTimeout: Duration = .seconds(60),
                interactiveIdleTimeout: Duration = .seconds(120),
                now: @escaping @Sendable () -> Date = { Date() },
                http: any HTTPClient = URLSessionHTTPClient(),
                googleGrants: any GoogleGrantStore = InMemoryGoogleGrantStore(),
                googleConfig: GoogleOAuthConfig? = nil) {
        self.transportFactory = transportFactory
        self.credentials = credentials
        self.availableDiskBytes = availableDiskBytes
        self.pollInterval = pollInterval
        self.fullReconcileInterval = fullReconcileInterval
        self.commandTimeout = commandTimeout
        self.interactiveIdleTimeout = interactiveIdleTimeout
        self.now = now
        self.http = http
        self.googleGrants = googleGrants
        self.googleConfig = googleConfig
    }

    public static func live() -> MailEnvironment {
        var env = MailEnvironment(transportFactory: NetworkTransport.factory, credentials: KeychainCredentialStore(),
                        googleGrants: KeychainGoogleGrantStore(), googleConfig: GoogleOAuthConfig.load())
        env.microsoftConfig = MicrosoftOAuthConfig.load()
        env.submitter = CurlSMTP()
        return env
    }

    /// The token-endpoint client for the configured Google sign-in, if any.
    var googleClient: GoogleOAuthClient? {
        googleConfig.map { GoogleOAuthClient(config: $0, http: http, now: now) }
    }

    public static let systemAvailableBytes: @Sendable (URL) -> Int64 = { url in
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let bytes = values?.volumeAvailableCapacityForImportantUsage, bytes > 0 { return bytes }
        // The quota API can return zero when the process cannot access the volume service.
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: url.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    }
}

// MARK: - Service

/// The single entry point the UI uses (contracts/core-api.md). Never blocks the main thread:
/// everything here runs on this actor or on `MailStore` / `SyncEngine`.
public actor MailService {
    nonisolated let store: MailStore
    nonisolated let env: MailEnvironment
    nonisolated let engine: SyncEngine
    /// Imported archives (spec 009): their originals and the background importer.
    nonisolated let archiveBlobs: ArchiveBlobStore
    nonisolated let archiveImporter: ArchiveImporter
    public nonisolated let directory: URL
    public nonisolated let cacheDirectory: URL
    public nonisolated let events: AsyncStream<MailEvent>
    nonisolated let continuation: AsyncStream<MailEvent>.Continuation
    var configuringSMTP = Set<String>()
    var submitting = Set<UUID>()
    var retiredDrafts = Set<UUID>()
    /// Discarded drafts the user can still bring back (spec 010 data-model.md DiscardedDraft).
    var discarded: [UUID: HeldDraft] = [:]
    var removingAccounts = Set<String>()
    var pollTask: Task<Void, Never>?
    private var writeBack: Task<Void, Never>?
    /// The last background revocation, so tests can wait for it.
    private(set) var revocation: Task<Void, Never>?

    public init(directory: URL, cacheDirectory: URL? = nil, environment: MailEnvironment = .live()) throws {
        self.directory = directory
        self.cacheDirectory = cacheDirectory ?? directory.appendingPathComponent("Cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
        let store = try MailStore(directory: directory)
        self.store = store
        Task { await store.buildAddressIndex() }
        // Undo lasts for one run; whatever the last run still held is gone for good (spec 010 FR-1010).
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("Discarded", isDirectory: true))
        env = environment
        let (stream, continuation) = AsyncStream.makeStream(of: MailEvent.self, bufferingPolicy: .bufferingNewest(1000))
        events = stream
        self.continuation = continuation
        engine = SyncEngine(store: store, env: environment, directory: directory) { continuation.yield($0) }
        let blobs = ArchiveBlobStore(root: directory.appendingPathComponent("archives", isDirectory: true))
        archiveBlobs = blobs
        let now = environment.now
        let available = environment.availableDiskBytes
        archiveImporter = ArchiveImporter(store: store, blobs: blobs, now: now,
                                          availableBytes: { available(directory) },
                                          emit: { continuation.yield($0) })
    }

    deinit {
        pollTask?.cancel()
        continuation.finish()
    }

    nonisolated func emit(_ e: MailEvent) { continuation.yield(e) }

    // MARK: Accounts

    public func accounts() async -> [Account] {
        (try? await store.accounts()) ?? []
    }

    public nonisolated func providers() -> [Provider] { Provider.all }

    public nonisolated func provider(forEmail email: String) -> Provider? { Provider.guess(forEmail: email) }

    func account(_ id: String) async -> Account? {
        await accounts().first { $0.id == id }
    }

    /// Verifies the login (connect, ID, LOGIN, find folders, SELECT INBOX) and only then saves the account
    /// and its password (FR-004, FR-005). Nothing is stored when verification fails.
    @discardableResult
    public func addAccount(_ draft: AccountDraft, password: String, startSync: Bool = true) async throws -> Account {
        let account = try draft.validated(now: env.now())
        try await ensureNew(account)
        let probe = AccountSession(account: account, password: password, env: env)
        return try await register(account, probe: probe, startSync: startSync,
                                  save: { try self.env.credentials.setPassword(password, for: account.id) },
                                  discard: { self.env.credentials.deletePassword(for: account.id) })
    }

    // MARK: Google sign-in (spec 003)

    /// Whether this build can offer “用 Google 登录” (FR-222).
    public nonisolated var googleSignInAvailable: Bool { env.googleConfig != nil }

    /// The configured client, for the app's sign-in window.
    public nonisolated var googleConfig: GoogleOAuthConfig? { env.googleConfig }

    /// Exchanges the code from the sign-in window for a GoogleAuthorization (FR-204, FR-207).
    public func completeGoogleSignIn(code: String, request: GoogleAuthRequest) async throws -> GoogleAuthorization {
        guard let client = env.googleClient else { throw Self.googleNotConfigured }
        return try await client.exchange(code: code, request: request)
    }

    /// Adds the account the user signed in to on Google's page (FR-204, FR-208).
    public func addGoogleAccount(_ authorization: GoogleAuthorization, startSync: Bool = true) async throws -> Account {
        guard let client = env.googleClient else { throw Self.googleNotConfigured }
        guard GoogleOAuthClient.grants(authorization.scope, GoogleOAuthConfig.mailScope) else { throw MailError.googleScopeMissing }
        var account = try AccountDraft(email: authorization.email, providerID: "gmail", host: "imap.gmail.com",
                                       username: authorization.email).validated(now: env.now())
        account.auth = .google
        try await ensureNew(account)
        let tokens = GoogleTokenProvider(accountID: account.id, client: client, grants: env.googleGrants,
                                         now: env.now, initial: authorization.accessToken)
        let probe = AccountSession(account: account, credential: .google(tokens), env: env)
        let grant = authorization.grant(at: env.now())
        return try await register(account, probe: probe, startSync: startSync,
                                  save: { try self.env.googleGrants.setGrant(grant, for: account.id) },
                                  discard: { self.env.googleGrants.deleteGrant(for: account.id) })
    }

    /// Signs an account in again (FR-213), or moves a password account to Google sign-in (FR-219).
    /// Local mail, read state and spam senders stay; nothing is downloaded again.
    public func reauthorize(_ accountID: String, with authorization: GoogleAuthorization) async throws {
        guard env.googleConfig != nil else { throw Self.googleNotConfigured }
        guard let account = await account(accountID) else { throw MailError.invalidAccount(L10n.tr("找不到这个账号")) }
        guard Self.sameGoogleAccount(authorization.email, account.email) else {
            throw MailError.invalidAccount(L10n.tr("你登录的是 \(authorization.email)，不是 \(account.email)"))
        }
        guard GoogleOAuthClient.grants(authorization.scope, GoogleOAuthConfig.mailScope) else { throw MailError.googleScopeMissing }
        try env.googleGrants.setGrant(authorization.grant(at: env.now()), for: accountID)
        if account.auth == .password {
            do {
                try await store.setAuth(.google, for: accountID)
            } catch {
                env.googleGrants.deleteGrant(for: accountID)
                throw MailError.from(error, host: account.host)
            }
            env.credentials.deletePassword(for: accountID)
            emit(.accountsChanged)
        }
        await engine.resetSession(accountID)
        refresh(accountID)
    }

    static let googleNotConfigured = MailError.reauthRequired(.clientChanged, detail: L10n.tr("此版本的 inlook 没有配置 Google 登录"))

    /// gmail.com and googlemail.com are the same mailbox.
    static func sameGoogleAccount(_ a: String, _ b: String) -> Bool {
        canonicalEmail(a) == canonicalEmail(b)
    }

    static func canonicalEmail(_ email: String) -> String {
        let e = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return e.hasSuffix("@googlemail.com") ? String(e.dropLast("googlemail.com".count)) + "gmail.com" : e
    }

    // MARK: Adding (shared)

    func ensureNew(_ account: Account) async throws {
        let existing = try await store.accounts()
        let email = Self.canonicalEmail(account.email)
        if existing.contains(where: { Self.canonicalEmail($0.email) == email && $0.host.lowercased() == account.host.lowercased() }) {
            throw MailError.invalidAccount(L10n.tr("这个邮箱已经添加过了"))
        }
    }

    /// Probe (connect, find folders, open the inbox), then store the account, its credential and folders.
    /// Nothing is left behind when any step fails.
    func register(_ account: Account, probe: AccountSession, startSync: Bool,
                          save: () throws -> Void, discard: () -> Void) async throws -> Account {
        let folders: DiscoveredFolders
        do {
            let conn = try await probe.syncConnection()
            folders = try await FolderDiscovery.discover(using: conn)
            _ = try await probe.select(conn, folders.inbox.path)
            await probe.closeAll()
        } catch {
            await probe.closeAll()
            throw MailError.from(error, host: account.host)
        }
        try await store.insertAccount(account)
        do {
            try save()
            try await store.upsertFolder(accountID: account.id, role: .inbox, path: folders.inbox.path, displayName: "收件箱")
            if let sent = folders.sent {
                try await store.upsertFolder(accountID: account.id, role: .sent, path: sent.path, displayName: sent.displayName)
            }
            if let junk = folders.junk {
                try await store.upsertFolder(accountID: account.id, role: .junk, path: junk.path, displayName: junk.displayName)
            }
        } catch {
            try? await store.deleteAccount(account.id)
            discard()
            throw MailError.from(error, host: account.host)
        }
        emit(.accountsChanged)
        if startSync { refresh(account.id) }
        return account
    }

    // MARK: Sync

    /// Starts a sync for one account (or all when nil). Returns immediately; progress arrives as events.
    public func refresh(_ accountID: String? = nil) {
        Task {
            if let accountID {
                await self.syncNow(accountID)
            } else {
                await withTaskGroup(of: Void.self) { group in
                    for a in await self.accounts() {
                        group.addTask { await self.syncNow(a.id) }
                    }
                }
            }
        }
    }

    /// The timer's refresh: accounts waiting for the user (sign in again, blocked by the admin…) are left alone,
    /// so Google is not asked again and again; ⌘R still retries them.
    func refreshAutomatically() async {
        await withTaskGroup(of: Void.self) { group in
            for a in await accounts() where await !engine.needsUserAction(a.id) {
                group.addTask { await self.syncNow(a.id) }
            }
        }
    }

    /// Runs one sync for the account and waits for it.
    func syncNow(_ accountID: String) async {
        guard let account = await account(accountID) else { return }
        await engine.sync(account)
    }

    public func status(_ accountID: String) async -> SyncStatus {
        await engine.status(accountID)
    }

    // MARK: List

    public func messages(in scope: Scope, matching query: String, page: PageRequest, excludingPinned: Bool = false,
                         filter: MailFilter = MailFilter(), keeping: Int64? = nil) async -> MessagePage {
        guard var result = try? await store.page(scope: scope, query: query, offset: page.offset, limit: page.limit,
                                                 excludingPinned: excludingPinned, filter: filter, keeping: keeping) else {
            return MessagePage(items: [], hasMore: false, searchNote: nil, failed: true)
        }
        if !SearchIndex.terms(query).isEmpty || !filter.isEmpty, await historyIncomplete(in: scope) {
            result.searchNote = [result.searchNote, SearchIndex.incompleteNote].compactMap { $0 }.joined(separator: "；")
        }
        return result
    }

    /// True while any folder in the scope is still backfilling older mail (data-model.md Folder.phase).
    private func historyIncomplete(in scope: Scope) async -> Bool {
        let folders = (try? await store.allFolders()) ?? []
        return folders.contains { f in
            let inScope: Bool
            switch scope {
            case .allInboxes: inScope = f.role == .inbox
            case .folder(let id, let role): inScope = f.accountID == id && f.role == role
            case .other(let id): inScope = f.role == .inbox && (id == nil || f.accountID == id)
            case .archive, .archiveFolder: inScope = false
            }
            return inScope && f.phase != .complete
        }
    }

    public func unreadCounts() async -> UnreadCounts {
        (try? await store.unreadCounts()) ?? UnreadCounts()
    }

    // MARK: Mark all read (User Story 1, 002)

    public func unreadIDs(in scope: Scope, matching query: String, filter: MailFilter = MailFilter()) async -> [Int64] {
        (try? await store.unreadIDs(scope: scope, query: query, filter: filter)) ?? []
    }

    /// Marks every unread message in the view read: locally at once, on the server in the background in
    /// batches; anything not written back is retried by the next sync (FR-101～FR-103). Returns the count.
    @discardableResult
    public func markAllRead(in scope: Scope, matching query: String, filter: MailFilter = MailFilter()) async -> Int {
        let ids = await unreadIDs(in: scope, matching: query, filter: filter)
        guard !ids.isEmpty else { return 0 }
        do { try await store.queueSeen(messageIDs: ids, seen: true) } catch { return 0 }
        for a in await accounts() { emit(.messagesChanged(a.id)) }
        let previous = writeBack
        writeBack = Task { [weak self] in
            await previous?.value
            await self?.writeBackPendingSeen()
        }
        return ids.count
    }

    /// Waits for background write-backs started by `markAllRead` (tests, app shutdown).
    func flushPendingWrites() async {
        await writeBack?.value
    }

    private func writeBackPendingSeen() async {
        for f in (try? await store.allFolders()) ?? [] {
            guard let pending = try? await store.pendingSeenUIDs(folderID: f.id), !pending.isEmpty,
                  let session = try? await session(for: f.accountID) else { continue }
            try? await session.sendPendingSeen(folder: f, store: store)
        }
    }

    // MARK: Spam (User Story 2, 002)

    /// Moves the message to the server's junk folder and adds its sender to the spam list (FR-108).
    /// When the server cannot be reached the move is queued; the sender rule applies at once either way.
    public func markSpam(_ id: Int64) async throws {
        guard let m = try await store.message(id: id) else { throw MailError.messageNotFound }
        if m.summary.folderRole == .archive { throw MailError.archiveReadOnly }
        try await store.addSpamSender(m.summary.fromAddress, at: env.now())
        emit(.messagesChanged(m.summary.accountID))
        guard m.summary.folderRole == .inbox,
              let junk = try await store.folders(accountID: m.summary.accountID).first(where: { $0.role == .junk }) else { return }
        await moveOnServer(m, to: junk)
    }

    /// Forgets the sender and, for mail in the junk folder, moves it back to the inbox (FR-109).
    public func markNotSpam(_ id: Int64) async throws {
        guard let m = try await store.message(id: id) else { throw MailError.messageNotFound }
        if m.summary.folderRole == .archive { throw MailError.archiveReadOnly }
        try await store.removeSpamSender(m.summary.fromAddress)
        // A junk move still waiting for the server must not happen after all.
        if m.summary.folderRole == .inbox { try? await store.clearMove(messageID: m.summary.id) }
        try? await store.aiMessageRestoredByUser(m)
        try? await store.aiSenderRuleRemovedByUser(m.summary.fromAddress)
        emit(.messagesChanged(m.summary.accountID))
        emit(.aiActivityChanged)
        guard m.summary.folderRole == .junk,
              let inbox = try await store.folders(accountID: m.summary.accountID).first(where: { $0.role == .inbox }) else { return }
        await moveOnServer(m, to: inbox)
    }

    enum MoveOutcome: Sendable, Equatable {
        case moved, queued, gone
        /// The account has no folder with that role.
        case noFolder
    }

    /// Moves one message to the account's folder with that role, queueing it when the server is unreachable.
    /// Used by the AI junk service (spec 008), which refreshes once per batch.
    @discardableResult
    func moveMessage(_ m: StoredMessage, to role: FolderRole) async -> MoveOutcome {
        if m.summary.folderRole == .archive { return .noFolder } // archives have nowhere to move to (FR-911)
        guard let target = try? await store.folders(accountID: m.summary.accountID).first(where: { $0.role == role }) else { return .noFolder }
        return await moveOnServer(m, to: target, refreshAfter: false)
    }

    @discardableResult
    private func moveOnServer(_ m: StoredMessage, to target: FolderState, refreshAfter: Bool = true) async -> MoveOutcome {
        let accountID = m.summary.accountID
        do {
            let session = try await session(for: accountID)
            let mapping = try await session.move(m, toPath: target.path)
            try await store.finishMove(m, to: target, mapping: mapping)
            emit(.messagesChanged(accountID))
            if refreshAfter { refresh(accountID) } // bring in the moved copy
            return .moved
        } catch MailError.messageNotFound {
            try? await store.deleteMessage(id: m.summary.id)
            emit(.messagesChanged(accountID))
            return .gone
        } catch {
            try? await store.queueMove(messageID: m.summary.id, to: target.role)
            return .queued
        }
    }

    public func spamSenders() async -> [SpamSender] {
        (try? await store.spamSenders()) ?? []
    }

    public func removeSpamSender(_ address: String) async {
        try? await store.removeSpamSender(address)
        try? await store.aiSenderRuleRemovedByUser(address)
        for a in await accounts() { emit(.messagesChanged(a.id)) }
    }

    // MARK: Reading

    private static let remoteContent = try! NSRegularExpression(
        pattern: #"(src|background|srcset|poster)\s*=\s*["']?\s*(https?:)?//|url\(\s*["']?\s*(https?:)?//"#,
        options: [.caseInsensitive])

    static func hasRemoteContent(_ html: String?) -> Bool {
        guard let html else { return false }
        return remoteContent.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) != nil
    }

    func session(for accountID: String) async throws -> AccountSession {
        guard let account = await account(accountID) else { throw MailError.messageNotFound }
        return try await engine.session(for: account)
    }

    /// Loads a message; text that was skipped or truncated during sync is downloaded now.
    public func message(_ id: Int64) async throws -> MessageDetail {
        guard var m = try await store.message(id: id) else { throw MailError.messageNotFound }
        if m.bodyState != .complete {
            do {
                try await completeBody(m)
                guard let updated = try await store.message(id: id) else { throw MailError.messageNotFound }
                m = updated
            } catch {
                let cached = try await store.body(messageID: id)
                guard m.bodyState == .truncated, cached.html != nil || cached.text != nil else { throw error }
            }
        }
        let body = try await store.body(messageID: id)
        let attachments = try await store.attachments(messageID: id)
        var html = body.html
        if var h = html {
            for a in attachments where a.isInline {
                guard let cid = a.contentID, h.contains("cid:\(cid)") else { continue }
                if let url = try? await attachmentFile(a.id), let data = try? Data(contentsOf: url) {
                    h = h.replacingOccurrences(of: "cid:\(cid)", with: "data:\(a.mimeType);base64,\(data.base64EncodedString())")
                }
            }
            html = h
        }
        let origin = m.summary.folderRole == .archive ? try await store.archiveOrigin(messageID: id) : nil
        // Archive attachment sizes are already decoded sizes.
        let visible = attachments.filter { !$0.isInline }.map {
            AttachmentInfo(id: $0.id, filename: $0.filename, mimeType: $0.mimeType,
                           approximateSize: $0.encoding == "base64" && origin == nil ? ($0.size / 4) * 3 : $0.size)
        }
        var detail = MessageDetail(summary: m.summary, to: m.to, cc: m.cc, html: html, text: body.text,
                                   attachments: visible, hasRemoteContent: Self.hasRemoteContent(html), isPartial: m.bodyState == .truncated)
        if let origin {
            detail.archiveName = await account(origin.accountID)?.displayName
            detail.dateUncertain = origin.dateUncertain
        }
        return detail
    }

    func completeBody(_ m: StoredMessage) async throws {
        let session = try await session(for: m.summary.accountID)
        let uid = m.uid
        if let parts = m.textParts {
            let items = "(UID " + parts.map { "BODY.PEEK[\($0.partID)]" }.joined(separator: " ") + ")"
            let result = try await session.withInteractive(selecting: m.folderPath, validity: m.uidValidity) { conn in
                try await conn.fetch("\(uid)", items, byUID: true, timeout: .seconds(600)).first { $0.uid == uid }
            }
            guard let result else { throw MailError.messageNotFound }
            let decoded = FolderSync.decodeTextParts(parts, from: result, partial: false)
            try await store.saveText(for: m, text: decoded.text, html: decoded.html, state: .complete)
        } else {
            let raw = try await session.withInteractive(selecting: m.folderPath, validity: m.uidValidity) { conn in
                try await conn.fetch("\(uid)", "(UID BODY.PEEK[])", byUID: true, timeout: .seconds(600)).first { $0.uid == uid }?.section("")
            }
            guard let raw else { throw MailError.messageNotFound }
            let parsed = MIMEParser.parse(raw)
            try await store.saveText(for: m, text: parsed.text, html: parsed.rawHTML, state: .complete,
                                     attachments: parsed.attachments.map(\.partInfo))
        }
        emit(.messagesChanged(m.summary.accountID))
    }

    /// Downloads an attachment (or inline image) into the cache on first use and returns its file (FR-023, FR-033).
    public func attachmentFile(_ id: Int64) async throws -> URL {
        guard let a = try await store.attachment(id: id), let m = try await store.message(id: a.messageID) else {
            throw MailError.messageNotFound
        }
        // SQLite row IDs can be reused after expunge or a UIDVALIDITY reset.
        let identity = "\(m.folderID)-\(m.uidValidity)-\(m.uid)"
        let dir = attachmentCache.appendingPathComponent("\(id)/\(identity)", isDirectory: true)
        let url = dir.appendingPathComponent(Self.safeFilename(a.filename))
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.setAttributes([.modificationDate: env.now()], ofItemAtPath: url.path)
            return url
        }
        let data: [UInt8]
        if let origin = try await store.archiveOrigin(messageID: m.summary.id) {
            // Archive mail: the part comes from the stored original; nothing goes over the network (spec 009 FR-910).
            let raw = try archiveBlobs.read(account: origin.accountID, blob: origin.blob)
            guard let part = MIMEParser.parse(raw).attachments.first(where: { $0.partID == a.partID }) else { throw MailError.messageNotFound }
            data = part.data
        } else {
            let session = try await session(for: m.summary.accountID)
            let uid = m.uid
            let part = a.partID
            let encoded = try await session.withInteractive(selecting: m.folderPath, validity: m.uidValidity) { conn in
                try await conn.fetch("\(uid)", "(UID BODY.PEEK[\(part)])", byUID: true, timeout: .seconds(600))
                    .first { $0.uid == uid }?.section(part)
            }
            guard let encoded else { throw MailError.messageNotFound }
            data = TransferDecoding.decode(encoded, encoding: a.encoding)
        }
        guard try await store.attachment(id: id) == a else { throw MailError.messageNotFound }
        try DiskGuard(directory: cacheDirectory, availableBytes: env.availableDiskBytes).check(needing: Int64(data.count))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(data).write(to: url, options: .atomic)
        trimCacheIfNeeded(keeping: url)
        return url
    }

    /// Removes `/`, `:` and control characters so a hostile name cannot escape the target folder.
    public nonisolated static func safeFilename(_ name: String) -> String {
        var s = String(name.unicodeScalars.map { c -> Character in
            if c == "/" || c == ":" || c == "\\" || c.value < 0x20 || c.value == 0x7F { return "_" }
            return Character(c)
        })
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.isEmpty { s = L10n.tr("附件") }
        return String(s.prefix(200))
    }

    /// Updates the read flag locally at once, then on the server (FR-024). Only `\Seen` is ever written.
    public func setSeen(_ id: Int64, _ seen: Bool) async {
        guard let m = try? await store.message(id: id) else { return }
        do {
            try await store.queueSeen(messageID: id, seen: seen)
            emit(.messagesChanged(m.summary.accountID))
            if m.summary.folderRole == .archive { return } // read state stays on this Mac (FR-911)
            let session = try await session(for: m.summary.accountID)
            try await session.sendPendingSeen(m, store: store)
        } catch {
            await engine.setState(m.summary.accountID, .failed(MailError.from(error, host: "")))
            emit(.messagesChanged(m.summary.accountID))
        }
    }

    // MARK: Accounts (User Story 3)

    /// Deletes the account's local mail, index, cached files and password. The server is not touched (FR-006);
    /// for a Google account the sign-in is also revoked at Google, in the background and best effort (FR-221).
    public func removeAccount(_ id: String) async {
        if let a = await account(id), a.isArchive { await deleteArchive(id); return }
        guard removingAccounts.insert(id).inserted else { return }
        defer { removingAccounts.remove(id) }
        let grant = env.googleGrants.grant(for: id)
        await engine.forget(id)
        do {
            let removed = try await store.deleteAccountAndDrafts(id)
            purgeDiscarded(discarded.filter { $0.value.draft.accountID == id }.map(\.key))
            for draftID in removed { retireDraft(draftID) }
        } catch {
            await engine.restoreAfterRemovalFailure(id, error: MailError.from(error, host: ""))
            return
        }
        env.credentials.deletePassword(for: MicrosoftGrant.key(id))
        env.credentials.deletePassword(for: "SMTP." + id)
        env.credentials.deletePassword(for: id)
        env.googleGrants.deleteGrant(for: id)
        if let grant, let client = env.googleClient {
            revocation = Task { await client.revoke(grant) }
        }
        await purgeOrphanedCache()
        emit(.accountsChanged)
        emit(.messagesChanged(id))
    }

    /// Polls every `pollInterval` while the app runs (FR-011). Calling it again is harmless.
    public func startAutoRefresh() async {
        await engine.enableMonitoring()
        guard pollTask == nil else { return }
        let interval = env.pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                await self.refreshAutomatically()
            }
        }
    }

    // MARK: Storage (FR-034, research.md R15)

    static let cacheLimit: Int64 = 500 * 1024 * 1024

    private var attachmentCache: URL { cacheDirectory.appendingPathComponent("attachments", isDirectory: true) }

    public func storageUsage() async -> StorageUsage {
        StorageUsage(databaseBytes: store.databaseBytes(), cacheBytes: Self.directorySize(cacheDirectory),
                     archives: await archiveUsage())
    }

    public func clearCache() async {
        try? FileManager.default.removeItem(at: attachmentCache)
    }

    /// Keeps the attachment cache under 500 MB by removing the least recently used files.
    func trimCacheIfNeeded(keeping url: URL) {
        let files = Self.files(in: attachmentCache)
        var total = files.reduce(Int64(0)) { $0 + $1.size }
        guard total > Self.cacheLimit else { return }
        let active = url.deletingLastPathComponent().lastPathComponent
        for f in files.sorted(by: { $0.modified < $1.modified }) where total > Self.cacheLimit * 8 / 10 {
            let folder = f.url.deletingLastPathComponent()
            guard folder.lastPathComponent != active else { continue }
            do {
                try FileManager.default.removeItem(at: folder)
                total -= f.size
            } catch { continue }
        }
    }

    func purgeOrphanedCache() async {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: attachmentCache, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs {
            guard let id = Int64(dir.lastPathComponent) else { continue }
            if (try? await store.attachment(id: id)) == nil {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    private static func files(in dir: URL) -> [(url: URL, size: Int64, modified: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys) else { return [] }
        var out: [(URL, Int64, Date)] = []
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            out.append((url, Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast))
        }
        return out
    }

    static func directorySize(_ dir: URL) -> Int64 {
        files(in: dir).reduce(0) { $0 + $1.size }
    }
}
