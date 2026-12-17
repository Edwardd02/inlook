import Foundation
import Testing
@testable import MyMailCore

/// research.md R204, R207; data-model.md AccessToken.expiresAt, GoogleGrant.clientID
@Suite("Google 登录：续期与失效分类")
struct GoogleTokenProviderTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { t } }
        func advance(_ s: TimeInterval) { lock.withLock { t += s } }
    }

    private func make(_ fake: FakeGoogleAuthServer, clock: Clock, grantClientID: String = FakeGoogleAuthServer.clientID,
                      config: GoogleOAuthConfig? = FakeGoogleAuthServer.config) throws -> GoogleTokenProvider {
        let grants = InMemoryGoogleGrantStore()
        try grants.setGrant(GoogleGrant(refreshToken: "rt", clientID: grantClientID, email: "a@gmail.com",
                                        scope: GoogleOAuthConfig.mailScope, grantedAt: clock.now), for: "acc")
        let client = config.map { GoogleOAuthClient(config: $0, http: fake, now: { clock.now }) }
        return GoogleTokenProvider(accountID: "acc", client: client, grants: grants, now: { clock.now })
    }

    @Test func cachesUntilFiveMinutesBeforeExpiry() async throws {
        let fake = FakeGoogleAuthServer()
        let clock = Clock()
        let p = try make(fake, clock: clock)
        let first = try await p.accessToken()
        #expect(try await p.accessToken() == first)
        #expect(fake.count(grantType: "refresh_token") == 1)
        clock.advance(3600 - 301)            // 5 min 1 s left: still fresh
        #expect(try await p.accessToken() == first)
        clock.advance(2)                     // under 5 min left: renew
        let second = try await p.accessToken()
        #expect(second != first)
        #expect(fake.count(grantType: "refresh_token") == 2)
        let form = try #require(fake.requests.last?.form)
        #expect(form["refresh_token"] == "rt")
        #expect(form["client_id"] == FakeGoogleAuthServer.clientID)
    }

    @Test func concurrentCallersShareOneRenewal() async throws {
        let fake = FakeGoogleAuthServer()
        fake.delay = .milliseconds(100)
        let p = try make(fake, clock: Clock())
        let tokens = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<10 { group.addTask { try? await p.accessToken() } }
            var out: [String?] = []
            for await t in group { out.append(t) }
            return out
        }
        #expect(Set(tokens).count == 1)
        #expect(tokens.allSatisfy { $0 != nil })
        #expect(fake.count(grantType: "refresh_token") == 1)
    }

    @Test func invalidateForcesRenewal() async throws {
        let fake = FakeGoogleAuthServer()
        let p = try make(fake, clock: Clock())
        let first = try await p.accessToken()
        await p.invalidate()
        #expect(try await p.accessToken() != first)
        #expect(fake.count(grantType: "refresh_token") == 2)
    }

    @Test func revokedGrantNeedsSignIn() async throws {
        let fake = FakeGoogleAuthServer()
        fake.refreshBehavior = .oauthError(status: 400, error: "invalid_grant", description: "Token has been expired or revoked.")
        let p = try make(fake, clock: Clock())
        await #expect(throws: MailError.reauthRequired(.revoked, detail: "invalid_grant: Token has been expired or revoked.")) {
            _ = try await p.accessToken()
        }
    }

    @Test func otherClientNeedsSignIn() async throws {
        let fake = FakeGoogleAuthServer()
        let p = try make(fake, clock: Clock(), grantClientID: "111-old.apps.googleusercontent.com")
        await #expect(throws: MailError.reauthRequired(.clientChanged, detail: "保存的登录来自另一个 Google 登录客户端")) {
            _ = try await p.accessToken()
        }
        #expect(fake.requests.isEmpty)

        fake.refreshBehavior = .oauthError(status: 401, error: "unauthorized_client")
        let q = try make(fake, clock: Clock())
        do { _ = try await q.accessToken(); Issue.record("expected failure") } catch {
            if case .reauthRequired(.clientChanged, _) = error {} else { Issue.record("\(error)") }
        }
    }

    @Test func missingConfigurationOrGrant() async throws {
        let fake = FakeGoogleAuthServer()
        let noConfig = try make(fake, clock: Clock(), config: nil)
        do { _ = try await noConfig.accessToken(); Issue.record("expected failure") } catch {
            #expect(error.needsUserAction)
        }
        let empty = GoogleTokenProvider(accountID: "nobody", client: GoogleOAuthClient(config: FakeGoogleAuthServer.config, http: fake),
                                        grants: InMemoryGoogleGrantStore(), now: { Date() })
        await #expect(throws: MailError.reauthRequired(.revoked, detail: "钥匙串中找不到 Google 登录授权")) {
            _ = try await empty.accessToken()
        }
    }

    /// SC-205: network trouble is never reported as "sign in again".
    @Test(arguments: [FakeGoogleAuthServer.Behavior.network(.notConnectedToInternet), .network(.timedOut),
                      .status(500), .status(503), .status(429)])
    func temporaryFailuresAreNotReauth(_ behavior: FakeGoogleAuthServer.Behavior) async throws {
        let fake = FakeGoogleAuthServer()
        fake.refreshBehavior = behavior
        let p = try make(fake, clock: Clock())
        do {
            _ = try await p.accessToken()
            Issue.record("expected failure")
        } catch {
            #expect(!error.needsUserAction, "\(error)")
            switch error {
            case .cannotConnect, .timeout: break
            default: Issue.record("unexpected \(error)")
            }
        }
        // Once the network is back, the same provider recovers.
        fake.refreshBehavior = .issue
        #expect(!(try await p.accessToken()).isEmpty)
    }
}
