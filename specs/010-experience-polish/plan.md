# Implementation Plan: 第十轮——初步体验改进

**Date** 2026-12-21 · **Spec** [spec.md](spec.md) · **Research** [research.md](research.md)

## Technical Context

Swift 6 / SwiftUI / SwiftPM，macOS 15+，无第三方依赖；SQLite WAL + FTS5；Swift Testing。不改数据库结构，不加依赖。

## Constitution Check（v4.0.1）

| 原则 | 结论 |
| --- | --- |
| I 快 | 日期用主键区间；10 万封性能测试加入筛选；列表不再等待未读统计 |
| II 隐私 | 全部在本机；已丢弃草稿关闭提示或下次启动即清除；给 AI 的结果不含未开放账号信息 |
| III 少而精 | 每项都来自用户本次反馈；筛选只有四种，不做语法 |
| IV 透明 | 加载/空/失败分开；AI 批量移动先确认，仍有记录和撤销；AI 不能自行确认。属收紧，不需修订约定 |
| V 测试先行 | 筛选、丢弃恢复、AI 确认、列表状态先写测试 |

设计后复核：无违反。

## 设计

- **核心** `Storage/MailFilter.swift`：条件与 SQL；`MailStore.page` / `unreadIDs`、`MailService.messages` / `unreadIDs` / `markAllRead` 增加 `filter`。`MessagePage.failed`。
- **核心** `Compose/DiscardedDrafts.swift`：`discardDraft(id:latest:)`、`restoreDraft(id:)`、`purgeDiscarded(ids:)`。
- **核心** `AI/AIJunkProposal.swift`：范围计算、待确认队列、确认与拒绝。`AIJunkService.move` 增加关卡。
- **界面** `ListState.swift`：`ListKey`、`ListPhase` 纯逻辑；`AppModel.reload` 改为合并刷新。
- **界面** `Views/ListHeader.swift`：视图标题、范围、筛选弹出框与标签；`Views/NoticeBars.swift`：草稿撤销与 AI 待确认提示条；`Views/AIProposalView.swift`。
- 修改 `ComposeView`、`ComposeModel`、`DraftListView`、`MessageRow`、`MessageListView`、`AIActivityView`、`AISettingsView`、`SidebarView`、`InlookApp`。

工作区中 009 的未提交改动（导入入口移到设置、搁置标注）保持原样，本轮在其上修改。
