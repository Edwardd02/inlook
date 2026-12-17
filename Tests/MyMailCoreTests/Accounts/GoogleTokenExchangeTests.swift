import Foundation
import Testing
@testable import MyMailCore

/// research.md R202–R203; data-model.md GoogleAuthorization
@Suite("Google 登录：换取凭据")
struct GoogleTokenExchangeTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func setup(_ email: String = "Someone@Brown.edu") -> (FakeGoogleAuthServer, GoogleOAuthClient, GoogleAuthRequest) {
        let fake = FakeGoogleAuthServer(email: email)
        let config = FakeGoogleAuthServer.config
        let fixed = now
        let client = GoogleOAuthClient(config: config, http: fake, now: { fixed })
        return (fake, client, GoogleAuthRequest(config: config, loginHint: email, verifier: "verifier-123", state: "s"))
    }

    @Test func exchangeSendsPKCEAndNoSecret() async throws {
        let (fake, client, request) = setup()
        let auth = try await client.exchange(code: "the-code", request: request)
        let form = try #require(fake.requests.first?.form)
        #expect(fake.requests.first?.path == "/token")
        #expect(form["grant_type"] == "authorization_code")
        #expect(form["code"] == "the-code")
        #expect(form["code_verifier"] == "verifier-123")
        #expect(form["client_id"] == FakeGoogleAuthServer.clientID)
        #expect(form["redirect_uri"] == FakeGoogleAuthServer.config.redirectURI)
        #expect(form["client_secret"] == nil)

        #expect(auth.email == "someone@brown.edu")             // GoogleAuthorization.email, lowercased
        #expect(auth.refreshToken.hasPrefix("rt-"))            // GoogleAuthorization.refreshToken
        #expect(auth.accessToken.expiresAt == now.addingTimeInterval(3600)) // GoogleAuthorization.accessToken
        #expect(auth.scope.contains("https://mail.google.com/")) // GoogleAuthorization.scope
        #expect(auth.clientID == FakeGoogleAuthServer.clientID) // GoogleAuthorization.clientID
        #expect(!"\(auth)".contains(auth.refreshToken))
        #expect(!"\(auth.accessToken)".contains(auth.accessToken.value))
    }

    @Test func unverifiedEmailIsRejected() async {
        let (fake, client, request) = setup()
        fake.emailVerified = false
        await #expect(throws: MailError.googleSignInFailed("Google 账号的邮箱地址尚未验证")) {
            _ = try await client.exchange(code: "c", request: request)
        }
    }

    @Test func missingRefreshTokenFails() async {
        let (fake, client, request) = setup()
        fake.omitRefreshToken = true
        await #expect(throws: MailError.googleSignInFailed("Google 没有返回长期登录凭据")) {
            _ = try await client.exchange(code: "c", request: request)
        }
    }

    @Test func uncheckedMailPermissionIsExplained() async {
        let (fake, client, request) = setup()
        fake.scope = "openid https://www.googleapis.com/auth/userinfo.email"
        await #expect(throws: MailError.googleScopeMissing) {
            _ = try await client.exchange(code: "c", request: request)
        }
    }

    @Test func badCodeIsASignInFailureAndNetworkIsTemporary() async {
        let (fake, client, request) = setup()
        fake.exchangeBehavior = .oauthError(status: 400, error: "invalid_request", description: "Malformed auth code.")
        await #expect(throws: MailError.googleSignInFailed("invalid_request: Malformed auth code.")) {
            _ = try await client.exchange(code: "c", request: request)
        }
        fake.exchangeBehavior = .network(.notConnectedToInternet)
        do {
            _ = try await client.exchange(code: "c", request: request)
            Issue.record("expected failure")
        } catch {
            #expect(!error.needsUserAction)
            if case .cannotConnect(let host, _) = error { #expect(host == "oauth2.googleapis.com") } else { Issue.record("\(error)") }
        }
    }
}
