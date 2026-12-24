# Tasks: 第十轮——初步体验改进

测试任务先于对应实现。US 编号见 [spec.md](spec.md)。

## Phase 1: 基础

- [X] T001 在 `Tests/InlookTests/ListStateTests.swift` 与 `Sources/inlook/ListState.swift` 写 `ListKey`、`ListPhase` 及测试（data-model.md ListKey）

## Phase 2: US1 误导与损失 (P1)

- [X] T002 [US1] 在 `Sources/inlook/AppModel.swift` 合并相同条件的刷新、丢弃过期结果、先显示邮件后更新未读数；`MessagePage.failed`
- [X] T003 [US1] 在 `Sources/inlook/Views/MessageListView.swift` 区分加载、空、失败、首次收信
- [X] T004 [US1] 在 `Tests/MyMailCoreTests/Compose/DiscardedDraftTests.swift` 写丢弃/撤销/清除测试（data-model.md DiscardedDraft）
- [X] T005 [US1] 在 `Sources/MyMailCore/Compose/DiscardedDrafts.swift` 实现丢弃保留、恢复、清除
- [X] T006 [US1] 在 `Sources/inlook/ComposeModel.swift`、`AppModel+Compose.swift`、`Views/DraftListView.swift`、`Views/NoticeBars.swift` 加丢弃入口与撤销
- [X] T007 [US1] 在 `Sources/inlook/Views/ComposeView.swift` 修正标签列与字段边界

## Phase 3: US2 清楚 (P2)

- [X] T008 [US2] 在 `Tests/InlookTests/ComposeModelTests.swift` 与 `ComposeModel.swift` 加保存状态和收件人判断；底栏显示
- [X] T009 [US2] 在 `Sources/inlook/Views/MessageRow.swift` 提高字号与对比度
- [X] T010 [US2] 在 `Sources/inlook/Views/ListHeader.swift` 显示视图、账号、搜索范围

## Phase 4: US3 筛选 (P2)

- [X] T011 [US3] 在 `Tests/MyMailCoreTests/Storage/FilterTests.swift` 写筛选测试（data-model.md MailFilter）
- [X] T012 [US3] 在 `Sources/MyMailCore/Storage/MailFilter.swift`、`MailStore.swift`、`MailService.swift` 实现筛选
- [X] T013 [US3] 在 `AppModel.swift`、`Views/ListHeader.swift` 接入筛选、标签、清除，并用于分页和全部标为已读
- [X] T014 [US3] 在 `Tests/MyMailCoreTests/Performance/SearchPerformanceTests.swift` 加 10 万封筛选性能

## Phase 5: US4 AI 影响范围 (P2)

- [X] T015 [US4] 在 `Tests/MyMailCoreTests/AI/AIProposalTests.swift` 写确认关卡测试（data-model.md AIJunkProposal）
- [X] T016 [US4] 在 `Sources/MyMailCore/AI/AIJunkProposal.swift`、`AIJunkService.swift`、`AITools.swift`、`AIPrompts.swift` 实现
- [X] T017 [US4] 在 `AIAccessController.swift`、`Views/AIProposalView.swift`、`AIActivityView.swift`、`AISettingsView.swift`、`SidebarView.swift` 实现界面与设置

## Phase 6: 收尾

- [X] T018 三种语言文字补齐；README、docs/mcp-setup.md、008 契约、roadmap 更新
- [X] T019 `swift build`、全部测试、打包
- [ ] T020 演示副本界面检查：三种语言写信、切换、撤销、筛选、AI 确认
  - 已看：英文全流程（切换、筛选、丢弃撤销、AI 逐封勾选与确认）；日文列表与写信；中文列表。
  - 未看：中文写信窗口、整批撤销确认框、设置里的确认开关、内联回复底栏、浅色外观。
- [ ] T021 用户真实邮箱验收：发送、附件、同步、断网恢复

依赖：T001 → T002–T003；T004 → T005 → T006；T011 → T012 → T013–T014；T015 → T016 → T017。各故事可独立交付。
