import Foundation
@testable import MyMailCore

/// A MailService wired to a FakeIMAPServer and in-memory credentials.
struct ServiceHarness {
    let service: MailService
    let credentials: InMemoryCredentialStore
    let grants: InMemoryGoogleGrantStore
    let google: FakeGoogleAuthServer
    let directory: URL

    init(_ server: FakeIMAPServer, servers: [String: FakeIMAPServer] = [:],
         disk: @escaping @Sendable (URL) -> Int64 = { _ in Int64.max },
         commandTimeout: Duration = .seconds(5),
         now: @escaping @Sendable () -> Date = { Date() },
         google: FakeGoogleAuthServer? = nil,
         submitter: (any MailSubmitting)? = nil,
         googleConfig: GoogleOAuthConfig? = FakeGoogleAuthServer.config) throws {
        credentials = InMemoryCredentialStore()
        grants = InMemoryGoogleGrantStore()
        let google = google ?? FakeGoogleAuthServer(email: server.options.username)
        if google.onIssue == nil { google.onIssue = { [server] token in server.acceptToken(token) } }
        self.google = google
        directory = makeTempDirectory()
        let defaultFactory = server.transportFactory()
        let byHost = servers.mapValues { $0.transportFactory() }
        let factory: TransportFactory = { host, port in
            if let f = byHost[host] { return f(host, port) }
            return defaultFactory(host, port)
        }
        var env = MailEnvironment(transportFactory: factory, credentials: credentials, availableDiskBytes: disk,
                                  pollInterval: .seconds(3600), fullReconcileInterval: 3600,
                                  commandTimeout: commandTimeout, interactiveIdleTimeout: .seconds(1), now: now,
                                  http: google, googleGrants: grants, googleConfig: googleConfig)
        env.submitter = submitter
        service = try MailService(directory: directory, cacheDirectory: directory.appendingPathComponent("Cache"), environment: env)
    }

    var store: MailStore { service.store }

    /// Adds the fake server's account (Gmail-style by default).
    @discardableResult
    func addAccount(_ server: FakeIMAPServer, provider: String = "gmail", host: String = "imap.gmail.com") async throws -> Account {
        let o = server.options
        return try await service.addAccount(AccountDraft(email: o.username, providerID: provider, host: host),
                                            password: o.password, startSync: false)
    }

    /// Adds the fake server's account through Google sign-in.
    @discardableResult
    func addGoogleAccount(_ server: FakeIMAPServer, startSync: Bool = false) async throws -> Account {
        try await service.addGoogleAccount(google.authorization(email: server.options.username), startSync: startSync)
    }

    func folder(_ account: Account, _ role: FolderRole) async throws -> FolderState {
        try await store.folders(accountID: account.id).first { $0.role == role }!
    }

    func inboxPage(limit: Int = 500) async throws -> [MessageSummary] {
        try await store.page(scope: .allInboxes, query: "", offset: 0, limit: limit).items
    }
}

/// Opens a logged-in connection straight to the fake server.
func connectedClient(_ server: FakeIMAPServer) async throws -> IMAPConnection {
    let c = IMAPConnection(transport: server.transportFactory()("fake", 993))
    try await c.open()
    try await c.identify()
    try await c.login(username: server.options.username, password: server.options.password)
    try await c.refreshCapabilities()
    return c
}

/// Waits for the first event matching `predicate`, or returns nil after `timeout`.
func firstEvent(_ service: MailService, timeout: Duration = .seconds(5),
                where predicate: @escaping @Sendable (MailEvent) -> Bool) async -> MailEvent? {
    await withTaskGroup(of: MailEvent?.self) { group in
        group.addTask {
            for await e in service.events where predicate(e) { return e }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}
