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

首次启动时填写邮箱地址，确认自动识别的服务商和高级设置里的服务器地址，再填写授权码。客户端使用隐式 TLS，默认端口 993。登录和收件箱验证成功后，应用才保存账号。请只在本机应用的密码框里填写凭据。

| 邮箱 | 应用预设的服务器 | 获取凭据的入口 |
| --- | --- | --- |
| Gmail | imap.gmail.com | 开启两步验证后，在 [应用专用密码](https://myaccount.google.com/apppasswords) 中生成密码。若账号策略禁用该入口，当前版本不支持改用 OAuth 登录。 |
| QQ、Foxmail | imap.qq.com | 网页邮箱设置中开启 IMAP 服务，按照提示生成授权码。 |
| 网易 163、126 | imap.163.com、imap.126.com | 网页邮箱设置的 POP3/SMTP/IMAP 页面中开启 IMAP 并新增客户端授权密码。 |
| iCloud | imap.mail.me.com | 在 [Apple 账户](https://account.apple.com/) 的登录与安全中生成 App 专用密码。 |
| 腾讯企业邮箱 | imap.exmail.qq.com | 在企业邮箱网页版设置中生成客户端专用密码，具体取决于组织策略。 |
| 其他 IMAP | 手动填写 | 使用服务商提供的主机、TLS 端口、用户名和允许 IMAP 登录的密码。 |

## 阅读与搜索

首次同步先取每个文件夹最新 200 封的邮件头，再分批补齐正文和历史。默认每 3 分钟检查一次。已缓存的内容可离线阅读和搜索。每个正文部分先取最多 512 KiB，打开长邮件时尝试下载全文。附件按需下载，邮件内嵌的图片会在阅读时获取。远程资源默认受限，点击“显示图片”只对当前阅读生效。

用空格分隔多个词可查找同时包含它们的邮件。三个字符以上支持子串匹配，两个汉字也能搜正文。单字、两位数字等短词只查发件人、收件人和主题。按当前视图搜索，最多处理前八个关键词。

| 按键 | 操作 |
| --- | --- |
| J / ↓、K / ↑ | 列表中下一封、上一封 |
| U | 切换已读和未读，离线操作在恢复同步后重试 |
| ⌘F、/ | 聚焦搜索框，输入框中的 / 正常输入 |
| Esc | 清空搜索并回到列表 |
| ⌘R | 立即收取所有账号 |
| ⇧⌘N | 添加账号 |

打开未读邮件会同步已读状态。右击账号或文件夹可立即收信或删除本机账号。删除需要确认，会清除本机记录、缓存和凭据，保留服务器邮件。点击侧边栏底部的本地占用可清理附件缓存。磁盘可用空间低于 500 MiB 时暂停同步，恢复后自动重试。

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
