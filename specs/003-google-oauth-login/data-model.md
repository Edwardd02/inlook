# Data Model: inlook 第三轮——用 Google 账号正常登录

在 001/002 的数据模型上增量修改。数据库 `user_version` 2 → 3。

## Account（修改）

| 字段 | 类型 | 规则 |
|---|---|---|
| `auth` | `AuthMethod`：`password` \| `google` | 新增。数据库列 `auth TEXT NOT NULL DEFAULT 'password' CHECK(auth IN ('password','google'))`。v2 → v3 迁移时已有账号一律为 `password`（FR-218）。 |
| 其余字段 | 不变 | Google 账号：`provider = "gmail"`，`host = "imap.gmail.com"`，`port = 993`，`username = email`（取 Google 返回的实际邮箱，小写）。 |

**状态转换**

```text
password ──(改用 Google 登录：授权成功且邮箱一致)──▶ google
google   ──(不提供反向转换；需要时删除账号后用应用专用密码重新添加)
```

**唯一性**：沿用 `UNIQUE(email, host)`；比较时邮箱不区分大小写。`googlemail.com` 与 `gmail.com` 视为同一账号——以 Google 返回的 `email` 为准（FR-208）。

## GoogleGrant（新增，只存钥匙串）

钥匙串通用密码项：服务 `MyMail.GoogleOAuth`，账户名 = `Account.id`，标签“inlook Google 登录授权”，值为 JSON：

| 字段 | 类型 | 规则 |
|---|---|---|
| `refreshToken` | String | 必填，非空。绝不写入日志、文件或数据库（FR-210）。 |
| `clientID` | String | 必填。签发该凭据的客户端 ID；与当前配置不同时视为需要重新登录（R204、R207）。 |
| `email` | String | 必填。Google 返回的实际邮箱（小写），用于 XOAUTH2 的 `user=` 和重新登录时的一致性检查。 |
| `scope` | String | 必填。实际授予的权限，空格分隔；必须包含 `https://mail.google.com/`（FR-207）。 |
| `grantedAt` | Date | 必填。 |

生命周期：添加账号或重新登录成功时写入（覆盖）；删除账号时删除并尝试撤销（FR-221）；改用 Google 登录时写入并删除旧的密码项（FR-219）。

## AccessToken（新增，仅内存）

| 字段 | 类型 | 规则 |
|---|---|---|
| `value` | String | 不持久化、不记录日志。 |
| `expiresAt` | Date | `获取时刻 + expires_in`；距离过期 < 5 分钟即视为需要续期。 |

由每个账号一个的 `GoogleTokenProvider` 持有；同一账号的并发请求共享同一次续期。

## GoogleOAuthConfig（新增，构建配置）

| 字段 | 类型 | 规则 |
|---|---|---|
| `clientID` | String | 形如 `<数字>-<字母数字>.apps.googleusercontent.com`；否则视为未配置（FR-222）。 |
| `redirectScheme` | String（派生） | `com.googleusercontent.apps.<去掉后缀的 clientID>` |
| `redirectURI` | String（派生） | `<redirectScheme>:/oauth2redirect` |
| `scopes` | [String]（常量） | `https://mail.google.com/`、`openid`、`email` |

来源优先级：环境变量 `MYMAIL_GOOGLE_CLIENT_ID` → Info.plist `InlookGoogleClientID`（由 `scripts/build-app.sh` 从 `Config/google-oauth.env` 写入）→ 无（功能隐藏）。

## GoogleAuthorization（新增，一次登录的中间结果，仅内存）

| 字段 | 类型 | 说明 |
|---|---|---|
| `email` | String | 来自 `id_token` 载荷的 `email`（小写）；`email_verified` 为 false 时拒绝。 |
| `refreshToken` | String | 令牌接口返回；缺失时视为登录失败。 |
| `accessToken` | AccessToken | 令牌接口返回。 |
| `scope` | String | 令牌接口返回的实际授予权限。 |
| `clientID` | String | 本次使用的客户端 ID。 |

## SyncStatus / MailError（修改）

新增三种需要用户处理的错误，作为 `SyncStatus.State.failed(...)` 出现：

| MailError | userMessage（发生了什么） | advice（怎么做） | 操作 |
|---|---|---|---|
| `.reauthRequired(reason)` | “需要重新登录 Google 账号” | 按 reason：`revoked`“你可能在 Google 账号里撤销了 inlook 的访问，或修改了密码。”；`clientChanged`“inlook 的 Google 登录配置已更改。”；`rejectedByServer`“Google 不再接受之前的登录。” 均附“重新登录后会继续收信，已下载的邮件都在。” | 重新登录 |
| `.blockedByAdmin(domain)` | “\(domain) 的管理员不允许 inlook 访问邮件” | “这不是密码问题。请联系学校或公司的 IT 部门，请他们允许 inlook 访问邮件；如果他们允许应用专用密码，也可以改用应用专用密码。” | 改用应用专用密码（仅添加时） |
| `.googleScopeMissing` | “没有获得访问邮件的权限” | “在 Google 授权页面上需要勾选允许访问邮件，inlook 才能收信。inlook 只会执行你明确发起的操作。” | 重新登录 |
| `.googleSignInFailed(detail)` | “Google 登录没有完成” | “请重试；如果反复出现，请检查网络后再试。” | 重试 |

`serverDetail` 对上述错误返回 Google 的原始 `error` / `error_description`（不含任何凭据），供“详细信息”展开。

**判断“需要用户处理”**：`MailError.needsUserAction` 对 `reauthRequired`、`blockedByAdmin`、`googleScopeMissing`、`credentialsMissing`、`authenticationFailed` 返回 true；这些状态下自动刷新不再反复尝试登录（避免对 Google 反复发起失败请求），直到用户重新登录或手动收信。
