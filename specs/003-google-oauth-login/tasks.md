---

description: "Task list for inlook 第三轮——用 Google 账号正常登录"
---

# Tasks: inlook 第三轮——用 Google 账号正常登录

**Input**: Design documents from `/specs/003-google-oauth-login/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/

**Tests**: 宪法原则 V 要求核心逻辑测试先行；登录窗口与界面按 quickstart.md 手动验收（需要用户的 Google 客户端 ID）。

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)

---

## Phase 1: Setup (Shared Infrastructure)

- [X] T001 [P] 新增 `Config/google-oauth.env.example`（一行 `GOOGLE_CLIENT_ID=` 加中文注释，指向 google-cloud-setup.md），并在 `.gitignore` 中忽略 `Config/*.env`
- [X] T002 构建脚本读取 `Config/google-oauth.env` 或环境变量 `INLOOK_GOOGLE_CLIENT_ID`，用 `PlistBuddy` 写入打包后 Info.plist 的 `InlookGoogleClientID`（data-model.md GoogleOAuthConfig.clientID 的来源优先级；格式校验留给应用，脚本只在缺失时提示“未配置 Google 登录”），写在 `scripts/build-app.sh`

---

## Phase 2: Foundational (Blocking Prerequisites)

**⚠️ CRITICAL**: 所有用户故事都依赖本阶段。

- [X] T003 [P] 迁移测试：用 v2 表结构建库并写入账号，打开后升级到 v3，已有账号 `auth` 为 `password`，可写入 `google`，非法值被拒（data-model.md Account.auth），追加到 `Tests/MyMailCoreTests/Storage/MigrationTests.swift`
- [X] T004 [P] 新增 `AuthMethod`（`password`/`google`）与 `Account.auth`（data-model.md Account.auth），解码旧数据时默认 `.password`，写在 `Sources/MyMailCore/Accounts/Account.swift`
- [X] T005 数据库 v3：`account` 表 `ALTER TABLE ADD COLUMN auth ... CHECK`（data-model.md Account.auth），`MailStore` 读写 `auth` 并新增 `setAuth(_:for:)`，写在 `Sources/MyMailCore/Storage/Schema.swift` 与 `Sources/MyMailCore/Storage/MailStore.swift`（依赖 T004，使 T003 通过）
- [X] T006 [P] 错误测试：四种新错误的“发生了什么/怎么做”文案、`serverDetail` 不含凭据、`needsUserAction` 的取值（data-model.md MailError.reauthRequired、MailError.blockedByAdmin、MailError.googleScopeMissing、MailError.googleSignInFailed），写在 `Tests/MyMailCoreTests/Service/MailErrorTests.swift`
- [X] T007 实现 `MailError.reauthRequired(ReauthReason)`、`.blockedByAdmin(domain:)`、`.googleScopeMissing`、`.googleSignInFailed(String)` 与 `needsUserAction`（data-model.md MailError.reauthRequired、MailError.blockedByAdmin、MailError.googleScopeMissing、MailError.googleSignInFailed），写在 `Sources/MyMailCore/Service/MailError.swift`（使 T006 通过）
- [X] T008 [P] 新增 `HTTPClient` 协议与 `URLSessionHTTPClient`（ephemeral 配置，不存 Cookie 与缓存；research.md R209），写在 `Sources/MyMailCore/Accounts/GoogleOAuth.swift`
- [X] T009 [P] 新增 `GoogleGrant` 与 `GoogleGrantStore`（钥匙串服务 `MyMail.GoogleOAuth`、内存实现），JSON 字段与校验见 data-model.md GoogleGrant.refreshToken、GoogleGrant.clientID、GoogleGrant.email、GoogleGrant.scope、GoogleGrant.grantedAt（refreshToken 为空时拒绝保存），写在 `Sources/MyMailCore/Accounts/Keychain.swift`
- [X] T010 [P] 测试桩 `FakeGoogleAuthServer`：实现 `HTTPClient`，按脚本返回令牌接口（换取 / 续期 / 撤销）的 JSON 与状态码，可模拟网络错误、5xx、`invalid_grant`、`admin_policy_enforced`，并记录收到的请求，写在 `Tests/MyMailCoreTests/Support/FakeGoogleAuthServer.swift`
- [X] T011 [P] `FakeIMAPServer` 支持 `AUTHENTICATE XOAUTH2`：接受一组有效 access token；无效时先发 `+ <base64 JSON>` 挑战、等客户端空行后回 `NO`；可配置“域名禁用 IMAP”的 `NO` 文本，写在 `Tests/MyMailCoreTests/Support/FakeIMAPServer.swift`
- [X] T012 `MailEnvironment` 新增 `http`、`googleGrants`、`googleConfig`，`live()` 使用 `URLSessionHTTPClient`、`KeychainGoogleGrantStore`、`GoogleOAuthConfig.load()`；测试辅助默认使用假实现，写在 `Sources/MyMailCore/Service/MailService.swift` 与 `Tests/MyMailCoreTests/Support/ServiceHelpers.swift`（依赖 T008、T009）

**Checkpoint**: 基础就绪，`swift test` 全部通过（含已有 201 项）。

---

## Phase 3: User Story 1 - 用 Google 登录添加账号 (Priority: P1) 🎯 MVP

**Goal**: 输入 Gmail 或 Google 托管邮箱 → “用 Google 登录” → 在 Google 页面完成登录 → 自动添加并开始同步，全程不输入密码。

**Independent Test**: 配置客户端 ID 后，用 gmail.com 与 brown.edu 各添加一次（quickstart 1–7）；自动化部分用假服务器完成“回调 → 换取 → XOAUTH2 试连 → 写库 → 同步”。

### Tests for User Story 1

- [X] T013 [P] [US1] 配置与授权请求测试：客户端 ID 格式校验与 scheme/回调地址推导（data-model.md GoogleOAuthConfig.clientID、GoogleOAuthConfig.redirectScheme、GoogleOAuthConfig.redirectURI、GoogleOAuthConfig.scopes）、环境变量优先于 Info.plist、PKCE S256 已知向量、授权地址包含 `login_hint`/`prompt=consent`/`state`/`code_challenge`、回调解析（正常、`state` 不符、缺 `code`、`access_denied` 返回 nil），写在 `Tests/MyMailCoreTests/Accounts/GoogleOAuthTests.swift`
- [X] T014 [P] [US1] 换取凭据测试：令牌接口请求体正确（无客户端密钥、含 `code_verifier`）；从 `id_token` 载荷取邮箱并转小写、`email_verified=false` 拒绝（data-model.md GoogleAuthorization.email）；缺 refresh token → `.googleSignInFailed`（data-model.md GoogleAuthorization.refreshToken）；`scope` 不含 `https://mail.google.com/` → `.googleScopeMissing`（data-model.md GoogleAuthorization.scope）；记录 `clientID` 与 access token 到期时间（data-model.md GoogleAuthorization.clientID、GoogleAuthorization.accessToken），写在 `Tests/MyMailCoreTests/Accounts/GoogleTokenExchangeTests.swift`
- [X] T015 [P] [US1] XOAUTH2 测试：SASL 串格式（`user=…\x01auth=Bearer …\x01\x01` 的 base64）、成功登录、收到 `+` 挑战时回空行并抛 `authChallenge(status:)`、日志中不出现 access token，写在 `Tests/MyMailCoreTests/IMAP/XOAuth2Tests.swift`
- [X] T016 [P] [US1] 添加 Google 账号测试：`addGoogleAccount` 用 XOAUTH2 试连并发现收件箱/已发送/垃圾箱，写库 `auth = google`、保存 GoogleGrant、开始同步并能收到邮件；重复地址（含大小写、googlemail.com）报“已经添加过了”；试连失败时不留下账号和钥匙串项；`googleSignInAvailable` 随配置变化，写在 `Tests/MyMailCoreTests/Service/GoogleAccountTests.swift`

### Implementation for User Story 1

- [X] T017 [US1] 实现 `GoogleOAuthConfig`（data-model.md GoogleOAuthConfig.clientID、GoogleOAuthConfig.redirectScheme、GoogleOAuthConfig.redirectURI、GoogleOAuthConfig.scopes；`load` 的来源优先级）、`PKCE`、`GoogleAuthRequest`（构造授权地址、解析回调），写在 `Sources/MyMailCore/Accounts/GoogleOAuth.swift`（使 T013 通过）
- [X] T018 [US1] 实现 `GoogleAuthorization`、`AccessToken`（data-model.md AccessToken.value、AccessToken.expiresAt）与 `GoogleOAuthClient.exchange`（data-model.md GoogleAuthorization.email、GoogleAuthorization.refreshToken、GoogleAuthorization.accessToken、GoogleAuthorization.scope、GoogleAuthorization.clientID），写在 `Sources/MyMailCore/Accounts/GoogleOAuth.swift`（依赖 T017，使 T014 通过）
- [X] T019 [P] [US1] 实现 `IMAPConnection.authenticateXOAUTH2(user:accessToken:)`、`IMAPError.authChallenge`、`AUTHENTICATE` 日志隐藏参数（research.md R205），写在 `Sources/MyMailCore/IMAP/IMAPConnection.swift`（使 T015 通过）
- [X] T020 [US1] 新增 `GoogleTokenProvider`（actor）：用添加时拿到的 access token 起步，按 data-model.md AccessToken.expiresAt 的 5 分钟规则调用 `GoogleOAuthClient.refresh` 续期（本故事只需成功路径），access token 只在内存（data-model.md AccessToken.value），写在 `Sources/MyMailCore/Sync/GoogleTokenProvider.swift`（依赖 T018）
- [X] T021 [US1] `AccountSession` 改为通过 `IMAPCredential`（`.password` / `.oauth`）登录；`SyncEngine.session(for:)` 对 Google 账号从 `googleGrants` 取凭据并建 `GoogleTokenProvider`，写在 `Sources/MyMailCore/Sync/AccountSession.swift` 与 `Sources/MyMailCore/Sync/SyncEngine.swift`（依赖 T019、T020）
- [X] T022 [US1] 实现 `MailService.addGoogleAccount(_:startSync:)` 与 `googleSignInAvailable`：以授权结果的邮箱为准查重，XOAUTH2 试连 + 文件夹发现，成功后写库（data-model.md Account.auth = google）并保存 GoogleGrant，失败回滚，写在 `Sources/MyMailCore/Service/MailService.swift`（依赖 T021，使 T016 通过）
- [X] T023 [P] [US1] 新增 `GoogleSignIn`：`GoogleAuthorizing` 协议与基于 `ASWebAuthenticationSession`（`.customScheme`、附着当前窗口、`prefersEphemeralWebBrowserSession = false`）的实现，取消返回 nil，同一时间只允许一个流程，写在 `Sources/inlook/GoogleSignIn.swift`
- [X] T024 [US1] `AppModel` 新增 `googleSignInAvailable`、`signInWithGoogle(email:)`（打开登录窗口 → 换取凭据 → `addGoogleAccount`）、账号不一致时的待确认状态（“添加实际账号 / 重新登录 / 取消”），写在 `Sources/inlook/AppModel.swift`（依赖 T022、T023）
- [X] T025 [US1] 添加账号窗口：Google 邮箱且已配置时隐藏密码框、主按钮“用 Google 登录”、说明行“将打开 Google 登录页面，inlook 不会看到你的密码”、进行中状态与取消、账号不一致确认框、学校/企业域名取消后的灰色说明、未配置时的“（此版本未配置 Google 登录）”（contracts/ui.md），写在 `Sources/inlook/Views/AddAccountView.swift`（依赖 T024）

**Checkpoint**: US1 可独立演示：能用 Google 登录添加账号并收信。

---

## Phase 4: User Story 2 - 长期保持登录，失效时一键重新登录 (Priority: P1)

**Goal**: 自动续期；只有真正失效才显示“需要重新登录”，一键恢复且不丢数据；网络问题不误报。

**Independent Test**: 假服务器模拟“续期返回 invalid_grant / IMAP 拒绝 / 网络中断”，确认三者分别得到需要重新登录、强制续期后重试、临时错误；`reauthorize` 后同步恢复且邮件未重新下载（quickstart 8–11）。

### Tests for User Story 2

- [X] T026 [P] [US2] 续期测试：有效期内不发请求、到期前 5 分钟续期（data-model.md AccessToken.expiresAt）、并发 10 个请求只续期一次、`invalidate()` 后强制续期；`invalid_grant` → `.reauthRequired(.revoked)`；`invalid_client` / `unauthorized_client` 或保存的 clientID 与当前配置不同 → `.reauthRequired(.clientChanged)`（data-model.md GoogleGrant.clientID）；网络错误、超时、5xx、429 → 临时错误而不是需要重新登录，写在 `Tests/MyMailCoreTests/Sync/GoogleTokenProviderTests.swift`
- [X] T027 [P] [US2] 重新登录测试：IMAP 拒绝 → 强制续期后重试成功；仍被拒 → `.reauthRequired(.rejectedByServer)`；需要用户处理的状态下自动刷新不再尝试登录、手动收信仍会尝试；`reauthorize` 邮箱一致时保存新凭据、清除失败状态、立即同步，邮件数与已读状态不变且不重新下载；邮箱不一致时报“你登录的是 X，不是 Y”；Google 账号缺少凭据时报 `.reauthRequired(.revoked)` 而非 `.credentialsMissing`，写在 `Tests/MyMailCoreTests/Service/GoogleReauthTests.swift`

### Implementation for User Story 2

- [X] T028 [US2] `GoogleOAuthClient.refresh` 按 research.md R207 分类令牌接口的错误（invalid_grant、invalid_client/unauthorized_client、网络/5xx/429），写在 `Sources/MyMailCore/Accounts/GoogleOAuth.swift`
- [X] T029 [US2] 完善 `GoogleTokenProvider`：并发共享一次续期、`invalidate()`、启动时检查 data-model.md GoogleGrant.clientID 与当前配置是否一致，写在 `Sources/MyMailCore/Sync/GoogleTokenProvider.swift`（依赖 T028，使 T026 通过）
- [X] T030 [US2] `AccountSession` 在 XOAUTH2 被拒时 `invalidate()` 后重试一次、仍失败按 R207 分类；`SyncEngine` 对 `needsUserAction` 的失败状态跳过自动刷新、Google 账号缺凭据报 `.reauthRequired(.revoked)`，写在 `Sources/MyMailCore/Sync/AccountSession.swift` 与 `Sources/MyMailCore/Sync/SyncEngine.swift`
- [X] T031 [US2] 实现 `MailService.reauthorize(_:with:)`（邮箱一致性检查、覆盖 GoogleGrant、关闭旧会话、清除失败状态、立即同步），写在 `Sources/MyMailCore/Service/MailService.swift`（依赖 T030，使 T027 通过）
- [X] T032 [US2] `AppModel.reauthorize(accountID:)`：打开登录窗口（预填账号邮箱）→ 换取 → `reauthorize`，写在 `Sources/inlook/AppModel.swift`
- [X] T033 [P] [US2] 侧边栏：`.reauthRequired` 显示橙色“需要重新登录”、`.googleScopeMissing` 显示“缺少邮件权限”，点击弹出说明 + 建议 + 折叠详情 + “重新登录”（contracts/ui.md），写在 `Sources/inlook/Views/SidebarView.swift`（依赖 T032）
- [X] T034 [P] [US2] 设置 → 账号：显示登录方式“Google 登录 / 应用专用密码 / 授权码”（FR-224），需要处理时显示“重新登录…”，写在 `Sources/inlook/Views/SettingsView.swift`（依赖 T032）

**Checkpoint**: US1 + US2 可用：长期保持登录、失效可恢复。

---

## Phase 5: User Story 3 - 被学校或公司管理员拦截时说清楚原因 (Priority: P2)

**Goal**: 管理员拦截时显示“\(domain) 的管理员不允许 inlook 访问邮件”和办法，而不是笼统的失败。

**Independent Test**: 假服务器分别在回调、令牌接口、IMAP 三处返回拦截信号，确认都得到 `.blockedByAdmin(domain:)` 且文案一致（quickstart 12）。

### Tests for User Story 3

- [X] T035 [P] [US3] 拦截识别测试：回调 `error=admin_policy_enforced` / `org_internal`、令牌接口 `admin_policy_enforced`（或 `error_description` 包含）、IMAP `NO` 文本含 “disabled for your domain”/“administrator” → `.blockedByAdmin(domain:)`，域名取自账号邮箱；添加时与同步时文案相同（FR-216），写在 `Tests/MyMailCoreTests/Accounts/BlockedByAdminTests.swift`

### Implementation for User Story 3

- [X] T036 [US3] 在回调解析与令牌接口分类中识别管理员拦截，写在 `Sources/MyMailCore/Accounts/GoogleOAuth.swift`
- [X] T037 [US3] IMAP 登录被拒文本中识别管理员拦截（扩展 `loginRefused` 以接收账号域名），写在 `Sources/MyMailCore/Service/MailError.swift` 与 `Sources/MyMailCore/Sync/AccountSession.swift`（使 T035 通过）
- [X] T038 [P] [US3] 添加窗口：`.blockedByAdmin` 的提示框附“改用应用专用密码”按钮，写在 `Sources/inlook/Views/AddAccountView.swift`
- [X] T039 [P] [US3] 侧边栏：`.blockedByAdmin` 显示“被管理员拦截”，popover 按钮为“重新尝试登录”，写在 `Sources/inlook/Views/SidebarView.swift`

**Checkpoint**: 拦截情况在添加与同步时都有专门说明。

---

## Phase 6: User Story 4 - 应用专用密码作为备选 (Priority: P3)

**Goal**: 应用专用密码收在“高级”里；旧账号照常工作；可在设置里改用 Google 登录。

**Independent Test**: 用应用专用密码添加 Gmail 后改用 Google 登录，确认 `auth` 变为 google、旧密码被删除、邮件不重新下载（quickstart 13–14）。

### Tests for User Story 4

- [X] T040 [P] [US4] 改用 Google 登录测试：密码账号 `reauthorize` 后 `auth = google`（data-model.md Account.auth）、钥匙串中旧密码被删除、GoogleGrant 已保存、本地邮件与已读状态不变；邮箱不一致时什么都不改；未迁移的密码账号照常同步，写在 `Tests/MyMailCoreTests/Service/SwitchToGoogleTests.swift`

### Implementation for User Story 4

- [X] T041 [US4] `reauthorize` 支持 `.password` → `.google`：在一个事务里 `setAuth`、保存 GoogleGrant，然后删除旧密码并重建会话（research.md R208），写在 `Sources/MyMailCore/Service/MailService.swift`（使 T040 通过）
- [X] T042 [P] [US4] 添加窗口“高级”中加入“改用应用专用密码”开关，打开后恢复 002 的密码框与“怎么获取？”，写在 `Sources/inlook/Views/AddAccountView.swift`
- [X] T043 [US4] `AppModel.switchToGoogle(accountID:)` 与设置 → 账号的“改用 Google 登录…”按钮（仅 provider == gmail 且已配置时显示），写在 `Sources/inlook/AppModel.swift` 与 `Sources/inlook/Views/SettingsView.swift`

**Checkpoint**: 全部用户故事可独立运行。

---

## Phase 7: Polish & Cross-Cutting Concerns

- [X] T044 [P] 删除账号测试：Google 账号删除后 GoogleGrant 被删、向撤销接口发出请求、撤销失败不影响删除（FR-221），追加到 `Tests/MyMailCoreTests/Service/RemoveAccountTests.swift`
- [X] T045 `removeAccount` 对 Google 账号删除 GoogleGrant 并在后台调用 `GoogleOAuthClient.revoke`，写在 `Sources/MyMailCore/Service/MailService.swift`（使 T044 通过）
- [X] T046 [P] README 增加“用 Google 登录”一节：配置步骤链接 google-cloud-setup.md、未审核提示、学校拦截说明，写在 `README.md`
- [X] T047 全量 `swift test` 与 `scripts/build-app.sh`（有 / 无客户端配置各一次），确认无 token 出现在日志与崩溃信息中
- [ ] T048 按 `specs/003-google-oauth-login/quickstart.md` 手动验收 1–16（需用户提供客户端 ID 并在 Google 页面亲自登录）

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: 无依赖
- **Foundational (Phase 2)**: 依赖 Setup 中无；T005 依赖 T004，T012 依赖 T008、T009——阻塞全部用户故事
- **US1 (Phase 3)**: 依赖 Foundational；MVP
- **US2 (Phase 4)**: 依赖 US1 的 T018、T020、T021（续期与会话），在其上补全失效处理
- **US3 (Phase 5)**: 依赖 US1 的 T017/T018（回调与令牌接口）和 US2 的 T028（错误分类入口）
- **US4 (Phase 6)**: 依赖 US2 的 T031（`reauthorize`）
- **Polish (Phase 7)**: 依赖所需故事完成

### Within Each User Story

- 测试先写并确认失败，再实现
- 核心库（MyMailCore）先于应用层（inlook）
- 同一文件的任务按编号顺序执行：`GoogleOAuth.swift`（T008 → T017 → T018 → T028 → T036）、`MailService.swift`（T012 → T022 → T031 → T041 → T045）、`AddAccountView.swift`（T025 → T038 → T042）、`SidebarView.swift`（T033 → T039）

### Parallel Opportunities

- Setup：T001 与 T002 前半可并行
- Foundational：T003、T004、T006、T008、T009、T010、T011 互不相关
- US1 测试 T013–T016 并行；实现中 T019、T023 可与 T017/T018 并行
- US2 测试 T026、T027 并行；T033、T034 并行
- US3：T038、T039 并行

---

## Parallel Example: User Story 1

```bash
# 先并行写测试：
Task: "T013 配置与授权请求测试 Tests/MyMailCoreTests/Accounts/GoogleOAuthTests.swift"
Task: "T014 换取凭据测试 Tests/MyMailCoreTests/Accounts/GoogleTokenExchangeTests.swift"
Task: "T015 XOAUTH2 测试 Tests/MyMailCoreTests/IMAP/XOAuth2Tests.swift"
Task: "T016 添加 Google 账号测试 Tests/MyMailCoreTests/Service/GoogleAccountTests.swift"

# 再并行实现互不相关的部分：
Task: "T019 IMAPConnection.authenticateXOAUTH2"
Task: "T023 Sources/inlook/GoogleSignIn.swift"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Phase 1 + Phase 2
2. Phase 3（US1）→ 用真实客户端 ID 添加 brown.edu 账号验证（同时验证学校是否拦截）
3. 若学校拦截：US3 的价值立即显现，优先做 Phase 5

### Incremental Delivery

1. US1：能登录 → 2. US2：长期可用 → 3. US3：拦截说明 → 4. US4：备选与迁移 → 5. Polish

### Notes

- 真实 Google 登录只能由用户在浏览器里完成；自动化测试全部使用 FakeGoogleAuthServer 与 FakeIMAPServer
- 每个任务或逻辑组完成后提交
- 不在任何日志、测试输出或错误详情中打印 refresh token 或 access token
