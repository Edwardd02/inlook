# 006 技术依据与取舍

2026-12-17 核对微软官方文档，链接见 [配置说明](microsoft-setup.md)。

- 个人 Outlook.com 与 Microsoft 365 都支持委托 OAuth 的 IMAP/SMTP；权限分别为 `https://outlook.office.com/IMAP.AccessAsUser.All` 和 `https://outlook.office.com/SMTP.Send`，通过 `offline_access` 续期。
- 使用公共客户端授权码 + PKCE S256，系统身份验证会话回调 `msauth.local.inlook.app://auth` 与 Entra iOS/macOS 平台 Bundle ID 对应；不引入 MSAL 依赖或嵌入密钥。
- ID token 只从固定 HTTPS token endpoint 取得；核对客户端、nonce、期限、租户 issuer 及 oid，稳定身份使用 tenant + oid。邮箱地址仍需通过实际 IMAP 收件箱验证，不将显示名视为邮箱身份。
- 令牌解析不回显服务商原始 error_description，避免授权值进入用户提示；只使用错误类型及已知数字代码分类。一般 IMAP 认证失败不猜测为管理员拦截。
- 自动续期合并并发请求，更新长期凭据；已移除或更换的授权不能被迟到的续期覆盖。
- SQLite v5 扩展账号登录类型，重建旧 CHECK 约束时保留关联邮件、文件夹、草稿及状态。自定义 SMTP 仅属于密码账号，迁移到微软登录后清理旧 SMTP 设置及凭据，保留签名。
- 不把已有邮件数据格式或同步范围扩展到 Graph、共享邮箱或独立云。005 尚未实施，其集成场景保留为条件验收。
