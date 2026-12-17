import Foundation
import Testing
@testable import MyMailCore

/// US3: the organisation's admin blocks inlook (FR-215, FR-216, research.md R207).
@Suite("被管理员拦截")
struct BlockedByAdminTests {
    let expected = MailError.blockedByAdmin(domain: "brown.edu", detail: "")

    private func isBlocked(_ e: MailError, _ domain: String = "brown.edu") -> Bool {
        if case .blockedByAdmin(let d, _) = e { return d == domain }
        return false
    }

    @Test(arguments: ["admin_policy_enforced", "org_internal"])
    func callbackError(_ code: String) throws {
        let request = GoogleAuthRequest(config: FakeGoogleAuthServer.config, loginHint: "someone@brown.edu", state: "s")
        do {
            _ = try request.authorizationCode(from: URL(string: "\(FakeGoogleAuthServer.config.redirectURI)?error=\(code)&state=s")!)
            Issue.record("expected failure")
        } catch {
            #expect(isBlocked(error))
            #expect(error.userMessage == "brown.edu 的管理员不允许 inlook 访问邮件")
        }
    }

    @Test func tokenEndpointDuringRefresh() async throws {
        let fake = FakeGoogleAuthServer()
        let client = GoogleOAuthClient(config: FakeGoogleAuthServer.config, http: fake)
        let grant = GoogleGrant(refreshToken: "rt", clientID: FakeGoogleAuthServer.clientID, email: "someone@brown.edu",
                                scope: GoogleOAuthConfig.mailScope, grantedAt: Date())
        fake.refreshBehavior = .oauthError(status: 400, error: "admin_policy_enforced")
        do { _ = try await client.refresh(grant); Issue.record("expected failure") } catch { #expect(isBlocked(error)) }

        fake.refreshBehavior = .oauthError(status: 400, error: "invalid_grant", description: "admin_policy_enforced: blocked by admin")
        do { _ = try await client.refresh(grant); Issue.record("expected failure") } catch { #expect(isBlocked(error)) }
    }

    @Test func imapRefusalForGoogleAccount() async throws {
        let server = FakeIMAPServer(options: .init(username: "someone@brown.edu"))
        let h = try ServiceHarness(server)
        let account = try await h.addGoogleAccount(server)
        server.options.oauthNoText = "[ALERT] IMAP access is disabled for your domain. Please contact your domain administrator for questions about this feature. (Failure)"
        await h.service.engine.resetSession(account.id)
        await h.service.syncNow(account.id)
        guard case .failed(let e) = await h.service.status(account.id).state else { Issue.record("not failed"); return }
        #expect(isBlocked(e))
        #expect(e.needsUserAction)
    }

    @Test func sameExplanationWhenAddingAndWhenSyncing() async throws {
        let server = FakeIMAPServer(options: .init(username: "someone@brown.edu"))
        server.options.oauthNoText = "[ALERT] IMAP access is disabled for your domain. Please contact your domain administrator (Failure)"
        let h = try ServiceHarness(server)
        do {
            _ = try await h.addGoogleAccount(server)
            Issue.record("expected failure")
        } catch let e as MailError {
            #expect(isBlocked(e))
            #expect(e.userMessage == expected.userMessage)
            #expect(e.advice == expected.advice)
        }
    }

    @Test func passwordLoginRefusedByAdminToo() {
        let e = MailError.loginRefused("[ALERT] IMAP access is disabled for your domain. Please contact your domain administrator",
                                       provider: "gmail", email: "someone@brown.edu")
        #expect(isBlocked(e))
        // Ordinary wrong passwords stay what they were.
        #expect(MailError.loginRefused("[AUTHENTICATIONFAILED] Invalid credentials (Failure)", provider: "gmail", email: "a@gmail.com")
                == .authenticationFailed(serverMessage: "[AUTHENTICATIONFAILED] Invalid credentials (Failure)", provider: "gmail"))
    }
}
