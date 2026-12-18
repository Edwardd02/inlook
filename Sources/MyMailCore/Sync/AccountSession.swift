import Foundation
import os

/// Mutual exclusion that can be held across `await` (actors alone are re-entrant).
actor AsyncLock {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func unlock() {
        if waiters.isEmpty { locked = false } else { waiters.removeFirst().resume() }
    }
}

/// How a session signs in to IMAP (contracts/core-api.md IMAPCredential).
enum IMAPCredential: Sendable {
    case password(String)
    case google(GoogleTokenProvider)
    case microsoft(MicrosoftTokenProvider)
}

/// Connections for one account (research.md R9): a sync connection used serially by the sync engine,
/// and an interactive connection (open message, attachment, read flag) that is opened on demand,
/// serialized with a lock, and closed after being idle.
actor AccountSession {
    let account: Account
    private let credential: IMAPCredential
    private let env: MailEnvironment
    private var syncConn: IMAPConnection?
    private var listenerConn: IMAPConnection?
    private var connecting: [UUID: IMAPConnection] = [:]
    private var interactiveConn: IMAPConnection?
    private let interactiveLock = AsyncLock()
    private var idleGeneration = 0
    private var closed = false

    private static let log = Logger(subsystem: "local.inlook", category: "imap")

    init(account: Account, credential: IMAPCredential, env: MailEnvironment) {
        self.account = account
        self.credential = credential
        self.env = env
    }

    init(account: Account, password: String, env: MailEnvironment) {
        self.init(account: account, credential: .password(password), env: env)
    }

    /// Greeting → ID (163/126 require it before LOGIN) → LOGIN or XOAUTH2 → CAPABILITY.
    func connect() async throws -> IMAPConnection {
        let host = account.host
        let conn = IMAPConnection(transport: env.transportFactory(host, account.port), defaultTimeout: env.commandTimeout) { line in
            Self.log.debug("\(host, privacy: .private) \(line, privacy: .private)")
        }
        let connectionID = UUID()
        connecting[connectionID] = conn
        defer { connecting[connectionID] = nil }
        do {
            try Task.checkCancellation()
            try await conn.open()
            try await conn.identify()
            switch credential {
            case .password(let password):
                do {
                    try await conn.login(username: account.username, password: password)
                } catch IMAPError.no(let text) {
                    throw MailError.loginRefused(text, provider: account.provider, email: account.email)
                } catch IMAPError.bad(let text) {
                    throw MailError.loginRefused(text, provider: account.provider, email: account.email)
                }
            case .microsoft(let tokens):
                try await signInWithMicrosoft(conn, tokens)
            case .google(let tokens):
                try await signInWithGoogle(conn, tokens)
            }
            try await conn.refreshCapabilities()
            guard !closed else { throw CancellationError() }
            return conn
        } catch {
            await conn.close()
            throw MailError.from(error, host: host)
        }
    }

    /// XOAUTH2 with the current token; when refused, renew once and retry; when still refused, the user must
    /// sign in again — unless the domain's admin is the reason (research.md R205, R207).
    private func signInWithGoogle(_ conn: IMAPConnection, _ tokens: GoogleTokenProvider) async throws {
        let user = account.username
        do {
            try await conn.authenticateXOAUTH2(user: user, accessToken: try await tokens.accessToken())
            return
        } catch IMAPError.authChallenge(_, let text) {
            if let blocked = MailError.adminBlock(text, email: account.email) { throw blocked }
            await tokens.invalidate()
        }
        do {
            try await conn.authenticateXOAUTH2(user: user, accessToken: try await tokens.accessToken())
        } catch IMAPError.authChallenge(_, let text) {
            if let blocked = MailError.adminBlock(text, email: account.email) { throw blocked }
            throw MailError.reauthRequired(.rejectedByServer, detail: text)
        }
    }

    private func signInWithMicrosoft(_ conn: IMAPConnection, _ tokens: MicrosoftTokenProvider) async throws {
        guard account.host.lowercased() == "outlook.office365.com", account.port == 993 else { throw MailError.microsoftAccessDenied(L10n.tr("Microsoft 授权只能连接官方邮件服务")) }
        for attempt in 0..<2 {
            do { try await conn.authenticateXOAUTH2(user: account.username, accessToken: try await tokens.accessToken()); return }
            catch IMAPError.authChallenge {
                if attempt == 0 { await tokens.invalidate(); continue }
                throw MailError.microsoftAccessDenied(L10n.tr("微软收信服务拒绝了授权。请确认已开通邮箱、允许 IMAP，并检查组织访问策略；也可重新登录后重试"))
            }
        }
    }

    /// SMTP uses the same short-lived access token without taking the IMAP connection lock.
    func submissionSecret() async throws -> (value: String, oauth: Bool) {
        guard !closed else { throw ComposeError.unavailableAccount }
        switch credential {
        case .password(let password): return (password, false)
        case .microsoft(let tokens):
            guard let grant = MicrosoftGrant.load(account.id, from: env.credentials), MicrosoftOAuthClient.permits(grant.scope, MicrosoftOAuthConfig.smtpScope) else { throw MailError.microsoftAccessDenied(L10n.tr("没有获得 SMTP 发信权限；收信仍可使用")) }
            return (try await tokens.accessToken(), true)
        case .google(let tokens):
            let token = try await tokens.accessToken()
            guard !closed else { throw ComposeError.unavailableAccount }
            return (token, true)
        }
    }

    func listenerConnection() async throws -> IMAPConnection {
        if let c = listenerConn, await !c.isClosed { return c }
        let c = try await connect()
        guard !Task.isCancelled, !closed else { await c.close(); throw CancellationError() }
        listenerConn = c
        return c
    }

    func dropListenerConnection() async {
        let c = listenerConn
        listenerConn = nil
        await c?.close()
    }

    func syncConnection() async throws -> IMAPConnection {
        if let c = syncConn, await !c.isClosed { return c }
        let c = try await connect()
        syncConn = c
        return c
    }

    func dropSyncConnection() async {
        if let c = syncConn { await c.close() }
        syncConn = nil
    }

    /// SELECT, retrying once after re-sending ID when the server says “Unsafe Login” (163).
    func select(_ conn: IMAPConnection, _ path: String, condstore: Bool = false) async throws -> SelectedMailbox {
        do {
            return try await conn.select(path, condstore: condstore)
        } catch IMAPError.no(let text) where text.lowercased().contains("unsafe login") {
            try await conn.identify()
            return try await conn.select(path, condstore: condstore)
        }
    }

    func ensureSelected(_ conn: IMAPConnection, _ path: String) async throws {
        if await conn.selected != path { _ = try await select(conn, path) }
    }

    /// Runs `body` on the interactive connection with `path` selected, one caller at a time.
    func withInteractive<T: Sendable>(selecting path: String, validity: UInt32?,
                                      _ body: @Sendable (IMAPConnection) async throws -> T) async throws -> T {
        await interactiveLock.lock()
        idleGeneration += 1
        do {
            guard !closed else { throw CancellationError() }
            let conn: IMAPConnection
            if let c = interactiveConn, await !c.isClosed {
                conn = c
            } else {
                conn = try await connect()
                interactiveConn = conn
            }
            try await ensureSelected(conn, path)
            if let validity, await conn.selectedValidity != validity { throw MailError.messageNotFound }
            let result = try await body(conn)
            await interactiveLock.unlock()
            scheduleIdleClose()
            return result
        } catch {
            if let c = interactiveConn { await c.close(); interactiveConn = nil }
            await interactiveLock.unlock()
            throw MailError.from(error, host: account.host)
        }
    }

    func sendPendingSeen(_ m: StoredMessage, store: MailStore) async throws {
        try await withInteractive(selecting: m.folderPath, validity: m.uidValidity) { conn in
            let id = m.summary.id
            guard let seen = try await store.desiredSeen(id) else { return }
            try await conn.storeSeen(uid: m.uid, seen)
            try await store.acknowledgeSeen(id, seen)
        }
    }

    /// Batched write-back of a folder's pending read flags: one `UID STORE <set>` per 1000 messages (research.md R104).
    func sendPendingSeen(folder f: FolderState, store: MailStore) async throws {
        let pending = try await store.pendingSeenUIDs(folderID: f.id)
        guard !pending.isEmpty else { return }
        try await withInteractive(selecting: f.path, validity: f.uidValidity) { conn in
            for seen in [true, false] {
                let group = pending.filter { $0.seen == seen }
                var start = 0
                while start < group.count {
                    let chunk = Array(group[start..<min(start + 1000, group.count)])
                    try await conn.storeSeen(set: UIDSet.format(chunk.map(\.uid)), seen)
                    for p in chunk { try await store.acknowledgeSeen(p.id, seen) }
                    start += 1000
                }
            }
        }
    }

    /// Moves one message to another folder on the server (research.md R103): MOVE when offered, otherwise
    /// COPY + \\Deleted + UID EXPUNGE of that message only. Never a folder-wide EXPUNGE.
    func move(_ m: StoredMessage, toPath target: String) async throws -> UIDCopyMapping? {
        try await withInteractive(selecting: m.folderPath, validity: m.uidValidity) { conn in
            let caps = await conn.capabilities
            let uid = "\(m.uid)"
            if caps.contains("MOVE") {
                return try await conn.move(uids: uid, to: target)
            } else {
                let mapping = try await conn.copy(uids: uid, to: target)
                try await conn.markDeleted(uids: uid)
                if caps.contains("UIDPLUS") { try await conn.expunge(uids: uid) }
                return mapping
            }
        }
    }

    func invalidateInteractive() async {
        let old = interactiveConn
        interactiveConn = nil
        await old?.close()
    }

    private func scheduleIdleClose() {
        idleGeneration += 1
        let generation = idleGeneration
        let delay = env.interactiveIdleTimeout
        Task {
            try? await Task.sleep(for: delay)
            await self.closeInteractiveIfIdle(generation)
        }
    }

    private func closeInteractiveIfIdle(_ generation: Int) async {
        guard generation == idleGeneration, let c = interactiveConn else { return }
        interactiveConn = nil
        await c.logout()
    }

    func closeAll() async {
        closed = true
        for c in connecting.values { await c.close() }
        connecting = [:]
        await dropListenerConnection()
        if let c = syncConn { await c.close() }
        if let c = interactiveConn { await c.close() }
        syncConn = nil
        interactiveConn = nil
    }
}
