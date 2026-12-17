import Foundation
import Testing
@testable import MyMailCore

/// research.md R202, R206; data-model.md GoogleOAuthConfig
@Suite("Google 登录：配置与授权请求")
struct GoogleOAuthTests {
    let id = "1234567890-abcdefghij.apps.googleusercontent.com"

    @Test func clientIDFormatAndDerivedRedirect() throws {
        let config = try #require(GoogleOAuthConfig(clientID: "  \(id)\n"))
        #expect(config.clientID == id)
        #expect(config.redirectScheme == "com.googleusercontent.apps.1234567890-abcdefghij")
        #expect(config.redirectURI == "com.googleusercontent.apps.1234567890-abcdefghij:/oauth2redirect")
        #expect(GoogleOAuthConfig.scopes == ["https://mail.google.com/", "openid", "email"])

        for bad in ["", "abc", "1234567890-abc.apps.example.com", "-abc.apps.googleusercontent.com",
                    "12ab-xyz.apps.googleusercontent.com", "123-.apps.googleusercontent.com", "123-ab_c.apps.googleusercontent.com"] {
            #expect(GoogleOAuthConfig(clientID: bad) == nil, "\(bad)")
        }
    }

    @Test func environmentOverridesInfoPlistAndMissingMeansHidden() {
        let other = "987-zyx.apps.googleusercontent.com"
        #expect(GoogleOAuthConfig.load(bundle: .main, environment: ["MYMAIL_GOOGLE_CLIENT_ID": other])?.clientID == other)
        #expect(GoogleOAuthConfig.load(bundle: .main, environment: ["MYMAIL_GOOGLE_CLIENT_ID": "nonsense"]) == nil)
        // The test bundle has no InlookGoogleClientID.
        #expect(GoogleOAuthConfig.load(bundle: .main, environment: [:]) == nil)
    }

    @Test func pkceMatchesRFC7636Example() {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let v = PKCE.makeVerifier()
        #expect(v.count == 43)
        #expect(v.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        #expect(PKCE.makeVerifier() != v)
        #expect(PKCE.makeState() != PKCE.makeState())
    }

    @Test func authorizationURLCarriesEverythingGoogleNeeds() throws {
        let config = try #require(GoogleOAuthConfig(clientID: id))
        let request = GoogleAuthRequest(config: config, loginHint: " Someone@Brown.edu ", verifier: "v" + String(repeating: "x", count: 42), state: "st")
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(request.url.host == "accounts.google.com")
        #expect(items["client_id"] == id)
        #expect(items["redirect_uri"] == config.redirectURI)
        #expect(items["response_type"] == "code")
        #expect(items["scope"] == "https://mail.google.com/ openid email")
        #expect(items["code_challenge"] == PKCE.challenge(for: request.verifier))
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["state"] == "st")
        #expect(items["prompt"] == "consent")
        #expect(items["access_type"] == "offline")
        #expect(items["login_hint"] == "someone@brown.edu")
        #expect(request.callbackScheme == config.redirectScheme)
        #expect(items["client_secret"] == nil)
    }

    @Test func callbackParsing() throws {
        let config = try #require(GoogleOAuthConfig(clientID: id))
        let request = GoogleAuthRequest(config: config, loginHint: "a@gmail.com", state: "good")
        let base = config.redirectURI
        #expect(try request.authorizationCode(from: URL(string: "\(base)?state=good&code=4%2F0Abc&scope=x")!) == "4/0Abc")
        // The user declined: back to the form, no error (FR-206).
        #expect(try request.authorizationCode(from: URL(string: "\(base)?error=access_denied&state=good")!) == nil)
        #expect(throws: MailError.googleSignInFailed("state 不一致")) {
            try request.authorizationCode(from: URL(string: "\(base)?state=evil&code=abc")!)
        }
        #expect(throws: MailError.googleSignInFailed("回调中没有授权码")) {
            try request.authorizationCode(from: URL(string: "\(base)?state=good")!)
        }
    }
}
