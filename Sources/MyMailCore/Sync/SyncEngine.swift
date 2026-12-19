import Foundation

/// Runs synchronization per account. Accounts never wait on each other and a failure in one account
/// does not touch another (FR-014). Concurrent requests for the same account join the running sync.
actor SyncEngine {
    private let store: MailStore
    private let env: MailEnvironment
    private let directory: URL
    private let emit: @Sendable (MailEvent) -> Void
    private var monitoringEnabled = false
    private var monitoringPaused = false
    private var listeners: [String: Task<Void, Never>] = [:]
    private var listenerFailures: [String: Int] = [:]
    private var sessions: [String: AccountSession] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    private var initialized: Set<String> = []
    private var forgotten: Set<String> = []
    private var wantsNewMail: Set<String> = []
    private var junkChecked: Set<String> = []
    private(set) var statuses: [String: SyncStatus] = [:]

    init(store: MailStore, env: MailEnvironment, directory: URL, emit: @escaping @Sendable (MailEvent) -> Void) {
        self.store = store
        self.env = env
        self.directory = directory
        self.emit = emit
    }

    // MARK: Sessions

    func session(for account: Account) throws -> AccountSession {
        guard !forgotten.contains(account.id) else { throw MailError.messageNotFound }
        // Archives never connect to anything (spec 009 FR-909).
        guard !account.isArchive else { throw MailError.archiveReadOnly }
        if let s = sessions[account.id] { return s }
        let credential: IMAPCredential
        switch account.auth {
        case .password:
            guard let password = env.credentials.password(for: account.id) else { throw MailError.credentialsMissing }
            credential = .password(password)
        case .microsoft:
            guard MicrosoftGrant.load(account.id, from: env.credentials) != nil else { throw MailError.microsoftReauth(L10n.tr("钥匙串中找不到 Microsoft 授权")) }
            credential = .microsoft(MicrosoftTokenProvider(accountID: account.id, client: env.microsoftClient, credentials: env.credentials, now: env.now))
        case .google:
            guard env.googleGrants.grant(for: account.id) != nil else {
                throw MailError.reauthRequired(.revoked, detail: L10n.tr("钥匙串中找不到 Google 登录授权"))
            }
            credential = .google(GoogleTokenProvider(accountID: account.id, client: env.googleClient,
                                                     grants: env.googleGrants, now: env.now))
        }
        let s = AccountSession(account: account, credential: credential, env: env)
        sessions[account.id] = s
        return s
    }

    /// New credentials (signed in again, or switched to Google): drop the old session so the next
    /// connection uses them, and clear the failure the user just fixed (FR-213).
    func resetSession(_ accountID: String) async {
        await stopListener(accountID)
        let task = running[accountID]
        task?.cancel()
        await sessions.removeValue(forKey: accountID)?.closeAll()
        await task?.value
        setState(accountID, .idle)
    }

    /// True when the last sync failed in a way only the user can fix (MailError.needsUserAction).
    func needsUserAction(_ accountID: String) -> Bool {
        if case .failed(let e) = statuses[accountID]?.state { return e.needsUserAction }
        return false
    }

    func forget(_ accountID: String) async {
        forgotten.insert(accountID)
        await stopListener(accountID)
        let task = running[accountID]
        task?.cancel()
        let session = sessions.removeValue(forKey: accountID)
        await session?.closeAll()
        await task?.value
        initialized.remove(accountID)
        wantsNewMail.remove(accountID)
        statuses[accountID] = nil
    }

    func restoreAfterRemovalFailure(_ id: String, error: MailError) {
        forgotten.remove(id)
        setState(id, .failed(error))
    }

    func shutdown() async {
        monitoringPaused = true
        for id in Array(listeners.keys) { await stopListener(id) }
        for t in running.values { t.cancel() }
        for s in sessions.values { await s.closeAll() }
        sessions = [:]
    }

    func enableMonitoring() { monitoringEnabled = true; monitoringPaused = false }

    func suspendMonitoring() async {
        monitoringPaused = true
        for task in running.values { task.cancel() }
        for id in Array(listeners.keys) { await stopListener(id) }
        for session in sessions.values { await session.closeAll() }
        for task in running.values { await task.value }
        sessions = [:]
    }

    func resumeMonitoring() { monitoringPaused = false }

    private func reception(_ id: String, _ text: String) {
        guard !forgotten.contains(id) else { return }
        var status = statuses[id] ?? SyncStatus()
        status.reception = text
        statuses[id] = status
        emit(.status(id, status))
    }

    private func startListener(_ account: Account, folder: FolderState) {
        guard monitoringEnabled, !monitoringPaused, !forgotten.contains(account.id), listeners[account.id] == nil else { return }
        listeners[account.id] = Task { await self.listen(account, folder: folder) }
    }

    private func stopListener(_ id: String) async {
        let task = listeners[id]
        task?.cancel()
        await sessions[id]?.dropListenerConnection()
        await task?.value
        listeners[id] = nil
        listenerFailures[id] = nil
    }

    private func listen(_ account: Account, folder: FolderState) async {
        let id = account.id
        while !Task.isCancelled, !monitoringPaused, !forgotten.contains(id) {
            do {
                let session = try session(for: account)
                let conn = try await session.listenerConnection()
                guard await conn.capabilities.contains("IDLE") else {
                    reception(id, L10n.tr("定时检查 · 服务器不支持即时收信"))
                    await session.dropListenerConnection()
                    return
                }
                _ = try await session.select(conn, folder.path)
                // Catch changes between the sync SELECT and entering IDLE, including reconnect gaps.
                requestNewMail(account)
                reception(id, L10n.tr("即时收信 · 等待新邮件"))
                let began = env.now()
                while !Task.isCancelled {
                    let changed = try await conn.idle()
                    if Task.isCancelled { break }
                    if changed { requestNewMail(account) }
                    if env.now().timeIntervalSince(began) > 60 { listenerFailures[id] = 0 }
                }
                await session.dropListenerConnection()
            } catch {
                await sessions[id]?.dropListenerConnection()
                if Task.isCancelled || monitoringPaused || forgotten.contains(id) { return }
                let problem = MailError.from(error, host: account.host)
                if problem.needsUserAction {
                    reception(id, L10n.tr("定时检查 · 需要处理登录问题"))
                    setState(id, .failed(problem))
                    return
                }
                let attempt = min((listenerFailures[id] ?? 0) + 1, 7)
                listenerFailures[id] = attempt
                let seconds = min(300, 5 * (1 << (attempt - 1)))
                reception(id, L10n.tr("定时检查 · 即时连接中断，\(seconds) 秒后重试"))
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            }
        }
    }

    private func requestNewMail(_ account: Account) {
        if running[account.id] != nil { wantsNewMail.insert(account.id) }
        else { Task { await self.sync(account) } }
    }

    // MARK: Status

    func status(_ accountID: String) -> SyncStatus { statuses[accountID] ?? SyncStatus() }

    func setState(_ accountID: String, _ state: SyncStatus.State, success: Bool = false) {
        guard !forgotten.contains(accountID) else { return }
        var s = statuses[accountID] ?? SyncStatus()
        s.state = state
        if success { s.lastSuccess = env.now() }
        statuses[accountID] = s
        emit(.status(accountID, s))
    }

    func setProgress(_ accountID: String, _ role: FolderRole, synced: Int, total: Int) {
        var s = statuses[accountID] ?? SyncStatus()
        s.backfill[role] = BackfillProgress(synced: synced, total: total)
        statuses[accountID] = s
        emit(.backfillProgress(accountID, role, synced: synced, total: total))
    }

    // MARK: Sync

    var isSyncing: Bool { !running.isEmpty }

    /// Runs one sync for the account and returns when it is finished.
    func sync(_ account: Account) async {
        guard !account.isArchive, !forgotten.contains(account.id), !monitoringPaused else { return }
        if let t = running[account.id] {
            // A long backfill is running: ask it to check for new mail at its next step, then wait.
            wantsNewMail.insert(account.id)
            await t.value
            return
        }
        let t = Task { await self.run(account) }
        running[account.id] = t
        await t.value
        running[account.id] = nil
        if !Task.isCancelled, wantsNewMail.remove(account.id) != nil, !needsUserAction(account.id), !monitoringPaused {
            await sync(account)
        }
    }

    private func run(_ account: Account) async {
        let id = account.id
        setState(id, .syncing(L10n.tr("连接中…")))
        do {
            try Task.checkCancellation()
            let session = try session(for: account)
            let fs = FolderSync(account: account, session: session, store: store, env: env, directory: directory, emit: emit)
            try fs.checkDisk()
            let conn = try await session.syncConnection()
            var all = try await store.folders(accountID: id)
            // Accounts added before 002 have no junk folder yet: look for it once (FR-106).
            if !all.contains(where: { $0.role == .junk }), !junkChecked.contains(id) {
                junkChecked.insert(id)
                if let j = try await FolderDiscovery.discover(using: conn).junk {
                    all.append(try await store.upsertFolder(accountID: id, role: .junk, path: j.path, displayName: j.displayName))
                }
            }
            // Primary mail first; the junk folder follows silently at the end (FR-107).
            var folders = all.filter { $0.role != .junk }
            let junk = all.first { $0.role == .junk }

            setState(id, .syncing(L10n.tr("检查新邮件…")))
            wantsNewMail.remove(id)
            for i in folders.indices {
                try Task.checkCancellation()
                var (f, box) = try await fs.open(folders[i], conn)
                if f.phase == .new {
                    try await fs.syncHead(&f, box, conn)
                } else {
                    if !initialized.contains(id) { f.lastFullReconcile = nil }
                    try await updateExisting(&f, box, conn, fs)
                }
                // Replay offline toggles only after validating the mailbox generation and deletions.
                try await session.sendPendingSeen(folder: f, store: store)
                folders[i] = f
                if f.role == .inbox { startListener(account, folder: f) }
                try await reportProgress(f)
            }

            initialized.insert(id)
            for i in folders.indices {
                try Task.checkCancellation()
                let pending = try await store.pendingBodyCount(folderID: folders[i].id)
                var done = 0
                while done < pending {
                    setState(id, .syncing(L10n.tr("下载正文 \(done) / \(pending)")))
                    let count = try await fs.downloadText(folders[i], conn, maxMessages: FolderSync.textBatch)
                    if count == 0 { break }
                    done += count
                    if wantsNewMail.remove(id) != nil {
                        for j in folders.indices {
                            var (current, box) = try await fs.open(folders[j], conn)
                            if current.phase == .new { try await fs.syncHead(&current, box, conn) }
                            else { try await fs.fetchNew(&current, conn) }
                            folders[j] = current
                        }
                    }
                }
            }

            try await continueSync(&folders, conn, fs)
            try await replayMoves(id, session, folders + (junk.map { [$0] } ?? []))
            if var j = junk { try await syncJunk(&j, conn, fs, session) }

            setState(id, .idle, success: true)
        } catch is CancellationError {
            setState(id, .idle)
        } catch {
            let e = MailError.from(error, host: account.host)
            if let s = sessions[id] { await s.dropSyncConnection() }
            if case .diskFull = e { setState(id, .paused(e)) } else { setState(id, .failed(e)) }
        }
    }

    /// The junk folder: newest 200 only, no history backfill, no status text of its own (research.md R102).
    private func syncJunk(_ junk: inout FolderState, _ conn: IMAPConnection, _ fs: FolderSync, _ session: AccountSession) async throws {
        var (f, box) = try await fs.open(junk, conn)
        if f.phase == .new {
            try await fs.syncHead(&f, box, conn)
            if f.phase != .complete {
                f.phase = .complete
                try await store.saveFolderState(f)
            }
        } else {
            try await updateExisting(&f, box, conn, fs)
        }
        try await session.sendPendingSeen(folder: f, store: store)
        try await fs.downloadText(f, conn, maxMessages: FolderSync.headCount)
        junk = f
    }

    /// Spam / not-spam moves that could not be done when the user asked (FR-111).
    private func replayMoves(_ accountID: String, _ session: AccountSession, _ folders: [FolderState]) async throws {
        let pending = try await store.pendingMoves(accountID: accountID)
        guard !pending.isEmpty else { return }
        for (messageID, target) in pending {
            guard let m = try await store.message(id: messageID),
                  let destination = folders.first(where: { $0.role == target }) else {
                try await store.clearMove(messageID: messageID)
                continue
            }
            do {
                let mapping = try await session.move(m, toPath: destination.path)
                try await store.finishMove(m, to: destination, mapping: mapping)
            } catch MailError.messageNotFound {
                try await store.clearMove(messageID: messageID)
            }
        }
        emit(.messagesChanged(accountID))
    }

    /// Folders already set up: new mail since last time, then read/deleted changes made elsewhere.
    func updateExisting(_ f: inout FolderState, _ box: SelectedMailbox, _ conn: IMAPConnection, _ fs: FolderSync) async throws {
        try await fs.fetchNew(&f, conn)
        try await fs.reconcile(&f, box, conn)
    }

    /// After the newest mail is readable: backfill older history step by step, checking for new mail
    /// every poll interval or when the user asks (⌘R) so a long backfill never hides new mail.
    func continueSync(_ folders: inout [FolderState], _ conn: IMAPConnection, _ fs: FolderSync) async throws {
        let id = fs.account.id
        var serverUIDs: [Int64: [UInt32]] = [:]
        var lastCheck = env.now()
        while folders.contains(where: { $0.phase == .backfilling }) {
            for i in folders.indices where folders[i].phase == .backfilling {
                try Task.checkCancellation()
                var cache = serverUIDs[folders[i].id]
                let local = (try? await store.messageCount(folderID: folders[i].id)) ?? 0
                setState(id, .syncing(L10n.tr("同步历史邮件 \(local.formatted()) / \(folders[i].serverCount.formatted())")))
                try await fs.backfillStep(&folders[i], conn, serverUIDs: &cache)
                serverUIDs[folders[i].id] = cache
                try await reportProgress(folders[i])

                let due = env.now().timeIntervalSince(lastCheck) >= env.pollInterval.timeInterval
                if due || wantsNewMail.remove(id) != nil {
                    lastCheck = env.now()
                    for j in folders.indices {
                        var (f, box) = try await fs.open(folders[j], conn)
                        if f.phase == .new {
                            serverUIDs[f.id] = nil
                            try await fs.syncHead(&f, box, conn)
                        } else {
                            try await fs.fetchNew(&f, conn)
                        }
                        try await fs.downloadText(f, conn, maxMessages: FolderSync.headCount)
                        folders[j] = f
                    }
                }
            }
        }
        for f in folders { try await reportProgress(f) }
    }

    private func reportProgress(_ f: FolderState) async throws {
        let local = try await store.messageCount(folderID: f.id)
        try Task.checkCancellation()
        setProgress(f.accountID, f.role, synced: min(local, f.serverCount), total: f.serverCount)
    }
}
