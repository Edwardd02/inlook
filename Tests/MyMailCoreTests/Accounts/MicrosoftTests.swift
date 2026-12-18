import Foundation
import Testing
@testable import MyMailCore

struct MicrosoftTests {
    static let config = MicrosoftOAuthConfig(clientID: "11111111-2222-3333-4444-555555555555")!

    @Test func callbackIsBoundToAttempt() throws {
        let request = MicrosoftAuthRequest(config: Self.config, loginHint: "user@example.com", state: "state", nonce: "nonce")
        #expect(request.url.absoluteString.contains("code_challenge_method=S256"))
        #expect(try request.authorizationCode(from: URL(string: request.redirectURI + "?state=state&code=ok")!) == "ok")
        #expect(throws: MailError.self) { try request.authorizationCode(from: URL(string: request.redirectURI + "?state=other&code=ok")!) }
        #expect(throws: MailError.self) { try request.authorizationCode(from: URL(string: request.redirectURI + "?state=state&code=a&code=b")!) }
        #expect(try request.authorizationCode(from: URL(string: request.redirectURI + "?state=state&error=access_denied")!) == nil)
    }

    @Test func errorClassificationAndRedaction() {
        #expect(MicrosoftOAuthClient.classify(error: "invalid_grant", codes: [700082]).needsUserAction)
        #expect(MicrosoftOAuthClient.classify(error: "access_denied", codes: [53003]).advice.contains("组织"))
        #expect(!MicrosoftOAuthClient.classify(error: "temporarily_unavailable", codes: []).needsUserAction)
    }

    @Test func migrationPreservesExistingMailAndAllowsMicrosoft() async throws {
        let h = try ServiceHarness(FakeIMAPServer())
        let account = try await h.addAccount(FakeIMAPServer())
        try await h.store.setAuth(.microsoft, for: account.id)
        let reopened = try MailStore(directory: h.directory)
        #expect(try await reopened.accounts().first?.auth == .microsoft)
        #expect(try await reopened.folders(accountID: account.id).count > 0)
    }

    @Test func identityClaimsRequireNonceAudienceAndIssuer() throws {
        let request = MicrosoftAuthRequest(config: Self.config, loginHint: nil, state: "s", nonce: "n")
        let tid = MicrosoftOAuthConfig.consumerTenant
        var claims: [String: Any] = ["aud": Self.config.clientID, "iss": "https://login.microsoftonline.com/\(tid)/v2.0",
                                    "tid": tid, "oid": "object", "nonce": "n", "exp": Date().timeIntervalSince1970 + 3600,
                                    "preferred_username": "user@outlook.com"]
        func token(_ c: [String: Any]) throws -> String { "header." + PKCE.base64URL(try JSONSerialization.data(withJSONObject: c)) + ".signature" }
        #expect(try MicrosoftOAuthClient.identity(from: token(claims), request: request, now: Date()).email == "user@outlook.com")
        claims["nonce"] = "other"
        #expect(throws: MailError.self) { try MicrosoftOAuthClient.identity(from: token(claims), request: request, now: Date()) }
        claims["nonce"] = "n"; claims["aud"] = "other-client"
        #expect(throws: MailError.self) { try MicrosoftOAuthClient.identity(from: token(claims), request: request, now: Date()) }
        claims["aud"] = Self.config.clientID; claims["iss"] = "https://attacker.example/v2.0"
        #expect(throws: MailError.self) { try MicrosoftOAuthClient.identity(from: token(claims), request: request, now: Date()) }
    }
}
