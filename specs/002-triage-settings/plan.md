# Implementation Plan: inlook 第二轮——分拣、设置与体验修正

**Branch**: `002-triage-settings` | **Date**: 2026-12-17 | **Spec**: [spec.md](./spec.md)

**Note**: This template is filled in by the `/speckit-plan` command; its definition describes the execution workflow.

## Summary

在 001 之上增加：全部标为已读（批量本地 + 后台按 UID 集合写回）、主要/其它分拣（查询时按“垃圾箱文件夹 ∪ 垃圾发件人”计算）、标为垃圾/不是垃圾（服务器 MOVE，离线排队）、垃圾箱静默同步、设置窗口、按 MX 记录自动识别服务器的添加账号流程，并修复悬停闪烁。详见 [research.md](./research.md)。

## Technical Context

**Language/Version**: Swift 6（同 001）

**Primary Dependencies**: 同 001；新增系统 `dnssd`（MX 查询）

**Storage**: 同 001；数据库 `user_version` 1 → 2（重建 folder 表、新增 spam_sender、pending_move）；显示偏好存 UserDefaults

**Testing**: Swift Testing；FakeIMAPServer 增加垃圾箱文件夹、MOVE / COPY / EXPUNGE 支持

**Target Platform**: macOS 15+

**Project Type**: desktop-app（核心库 MyMailCore + 应用 inlook）

**Performance Goals**: 1 万封全部标为已读本地 1 秒内完成（SC-101）；分类查询不降低 001 的搜索性能（10 万封 < 300 ms）

**Constraints**: 服务器写操作只在用户明确操作后发生；MX 查询 3 秒超时、不经第三方服务

**Scale/Scope**: 5 个用户故事、23 条功能需求

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| 原则 | 结论 | 说明 |
|---|---|---|
| I. 快就是功能 | ✅ | 分类在查询时计算；全部已读本地即时、写回后台批量 |
| II. 本地优先，隐私默认 | ✅（需澄清） | 远程图片改为默认显示是用户的明确选择，阻止选项保留在设置中；MX 查询用系统 DNS |
| III. 专注少而精 | ✅（需澄清） | “主要/其它”只按两条透明规则分类，不是不透明的自动分类 |
| IV. 状态透明，绝不静默失败 | ✅ | 服务器移动只在用户明确操作后发生；失败排队并在账号状态中说明 |
| V. 测试先行 | ✅ | 核心变更全部先写测试 |

**宪法修订（v1.0.0 → v2.0.0，MAJOR：原则 II 的默认值被重新定义，经用户要求）**：
- 原则 II：远程资源默认是否阻止由用户在设置中选择，默认值遵从用户决定；邮件脚本仍永不执行。
- 原则 III：允许按用户可理解、可撤销的明确规则（服务器垃圾箱、用户标记的发件人）分拣；仍不做不透明的自动分类。
- 原则 IV：服务器写操作限于用户明确发起的操作（已读/未读、标为垃圾/不是垃圾）。

**结论**：修订后无违规。

## Project Structure

### Documentation (this feature)

```text
specs/002-triage-settings/
├── plan.md  research.md  data-model.md  quickstart.md
├── contracts/core-api.md  contracts/ui.md
├── checklists/requirements.md
└── tasks.md
```

### Source Code (repository root)

```text
Sources/MyMailCore/
├── IMAP/FolderDiscovery.swift      # + 垃圾箱识别
├── IMAP/IMAPConnection.swift       # + move / copy / expunge / 批量 STORE
├── Accounts/ServerDiscovery.swift  # 新增：按域名与 MX 记录识别服务器
├── Storage/Schema.swift            # v2 迁移、spam_sender、pending_move
├── Storage/MailStore.swift         # 分类查询、垃圾发件人、批量已读、待移动
├── Storage/SearchIndex.swift       # 分类条件
├── Sync/SyncEngine.swift           # 垃圾箱静默同步、补做移动与已读
├── Sync/AccountSession.swift       # 移动、批量写回
└── Service/MailService.swift       # markAllRead / markSpam / markNotSpam / spamSenders
Sources/inlook/
├── AppModel.swift                  # 分类、全部已读、垃圾、设置
├── InlookApp.swift                 # Settings 场景、菜单命令
└── Views/{SettingsView, MessageListView, ReaderView, SidebarView, AddAccountView}.swift
Tests/MyMailCoreTests/
├── Storage/TriageTests.swift  Sync/JunkSyncTests.swift  Service/MarkAllReadTests.swift
├── Service/SpamTests.swift  Accounts/ServerDiscoveryTests.swift  Storage/MigrationTests.swift
```

**Structure Decision**: 沿用 001 的两层结构；新功能的服务器交互全部在核心层，界面只调用 `MailService`。

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

无违规（见上方宪法修订）。
