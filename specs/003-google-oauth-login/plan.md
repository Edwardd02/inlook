# Implementation Plan: inlook 第三轮——用 Google 账号正常登录

**Branch**: `003-google-oauth-login` | **Date**: 2026-12-17 | **Spec**: [spec.md](./spec.md)

**Note**: This template is filled in by the `/speckit-plan` command; its definition describes the execution workflow.

## Summary

为 Gmail 和 Google 托管的学校/企业邮箱增加“用 Google 登录”：打包版用系统默认浏览器打开 Google 授权页（PKCE、预填邮箱），核心库换取长期凭据存入钥匙串，收信时用短期凭据以 IMAP `AUTHENTICATE XOAUTH2` 登录，到期自动续期；失效、被管理员拦截、缺少权限分别给出中文说明和“重新登录”。应用专用密码保留为备选，已有账号不受影响；客户端 ID 在构建时注入、不进仓库。详见 [research.md](./research.md)。

## Technical Context

**Language/Version**: Swift 6（同 001/002）

**Primary Dependencies**: 同 002；新增系统框架 `AuthenticationServices`（仅应用层）、`CryptoKit`（PKCE S256）、`Foundation.URLSession`（令牌接口）。无第三方依赖。

**Storage**: SQLite `user_version` 2 → 3（`account.auth` 列）；Google 长期凭据存钥匙串服务 `MyMail.GoogleOAuth`；短期凭据仅内存。

**Testing**: Swift Testing；新增 `FakeGoogleAuthServer`（HTTPClient 脚本桩）；FakeIMAPServer 增加 `AUTHENTICATE XOAUTH2`（含 Gmail 式 `+` 挑战）和“管理员禁用”响应；GoogleSignInTests 模拟外部浏览器和系统认证会话回调，真实授权按 quickstart 手动验证。

**Target Platform**: macOS 15+（`ASWebAuthenticationSession.Callback.customScheme` 需 14.4+）

**Project Type**: desktop-app（核心库 MyMailCore + 应用 inlook）

**Performance Goals**: 从 Google 回到 inlook 到收件箱开始出现邮件 ≤ 10 秒（SC-201 的 2 分钟里绝大部分是用户在 Google 页面的操作）；续期每账号每小时 ≤ 1 次请求，不阻塞界面。

**Constraints**: 只与 Google 自己的服务（accounts.google.com、oauth2.googleapis.com、imap.gmail.com）通信；凭据不落盘、不进日志；网络故障绝不被报成“需要重新登录”。

**Scale/Scope**: 4 个用户故事、24 条功能需求；预计核心库 ~600 行、应用层 ~300 行、测试 ~600 行。

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| 原则 | 结论 | 说明 |
|---|---|---|
| I. 快就是功能 | ✅ | 续期在后台、按需进行；登录后立即开始同步，先同步收件箱和已发送 |
| II. 本地优先，隐私默认 | ✅（需修订措辞） | 只与邮件服务商 Google 本身通信，无第三方中转；长期凭据只在钥匙串，短期凭据只在内存，日志隐藏 AUTHENTICATE 参数。原文只提“密码和授权码”，需扩展到登录授权凭据 |
| III. 专注少而精 | ✅ | 只做 Google 一家的登录；不做发信、不做微软 |
| IV. 状态透明，绝不静默失败 | ✅ | 失效、拦截、缺权限、网络问题四类分别说明（R207）；被拦截时给出原因和办法；需要用户处理的状态不再反复自动重试 |
| V. 测试先行 | ✅ | PKCE、回调解析、令牌响应、错误分类、XOAUTH2、迁移、重新登录全部先写测试 |
| 技术约束 | ⚠️ → 修订 | 原文“OAuth 登录在后续版本考虑”与本功能冲突 |

**宪法修订（v2.0.0 → v2.1.0，MINOR：扩展约束，未重新定义原则）**：
- 原则 II：“密码和授权码只能存放在 macOS 钥匙串中”→“密码、授权码和登录授权凭据只能存放在 macOS 钥匙串中”。
- 技术约束：Google 邮箱（含 Google 托管的学校/企业邮箱）通过 Google 登录访问，应用专用密码作为备选；其它邮箱仍用授权码。

**结论**：修订后无违规。Phase 1 设计后复查：仍无违规（新增 HTTP 访问仅限 Google 授权与令牌接口；撤销请求只在用户删除账号时发出）。

## Project Structure

### Documentation (this feature)

```text
specs/003-google-oauth-login/
├── plan.md  research.md  data-model.md  quickstart.md
├── contracts/core-api.md  contracts/ui.md
├── google-cloud-setup.md      # 用户创建 OAuth 客户端的步骤
├── checklists/requirements.md
└── tasks.md                   # /speckit-tasks 生成
```

### Source Code (repository root)

```text
Config/
├── google-oauth.env.example        # 新增：GOOGLE_CLIENT_ID=...（真实文件 google-oauth.env 不提交）
scripts/build-app.sh                # 修改：把客户端 ID 写入打包后的 Info.plist

Sources/MyMailCore/
├── Accounts/
│   ├── Account.swift               # 修改：AuthMethod、Account.auth
│   ├── Keychain.swift              # 修改：GoogleGrantStore（钥匙串 / 内存）
│   └── GoogleOAuth.swift           # 新增：GoogleOAuthConfig、PKCE、GoogleAuthRequest、GoogleOAuthClient、HTTPClient
├── IMAP/IMAPConnection.swift       # 修改：authenticateXOAUTH2、IMAPError.authChallenge、日志隐藏
├── Service/
│   ├── MailError.swift             # 修改：reauthRequired、blockedByAdmin、googleScopeMissing、googleSignInFailed、needsUserAction
│   └── MailService.swift           # 修改：环境、addGoogleAccount、reauthorize、removeAccount 撤销
├── Storage/
│   ├── Schema.swift                # 修改：v3 迁移（account.auth）
│   └── MailStore.swift             # 修改：读写 auth、setAuth
└── Sync/
    ├── AccountSession.swift        # 修改：IMAPCredential、XOAUTH2 登录与一次重试
    ├── GoogleTokenProvider.swift   # 新增：短期凭据缓存与续期
    └── SyncEngine.swift            # 修改：按登录方式建会话；需要用户处理的状态不自动重试

Sources/inlook/
├── GoogleSignIn.swift              # 新增：默认浏览器回调与系统认证会话（GoogleAuthorizing）
├── AppModel.swift                  # 修改：signInWithGoogle、reauthorize、switchToGoogle
└── Views/
    ├── AddAccountView.swift        # 修改：Google 主按钮、高级里的应用专用密码、账号不一致确认、拦截提示
    ├── SidebarView.swift           # 修改：需要重新登录 / 被拦截 状态与 popover
    └── SettingsView.swift          # 修改：登录方式、重新登录、改用 Google 登录

Tests/MyMailCoreTests/
├── Accounts/GoogleOAuthTests.swift       # 新增：配置解析、PKCE、授权地址、回调解析、令牌交换、错误分类
├── Sync/GoogleTokenProviderTests.swift   # 新增：缓存、到期续期、并发共享、失效分类
├── IMAP/XOAuth2Tests.swift               # 新增：SASL 串、挑战处理、日志不含凭据
├── Service/GoogleAccountTests.swift      # 新增：添加、重复、重新登录、改用 Google、删除撤销、需要用户处理的状态
├── Storage/MigrationTests.swift          # 修改：v2 → v3
└── Support/FakeGoogleAuthServer.swift    # 新增；FakeIMAPServer.swift 修改
```

**Structure Decision**: 沿用 001/002 的两层结构。所有可测试的逻辑（地址构造、回调解析、令牌接口、错误分类、XOAUTH2、续期）放在 MyMailCore；应用层负责浏览器跳转、回调分发和界面。

## Complexity Tracking

无违规，无需记录。
