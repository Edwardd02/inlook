import Foundation
import Testing
@testable import MyMailCore

private actor MicrosoftHTTP: HTTPClient {
    var replies: [(Int, Data)]
    var requests: [URLRequest] = []
    let delay: Duration
    init(_ replies: [(Int, [String: Any])], delay: Duration = .zero) throws {
        self.replies = try replies.map { ($0.0, try JSONSerialization.data(withJSONObject: $0.1)) }
        self.delay = delay
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !replies.isEmpty else { throw URLError(.notConnectedToInternet) }
        let next = replies.removeFirst()
        if delay > .zero { try await Task.sleep(for: delay) }
        return (next.1, HTTPURLResponse(url: request.url!, statusCode: next.0, httpVersion: nil, headerFields: nil)!)
    }
}

struct MicrosoftServiceTests {
    let config = MicrosoftTests.config
    func authorization(_ server: FakeIMAPServer, identity: String = "tenant:object") -> MicrosoftAuthorization {
        server.acceptToken("access")
        return MicrosoftAuthorization(grant: MicrosoftGrant(email: server.options.username, identity: identity,
                                      tenant: MicrosoftOAuthConfig.consumerTenant, refreshToken: "refresh-secret", clientID: config.clientID,
                                      scope: MicrosoftOAuthConfig.imapScope + " " + MicrosoftOAuthConfig.smtpScope),
                                      token: AccessToken(value: "access", expiresAt: Date().addingTimeInterval(3600)))
    }
    func service(_ server: FakeIMAPServer, credentials: InMemoryCredentialStore = InMemoryCredentialStore(), http: (any HTTPClient)? = nil) throws -> MailService {
        var env = MailEnvironment(transportFactory: server.transportFactory(), credentials: credentials)
        env.microsoftConfig = config
        if let http { env.http = http }
        return try MailService(directory: makeTempDirectory(), environment: env)
    }

    @Test func tokenExchangeAndConcurrentRotation() async throws {
        let request = MicrosoftAuthRequest(config: config, loginHint: nil, nonce: "n")
        let tenant = MicrosoftOAuthConfig.consumerTenant
        let claims: [String: Any] = ["aud": config.clientID, "iss": "https://login.microsoftonline.com/\(tenant)/v2.0", "tid": tenant,
                                    "oid": "o", "nonce": "n", "exp": Date().timeIntervalSince1970 + 3600, "email": "u@outlook.com"]
        let http = try MicrosoftHTTP([(200, ["access_token": "access", "expires_in": 3600, "refresh_token": "old",
                                             "scope": "IMAP.AccessAsUser.All SMTP.Send", "id_token": FakeGoogleAuthServer.idToken(claims)]),
                                      (200, ["access_token": "fresh", "expires_in": 3600, "refresh_token": "rotated", "scope": "IMAP.AccessAsUser.All SMTP.Send"])], delay: .milliseconds(20))
        let client = MicrosoftOAuthClient(config: config, http: http, now: { Date() })
        let auth = try await client.exchange("code", request: request)
        let credentials = InMemoryCredentialStore()
        try auth.grant.save("a", to: credentials)
        let provider = MicrosoftTokenProvider(accountID: "a", client: client, credentials: credentials, now: { Date() })
        async let first = provider.accessToken()
        async let second = provider.accessToken()
        #expect(try await first == "fresh")
        #expect(try await second == "fresh")
        #expect(MicrosoftGrant.load("a", from: credentials)?.refreshToken == "rotated")
        #expect(await http.requests.count == 2)
        let form = FakeGoogleAuthServer.parseForm(try #require(await http.requests.first?.httpBody))
        #expect(form["code_verifier"] == request.verifier)
        #expect(form["client_secret"] == nil)
    }

    @Test func temporaryFailurePreservesGrantAndDoesNotRequireLogin() async throws {
        let server = FakeIMAPServer(), credentials = InMemoryCredentialStore()
        let grant = authorization(server).grant
        try grant.save("a", to: credentials)
        let http = try MicrosoftHTTP([(503, [:])])
        let provider = MicrosoftTokenProvider(accountID: "a", client: MicrosoftOAuthClient(config: config, http: http, now: { Date() }), credentials: credentials, now: { Date() })
        do { _ = try await provider.accessToken(); Issue.record("Should fail") }
        catch let error as MailError { #expect(!error.needsUserAction) }
        #expect(MicrosoftGrant.load("a", from: credentials) == grant)
    }

    @Test func removedGrantCannotBeRecreatedByLateRenewal() async throws {
        let server = FakeIMAPServer(), credentials = InMemoryCredentialStore()
        try authorization(server).grant.save("a", to: credentials)
        let http = try MicrosoftHTTP([(200, ["access_token": "fresh", "expires_in": 3600, "refresh_token": "rotated"])], delay: .milliseconds(80))
        let provider = MicrosoftTokenProvider(accountID: "a", client: MicrosoftOAuthClient(config: config, http: http, now: { Date() }), credentials: credentials, now: { Date() })
        let request = Task { try await provider.accessToken() }
        while await http.requests.isEmpty { await Task.yield() }
        credentials.deletePassword(for: MicrosoftGrant.key("a"))
        do { _ = try await request.value; Issue.record("Must not restore removed grant") } catch {}
        #expect(MicrosoftGrant.load("a", from: credentials) == nil)
    }

    @Test func accountProbeReauthorizationAndRemoval() async throws {
        let server = FakeIMAPServer(), credentials = InMemoryCredentialStore()
        let service = try service(server, credentials: credentials)
        let auth = authorization(server)
        let a = try await service.addMicrosoftAccount(auth, startSync: false)
        #expect(a.auth == .microsoft)
        #expect(a.canSend)
        #expect(server.commands("AUTHENTICATE").count > 0)
        #expect(MicrosoftGrant.load(a.id, from: credentials)?.identity == auth.grant.identity)
        var draft = try await service.compose(kind: .new, accountID: a.id)
        draft.body = "保留草稿"
        try await service.saveDraft(draft)
        do { try await service.reauthorizeMicrosoft(a.id, with: authorization(server, identity: "another")); Issue.record("Must reject wrong identity") } catch {}
        #expect(MicrosoftGrant.load(a.id, from: credentials)?.identity == auth.grant.identity)
        #expect(try await service.draft(id: draft.id)?.body == "保留草稿")
        await service.removeAccount(a.id)
        #expect(await service.accounts().isEmpty)
        #expect(MicrosoftGrant.load(a.id, from: credentials) == nil)
    }

    @Test func passwordMigrationProbesBeforeReplacingCredentials() async throws {
        let server = FakeIMAPServer(), credentials = InMemoryCredentialStore()
        let service = try service(server, credentials: credentials)
        let a = try await service.addAccount(AccountDraft(email: server.options.username, providerID: "custom", host: "outlook.office365.com"), password: server.options.password, startSync: false)
        try await service.setSignature("保留签名", accountID: a.id)
        try await service.reauthorizeMicrosoft(a.id, with: authorization(server))
        #expect(await service.accounts().first?.auth == .microsoft)
        #expect(credentials.password(for: a.id) == nil)
        #expect(try await service.signature(accountID: a.id) == "保留签名")
    }

    @Test func v4RebuildPreservesForeignKeysAndDrafts() async throws {
        let directory = makeTempDirectory()
        let path = directory.appendingPathComponent("mail.sqlite").path
        do {
            let db = try SQLiteDatabase(path: path)
            try Schema.create(in: db)
            try db.execute("""
                PRAGMA foreign_keys=OFF;
                DROP TABLE account;
                CREATE TABLE account(id TEXT PRIMARY KEY,email TEXT NOT NULL,display_name TEXT NOT NULL,provider TEXT NOT NULL,
                    host TEXT NOT NULL,port INTEGER NOT NULL,username TEXT NOT NULL,created_at REAL NOT NULL,
                    auth TEXT NOT NULL DEFAULT 'password' CHECK(auth IN ('password','google')),UNIQUE(email,host));
                INSERT INTO account VALUES('a','u@example.com','u','custom','imap.example.com',993,'u',0,'password');
                INSERT INTO folder(id,account_id,role,path,display_name) VALUES(1,'a','inbox','INBOX','收件箱');
                INSERT INTO message(id,folder_id,uid,date,subject) VALUES(1,1,1,0,'原邮件');
                INSERT INTO pending_seen VALUES(1,1);
                PRAGMA user_version=4;
                PRAGMA foreign_keys=ON;
                """)
        }
        let store = try MailStore(directory: directory)
        #expect(try await store.message(id: 1)?.summary.subject == "原邮件")
        #expect(try await store.desiredSeen(1) == true)
        try await store.setAuth(.microsoft, for: "a")
        #expect(try await store.accounts().first?.auth == .microsoft)
        let db = try SQLiteDatabase(path: path)
        var failures = 0
        try db.query("PRAGMA foreign_key_check") { _ in failures += 1 }
        #expect(failures == 0)
    }
}
