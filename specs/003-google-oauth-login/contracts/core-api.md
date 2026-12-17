# Contract: MyMailCore 接口变化（003）

在 [002 core-api](../../002-triage-settings/contracts/core-api.md) 基础上新增或修改。登录窗口本身在应用层（见 [ui.md](./ui.md)），核心库只负责“构造请求 → 解析回调 → 换取/续期凭据 → 分类错误 → 用凭据收信”。

## 账号

```swift
public enum AuthMethod: String, Codable, Sendable { case password, google }

public struct Account {            // 新增字段
    public var auth: AuthMethod    // 已有账号迁移后为 .password
}
```

## 配置

```swift
public struct GoogleOAuthConfig: Sendable, Equatable {
    public let clientID: String
    public var redirectScheme: String { get }   // com.googleusercontent.apps.<id>
    public var redirectURI: String { get }      // <scheme>:/oauth2redirect
    public static let scopes: [String]          // ["https://mail.google.com/", "openid", "email"]

    /// 格式不对返回 nil（FR-222）
    public init?(clientID: String)
    /// MYMAIL_GOOGLE_CLIENT_ID → Info.plist InlookGoogleClientID → nil
    public static func load(bundle: Bundle = .main,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> GoogleOAuthConfig?
}
```

## 一次登录

```swift
/// 一次授权请求：包含 PKCE verifier 与 state，供应用层打开登录窗口后解析回调。
public struct GoogleAuthRequest: Sendable {
    public let url: URL                 // accounts.google.com/o/oauth2/v2/auth?...（含 login_hint、prompt=consent）
    public let callbackScheme: String
    public init(config: GoogleOAuthConfig, loginHint: String?,
                verifier: String = PKCE.makeVerifier(), state: String = PKCE.makeState())

    /// 回调地址 → 授权码。用户拒绝返回 nil；state 不符、缺 code → .googleSignInFailed；
    /// admin_policy_enforced / org_internal → .blockedByAdmin(domain: loginHint 的域名)
    public func authorizationCode(from callback: URL) throws(MailError) -> String?
}

public enum PKCE {
    public static func makeVerifier() -> String          // 43–128 位 base64url
    public static func challenge(for verifier: String) -> String   // S256
    public static func makeState() -> String
}

/// 与 Google 令牌接口打交道（换取、续期、撤销）。HTTP 经 MailEnvironment.http，可在测试中替换。
public struct GoogleOAuthClient: Sendable {
    public init(config: GoogleOAuthConfig, http: any HTTPClient, now: @escaping @Sendable () -> Date)
    /// 授权码 → GoogleAuthorization；缺 mail 权限 → .googleScopeMissing；无 refresh token / 无 email → .googleSignInFailed
    public func exchange(code: String, request: GoogleAuthRequest) async throws(MailError) -> GoogleAuthorization
    /// 续期；错误按 research.md R207 分类（invalid_grant → .reauthRequired(.revoked) 等；网络问题 → .cannotConnect/.timeout）
    public func refresh(_ grant: GoogleGrant) async throws(MailError) -> AccessToken
    /// 尽力撤销，失败不抛错
    public func revoke(_ grant: GoogleGrant) async
}

public struct GoogleAuthorization: Sendable {
    public let email: String; public let refreshToken: String
    public let accessToken: AccessToken; public let scope: String; public let clientID: String
}

public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}
public struct URLSessionHTTPClient: HTTPClient { public init() }   // ephemeral，不存 Cookie/缓存
```

## 凭据存储

```swift
public struct GoogleGrant: Codable, Sendable, Equatable {
    public var refreshToken: String; public var clientID: String
    public var email: String; public var scope: String; public var grantedAt: Date
}

public protocol GoogleGrantStore: Sendable {
    func setGrant(_ grant: GoogleGrant, for accountID: String) throws
    func grant(for accountID: String) -> GoogleGrant?
    func deleteGrant(for accountID: String)
}
public struct KeychainGoogleGrantStore: GoogleGrantStore { public init(service: String = "MyMail.GoogleOAuth") }
public final class InMemoryGoogleGrantStore: GoogleGrantStore { public init() }

public struct MailEnvironment {     // 新增
    public var http: any HTTPClient                 // 默认 URLSessionHTTPClient()
    public var googleGrants: any GoogleGrantStore   // 默认 KeychainGoogleGrantStore()
    public var googleConfig: GoogleOAuthConfig?     // 默认 GoogleOAuthConfig.load()
}
```

## 服务

```swift
extension MailService {
    /// 是否可以“用 Google 登录”（客户端已配置）
    public nonisolated var googleSignInAvailable: Bool { get }

    /// 用登录结果添加账号：先用 XOAUTH2 试连并发现文件夹，成功后写库和钥匙串，开始同步（FR-204）。
    /// 已存在 → .invalidAccount("这个邮箱已经添加过了")（FR-208）
    public func addGoogleAccount(_ authorization: GoogleAuthorization, startSync: Bool = true) async throws -> Account

    /// 重新登录（FR-213）或把密码账号改为 Google 登录（FR-219）。
    /// authorization.email 必须与账号邮箱一致，否则 .invalidAccount("你登录的是 X，不是 Y")。
    /// 保存新 GoogleGrant；若原为 .password 则改为 .google 并删除旧密码；关闭旧会话，清除失败状态，立即同步。
    public func reauthorize(_ accountID: String, with authorization: GoogleAuthorization) async throws

    /// removeAccount 对 Google 账号：额外删除 GoogleGrant，并在后台尝试撤销（FR-221）
}

extension MailError {
    case reauthRequired(ReauthReason)       // .revoked / .clientChanged / .rejectedByServer
    case blockedByAdmin(domain: String)
    case googleScopeMissing
    case googleSignInFailed(String)
    public var needsUserAction: Bool { get }
}
```

## IMAP

```swift
enum IMAPCredential: Sendable { case password(String), oauth(accessToken: String) }

extension IMAPConnection {
    /// AUTHENTICATE XOAUTH2（SASL-IR）。收到 "+" 挑战时解码 JSON、回空行、等待 NO，
    /// 抛 IMAPError.authChallenge(status: String?, text: String)。日志中隐藏参数。
    func authenticateXOAUTH2(user: String, accessToken: String) async throws
}

/// 每个 Google 账号一个；缓存 AccessToken，到期前 5 分钟续期；并发请求共享一次续期。
actor GoogleTokenProvider {
    func accessToken() async throws(MailError) -> String
    func invalidate()                    // IMAP 拒绝后强制下次续期
}
```

`AccountSession.connect()`：`auth == .google` 时取 access token 做 XOAUTH2；被拒 → `invalidate()` → 再试一次 → 仍被拒则按 R207 分类。`SyncEngine.session(for:)` 对 Google 账号查 `googleGrants`，缺失时报 `.reauthRequired(.revoked)` 而不是 `.credentialsMissing`。
