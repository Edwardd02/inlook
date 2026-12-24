<p align="center">
  <img src="Resources/inlook.png" width="128" alt="inlook app icon">
</p>

<h1 align="center">inlook: a native, local-first email client for macOS</h1>

<p align="center">
  Unified inbox, instant local search, and an MCP server that lets AI assistants work with your mail on your terms.
</p>

<p align="center">
  <a href="https://github.com/Edwardd02/inlook/releases/latest"><img src="https://img.shields.io/github/v/release/Edwardd02/inlook" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-black" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/Swift-6-orange" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MITNC--1.0-blue" alt="License: MITNC-1.0"></a>
</p>

<p align="center">
  <b>English</b> · <a href="README.zh-CN.md">简体中文</a>
</p>

**inlook is a free, source-available IMAP email client for Mac, written in Swift and SwiftUI.** It brings several mailboxes into one three-pane window, keeps a searchable copy of your mail on your own Mac, and connects directly to your mail provider without a relay server. It also includes an optional [Model Context Protocol (MCP)](docs/mcp-setup.md) server, so AI clients such as Claude, Cursor or Codex can search mail, summarize it and draft replies. That access is off by default, and AI can never send or delete mail.

![inlook on macOS: unified inbox, message list and reading pane](docs/images/inlook-en.png)

[Download](https://github.com/Edwardd02/inlook/releases/latest) · [Install](#install) · [Supported email providers](#supported-email-providers) · [AI and MCP](#ai-email-access-with-mcp) · [Privacy](#privacy-and-security) · [FAQ](#faq)

## At a glance

| | |
| --- | --- |
| **What it is** | Desktop email client for macOS |
| **Platform** | macOS 15 or later, Apple silicon and Intel |
| **Protocols** | IMAP and SMTP over TLS, with IMAP IDLE for prompt delivery |
| **Mail storage** | Local SQLite database with full-text search |
| **AI integration** | Built-in local MCP server, off by default |
| **Archive import** | Outlook for Mac `.olm`, `.mbox`, `.eml` |
| **Interface languages** | English, Simplified Chinese, Japanese |
| **Built with** | Swift 6, SwiftUI, WebKit; no third-party packages |
| **Price and license** | Free, [MITNC-1.0](#license) (source-available) |
| **Status** | Early release, see [Current limitations](#current-limitations) |

## Features

- **Unified inbox.** Read all accounts together or one at a time, with pinned messages and a Primary / Other split based on your server's Junk folder and the senders you marked. No algorithm decides what matters.
- **Fast local search.** Searches run on your Mac, work offline, and match substrings and Chinese text. In a synthetic benchmark of 100,000 messages, the first page of results had a 95th-percentile query time below 0.1 seconds.
- **Filters.** Narrow any list by account, date, unread state or attachments, alone or combined with keywords.
- **Plain-text composing.** Inline replies, forwards, attachments, per-account signatures, address completion from your own mail, and drafts that save themselves.
- **AI access you control.** Choose which accounts AI can see and which permissions it has. Moves can be undone, and every access is logged.
- **Outlook archive import.** Keep mail from an old Outlook, Apple Mail or Thunderbird mailbox as a read-only, searchable archive on your Mac.
- **Safe reading.** Scripts in messages never run, and remote images can be blocked by default.

## Install

1. Download the zip file from the [latest release](https://github.com/Edwardd02/inlook/releases/latest).
2. Unzip it and move `inlook.app` to your Applications folder.
3. Open inlook. macOS blocks the first launch because this release is **not notarized by Apple**. Dismiss the message, go to **System Settings → Privacy & Security**, and click **Open Anyway**.
4. Enter your email address, then the app password or authorization code from your provider.

To check your download, run this in the folder that contains both the zip and its `.sha256` file:

```bash
shasum -a 256 -c inlook-*-macos.zip.sha256
```

If you prefer not to run an app without notarization, [build it from source](#build-from-source).

## Supported email providers

inlook detects server settings from your address, including custom domains hosted by known providers.

| Provider | Sign-in with the downloaded app | Notes |
| --- | --- | --- |
| Gmail, Google Workspace | [App password](https://myaccount.google.com/apppasswords) | Needs 2-Step Verification; an organization may disable app passwords |
| iCloud Mail | [App-specific password](https://account.apple.com/) | |
| QQ Mail, Foxmail, Tencent Exmail | Authorization code | Sending has not been tested against live servers |
| NetEase 163, 126 | Authorization code | Sending has not been tested against live servers |
| Other IMAP servers | Password | Uses TLS on port 993 by default; set SMTP in the account's compose settings |
| Outlook.com, Microsoft 365 | Not available | Requires your own build, see below |

**Why is there no "Sign in with Google" or Microsoft button in the download?** Browser sign-in needs an OAuth client ID registered by whoever builds the app. Release packages contain no Google or Microsoft client IDs. To use browser sign-in, register your own client and build from source: [Google guide](specs/003-google-oauth-login/google-cloud-setup.md), [Microsoft guide](specs/006-microsoft-login/microsoft-setup.md) (both in Chinese).

## AI email access with MCP

inlook includes a local [MCP](https://modelcontextprotocol.io) server for your mail. Any MCP client that supports stdio servers can use it.

1. In inlook, open **Settings → AI Access**, turn on **Allow AI to access mail**, and select accounts.
2. Register the server in your AI client:

```json
{
  "mcpServers": {
    "inlook": {
      "command": "/Applications/inlook.app/Contents/MacOS/inlook-mcp"
    }
  }
}
```

3. Ask something like "Summarize today's mail" or "Draft a reply to the latest invoice".

| AI can, with your permission | AI cannot |
| --- | --- |
| Search and read mail in the accounts you select | Send mail |
| Save drafts for you to review and send | Delete mail or change its read state |
| Move mail to Junk, with a reason and undo | See passwords, tokens or accounts you did not select |

By default, moving two or more messages at once waits for your confirmation. See the [MCP setup guide](docs/mcp-setup.md) for client configuration, tools and troubleshooting.

## Import an Outlook for Mac archive

Choose **File → Import Mail Archive** and select an `.olm`, `.mbox` or `.eml` file, or a folder of `.eml` files. inlook keeps the folder structure, skips duplicates, and lists any message it could not read. The archive stays on your Mac and never connects to a server.

Only legacy Outlook for Mac can export `.olm` files. Windows `.pst` files are not supported.

## Privacy and security

- **Direct connections.** Mail travels between your Mac and your mail provider. inlook has no relay server, ads or analytics.
- **Credentials in Keychain.** Passwords and tokens are stored in the macOS Keychain.
- **Local mail database.** Messages are stored in `~/Library/Application Support/MyMail`. inlook does not encrypt this database separately, so turn on FileVault to protect data at rest.
- **Remote images.** They load by default, which can tell a sender that you opened a message. You can block them in Settings.
- **AI is your choice.** inlook uploads nothing to an AI service, but the AI client you connect sends the mail it reads to its own model provider.

## Build from source

You need macOS 15 or later and Xcode with a Swift 6 toolchain.

```bash
git clone https://github.com/Edwardd02/inlook.git
cd inlook
scripts/build-app.sh
open build/inlook.app
```

Run the tests with:

```bash
INLOOK_LANGUAGE=zh-Hans swift test
```

To enable browser sign-in, copy the `.env.example` files in `Config/` to `.env` files and add your own client IDs. Git ignores the `.env` files.

## Current limitations

- The app is not notarized, and it does not update itself.
- Composing is plain text only.
- Only the inbox, sent and junk folders sync. Other folders and Gmail labels are not shown.
- There is no archive or delete action for server mail, and no calendar or contacts.
- Drafts stay on your Mac and do not sync.
- Google and Microsoft browser sign-in are covered by automated tests, but full testing with live accounts is not finished.

## FAQ

### Is inlook free?

Yes. The app and its source code are free under the [MITNC-1.0 license](#license).

### Is inlook an Outlook alternative for Mac?

It can be if you want a native three-pane client for IMAP mail. It is not a full replacement: it has no calendar, contacts or Exchange protocol support, and the downloadable app cannot sign in to Outlook.com or Microsoft 365.

### Does inlook work with Gmail?

Yes, with a Google app password. Google browser sign-in works only in builds that include your own OAuth client ID.

### Can Claude, Cursor or another AI assistant read my email through inlook?

Only if you turn on AI Access and select accounts. The assistant can then search and read those accounts. Drafting and moving mail to Junk are separate permissions that are off by default.

### Can AI send email from inlook?

No. AI can save a draft, but only you can send it.

### Does inlook store my email in the cloud?

No. inlook keeps its copy on your Mac and connects directly to your mail provider.

### Can I open an OLM file without Outlook?

Yes. inlook can import `.olm` files exported by legacy Outlook for Mac, then browse and search them offline.

### Does inlook run on Windows, Linux or iPhone?

No. inlook supports macOS 15 and later only.

## Documentation

- [User guide](docs/user-guide.zh-CN.md) (Chinese)
- [MCP setup guide](docs/mcp-setup.md)
- [Roadmap](specs/roadmap.md) and [feature specifications](specs/) (Chinese)

Found a bug? [Open an issue](https://github.com/Edwardd02/inlook/issues), and remove private mail content from any screenshots or logs first.

## License

inlook is available under the [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE). Its terms are similar to MIT, but it grants no rights to Anthropic, PBC or its affiliates. Because of that restriction, inlook is source-available rather than open source as defined by the OSI.

Files in `.specify/` and `.claude/skills/speckit-*` come from [GitHub Spec Kit](https://github.com/github/spec-kit) and remain under its [MIT license](.specify/LICENSE).

inlook is an independent project. It is not affiliated with or endorsed by Microsoft, Google, Apple or Anthropic. Outlook, Gmail and other product names belong to their owners.
