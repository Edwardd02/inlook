# 为 inlook 创建 Google 登录客户端（自用版）

大约 10 分钟。做完后把“客户端 ID”交给 inlook 的构建配置即可（见最后一步）。
Google Cloud 控制台的按钮文字偶尔会调整，下面以 2026 年的中文界面为准，找不到时按英文名称对照。

## 0. 用哪个账号建

用你的**个人 Gmail 账号**登录 <https://console.cloud.google.com>。
不要用 brown.edu 账号建：学校账号通常没有创建项目的权限，而且个人账号建的客户端同样可以登录 brown.edu 邮箱（前提是学校没有拦截）。

## 1. 新建项目

1. 顶部项目选择器 →“新建项目”。
2. 项目名称填 `inlook`，位置保持“无组织”，点“创建”。
3. 创建完成后确认顶部选中的是这个项目。

## 2. 启用 Gmail API

左上角菜单 →“API 和服务”→“库”，搜索 **Gmail API** →“启用”。
（inlook 通过 IMAP 收信，严格说不一定需要这一步，但启用后可以避免个别情况下授权被拒。）

## 3. 配置“Google 身份验证平台”（原“OAuth 同意屏幕”）

左上角菜单 →“Google 身份验证平台”（Google Auth Platform）→“开始”。

1. **应用信息**：应用名称 `inlook`，用户支持电子邮件选你的 Gmail。
2. **受众群体**：选 **外部**（External）。
3. **联系信息**：填你的 Gmail。
4. 同意政策 →“创建”。

## 4. 添加访问邮件的权限

“Google 身份验证平台”→“数据访问”（Data Access）→“添加或移除范围”：

- 在“手动添加范围”里粘贴 `https://mail.google.com/`，点“添加到表格”。
- 再勾选 `openid` 和 `.../auth/userinfo.email`（用来确认你登录的是哪个邮箱）。
- 点“更新”，再点页面底部“保存”。

`https://mail.google.com/` 属于 Google 的“受限范围”，页面会提示需要验证——自用不需要提交验证，忽略即可。

## 5. 发布为“正式版”（很重要）

“Google 身份验证平台”→“受众群体”（Audience）→ 发布状态下点 **“发布应用”**（Publish app）→ 确认。

- 不发布、停留在“测试”状态时，Google 会让登录**每 7 天失效一次**。
- 发布后状态显示“正式版”并标注“需要验证”/“未验证”，这正是我们要的：登录长期有效，只是登录时会看到“Google 尚未验证此应用”，点“高级 → 转到 inlook（不安全）”继续即可。
- 未验证的应用最多 100 个不同的 Google 账号可以使用，自用足够。

## 6. 创建客户端

“Google 身份验证平台”→“客户端”（Clients）→“创建客户端”：

- **应用类型**：选 **iOS**（Google 的 macOS 原生应用也用这个类型；它没有“客户端密钥”，更适合装在电脑上的应用）。
- **名称**：`inlook Mac`
- **软件包 ID**（Bundle ID）：`local.mymail.app`
- 其它留空 →“创建”。

创建后会显示：

- **客户端 ID**：形如 `1234567890-abcdefg.apps.googleusercontent.com`
- **iOS 网址架构**：形如 `com.googleusercontent.apps.1234567890-abcdefg`

这两项都不是秘密（任何装了 App 的人都能看到），但仍然不要提交到 git 仓库。

## 7. 交给 inlook

在仓库根目录：

```bash
cp Config/google-oauth.env.example Config/google-oauth.env
```

编辑 `Config/google-oauth.env`，把 `GOOGLE_CLIENT_ID=` 后面换成你的**客户端 ID**，然后运行 `scripts/build-app.sh` 重新构建。这个文件已被 git 忽略，不会提交。没有填写时，“用 Google 登录”会自动隐藏，Google 邮箱退回应用专用密码方式。

## 以后发给别人用

需要在“受众群体 / 验证中心”提交 Google 验证。因为用到了受限范围，Google 会要求第三方安全评估（每年一次，费用不低）。到那时只需换上审核通过的客户端 ID，inlook 本身不用改。

## 常见问题

- **登录时显示“此应用被管理员阻止”/“Access blocked”**：是 brown.edu 的管理员禁止了未验证应用访问邮件。只能请学校 IT 把这个客户端 ID 加入允许名单。
- **显示“Google 尚未验证此应用”**：正常，点“高级”→“转到 inlook”。
- **每过一周就要重新登录**：第 5 步没有发布为正式版。
