import Foundation

public struct MicrosoftOAuthConfig: Sendable, Equatable {
    public let clientID: String
    public static let consumerTenant = "9188040d-6c67-4c5b-b112-36a304b66dad"
    public static let imapScope = "https://outlook.office.com/IMAP.AccessAsUser.All"
    public static let smtpScope = "https://outlook.office.com/SMTP.Send"
    public static let scopes = ["openid", "profile", "email", "offline_access", imapScope, smtpScope]
    public var redirectURI: String { "msauth.local.inlook.app://auth" }
    public init?(clientID: String) {
        guard let id = UUID(uuidString: clientID.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.clientID = id.uuidString.lowercased()
    }
    public static func load(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> Self? {
        (environment["INLOOK_MICROSOFT_CLIENT_ID"] ?? bundle.object(forInfoDictionaryKey: "InlookMicrosoftClientID") as? String).flatMap(Self.init)
    }
}

public struct MicrosoftAuthRequest: Sendable {
    public let url: URL
    public let redirectURI: String
    public let clientID: String
    let verifier: String
    let state: String
    let nonce: String
    public init(config: MicrosoftOAuthConfig, loginHint: String?, state: String = PKCE.makeState(), nonce: String = PKCE.makeState()) {
        clientID = config.clientID; redirectURI = config.redirectURI
        self.state = state; self.nonce = nonce; verifier = PKCE.makeVerifier()
        var c = URLComponents(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize")!
        c.queryItems = ["client_id": clientID, "redirect_uri": redirectURI, "response_type": "code",
                        "response_mode": "query", "scope": MicrosoftOAuthConfig.scopes.joined(separator: " "),
                        "code_challenge": PKCE.challenge(for: verifier), "code_challenge_method": "S256",
                        "state": state, "nonce": nonce, "prompt": "select_account", "login_hint": loginHint ?? ""]
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        url = c.url!
    }
    public func authorizationCode(from url: URL) throws -> String? {
        guard url.absoluteString.hasPrefix(redirectURI + "?"), let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.fragment == nil else {
            throw MailError.microsoftSignInFailed(L10n.tr("登录回调地址不匹配"))
        }
        let items = c.queryItems ?? []
        guard Set(items.map(\.name)).count == items.count,
              items.first(where: { $0.name == "state" })?.value == state else {
            throw MailError.microsoftSignInFailed(L10n.tr("登录请求已过期或不匹配，请重试"))
        }
        let error = items.first { $0.name == "error" }?.value
        if let error {
            let description = items.first { $0.name == "error_description" }?.value ?? ""
            let codes = description.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if error == "access_denied", !codes.contains(where: { [65001, 90094, 53003, 53000, 50105].contains($0) }) { return nil }
            throw MicrosoftOAuthClient.classify(error: error, codes: codes)
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else { throw MailError.microsoftSignInFailed(L10n.tr("未收到授权码")) }
        return code
    }
}

public struct MicrosoftGrant: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var email: String
    public var identity: String
    public var tenant: String
    public var refreshToken: String
    public var clientID: String
    public var scope: String
    public var description: String { "MicrosoftGrant(***)" }
    public var debugDescription: String { description }
    static func key(_ id: String) -> String { "MicrosoftOAuth." + id }
    static func load(_ id: String, from store: any CredentialStore) -> Self? {
        store.password(for: key(id)).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }
    func save(_ id: String, to store: any CredentialStore) throws {
        try store.setPassword(String(decoding: JSONEncoder().encode(self), as: UTF8.self), for: Self.key(id))
    }
}

public struct MicrosoftAuthorization: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let grant: MicrosoftGrant
    public let token: AccessToken
    public var email: String { grant.email }
    public var description: String { "MicrosoftAuthorization(***)" }
    public var debugDescription: String { description }
}

public struct MicrosoftOAuthClient: Sendable {
    let config: MicrosoftOAuthConfig
    let http: any HTTPClient
    let now: @Sendable () -> Date
    static let tokenURL = URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/token")!
    static func permits(_ scope: String, _ permission: String) -> Bool {
        let name = permission.split(separator: "/").last!
        return scope.split(separator: " ").contains { $0 == permission || $0 == name }
    }
    func exchange(_ code: String, request: MicrosoftAuthRequest) async throws -> MicrosoftAuthorization {
        guard request.clientID == config.clientID else { throw MailError.microsoftSignInFailed(L10n.tr("登录配置已改变")) }
        let json = try await post(["grant_type": "authorization_code", "code": code, "redirect_uri": request.redirectURI,
                                   "code_verifier": request.verifier])
        guard let id = json["id_token"] as? String else { throw MailError.microsoftSignInFailed(L10n.tr("微软未返回身份信息")) }
        let identity = try Self.identity(from: id, request: request, now: now())
        guard let refresh = json["refresh_token"] as? String, !refresh.isEmpty else { throw MailError.microsoftSignInFailed(L10n.tr("未获得长期登录授权，请重新同意授权")) }
        let scope = json["scope"] as? String ?? ""
        guard Self.permits(scope, MicrosoftOAuthConfig.imapScope) else { throw MailError.microsoftAccessDenied(L10n.tr("没有获得 IMAP 收信权限，请重新授权或联系组织管理员")) }
        return MicrosoftAuthorization(grant: MicrosoftGrant(email: identity.email, identity: identity.id, tenant: identity.tenant,
                                       refreshToken: refresh, clientID: config.clientID, scope: scope), token: try token(json))
    }
    func refresh(_ grant: MicrosoftGrant) async throws -> MicrosoftAuthorization {
        guard grant.clientID == config.clientID else { throw MailError.microsoftReauth(L10n.tr("Microsoft 登录配置已改变")) }
        let json = try await post(["grant_type": "refresh_token", "refresh_token": grant.refreshToken,
                                   "scope": MicrosoftOAuthConfig.scopes.joined(separator: " ")])
        var updated = grant
        if let refresh = json["refresh_token"] as? String, !refresh.isEmpty { updated.refreshToken = refresh }
        if let scope = json["scope"] as? String { updated.scope = scope }
        guard Self.permits(updated.scope, MicrosoftOAuthConfig.imapScope) else { throw MailError.microsoftAccessDenied(L10n.tr("IMAP 收信权限已失效，请联系组织管理员")) }
        return MicrosoftAuthorization(grant: updated, token: try token(json))
    }
    private func token(_ json: [String: Any]) throws -> AccessToken {
        guard let token = json["access_token"] as? String, !token.isEmpty,
              let seconds = (json["expires_in"] as? NSNumber)?.doubleValue, seconds > 0 else { throw MailError.microsoftSignInFailed(L10n.tr("微软返回的访问凭据不完整")) }
        return AccessToken(value: token, expiresAt: now().addingTimeInterval(seconds))
    }
    private func post(_ fields: [String: String]) async throws -> [String: Any] {
        var fields = fields; fields["client_id"] = config.clientID
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = GoogleOAuthClient.formBody(fields)
        let data: Data; let response: HTTPURLResponse
        do { (data, response) = try await http.send(request) }
        catch { throw MailError.cannotConnect(host: "login.microsoftonline.com", underlying: L10n.tr("无法连接 Microsoft 登录服务，请检查网络")) }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if (200..<300).contains(response.statusCode) { return json }
        if response.statusCode == 429 || response.statusCode >= 500 { throw MailError.cannotConnect(host: "login.microsoftonline.com", underlying: L10n.tr("服务暂时不可用")) }
        throw Self.classify(error: json["error"] as? String ?? "", codes: json["error_codes"] as? [Int] ?? [])
    }
    static func classify(error: String, codes: [Int]) -> MailError {
        if codes.contains(where: { [65001, 90094, 53003, 53000, 50105].contains($0) }) {
            return .microsoftAccessDenied(L10n.tr("组织需要管理员批准，或组织策略阻止了此应用。请联系学校或公司的 IT 部门（\(codes.map(String.init).joined(separator: ", "))）"))
        }
        if ["invalid_grant", "interaction_required", "login_required", "consent_required"].contains(error) { return .microsoftReauth(L10n.tr("登录授权已失效或需要再次验证")) }
        if ["invalid_client", "unauthorized_client"].contains(error) { return .microsoftReauth(L10n.tr("请检查 Microsoft 客户端配置与支持的账号类型")) }
        if error == "temporarily_unavailable" || error == "server_error" { return .cannotConnect(host: "login.microsoftonline.com", underlying: L10n.tr("微软服务暂时不可用")) }
        return .microsoftSignInFailed(L10n.tr("请检查客户端配置、邮箱权限后重试"))
    }
    // Claims only from the HTTPS token endpoint, never from a browser-supplied token.
    static func identity(from token: String, request: MicrosoftAuthRequest, now: Date) throws -> (email: String, id: String, tenant: String) {
        guard let claims = GoogleOAuthClient.claims(ofIDToken: token),
              (claims["aud"] as? String)?.lowercased() == request.clientID,
              claims["nonce"] as? String == request.nonce,
              let expiry = claims["exp"] as? Double, expiry > now.timeIntervalSince1970,
              let tid = claims["tid"] as? String, UUID(uuidString: tid) != nil,
              claims["iss"] as? String == "https://login.microsoftonline.com/\(tid)/v2.0",
              let oid = claims["oid"] as? String, !oid.isEmpty,
              let email = (claims["email"] as? String ?? claims["preferred_username"] as? String)?.lowercased(), Mailbox.validEmail(email) else {
            throw MailError.microsoftSignInFailed(L10n.tr("无法确认登录身份或邮箱地址，请重新登录"))
        }
        return (email, tid.lowercased() + ":" + oid, tid.lowercased())
    }
}

actor MicrosoftTokenProvider {
    let accountID: String
    let client: MicrosoftOAuthClient?
    let credentials: any CredentialStore
    let now: @Sendable () -> Date
    var token: AccessToken?
    var renewal: Task<MicrosoftAuthorization, Error>?
    init(accountID: String, client: MicrosoftOAuthClient?, credentials: any CredentialStore, now: @escaping @Sendable () -> Date, initial: AccessToken? = nil) {
        self.accountID = accountID; self.client = client; self.credentials = credentials; self.now = now; token = initial
    }
    func invalidate() { token = nil }
    func accessToken() async throws -> String {
        if let token, token.isFresh(at: now()) { return token.value }
        if let renewal { return try await renewal.value.token.value }
        guard let client, let grant = MicrosoftGrant.load(accountID, from: credentials) else { throw MailError.microsoftReauth(L10n.tr("缺少 Microsoft 登录配置或授权")) }
        let credentials = self.credentials, accountID = self.accountID
        let task = Task {
            let result = try await client.refresh(grant)
            guard MicrosoftGrant.load(accountID, from: credentials) == grant else { throw MailError.microsoftReauth(L10n.tr("授权已更改，请重试")) }
            try result.grant.save(accountID, to: credentials)
            return result
        }
        renewal = task
        defer { renewal = nil }
        let result = try await task.value
        token = result.token
        return result.token.value
    }
}
