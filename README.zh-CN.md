<p align="center">
  <img src="Resources/inlook.png" width="128" alt="inlook 应用图标">
</p>

<h1 align="center">inlook：本地优先的原生 macOS 邮件客户端</h1>

<p align="center">
  多账号统一收件箱、本地中文全文搜索，以及由你控制的 AI 邮件访问（MCP）。
</p>

<p align="center">
  <a href="https://github.com/Edwardd02/inlook/releases/latest"><img src="https://img.shields.io/github/v/release/Edwardd02/inlook" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-black" alt="macOS 15 或以上">
  <img src="https://img.shields.io/badge/Swift-6-orange" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MITNC--1.0-blue" alt="许可协议：MITNC-1.0"></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <b>简体中文</b>
</p>

**inlook 是一款免费、源码可用的 Mac 邮件客户端，使用 Swift 和 SwiftUI 编写，支持 IMAP 邮箱。** 它把多个邮箱放进同一个三栏窗口，在你的 Mac 上保存可搜索的邮件副本，并直接连接邮箱服务商，不经过中转服务器。它还内置可选的 [MCP（Model Context Protocol）](docs/mcp-setup.md)服务，让 Claude、Cursor、Codex 等 AI 客户端查找、总结邮件和起草回复。AI 访问默认关闭，而且 AI 不能发送或删除邮件。

![inlook 在 macOS 上的界面：统一收件箱、邮件列表和阅读区](docs/images/inlook-zh-CN.png)

[下载](https://github.com/Edwardd02/inlook/releases/latest) · [安装](#安装) · [支持的邮箱](#支持的邮箱) · [AI 与 MCP](#用-ai-处理邮件mcp) · [隐私](#隐私与安全) · [常见问题](#常见问题)

## 概览

| | |
| --- | --- |
| **类型** | macOS 桌面邮件客户端 |
| **系统要求** | macOS 15 或以上，支持 Apple 芯片和 Intel |
| **协议** | 基于 TLS 的 IMAP 和 SMTP，支持 IMAP IDLE 即时收信 |
| **邮件存储** | 本地 SQLite 数据库，带全文索引 |
| **AI 集成** | 内置本机 MCP 服务，默认关闭 |
| **存档导入** | Outlook for Mac `.olm`、`.mbox`、`.eml` |
| **界面语言** | 简体中文、English、日本語 |
| **技术栈** | Swift 6、SwiftUI、WebKit，无第三方软件包 |
| **价格与协议** | 免费，[MITNC-1.0](#许可协议)（源码可用） |
| **状态** | 早期版本，见[目前的限制](#目前的限制) |

## 功能

- **统一收件箱**：合并查看所有账号，也可以单独查看；支持置顶。“主要 / 其它”只依据服务器垃圾箱和你标记过的发件人划分，不用算法判断哪封重要。
- **本地搜索**：搜索在本机完成，离线可用，支持中文和子串匹配。在 10 万封合成邮件的测试中，首页结果的 95 分位查询时间低于 0.1 秒。
- **筛选**：按账号、日期、未读、附件缩小范围，可与关键词组合。
- **写信**：纯文本编辑、原位回复、转发、附件、每个账号独立签名、基于本机邮件的地址补全，草稿自动保存。
- **可控的 AI 访问**：自己选择开放哪些账号和权限；AI 移动的邮件可以撤销，每次访问都有记录。
- **导入 Outlook 存档**：把 Outlook、Apple 邮件或 Thunderbird 的旧邮件保存为本机只读存档，继续阅读和搜索。
- **安全阅读**：邮件中的脚本不会运行，远程图片可以设为默认阻止。

## 安装

1. 从[最新版本](https://github.com/Edwardd02/inlook/releases/latest)下载 zip 文件。
2. 解压，把 `inlook.app` 拖进“应用程序”文件夹。
3. 打开 inlook。这个版本**没有经过 Apple 公证**，首次启动会被 macOS 拦下。关闭提示后，到“系统设置 → 隐私与安全性”点“仍要打开”。
4. 填写邮箱地址，再填写服务商提供的应用专用密码或授权码。

想校验下载的文件，把 zip 和对应的 `.sha256` 放在同一个文件夹，在那里运行：

```bash
shasum -a 256 -c inlook-*-macos.zip.sha256
```

不想运行未公证的应用，可以[从源码构建](#从源码构建)。

## 支持的邮箱

inlook 会按地址自动识别服务器，包括托管在常见服务商的自定义域名。

| 邮箱 | 下载版的登录方式 | 说明 |
| --- | --- | --- |
| Gmail、Google Workspace | [应用专用密码](https://myaccount.google.com/apppasswords) | 需要开启两步验证；组织可能禁用应用专用密码 |
| iCloud 邮件 | [App 专用密码](https://account.apple.com/) | |
| QQ 邮箱、Foxmail、腾讯企业邮箱 | 授权码 | 发信尚未在真实服务器上测试 |
| 网易 163、126 | 授权码 | 发信尚未在真实服务器上测试 |
| 其他 IMAP 邮箱 | 密码 | 默认使用 TLS 和 993 端口；在账号的写信设置中填写 SMTP |
| Outlook.com、Microsoft 365 | 不可用 | 需要自行构建，见下 |

**为什么下载版没有“用 Google 登录”或微软登录？** 网页登录需要由构建者注册 OAuth 客户端 ID，而发布包不包含任何 Google 或 Microsoft 客户端 ID。需要网页登录时，请注册自己的客户端并从源码构建：[Google 配置步骤](specs/003-google-oauth-login/google-cloud-setup.md)、[Microsoft 配置步骤](specs/006-microsoft-login/microsoft-setup.md)。

## 用 AI 处理邮件（MCP）

inlook 内置本机 [MCP](https://modelcontextprotocol.io) 邮件服务，支持 stdio 的 MCP 客户端都可以接入。

1. 在 inlook 打开“设置 → AI 访问”，开启“允许 AI 访问邮件”，勾选账号。
2. 在 AI 客户端中添加：

```json
{
  "mcpServers": {
    "inlook": {
      "command": "/Applications/inlook.app/Contents/MacOS/inlook-mcp"
    }
  }
}
```

3. 直接提问，例如“总结我今天的邮件”或“给最近那封发票邮件起草回复”。

| 经你允许，AI 可以 | AI 不可以 |
| --- | --- |
| 搜索和阅读你勾选的账号 | 发送邮件 |
| 保存草稿，由你检查后发送 | 删除邮件或更改已读状态 |
| 把邮件移入垃圾箱，附理由且可撤销 | 看到密码、授权令牌或未勾选的账号 |

一次移动两封以上时，默认等你确认。各客户端配置、工具列表和排错方法见 [MCP 配置指南](docs/mcp-setup.md)（英文）。

## 导入 Outlook for Mac 存档

选择“文件 → 导入邮件存档…”，打开 `.olm`、`.mbox`、`.eml` 文件或装有 `.eml` 的文件夹。inlook 会保留文件夹结构、跳过重复邮件，并列出读不了的邮件。存档只在本机，不连接服务器。

只有旧版 Outlook for Mac 能导出 `.olm`。暂不支持 Windows 的 `.pst`。

## 隐私与安全

- **直接连接**：邮件只在你的 Mac 和邮箱服务商之间传输。inlook 没有中转服务器、广告或使用分析。
- **凭据存入钥匙串**：密码和授权令牌保存在 macOS 钥匙串。
- **邮件存在本机**：位于 `~/Library/Application Support/MyMail`。数据库没有单独加密，建议打开“文件保险箱”保护磁盘数据。
- **远程图片**：默认加载，发件人可能因此知道你打开了邮件。可以在设置中改为阻止。
- **AI 由你选择**：inlook 不会向 AI 服务上传邮件，但你接入的 AI 客户端会把读到的内容发给它的模型服务商。

## 从源码构建

需要 macOS 15 或以上，以及带 Swift 6 工具链的 Xcode。

```bash
git clone https://github.com/Edwardd02/inlook.git
cd inlook
scripts/build-app.sh
open build/inlook.app
```

运行测试：

```bash
INLOOK_LANGUAGE=zh-Hans swift test
```

需要网页登录时，把 `Config/` 中的 `.env.example` 复制为 `.env` 并填入自己的客户端 ID。Git 会忽略这些 `.env` 文件。

## 目前的限制

- 应用没有经过 Apple 公证，也不会自动更新。
- 只能写纯文本邮件。
- 只同步收件箱、已发送和垃圾箱，不显示其他文件夹和 Gmail 标签。
- 不能归档或删除服务器上的邮件，没有日历和通讯录。
- 草稿只保存在本机，不会同步。
- Google 和 Microsoft 网页登录已有自动测试，但真实账号测试尚未全部完成。

## 常见问题

### inlook 免费吗？

免费。应用和源码都按 [MITNC-1.0 协议](#许可协议)提供。

### inlook 能代替 Mac 上的 Outlook 吗？

如果你需要的是原生三栏界面的 IMAP 邮件客户端，可以。但它没有日历、通讯录和 Exchange 协议支持，下载版也不能登录 Outlook.com 或 Microsoft 365。

### inlook 支持 Gmail 吗？

支持，使用 Google 应用专用密码登录。只有填入自己 OAuth 客户端 ID 的构建才能用 Google 网页登录。

### Claude、Cursor 等 AI 能通过 inlook 读我的邮件吗？

只有在你开启“AI 访问”并勾选账号后才可以。起草邮件和移入垃圾箱是单独的权限，默认关闭。

### AI 能用 inlook 发邮件吗？

不能。AI 只能保存草稿，发送必须由你操作。

### inlook 会把邮件存到云端吗？

不会。inlook 的邮件副本保存在你的 Mac 上，并直接连接你的邮箱服务商。

### 没有 Outlook 能打开 OLM 文件吗？

可以。inlook 能导入旧版 Outlook for Mac 导出的 `.olm` 文件，之后可以离线浏览和搜索。

### 有 Windows、Linux 或 iPhone 版吗？

没有，只支持 macOS 15 及以上。

## 文档

- [用户手册](docs/user-guide.zh-CN.md)
- [MCP 配置指南](docs/mcp-setup.md)（英文）
- [开发路线](specs/roadmap.md)和[功能规格](specs/)

发现问题请[提交 issue](https://github.com/Edwardd02/inlook/issues)，截图和日志请先去掉私人邮件内容。

## 许可协议

inlook 采用 [MIT + NO CLAUDE License（MITNC-1.0）](LICENSE)：条款与 MIT 类似，但不授权 Anthropic, PBC 及其关联方使用。由于这项限制，它属于“源码可用”，不是 OSI 定义的开源软件。

`.specify/` 和 `.claude/skills/speckit-*` 来自 [GitHub Spec Kit](https://github.com/github/spec-kit)，仍按其 [MIT 协议](.specify/LICENSE)授权。

inlook 是独立项目，与 Microsoft、Google、Apple、Anthropic 没有关联，也未获其认可。Outlook、Gmail 等产品名称归各自所有者所有。
