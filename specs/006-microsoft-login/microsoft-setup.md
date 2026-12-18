# Microsoft 登录配置

inlook 使用个人 Microsoft 账号和 Microsoft 365 的委托授权，直接连接微软邮件服务。无需客户端密钥，不注册无人值守的应用权限。

## 注册应用

1. 打开 [Microsoft Entra 管理中心](https://entra.microsoft.com/)，进入“应用注册 → 新注册”。
2. 名称填写 inlook。支持的账号类型选择“任何组织目录中的账号和个人 Microsoft 账号”。这同时覆盖个人 Outlook 与允许第三方客户端的学校/公司邮箱。
3. 在“身份验证 → 添加平台”选择 **iOS/macOS**，Bundle ID 填 `local.inlook.app`，确认生成的回调为 `msauth.local.inlook.app://auth`。不要把它登记成网页或单页应用。
4. 添加 **Office 365 Exchange Online 的委托权限** `IMAP.AccessAsUser.All` 和 `SMTP.Send`。登录还请求 `openid`、`profile`、`email` 和 `offline_access`，用于确认身份及自动续期。不要添加 `IMAP.AccessAsApp` 或 `SMTP.SendAsApp`。
5. 如果组织要求管理员同意，由该组织的 IT 按其政策批准。inlook 不会修改组织的 IMAP、SMTP AUTH 或条件访问配置。
6. 复制“应用程序（客户端）ID”。不要创建或填写客户端密钥。

## 本机构建

将 `Config/microsoft-oauth.env.example` 复制为 `Config/microsoft-oauth.env`，把 `MICROSOFT_CLIENT_ID` 改为自己的客户端 ID，然后运行 `scripts/build-app.sh`。该本机文件被 git 忽略。

也可在构建时设置 `INLOOK_MICROSOFT_CLIENT_ID`。直接运行 SwiftPM 可执行文件时同样支持这个环境变量。应用使用系统身份验证会话打开微软页面，回调与本次请求、身份令牌的 nonce 和客户端 ID 绑定。

未配置时，微软邮箱界面会说明缺少配置并提供说明入口，不要求输入微软密码。Google 登录配置与微软配置可以同时存在。

## 收信与发信的区别

- 收信连接 `outlook.office365.com:993`，必须允许 IMAP，并且账号必须有真实邮箱。
- 个人邮箱发信使用 `smtp-mail.outlook.com:587`，组织邮箱使用 `smtp.office365.com:587`，均要求 STARTTLS 与 OAuth。
- 网页授权成功不能证明组织已启用 SMTP AUTH。发信被禁止时，收信仍可用，草稿保留并显示错误。
- 当前已发送副本按“先查询、不盲目追加”处理；如果服务商没有保存副本，提示邮件已发出但副本需要核对，不自动重发。
- 从账号设置删除 Microsoft 账号会清除本机数据及 inlook 保存的授权，但不等于撤销微软网站上的所有应用授权。个人账号可在微软账号隐私/应用管理中管理，组织账号按 IT 提供的入口管理。

## 验收

实际登录需要账号持有人在微软页面完成验证；实际投递需要专用测试邮箱与明确发送操作。模拟测试不能证明某一学校租户允许访问，也不能代替个人与组织邮箱的真实投递和副本份数验收。

## 官方依据

2026-12-17 核对：

- [IMAP / POP / SMTP 的 OAuth 授权与委托权限](https://learn.microsoft.com/en-us/exchange/client-developer/legacy-protocols/how-to-authenticate-an-imap-pop-smtp-application-by-using-oauth)
- [授权码与 PKCE 流程](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow)
- [iOS/macOS 应用注册与回调格式](https://learn.microsoft.com/en-us/entra/identity-platform/scenario-mobile-app-registration)
