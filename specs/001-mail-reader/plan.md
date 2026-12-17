# Implementation Plan: inlook 邮件阅读器（第一版）

**Branch**: `001-mail-reader` | **Date**: 2026-12-16 | **Spec**: [spec.md](./spec.md)

**Note**: This template is filled in by the `/speckit-plan` command; its definition describes the execution workflow.

## Summary

做一个只为“查邮件”的 macOS 原生邮件阅读器：支持 Gmail（应用专用密码）和通用 IMAP 邮箱，收取收件箱和已发送的
全部历史邮件，本地秒搜（含中文和子串），默认阻止追踪图片，同步状态和错误原因随时可见。

技术方案：Swift 6 + SwiftUI，SwiftPM 构建；核心逻辑放在不含界面的 `MyMailCore` 库中，测试先行。
自研精简 IMAP 客户端（Network 框架，零第三方依赖），按“头部优先 → 最新正文 → 历史回填 → 增量收信”同步，
只下载正文文字、附件按需下载；系统 SQLite 存储，正文 LZFSE 压缩，两张无内容 FTS5 索引（trigram + 中文两字组）
保证 10 万封邮件下 300 毫秒内出结果。详见 [research.md](./research.md)。

## Technical Context

**Language/Version**: Swift 6（Swift 6 语言模式，严格并发检查）；本机工具链 Swift 6.4.2

**Primary Dependencies**: 仅 Apple 系统框架——SwiftUI、Network（TLS 连接）、SQLite3（系统库 3.54.0）、
Security（钥匙串）、WebKit（邮件显示）、Foundation（LZFSE 压缩、字符集转换）。无第三方依赖。

**Storage**: 本地 SQLite（WAL）：`~/Library/Application Support/MyMail/mail.sqlite`；
附件/内嵌图片缓存：`~/Library/Caches/MyMail/`；凭据：macOS 钥匙串

**Testing**: Swift Testing（`swift test`）；邮件样本与录制的服务器对话；内存假 IMAP 服务器；10 万封搜索性能测试

**Target Platform**: macOS 15 及以上（Apple 芯片与 Intel 均可，开发机为 Apple 芯片、macOS 27）

**Project Type**: desktop-app（SwiftPM 包：核心库 + SwiftUI 可执行文件 + 测试）

**Performance Goals**:
- 冷启动到可浏览已缓存邮件 ≤ 2 秒（SC-002）
- 10 万封邮件本地搜索 p95 < 300 毫秒（SC-003）
- 新账号最新 50 封可读 ≤ 15 秒（SC-010）
- 列表滚动流畅（60 fps），切换邮件即时显示已下载正文

**Constraints**:
- 离线可读、可搜；网络操作不阻塞界面；连接超时 20 秒内报告
- 零遥测、零第三方服务器、零第三方依赖
- 第一版对服务器只读，唯一的写操作是 `\Seen` 标志
- 磁盘敏感：附件按需下载，可用空间 < 500 MB 时暂停同步
- 常驻内存目标 < 200 MB（新版 Outlook 约 373 MB，见调研）

**Scale/Scope**: 单用户；约 1～5 个账号；每账号 2 个文件夹；本地合计约 10 万～30 万封邮件；
约 8 个界面视图；4 个用户故事、35 条功能需求

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

对照 [constitution.md](../../.specify/memory/constitution.md) v1.0.0：

| 原则 / 约束 | Phase 0 前 | Phase 1 设计后 | 依据 |
|---|---|---|---|
| I. 快就是功能 | ✅ | ✅ | 本地优先读取；头部优先同步（R5）；交互连接不被回填阻塞（R9）；分页列表（R16）；搜索性能测试作为自动化关卡（R11） |
| II. 本地优先，隐私默认 | ✅ | ✅ | 直连用户的 IMAP 服务器、无遥测（R3）；钥匙串保存凭据、日志打码（R14）；CSP 默认阻止远程内容、禁用邮件脚本（R13）；悬停链接用的是应用自己的隔离脚本，邮件脚本仍被禁用 |
| III. 专注少而精 | ✅ | ✅ | 无第三方依赖；不做 IDLE、写信、日历、自动分类（R8、FR-032）；每项设计都对应到规格需求（见 data-model.md 末尾的对应表） |
| IV. 状态透明，绝不静默失败 | ✅ | ✅ | `MailError` + 中文说明与建议（contracts/ui.md）；侧边栏状态行；只在完整核对成功后删除本地邮件（R7）；服务器写操作仅限 `\Seen`（contracts/imap-subset.md） |
| V. 核心逻辑测试先行 | ✅ | ✅ | 核心库与界面分离（R2）；IMAP/MIME/存储/同步均有测试设计和假服务器（R18）；任务阶段按“先测试后实现”排序 |
| 技术约束：macOS 15、Swift/SwiftUI | ✅ | ✅ | Technical Context |
| 技术约束：IMAP（TLS）、Gmail 应用专用密码 + 通用 IMAP 授权码 | ✅ | ✅ | R3、R4 |
| 技术约束：本地缓存，支持中文与子串搜索 | ✅ | ✅ | R10、R11 |
| 技术约束：缓存可控，不得无限增长 | ✅ | ✅ | 附件按需（R6）；缓存 500 MB 上限且可清理、显示占用、磁盘不足暂停（R15）；数据库大小以邮箱文字总量为上限，符合用户选择的“全部邮件” |
| 开发流程：规格→计划→任务→实现，逐阶段审阅 | ✅ | ✅ | 本计划完成后等待用户审阅，再进入 /speckit-tasks |

**结论**：无违规，Complexity Tracking 无需填写。

**计划阶段对规格的一处调整**：US3 场景 6（他处的已读/删除何时反映到本地）改为“最近的邮件下一次同步、
较早的邮件最迟 1 小时内”，原因见 research.md R7（多数国内邮箱不支持 CONDSTORE）。已同步修改 spec.md。

## Project Structure

### Documentation (this feature)

```text
specs/001-mail-reader/
├── plan.md              # 本文件
├── research.md          # Phase 0：18 项技术决定
├── data-model.md        # Phase 1：表结构、状态机、需求对应
├── quickstart.md        # Phase 1：构建与验收指南
├── contracts/
│   ├── imap-subset.md   # 客户端使用的 IMAP 命令子集与兼容性矩阵
│   ├── core-api.md      # MyMailCore 对界面层的接口
│   └── ui.md            # 界面组成、快捷键、错误信息对照表
├── checklists/
│   └── requirements.md  # 规格质量检查（/speckit-specify 生成）
└── tasks.md             # Phase 2：由 /speckit-tasks 生成（本命令不生成）
```

### Source Code (repository root)

```text
Package.swift                      # 目标：MyMailCore（库）、inlook（可执行）、MyMailCoreTests
Sources/
├── MyMailCore/
│   ├── IMAP/
│   │   ├── Transport.swift          # 网络抽象；NetworkTransport（TLS）
│   │   ├── IMAPTokenizer.swift      # 原子 / 字符串 / 字面量 / 列表
│   │   ├── IMAPConnection.swift     # 命令发送、响应读取、超时看门狗
│   │   ├── FetchResponse.swift      # FETCH 数据项解析
│   │   ├── BodyStructure.swift      # BODYSTRUCTURE 解析与部件选择
│   │   ├── ModifiedUTF7.swift       # 文件夹名解码
│   │   └── FolderDiscovery.swift    # 识别收件箱与已发送
│   ├── MIME/
│   │   ├── MIMEParser.swift         # multipart 拆分、头部解析
│   │   ├── HeaderDecoding.swift     # RFC 2047 / 2231、地址解析
│   │   ├── Charset.swift            # 字符集转换（GB18030 等）
│   │   ├── TransferDecoding.swift   # base64、quoted-printable
│   │   ├── HTMLText.swift           # HTML 转纯文本、摘要
│   │   └── DateParsing.swift
│   ├── Storage/
│   │   ├── Database.swift           # SQLite 封装、事务、SQLITE_FULL 处理
│   │   ├── Schema.swift             # 建表与迁移
│   │   ├── MailStore.swift          # 读写 account/folder/message/body/attachment
│   │   ├── SearchIndex.swift        # fts_tri / fts_bi 写入与查询规划
│   │   └── CJKBigrams.swift         # 中文两字组拆分
│   ├── Sync/
│   │   ├── SyncEngine.swift         # 四阶段同步、轮询
│   │   ├── FolderSync.swift         # 单文件夹同步与完整核对
│   │   ├── AccountSession.swift     # 每账号的同步连接与交互连接
│   │   └── DiskGuard.swift          # 可用空间检查
│   ├── Accounts/
│   │   ├── Account.swift            # Account、AccountDraft、Provider 预设
│   │   └── Keychain.swift
│   └── Service/
│       ├── MailService.swift        # contracts/core-api.md 的实现
│       └── MailError.swift          # 错误与中文文字
└── inlook/
    ├── InlookApp.swift              # 应用入口、菜单命令、快捷键
    ├── AppModel.swift               # 界面状态，订阅 MailService.events
    └── Views/
        ├── SidebarView.swift
        ├── MessageListView.swift
        ├── MessageRow.swift
        ├── ReaderView.swift
        ├── MailWebView.swift        # WKWebView、CSP 注入、链接处理、悬停地址
        ├── AttachmentBar.swift
        └── AddAccountView.swift
Tests/
└── MyMailCoreTests/
    ├── Fixtures/
    │   ├── eml/                     # 按各客户端真实格式构造的样本邮件
    │   └── transcripts/             # 录制（脱敏）的服务器对话
    ├── Support/FakeIMAPServer.swift # 实现 contracts/imap-subset.md 的内存假服务器
    ├── IMAP/
    ├── MIME/
    ├── Storage/
    ├── Sync/
    └── Performance/SearchPerformanceTests.swift
Resources/
├── Info.plist
├── inlook.png                       # 图标源图
└── inlook.icns                      # 多尺寸应用图标
scripts/
└── build-app.sh                     # 打包 inlook.app 并签名
```

**Structure Decision**: 采用单一 SwiftPM 包、核心库与界面分离的结构。`MyMailCore` 不依赖 SwiftUI/AppKit，
全部可以通过 `swift test` 测试（宪法原则 V）；`inlook` 只包含界面并通过 `MailService` 访问核心层
（contracts/core-api.md）。打包由 `scripts/build-app.sh` 完成，不使用 Xcode 工程文件（research.md R2）。

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

无违规，无需填写。
