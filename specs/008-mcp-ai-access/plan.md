# Implementation Plan: 008 让 AI 通过 MCP 查阅、起草与清理邮件

**Branch**: `master`（沿用项目约定，不新建功能分支） | **Date**: 2026-12-18 | **Spec**: [spec.md](./spec.md)

## Summary

inlook 应用内承载一个 MCP 服务端：协议处理、权限检查、查询、起草和移入垃圾箱都在已运行的 inlook 进程里完成，复用现有 `MailService`、`DraftStore`、`markSpam`/`markNotSpam` 与本机搜索。应用包里另放一个很小的命令行程序 `inlook-mcp`，AI 客户端按标准 stdio 方式启动它；它只负责把每行 JSON-RPC 原样转发到 inlook 的本机 Unix 套接字（inlook 未运行时先在后台启动它），不读数据库、不碰钥匙串。

这样做的原因（详见 [research.md](./research.md)）：写操作需要 IMAP 会话和钥匙串凭据，只有主应用有；单一写入者避免两个进程同时改数据库和开 IMAP 连接；设置修改立即生效；界面能实时看到 AI 的操作。查询走单独的只读 SQLite 连接，不排在界面查询后面。

同时支持 MCP 2026-07-28（无握手、`server/discover`、每个请求自带 `_meta` 版本）和仍在使用 `initialize` 的 2025-11-25 / 2025-06-18 客户端，保证“任何支持标准本机 MCP 的客户端”都能接入。不引入第三方依赖。

## Technical Context

**Language/Version**: Swift 6（语言模式 v6），SwiftPM

**Primary Dependencies**: 仅系统框架——Foundation、AppKit（后台启动应用）、Darwin 套接字（`AF_UNIX`、`getpeereid`）、SQLite3；不引入 MCP SDK（见 research R802）

**Storage**: 现有 `Application Support/MyMail/mail.sqlite`（WAL），schema v6 → v7：新增 AI 访问设置、操作记录、读取概况表，草稿表加 AI 来源列（见 [data-model.md](./data-model.md)）；套接字 `Application Support/MyMail/mcp.sock`（目录 0700、套接字 0600）

**Testing**: Swift Testing；协议、权限、工具、存储、撤销用核心测试先行（`MyMailCoreTests/AI/`），沿用 `FakeIMAPServer`；套接字与 `inlook-mcp` 用管道端到端测试；性能沿用十万封基线

**Target Platform**: macOS 15+，未沙盒、Hardened Runtime，Apple Development 证书签名（失败时 ad-hoc）

**Project Type**: macOS 原生桌面应用 + 应用包内的命令行桥接程序

**Performance Goals**: 十万封邮件下 AI 查找第一页 < 1 秒；同时用户界面搜索仍 < 300 毫秒、缓存首屏 < 2 秒（原则 I）

**Constraints**: 仅本机，不开放网络端口；默认关闭；stdout 只能输出合法 MCP 消息；单次移动 ≤ 50 封、每页 ≤ 50 条、正文分段 ≤ 16,000 字符；AI 永远拿不到发信、删除、改已读能力

**Scale/Scope**: 单用户；同时连接的 AI 客户端 ≤ 8；6 个工具、2 个提示模板；设置页 1 个、操作记录界面 1 个

## Constitution Check

*GATE: 已对照 [项目约定 v4.0.0](../../.specify/memory/constitution.md)，Phase 1 设计后复核通过。*

| 原则 | 本计划的做法 | 结论 |
| --- | --- | --- |
| I 快就是功能 | AI 查询使用独立只读连接，不占用 `MailStore` actor；结果分页、正文分段；新增并发性能测试（AI 查询与界面搜索同时进行） | 通过 |
| II 本地优先 | 默认关闭；只经本机 Unix 套接字连接，不监听网络；套接字文件仅当前用户可读写并校验对端 uid；不向 AI 暴露任何凭据；设置页如实说明“邮件会由你选择的 AI 客户端发给其模型提供方”；inlook 自身不上传 | 通过（v4.0.0 原则 II 例外条款） |
| III 少而精 | 每项能力对应 spec 008 用户故事；不引入第三方依赖；AI 分类只在对话请求时发生，逐封附类别与理由、可撤销；不做后台自动分类 | 通过（v4.0.0 原则 III 条款） |
| IV 状态透明 | AI 写操作只有“起草”和“移入垃圾箱（记住发件人）”；全部写入操作记录，可在 inlook 撤销；离线沿用排队移动并显示“等待同步”；拒绝原因用界面语言说明；不提供发信、删除、改已读 | 通过（v4.0.0 原则 IV 条款） |
| V 测试先行 | JSON-RPC 解析与两种协议时代、权限矩阵、工具输入校验、存储迁移、撤销规则均先写测试 | 通过 |
| 技术约束 | Swift/SwiftUI，macOS 15；新增界面文字同时提供简中、英、日 | 通过 |

无违反项，不需要 Complexity Tracking。

## Project Structure

### Documentation (this feature)

```text
specs/008-mcp-ai-access/
├── spec.md
├── plan.md              # 本文件
├── research.md          # Phase 0：协议版本、架构、桥接、安全取舍
├── data-model.md        # Phase 1：v7 表结构、状态流转
├── quickstart.md        # Phase 1：验证步骤
├── contracts/
│   ├── mcp-server.md    # 对 AI 客户端：协议、工具、提示模板、错误
│   ├── bridge.md        # inlook-mcp ↔ inlook：套接字、启动、帧格式
│   └── ui.md            # 设置页、操作记录、草稿标记
├── checklists/requirements.md
└── tasks.md             # 由 /speckit-tasks 生成
```

### Source Code (repository root)

```text
Package.swift                      # 新增 InlookBridge 库、inlook-mcp 可执行目标
Sources/InlookBridge/              # 两端共用：套接字路径、帧读写、对端校验（无 MyMailCore 依赖）
├── BridgeSocket.swift
└── LineFramer.swift
Sources/inlook-mcp/main.swift      # stdio ↔ 套接字转发；必要时后台启动所在的 inlook.app
Sources/MyMailCore/AI/
├── JSONValue.swift                # 轻量 JSON 值类型与编解码
├── MCPProtocol.swift              # JSON-RPC 2.0 消息、错误码、两种协议时代
├── MCPServer.swift                # 按连接分发：discover/initialize/tools/prompts
├── AITools.swift                  # 6 个工具的输入校验与结果组装
├── AIPrompts.swift                # 2 个提示模板（三种语言）
├── AIAccessPolicy.swift           # 开关、账号范围、权限检查
├── AIMailReader.swift             # 只读 SQLite 连接上的查询
├── AIActivityStore.swift          # 操作记录、读取概况、保留期清理
├── AIJunkService.swift            # 移入垃圾箱、撤销、发件人规则归属
└── MCPSocketServer.swift          # 接受连接、校验 uid、每连接一个 MCPServer
Sources/MyMailCore/Storage/Schema.swift      # v7 迁移
Sources/MyMailCore/Storage/DraftStore.swift  # AI 来源、用户是否已编辑
Sources/inlook/
├── AIAccessController.swift       # 启停套接字服务、把设置变化推给策略
└── Views/AIAccessSettings.swift, AIActivityView.swift
Sources/inlook/Views/{SettingsView,SidebarView,DraftListView}.swift  # 入口与标记
Sources/MyMailCore/Resources/*.lproj/Localizable.strings              # 新文字三种语言
scripts/build-app.sh               # 拷贝并签名 Contents/MacOS/inlook-mcp
Tests/MyMailCoreTests/AI/          # 协议、工具、策略、记录、撤销、套接字、性能
Tests/InlookBridgeTests/           # 帧格式与 inlook-mcp 端到端
```

**Structure Decision**: 业务逻辑全部放在 `MyMailCore/AI`，可在测试里不经界面直接驱动；`InlookBridge` 保持极小，使 `inlook-mcp` 不链接 SQLite、libcurl 或 MyMailCore。界面层只负责设置、记录展示和生命周期。

## Phase 0 / Phase 1 产出

- [research.md](./research.md)：R801–R812
- [data-model.md](./data-model.md)：v7 迁移、实体、状态与撤销规则
- [contracts/mcp-server.md](./contracts/mcp-server.md)、[contracts/bridge.md](./contracts/bridge.md)、[contracts/ui.md](./contracts/ui.md)
- [quickstart.md](./quickstart.md)

## 验证

定向测试 → 全量 `swift test` → `swift build` → `scripts/build-app.sh` 打包并检查 `inlook-mcp` 签名 → 用两种 AI 客户端（一个 2026-07-28、一个仍用 `initialize`）按 quickstart 手动验收。真实邮箱的移入垃圾箱与撤销使用专用测试账号，不在自动测试中连接真实服务器。
