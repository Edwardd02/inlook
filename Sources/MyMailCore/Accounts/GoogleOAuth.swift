import CryptoKit
import Foundation

// Google sign-in (spec 003, research.md R201–R207). Everything here is UI-free and testable;
// the system sign-in window lives in the app target.

// MARK: - HTTP

/// The only way the core library talks HTTP; tests substitute a scripted fake (research.md R209).
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Ephemeral session: no cookies, no cache on disk.
public struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    public init(timeout: TimeInterval = 30) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

// MARK: - Configuration

/// The OAuth client the user created in Google Cloud (data-model.md GoogleOAuthConfig).
public struct GoogleOAuthConfig: Sendable, Equatable {
    /// data-model.md GoogleOAuthConfig.clientID: `<digits>-<letters/digits>.apps.googleusercontent.com`
    public let clientID: String

    /// data-model.md GoogleOAuthConfig.scopes. IMAP only accepts the full mail scope.
    public static let scopes = [mailScope, "openid", "email"]
    public static let mailScope = "https://mail.google.com/"
    static let suffix = ".apps.googleusercontent.com"

    public init?(clientID raw: String) {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.hasSuffix(Self.suffix) else { return nil }
        let parts = id.dropLast(Self.suffix.count).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty, parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
              !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        clientID = id
    }

    /// data-model.md GoogleOAuthConfig.redirectScheme: the reversed client ID Google registers for iOS-type clients.
    public var redirectScheme: String { "com.googleusercontent.apps." + clientID.dropLast(Self.suffix.count) }

    /// data-model.md GoogleOAuthConfig.redirectURI
    public var redirectURI: String { redirectScheme + ":/oauth2redirect" }

    /// MYMAIL_GOOGLE_CLIENT_ID → Info.plist InlookGoogleClientID → nil (FR-222, research.md R206).
    public static func load(bundle: Bundle = .main,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> GoogleOAuthConfig? {
        if let value = environment["MYMAIL_GOOGLE_CLIENT_ID"], !value.isEmpty { return GoogleOAuthConfig(clientID: value) }
        if let value = bundle.object(forInfoDictionaryKey: "InlookGoogleClientID") as? String { return GoogleOAuthConfig(clientID: value) }
        return nil
    }
}

// MARK: - PKCE

public enum PKCE {
    /// 32 random bytes → 43 base64url characters (RFC 7636 §4.1).
    public static func makeVerifier() -> String { base64URL(randomBytes(32)) }

    /// S256: base64url(SHA-256(verifier)).
    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func makeState() -> String { base64URL(randomBytes(24)) }

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Tokens

/// A short-lived token; memory only (data-model.md AccessToken).
public struct AccessToken: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// data-model.md AccessToken.value — never persisted or logged
    public let value: String
    /// data-model.md AccessToken.expiresAt
    public let expiresAt: Date

    public init(value: String, expiresAt: Date) {
        self.value = value
        self.expiresAt = expiresAt
    }

    /// Renew when less than five minutes remain (data-model.md AccessToken.expiresAt).
    public func isFresh(at now: Date) -> Bool { expiresAt.timeIntervalSince(now) > 5 * 60 }

    public var description: String { "AccessToken(***, expires \(expiresAt))" }
    public var debugDescription: String { description }
}

/// What one completed sign-in produced (data-model.md GoogleAuthorization).
public struct GoogleAuthorization: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// data-model.md GoogleAuthorization.email — the account the user actually signed in to, lowercased
    public let email: String
    /// data-model.md GoogleAuthorization.refreshToken
    public let refreshToken: String
    /// data-model.md GoogleAuthorization.accessToken
    public let accessToken: AccessToken
    /// data-model.md GoogleAuthorization.scope — what Google actually granted
    public let scope: String
    /// data-model.md GoogleAuthorization.clientID
    public let clientID: String

    public init(email: String, refreshToken: String, accessToken: AccessToken, scope: String, clientID: String) {
        self.email = email
        self.refreshToken = refreshToken
        self.accessToken = accessToken
        self.scope = scope
        self.clientID = clientID
    }

    /// The part that is kept in the Keychain.
    public func grant(at date: Date) -> GoogleGrant {
        GoogleGrant(refreshToken: refreshToken, clientID: clientID, email: email, scope: scope, grantedAt: date)
    }

    public var description: String { "GoogleAuthorization(\(email), ***)" }
    public var debugDescription: String { description }
}

// MARK: - Authorization request

/// One authorization attempt: the URL to open and what is needed to check the callback (research.md R202).
public struct GoogleAuthRequest: Sendable {
    public static let endpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!

    public let url: URL
    public let callbackScheme: String
    public let redirectURI: String
    public let clientID: String
    public let loginHint: String?
    let verifier: String
    let state: String

    public init(config: GoogleOAuthConfig, loginHint: String?,
                verifier: String = PKCE.makeVerifier(), state: String = PKCE.makeState()) {
        let hint = loginHint?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var components = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: GoogleOAuthConfig.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        if let hint, !hint.isEmpty { items.append(URLQueryItem(name: "login_hint", value: hint)) }
        components.queryItems = items
        url = components.url!
        callbackScheme = config.redirectScheme
        redirectURI = config.redirectURI
        clientID = config.clientID
        self.loginHint = (hint?.isEmpty ?? true) ? nil : hint
        self.verifier = verifier
        self.state = state
    }

    /// An external URL may come from any app or an older browser tab, including error redirects.
    public func matchesCallback(_ callback: URL) -> Bool {
        guard callback.absoluteString.hasPrefix(redirectURI + "?"),
              let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              components.fragment == nil else { return false }
        let states = components.queryItems?.filter { $0.name == "state" }
        return states?.count == 1 && states?.first?.value == state
    }

    /// The authorization code from the callback; nil when the user declined (FR-206).
    public func authorizationCode(from callback: URL) throws(MailError) -> String? {
        guard matchesCallback(callback) else { throw .googleSignInFailed(L10n.tr("state 不一致")) }
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false) else {
            throw .googleSignInFailed(L10n.tr("回调地址无法解析"))
        }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
        if let error = query["error"] {
            let description = query["error_description"] ?? ""
            if error == "access_denied" { return nil }
            throw GoogleOAuthClient.classify(error: error, description: description, domain: Self.domain(of: loginHint))
        }
        guard let code = query["code"], !code.isEmpty else { throw .googleSignInFailed(L10n.tr("回调中没有授权码")) }
        return code
    }

    static func domain(of email: String?) -> String {
        guard let email, let at = email.lastIndex(of: "@") else { return L10n.tr("你所在组织") }
        let domain = email[email.index(after: at)...]
        return domain.isEmpty ? L10n.tr("你所在组织") : String(domain)
    }
}

// MARK: - Token endpoint

/// Exchanges, renews and revokes grants at Google's token endpoint (research.md R202–R204, R207).
public struct GoogleOAuthClient: Sendable {
    public static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    public static let revokeURL = URL(string: "https://oauth2.googleapis.com/revoke")!
    static let host = "oauth2.googleapis.com"

    public let config: GoogleOAuthConfig
    let http: any HTTPClient
    let now: @Sendable () -> Date

    public init(config: GoogleOAuthConfig, http: any HTTPClient, now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.http = http
        self.now = now
    }

    /// Authorization code → GoogleAuthorization (FR-204, FR-205, FR-207).
    public func exchange(code: String, request: GoogleAuthRequest) async throws(MailError) -> GoogleAuthorization {
        let started = now()
        let json = try await post([
            "grant_type": "authorization_code",
            "code": code,
            "client_id": request.clientID,
            "redirect_uri": request.redirectURI,
            "code_verifier": request.verifier,
        ], domain: GoogleAuthRequest.domain(of: request.loginHint))
        let access = try Self.accessToken(from: json, fetchedAt: started)
        guard let refresh = json["refresh_token"] as? String, !refresh.isEmpty else {
            throw .googleSignInFailed(L10n.tr("Google 没有返回长期登录凭据"))
        }
        let scope = json["scope"] as? String ?? ""
        guard Self.grants(scope, GoogleOAuthConfig.mailScope) else { throw .googleScopeMissing }
        guard let idToken = json["id_token"] as? String, let claims = Self.claims(ofIDToken: idToken),
              let email = (claims["email"] as? String)?.lowercased(), !email.isEmpty else {
            throw .googleSignInFailed(L10n.tr("Google 没有返回邮箱地址"))
        }
        guard Self.isTrue(claims["email_verified"]) else { throw .googleSignInFailed(L10n.tr("Google 账号的邮箱地址尚未验证")) }
        return GoogleAuthorization(email: email, refreshToken: refresh, accessToken: access,
                                   scope: scope, clientID: request.clientID)
    }

    /// A fresh access token for a saved grant (FR-209, FR-211).
    public func refresh(_ grant: GoogleGrant) async throws(MailError) -> AccessToken {
        guard grant.clientID == config.clientID else {
            throw .reauthRequired(.clientChanged, detail: L10n.tr("保存的登录来自另一个 Google 登录客户端"))
        }
        let started = now()
        let json = try await post([
            "grant_type": "refresh_token",
            "refresh_token": grant.refreshToken,
            "client_id": config.clientID,
        ], domain: GoogleAuthRequest.domain(of: grant.email))
        return try Self.accessToken(from: json, fetchedAt: started)
    }

    /// Best effort (FR-221): failures are ignored.
    public func revoke(_ grant: GoogleGrant) async {
        var request = URLRequest(url: Self.revokeURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody(["token": grant.refreshToken])
        _ = try? await http.send(request)
    }

    // MARK: Helpers

    private func post(_ form: [String: String], domain: String) async throws(MailError) -> [String: Any] {
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formBody(form)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.send(request)
        } catch {
            throw Self.transportError(error)
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if (200..<300).contains(response.statusCode) { return json }
        // Google being unavailable is temporary, never "sign in again" (SC-205).
        if response.statusCode >= 500 || response.statusCode == 429 {
            throw .cannotConnect(host: Self.host, underlying: "HTTP \(response.statusCode)")
        }
        let error = json["error"] as? String ?? "HTTP \(response.statusCode)"
        throw Self.classify(error: error, description: json["error_description"] as? String ?? "", domain: domain)
    }

    /// research.md R207: what an OAuth error means for the user.
    static func classify(error: String, description: String, domain: String) -> MailError {
        let detail = description.isEmpty ? error : "\(error): \(description)"
        let lowered = (error + " " + description).lowercased()
        if lowered.contains("admin_policy_enforced") || lowered.contains("org_internal") {
            return .blockedByAdmin(domain: domain, detail: detail)
        }
        switch error {
        case "invalid_grant": return .reauthRequired(.revoked, detail: detail)
        case "invalid_client", "unauthorized_client": return .reauthRequired(.clientChanged, detail: detail)
        case "invalid_scope": return .googleScopeMissing
        default: return .googleSignInFailed(detail)
        }
    }

    static func transportError(_ error: Error) -> MailError {
        if let url = error as? URLError, url.code == .timedOut { return .timeout }
        return .cannotConnect(host: host, underlying: (error as NSError).localizedDescription)
    }

    static func accessToken(from json: [String: Any], fetchedAt: Date) throws(MailError) -> AccessToken {
        guard let value = json["access_token"] as? String, !value.isEmpty else {
            throw .googleSignInFailed(L10n.tr("Google 没有返回访问凭据"))
        }
        let seconds = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        return AccessToken(value: value, expiresAt: fetchedAt.addingTimeInterval(seconds))
    }

    static func grants(_ scope: String, _ wanted: String) -> Bool {
        scope.split(separator: " ").contains { $0 == wanted }
    }

    /// The payload of an ID token received directly from the token endpoint over TLS (OIDC Core §3.1.3.7).
    static func claims(ofIDToken token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func isTrue(_ value: Any?) -> Bool {
        switch value {
        case let b as Bool: b
        case let s as String: s.lowercased() == "true"
        case let n as NSNumber: n.boolValue
        default: false
        }
    }

    static func formBody(_ form: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = form.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
        return Data(body.utf8)
    }
}
