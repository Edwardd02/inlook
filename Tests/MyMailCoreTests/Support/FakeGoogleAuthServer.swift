import Foundation
@testable import MyMailCore

/// Scripted stand-in for Google's token and revoke endpoints (research.md R209).
/// Issued access tokens are reported through `onIssue` so a FakeIMAPServer can accept them.
final class FakeGoogleAuthServer: HTTPClient, @unchecked Sendable {
    enum Behavior: Sendable {
        /// Succeed and issue a new access token
        case issue
        /// HTTP error with an OAuth error body
        case oauthError(status: Int, error: String, description: String = "")
        /// Bare HTTP status (5xx, 429…)
        case status(Int)
        /// Transport failure
        case network(URLError.Code)
    }

    static let clientID = "1234567890-abcdefghij.apps.googleusercontent.com"
    static var config: GoogleOAuthConfig { GoogleOAuthConfig(clientID: clientID)! }

    private let lock = NSLock()
    private var _exchange: Behavior = .issue
    private var _refresh: Behavior = .issue
    private var _email: String
    private var _emailVerified = true
    private var _scope = "https://mail.google.com/ openid https://www.googleapis.com/auth/userinfo.email"
    private var _omitRefreshToken = false
    private var _expiresIn = 3600
    private var _delay: Duration = .zero
    private var _issued = 0
    private var _requests: [(path: String, form: [String: String])] = []
    var onIssue: (@Sendable (String) -> Void)?

    init(email: String = "user@example.com") { _email = email }

    // MARK: Script

    var exchangeBehavior: Behavior { get { lock.withLock { _exchange } } set { lock.withLock { _exchange = newValue } } }
    var refreshBehavior: Behavior { get { lock.withLock { _refresh } } set { lock.withLock { _refresh = newValue } } }
    var email: String { get { lock.withLock { _email } } set { lock.withLock { _email = newValue } } }
    var emailVerified: Bool { get { lock.withLock { _emailVerified } } set { lock.withLock { _emailVerified = newValue } } }
    var scope: String { get { lock.withLock { _scope } } set { lock.withLock { _scope = newValue } } }
    var omitRefreshToken: Bool { get { lock.withLock { _omitRefreshToken } } set { lock.withLock { _omitRefreshToken = newValue } } }
    var expiresIn: Int { get { lock.withLock { _expiresIn } } set { lock.withLock { _expiresIn = newValue } } }
    /// Delay before answering a refresh, to exercise concurrent callers.
    var delay: Duration { get { lock.withLock { _delay } } set { lock.withLock { _delay = newValue } } }

    // MARK: Observations

    var requests: [(path: String, form: [String: String])] { lock.withLock { _requests } }
    func count(grantType: String) -> Int { requests.filter { $0.form["grant_type"] == grantType }.count }
    var revokeCount: Int { requests.filter { $0.path == "/revoke" }.count }

    /// A ready-made sign-in result whose access token the IMAP server has already been told about.
    func authorization(email: String? = nil, now: Date = Date()) -> GoogleAuthorization {
        let token = issueToken()
        return GoogleAuthorization(email: (email ?? self.email).lowercased(), refreshToken: "rt-\(UUID().uuidString)",
                                   accessToken: AccessToken(value: token, expiresAt: now.addingTimeInterval(3600)),
                                   scope: GoogleOAuthConfig.mailScope + " openid email", clientID: Self.clientID)
    }

    // MARK: HTTPClient

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path ?? ""
        let form = Self.parseForm(request.httpBody ?? Data())
        lock.withLock { _requests.append((path, form)) }
        if path == "/revoke" { return reply(200, [:], request) }
        let behavior: Behavior
        switch form["grant_type"] {
        case "authorization_code": behavior = exchangeBehavior
        case "refresh_token":
            behavior = refreshBehavior
            let d = delay
            if d > .zero { try await Task.sleep(for: d) }
        default: return reply(400, ["error": "unsupported_grant_type"], request)
        }
        switch behavior {
        case .network(let code): throw URLError(code)
        case .status(let s): return reply(s, [:], request)
        case .oauthError(let s, let e, let d): return reply(s, ["error": e, "error_description": d], request)
        case .issue:
            var body: [String: Any] = ["access_token": issueToken(), "expires_in": expiresIn, "token_type": "Bearer", "scope": scope]
            if form["grant_type"] == "authorization_code" {
                if !omitRefreshToken { body["refresh_token"] = "rt-\(UUID().uuidString)" }
                body["id_token"] = Self.idToken(["email": email, "email_verified": emailVerified, "sub": "123"])
            }
            return reply(200, body, request)
        }
    }

    private func issueToken() -> String {
        let token = lock.withLock { () -> String in
            _issued += 1
            return "at-\(_issued)-\(UUID().uuidString.prefix(8))"
        }
        onIssue?(token)
        return token
    }

    private func reply(_ status: Int, _ body: [String: Any], _ request: URLRequest) -> (Data, HTTPURLResponse) {
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        return (data, response)
    }

    static func parseForm(_ data: Data) -> [String: String] {
        var out: [String: String] = [:]
        for pair in String(decoding: data, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            out[kv[0]] = kv[1].removingPercentEncoding ?? kv[1]
        }
        return out
    }

    static func idToken(_ claims: [String: Any]) -> String {
        func b64(_ d: Data) -> String { PKCE.base64URL(d) }
        let header = b64(Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8))
        let payload = b64((try? JSONSerialization.data(withJSONObject: claims)) ?? Data())
        return "\(header).\(payload).c2lnbmF0dXJl"
    }
}
