# Research: inlook 第三轮——用 Google 账号正常登录

所有决定都以“不引入第三方依赖、不经过第三方服务器、核心逻辑可在测试里完整模拟”为前提（宪法 II、V）。

## R201 登录页面：系统安全登录窗口 + 自定义回调地址

- **Decision**: 用 `AuthenticationServices` 的 `ASWebAuthenticationSession` 打开 Google 授权页面；回调使用 Google“iOS”类型客户端自带的反向客户端 ID 地址 `com.googleusercontent.apps.<ID>:/oauth2redirect`，通过 `ASWebAuthenticationSession.Callback.customScheme(_:)`（macOS 14.4+）截获。`prefersEphemeralWebBrowserSession = false`，以便沿用 Safari 中已登录的学校单点登录状态。
- **Rationale**: Google 禁止在应用内嵌网页里登录（`disallowed_useragent`），系统登录窗口是 Apple 和 Google 都推荐的方式；它天然支持单点登录、两步验证、通行密钥（FR-202）。自定义地址的回调由系统直接交回本应用，不需要在本机开 HTTP 端口，也不需要在 Info.plist 注册 URL 类型。“iOS”类型客户端没有客户端密钥，适合安装在用户电脑上的应用。
- **Alternatives considered**:
  - 本机回环地址（`http://127.0.0.1:port`）+“桌面应用”类型客户端：需要在本机临时监听端口，并且 Google 会下发一个并不保密的“客户端密钥”；系统窗口无法直接截获回环地址，只能改用默认浏览器 + 本地服务器，流程更长。
  - 应用内 WKWebView：被 Google 拒绝。
  - Google 官方 GoogleSignIn SDK：引入第三方依赖，且只解决登录这一步。

## R202 授权请求：PKCE + state + 预填邮箱

- **Decision**: 授权地址 `https://accounts.google.com/o/oauth2/v2/auth`，参数 `client_id`、`redirect_uri`、`response_type=code`、`scope`（见 R203）、`code_challenge`（S256）、`code_challenge_method=S256`、`state`（32 字节随机）、`login_hint=<用户输入的邮箱>`、`prompt=consent`、`access_type=offline`。回调必须校验 `state`；带 `error=` 的回调按 R207 分类。用授权码到 `https://oauth2.googleapis.com/token` 换取凭据（`grant_type=authorization_code`、`code_verifier`、无客户端密钥）。
- **Rationale**: PKCE 是公共客户端的标准做法，防止授权码被截获后冒用。`prompt=consent` 保证每次都会返回长期凭据（refresh token），重新登录时也能拿到新的。`login_hint` 满足 FR-203。
- **Alternatives considered**: 不带 `prompt=consent`——重新授权时 Google 可能不再返回 refresh token，导致“重新登录”后仍无法续期。

## R203 权限范围与账号确认

- **Decision**: 申请 `https://mail.google.com/ openid email`。换取凭据时 Google 同时返回 `id_token`（JWT）和实际授予的 `scope`。
  - 用 `id_token` 载荷中的 `email`（及 `email_verified`）确定用户实际登录的账号，用于 FR-205（地址不一致）和 FR-208（重复）。`id_token` 直接来自 Google 令牌接口（TLS），按 OpenID Connect 规范可不验签，只解析载荷。
  - 若返回的 `scope` 中没有 `https://mail.google.com/`（用户在细分授权页面取消勾选），视为 FR-207 的“缺少必需权限”。
- **Rationale**: IMAP 只接受 `https://mail.google.com/`（Google 不提供只读 IMAP 权限，`gmail.readonly` 仅适用于 Gmail API）。
- **Alternatives considered**: 改用 Gmail API + `gmail.readonly`——同样属于受限范围，还要重写整套同步，收益为零。

## R204 授权凭据的存放与续期

- **Decision**:
  - 钥匙串中新增服务名 `MyMail.GoogleOAuth`，按账号 ID 保存一项 JSON：`{refreshToken, clientID, scope, email}`（数据模型见 data-model.md GoogleGrant）。不写文件、不进日志（FR-210、宪法 II）。
  - 短期访问凭据（access token，约 1 小时）只放在内存里，由每个账号一个的 `GoogleTokenProvider`（actor）管理：到期前 5 分钟或被服务器拒绝时续期；同一账号的并发请求共享一次续期。
  - 续期请求：`grant_type=refresh_token`、`refresh_token`、`client_id`。
  - 保存 `clientID` 是为了以后更换为审核过的正式客户端时（FR-223），能识别“这是旧客户端签发的凭据”并提示重新登录，而不是报出难以理解的错误。
- **Rationale**: 长期凭据是唯一需要持久化的秘密，只放钥匙串；短期凭据每次启动续期一次，代价可以忽略（每账号每小时 ≤1 次请求）。
- **Alternatives considered**: 把 access token 也存进钥匙串——多一份需要保护的数据，只省下启动时的一次请求。

## R205 IMAP 登录：AUTHENTICATE XOAUTH2

- **Decision**: Google 账号用 `AUTHENTICATE XOAUTH2 <base64("user=" + email + "\x01auth=Bearer " + accessToken + "\x01\x01")>`（SASL-IR，一行发出）。Gmail 在失败时先返回一行 `+ <base64 JSON>` 挑战（如 `{"status":"400","schemes":"Bearer","scope":"https://mail.google.com/"}`），客户端必须回一个空行，随后收到 `NO`。
  - `IMAPConnection` 新增 `authenticateXOAUTH2(user:accessToken:)`：遇到 `+` 挑战时解码 JSON、回空行、等待 `NO`，抛出 `IMAPError.authChallenge(status:)`。现有 `command()` 对 `+` 行是直接跳过的，若沿用会一直等待，因此必须单独实现。
  - 日志中 `AUTHENTICATE` 与 `LOGIN` 一样隐藏参数。
  - `AccountSession.connect()` 改为向“凭据来源”要一个 `IMAPCredential`（`.password(String)` 或 `.oauth(accessToken)`）。OAuth 登录被拒时，先让 `GoogleTokenProvider` 强制续期一次再重试；仍被拒才按 R207 分类。这同时覆盖了“电脑时间不准导致误判过期”的边界情况。
- **Rationale**: 保留现有 IMAP 同步栈，改动集中在登录这一步。
- **Alternatives considered**: `AUTHENTICATE OAUTHBEARER`（RFC 7628）——Gmail 支持，但 XOAUTH2 是 Gmail 文档首推、兼容面最广的方式。

## R206 客户端配置：构建时注入，缺失时自动隐藏

- **Decision**:
  - 客户端 ID 放在仓库外不提交的文件 `Config/google-oauth.env`（`.gitignore` 忽略整个 `Config/*.env`），内容一行 `GOOGLE_CLIENT_ID=...`；仓库提交一份 `Config/google-oauth.env.example`。
  - `scripts/build-app.sh` 读取该文件（或环境变量 `INLOOK_GOOGLE_CLIENT_ID`），用 `PlistBuddy` 写入打包后 Info.plist 的 `InlookGoogleClientID`。
  - 应用启动时读取：`Bundle.main.object(forInfoDictionaryKey:)`，开发时也可用环境变量 `MYMAIL_GOOGLE_CLIENT_ID` 覆盖。回调地址的 scheme 由客户端 ID 反推（`com.googleusercontent.apps.` + ID 去掉 `.apps.googleusercontent.com`）。
  - 读不到或格式不对 → `GoogleOAuthConfig` 为 nil → 不显示“用 Google 登录”（FR-222）。
- **Rationale**: 满足 FR-223“与代码分离、可替换”；客户端 ID 虽不算秘密，也不进仓库。
- **Alternatives considered**: 在设置里让用户粘贴客户端 ID——把开发者配置暴露给最终用户，不利于以后分发。

## R207 失败分类

| 来源 | 信号 | 归类（MailError） | 用户看到 |
|---|---|---|---|
| 授权回调 | 用户关闭窗口（`canceledLogin`） | 不是错误 | 回到原状态（FR-206）；Google 托管的非 gmail.com 域名额外显示一行灰色提示（见下） |
| 授权回调 | `error=access_denied` | 不是错误 | 同上 |
| 授权回调 | `error=admin_policy_enforced` / `org_internal` | `.blockedByAdmin(domain:)` | 管理员拦截说明（FR-215） |
| 授权回调 | `state` 不匹配、缺少 `code` | `.googleSignInFailed(detail)` | “登录没有完成，请重试” |
| 令牌接口 | `invalid_grant` | `.reauthRequired(reason:)` | “需要重新登录”（撤销、改密码、长期未用、测试状态 7 天过期） |
| 令牌接口 | `admin_policy_enforced`，或 `error_description` 含 `admin_policy_enforced` / `org_internal` | `.blockedByAdmin(domain:)` | 管理员拦截说明（FR-216） |
| 令牌接口 | `invalid_client` / `unauthorized_client` / 保存的 clientID 与当前不同 | `.reauthRequired(reason: .clientChanged)` | “inlook 的 Google 登录配置已更改，请重新登录” |
| 令牌接口 | 网络错误、超时、HTTP 5xx、429 | `.cannotConnect` / `.timeout`（沿用） | 临时状态，自动重试（FR-211、SC-205） |
| 授权结果 | `scope` 不含 `https://mail.google.com/` | `.googleScopeMissing` | “需要允许访问邮件，inlook 才能收信”（FR-207） |
| IMAP | XOAUTH2 挑战 `status` 400/401，强制续期后仍失败 | `.reauthRequired(reason: .rejectedByServer)` | “需要重新登录” |
| IMAP | `NO` 文本含 “disabled for your domain”“administrator” 等 | `.blockedByAdmin(domain:)` | 管理员拦截说明 |

- **管理员拦截时的现实情况**: 多数情况下 Google 直接在登录页面显示“访问被阻止 / Error 400: admin_policy_enforced”，并不跳回应用，用户只能关闭窗口——应用收到的就是“取消”。因此在 Google 托管的学校/企业域名上，取消后在按钮下方显示一行不吓人的灰色说明：“如果 Google 页面显示‘访问被阻止’，是 \(domain) 的管理员不允许 inlook 访问邮件，可以联系 IT。” 这既符合 FR-206（不显示错误），又覆盖 US3 的识别需求。
- **Rationale**: 宪法 IV 要求“说清楚发生了什么、该怎么做”，且网络问题绝不能被报成“需要重新登录”（SC-205）。

## R208 账号登录方式与数据迁移

- **Decision**: `account` 表新增列 `auth TEXT NOT NULL DEFAULT 'password' CHECK(auth IN ('password', 'google'))`，数据库版本 2 → 3（`ALTER TABLE ADD COLUMN`，已有账号自动为 `password`，FR-218）。`Account` 增加 `auth: AuthMethod`。
- **改用 Google 登录（FR-219）**: 新授权成功且邮箱一致后，在一个事务里把 `auth` 改为 `google`、保存 GoogleGrant，然后删除旧密码；关闭现有会话以便用新凭据重连。本地邮件不动。
- **删除账号（FR-221）**: 先删本地数据和钥匙串，再向 `https://oauth2.googleapis.com/revoke` 发送撤销请求（后台、失败忽略）。
- **Alternatives considered**: 新建一张凭据表——登录方式是账号的属性，一列即可。

## R209 HTTP 与可测试性

- **Decision**: 核心库新增 `HTTPClient` 协议（`func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)`），生产用 `URLSession.shared`（`ephemeral` 配置，不写缓存和 Cookie），测试用 `FakeGoogleAuthServer` 按脚本返回令牌接口响应。`MailEnvironment` 增加 `http` 与 `googleGrants`（凭据存储），`now` 已存在，用于判断过期。
- **FakeIMAPServer**: 增加 `AUTHENTICATE XOAUTH2` 支持——接受一组有效 access token；无效时按 Gmail 的方式先发 `+` 挑战再回 `NO`；可配置“域名被管理员禁用 IMAP”的 `NO` 文本。
- **登录窗口本身**（`ASWebAuthenticationSession`）放在应用层，用协议 `GoogleAuthorizing` 隔开；核心逻辑（构造地址、解析回调、换凭据、分类错误）全部在 MyMailCore 中并有单元测试。

## R210 用户界面

- **添加账号**: 服务器识别结果为 Google（`provider == "gmail"`）且客户端已配置时，隐藏密码框，主按钮为“用 Google 登录”，下方说明“将打开 Google 登录页面，inlook 不会看到你的密码”；“高级”里有“改用应用专用密码”。登录进行中按钮显示进度并禁用，可取消。
- **账号不一致（FR-205）**: 弹出确认：“你登录的是 b@gmail.com，不是 a@gmail.com。” 按钮“添加 b@gmail.com”“重新登录”“取消”。
- **需要重新登录 / 被拦截**: 侧边栏账号行显示橙色状态“需要重新登录”或“被管理员拦截”，点击后在 popover 中显示原因、建议、可展开详情和“重新登录”按钮；设置 → 账号页同样提供“重新登录”。
- **设置 → 账号**: 每个账号显示登录方式（FR-224）；应用专用密码的 Google 邮箱显示“改用 Google 登录”。

## R211 宪法修订

- 技术约束中“OAuth 登录在后续版本考虑”改为：Google 邮箱（含 Google 托管的学校/企业邮箱）通过 Google 登录（OAuth 2.0 + PKCE，IMAP XOAUTH2）访问，应用专用密码作为备选。
- 原则 II“密码和授权码只能存放在 macOS 钥匙串中”扩展为“密码、授权码和登录授权凭据”。
- 版本 2.0.0 → 2.1.0（MINOR：扩展约束，未重新定义已有原则）。
