# inlook

inlook 是一个简体中文的 macOS 邮件阅读器。可合并查看多个账号的收件箱，也能单独浏览收件箱和已发送邮件。第一版提供收信、阅读、附件和本地搜索，不包含发信、回复或转发。

## 启动已打包的应用

在 Finder 打开项目的 build 文件夹，双击 inlook.app。也可在项目根目录运行 `open build/inlook.app`。如果旧版 MyMail 仍在运行，先按 ⌘Q 退出。两个版本共用本地数据目录和钥匙串服务，无需重新导入邮件。

## 从源码构建

需要 macOS 15 或以上版本、带 Swift 6 工具链的 Xcode。项目使用 SwiftUI、WebKit、Network、SQLite 和系统钥匙串，无第三方依赖。

```sh
swift test
scripts/build-app.sh
open build/inlook.app
```

脚本优先使用 Apple Development 证书，找不到证书时使用本机临时签名。临时签名在重新构建后可能导致钥匙串再次询问。可用环境变量 `SIGN_IDENTITY` 指定签名身份。脚本会把额外参数传给 SwiftPM。

应用图标的透明底原图在 `Resources/inlook.png`。更换原图后，先运行 `scripts/build-icon.sh` 生成多尺寸的 `Resources/inlook.icns`，再重新打包应用。

## 窗口布局

新版首次打开时，主窗口默认居中，目标尺寸为 1600 × 921 点。侧边栏、邮件列表和阅读区约占 16%、19% 和 65%。小屏幕会按可用空间缩小，分隔线可手动调整。后续启动沿用 macOS 窗口恢复行为。详见[界面约定](specs/001-mail-reader/contracts/ui.md)。

## 添加账号

首次启动时填写邮箱地址：Google 邮箱直接用 Google 账号登录，其它邮箱填写密码或授权码。应用按地址自动识别服务器：常见邮箱直接识别，学校或公司域名会通过系统 DNS 查询其 MX 记录（例如 brown.edu 识别为由 Google 托管）；无法识别时推测 `imap.<域名>` 并展开高级设置供核对。登录失败的原因和做法显示在密码框下方，服务器原话收在“详细信息”中。客户端使用隐式 TLS，默认端口 993。登录和收件箱验证成功后，应用才保存账号。请只在本机应用的密码框里填写凭据。

| 邮箱 | 应用预设的服务器 | 获取凭据的入口 |
| --- | --- | --- |
| Gmail 与 Google 托管的学校/公司邮箱 | imap.gmail.com | 默认“用 Google 登录”（见下节）。备选：高级设置中打开“改用应用专用密码”，开启两步验证后在 [应用专用密码](https://myaccount.google.com/apppasswords) 中生成。 |
| QQ、Foxmail | imap.qq.com | 网页邮箱设置中开启 IMAP 服务，按照提示生成授权码。 |
| 网易 163、126 | imap.163.com、imap.126.com | 网页邮箱设置的 POP3/SMTP/IMAP 页面中开启 IMAP 并新增客户端授权密码。 |
| iCloud | imap.mail.me.com | 在 [Apple 账户](https://account.apple.com/) 的登录与安全中生成 App 专用密码。 |
| 腾讯企业邮箱 | imap.exmail.qq.com | 在企业邮箱网页版设置中生成客户端专用密码，具体取决于组织策略。 |
| 其他 IMAP | 手动填写 | 使用服务商提供的主机、TLS 端口、用户名和允许 IMAP 登录的密码。 |

## 用 Google 登录

Gmail 和由 Google 托管的学校/公司邮箱（例如 brown.edu）在添加时不需要密码：点“用 Google 登录”，系统会打开 Google 自己的登录页面，支持学校单点登录、两步验证和通行密钥；在 Google 页面同意授权后自动回到 inlook 完成添加。inlook 看不到 Google 密码，登录授权只保存在钥匙串中，并在后台自动续期。

- **需要先配置客户端**：按 [google-cloud-setup.md](specs/003-google-oauth-login/google-cloud-setup.md) 在自己的 Google Cloud 项目里创建“iOS”类型的 OAuth 客户端并发布为“正式版”，然后复制 `Config/google-oauth.env.example` 为 `Config/google-oauth.env`，填入客户端 ID，再运行 `scripts/build-app.sh`。该文件不会提交到 git。没有配置时，“用 Google 登录”自动隐藏，Gmail 使用应用专用密码。
- **“Google 尚未验证此应用”**：自用的客户端未经 Google 审核，登录时会出现这个提示，点“高级 → 转到 inlook”即可。
- **需要重新登录**：如果在 Google 账号里撤销了 inlook 的访问或修改了密码，侧边栏会显示“需要重新登录”，点一下重新登录即可恢复，已下载的邮件都保留。网络问题只显示为临时状态并自动重试。
- **被管理员拦截**：学校或公司可能禁止未审核的应用访问邮件。此时 Google 页面会显示“访问被阻止”，inlook 会说明原因；只能请 IT 部门允许 inlook，或在组织允许时改用应用专用密码。
- 已经用应用专用密码添加的 Gmail 账号照常可用，也可以在“设置 → 账号”中点“改用 Google 登录…”。删除 Google 账号时，inlook 会同时尝试在 Google 撤销授权。

## 阅读与搜索

首次同步先取每个文件夹最新 200 封的邮件头，再分批补齐正文和历史。默认每 3 分钟检查一次。已缓存的内容可离线阅读和搜索。每个正文部分先取最多 512 KiB，打开长邮件时尝试下载全文。附件按需下载，邮件内嵌的图片会在阅读时获取。远程图片默认显示；可在设置（⌘,）中改为默认阻止，阻止时点击“显示图片”只对当前邮件生效。邮件中的脚本始终不运行。

用空格分隔多个词可查找同时包含它们的邮件。三个字符以上支持子串匹配，两个汉字也能搜正文。单字、两位数字等短词只查发件人、收件人和主题。按当前视图搜索，最多处理前八个关键词。

| 按键 | 操作 |
| --- | --- |
| J / ↓、K / ↑ | 列表中下一封、上一封 |
| U | 切换已读和未读，离线操作在恢复同步后重试 |
| ⌘F、/ | 聚焦搜索框，输入框中的 / 正常输入 |
| Esc | 清空搜索并回到列表 |
| ⌘R | 立即收取所有账号 |
| ⇧⌘A | 全部标为已读（当前视图，含搜索结果；需确认） |
| ⇧⌘J | 标为垃圾邮件 / 不是垃圾邮件 |
| ⌘, | 设置 |
| ⇧⌘N | 添加账号 |

打开未读邮件会同步已读状态。右击账号或文件夹可立即收信或删除本机账号。删除需要确认，会清除本机记录、缓存和凭据，保留服务器邮件。本地占用与清理缓存在设置的“存储”页。磁盘可用空间低于 500 MiB 时暂停同步，恢复后自动重试。

## 主要与其它

收件箱上方可切换“主要 / 其它”。“其它”包含服务器垃圾箱里的邮件，以及你标为垃圾的发件人发来的邮件；新账号先同步收件箱和已发送，再在后台同步垃圾箱（只保留最新 200 封）。

“标为垃圾邮件”会把邮件移到服务器垃圾箱，并把发件人加入名单，此后他的邮件进入“其它”；“不是垃圾邮件”把邮件移回收件箱并移出名单。离线时先在本机分拣，恢复联网后补做服务器上的移动。名单可在设置的“垃圾发件人”页管理。

“全部标为已读”立即在本机生效，后台按批写回服务器；写回失败的部分会在下次同步补写，期间不会被改回未读。

## 数据与演示

- 邮件数据库位于 `~/Library/Application Support/MyMail/mail.sqlite`。正文经过压缩，数据库本身未单独加密。
- 附件和内嵌图片缓存在 `~/Library/Caches/MyMail/attachments/`。缓存超过 500 MiB 时优先清理最久未用的文件，保留本次打开的文件。
- 密码和授权码保存在 macOS 钥匙串的 `MyMail.IMAP` 服务下。
- 设置 `MYMAIL_DATA_DIR` 会切换数据库和缓存目录。演示账号没有真实密码，侧边栏会提示缺少钥匙串凭据。

以下命令在空目录生成虚构邮件，并启动独立实例。演示数据只包含附件描述，实际下载需要连接邮箱。

```sh
demo="$(mktemp -d)"
MYMAIL_SEED_DIR="$demo" MYMAIL_SEED_DEBUG=1 swift test --filter seedDemoData
open -n -F --env "MYMAIL_DATA_DIR=$demo" build/inlook.app
```

[验收记录](specs/001-mail-reader/checklists/acceptance.md) · [性能记录](specs/001-mail-reader/checklists/performance.md) · [隐私检查](specs/001-mail-reader/checklists/privacy.md)
