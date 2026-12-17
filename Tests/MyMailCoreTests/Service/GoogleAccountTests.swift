import Foundation
import Testing
@testable import MyMailCore

/// US1: adding an account with Google sign-in (FR-201–FR-208).
@Suite("用 Google 登录添加账号")
struct GoogleAccountTests {
    @Test func addsAccountWithGrantAndSyncs() async throws {
        let server = FakeIMAPServer(options: .init(username: "someone@brown.edu"))
        server.addMessages(count: 3)
        let h = try ServiceHarness(server)
        let account = try await h.addGoogleAccount(server)

        #expect(account.auth == .google)
        #expect(account.provider == "gmail")
        #expect(account.host == "imap.gmail.com")
        #expect(account.email == "someone@brown.edu")
        #expect(try await h.store.accounts().first?.auth == .google)
        #expect(h.credentials.password(for: account.id) == nil) // no password anywhere (SC-202)
        let grant = try #require(h.grants.grant(for: account.id))
        #expect(grant.email == "someone@brown.edu")
        #expect(grant.clientID == FakeGoogleAuthServer.clientID)
        #expect(Set(try await h.store.folders(accountID: account.id).map(\.role)) == [.inbox, .sent, .junk])
        #expect(server.commands("AUTHENTICATE").count == 1)
        #expect(server.commands("LOGIN").isEmpty)

        await h.service.syncNow(account.id)
        #expect(try await h.inboxPage().count == 3)
        // After adding, the engine renews the short-lived token with the saved grant.
        #expect(h.google.count(grantType: "refresh_token") == 1)
    }

    @Test func duplicatesAreRejectedIncludingGooglemail() async throws {
        let server = FakeIMAPServer(options: .init(username: "someone@gmail.com"))
        let h = try ServiceHarness(server)
        try await h.addGoogleAccount(server)
        await #expect(throws: MailError.invalidAccount("这个邮箱已经添加过了")) {
            _ = try await h.service.addGoogleAccount(h.google.authorization(email: "SomeOne@gmail.com"), startSync: false)
        }
        await #expect(throws: MailError.invalidAccount("这个邮箱已经添加过了")) {
            _ = try await h.service.addGoogleAccount(h.google.authorization(email: "someone@googlemail.com"), startSync: false)
        }
        #expect(await h.service.accounts().count == 1)
    }

    @Test func passwordAccountForSameAddressCountsAsDuplicate() async throws {
        let server = FakeIMAPServer(options: .init(username: "user@example.com"))
        let h = try ServiceHarness(server)
        try await h.addAccount(server) // app password, imap.gmail.com
        await #expect(throws: MailError.invalidAccount("这个邮箱已经添加过了")) {
            _ = try await h.addGoogleAccount(server)
        }
    }

    @Test func failedProbeLeavesNothingBehind() async throws {
        let server = FakeIMAPServer(options: .init(username: "someone@gmail.com"))
        let h = try ServiceHarness(server)
        let stale = GoogleAuthorization(email: "someone@gmail.com", refreshToken: "rt",
                                        accessToken: AccessToken(value: "never-issued", expiresAt: Date().addingTimeInterval(3600)),
                                        scope: GoogleOAuthConfig.mailScope, clientID: FakeGoogleAuthServer.clientID)
        await #expect(throws: MailError.self) {
            _ = try await h.service.addGoogleAccount(stale, startSync: false)
        }
        #expect(await h.service.accounts().isEmpty)
        #expect(try await h.store.rowCount("folder") == 0)
    }

    @Test func missingMailScopeIsRefused() async throws {
        let server = FakeIMAPServer(options: .init(username: "someone@gmail.com"))
        let h = try ServiceHarness(server)
        let base = h.google.authorization()
        let limited = GoogleAuthorization(email: base.email, refreshToken: base.refreshToken, accessToken: base.accessToken,
                                          scope: "openid email", clientID: base.clientID)
        await #expect(throws: MailError.googleScopeMissing) {
            _ = try await h.service.addGoogleAccount(limited, startSync: false)
        }
        #expect(await h.service.accounts().isEmpty)
    }

    @Test func availabilityFollowsConfiguration() async throws {
        let server = FakeIMAPServer()
        #expect(try ServiceHarness(server).service.googleSignInAvailable)
        let hidden = try ServiceHarness(server, googleConfig: nil)
        #expect(!hidden.service.googleSignInAvailable)
        await #expect(throws: MailError.self) {
            _ = try await hidden.addGoogleAccount(server)
        }
    }

    @Test func completeSignInExchangesTheCode() async throws {
        let server = FakeIMAPServer(options: .init(username: "someone@gmail.com"))
        let h = try ServiceHarness(server)
        let request = GoogleAuthRequest(config: FakeGoogleAuthServer.config, loginHint: "someone@gmail.com")
        let auth = try await h.service.completeGoogleSignIn(code: "code", request: request)
        #expect(auth.email == "someone@gmail.com")
        let account = try await h.service.addGoogleAccount(auth, startSync: false)
        #expect(account.auth == .google)
    }
}
