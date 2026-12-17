---

description: "Task list for inlook 第二轮——分拣、设置与体验修正"
---

# Tasks: inlook 第二轮——分拣、设置与体验修正

**Input**: Design documents from `/specs/002-triage-settings/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/

**Tests**: 宪法原则 V 要求核心逻辑测试先行；界面按 quickstart.md 手动验收。

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)

---

## Phase 1: Foundational (Blocking Prerequisites)

- [X] T001 [P] 迁移测试：用 001 版表结构（user_version 1、role CHECK 只含 inbox/sent）建库并写入数据，打开后升级到 v2，数据完整且可写入 role = junk（data-model.md Folder.role），写在 `Tests/MyMailCoreTests/Storage/MigrationTests.swift`
- [X] T002 实现数据库 v2：重建 folder 表放宽 role 约束、新增 `spam_sender`（data-model.md SpamSender.address）与 `pending_move`（data-model.md PendingMove.target），写在 `Sources/MyMailCore/Storage/Schema.swift`（使 T001 通过）
- [X] T003 [P] 扩展测试用假服务器：各风格的垃圾箱文件夹（`\Junk` 属性、QQ 的 XLIST `\Spam`、名称）、`MOVE`/`COPY`/`EXPUNGE` 命令、可关闭 MOVE 能力，写在 `Tests/MyMailCoreTests/Support/FakeIMAPServer.swift`
- [X] T004 [P] 在 IMAP 连接中加入 `move`、`copy`、`expunge(uids:)`、按 UID 集合批量 `storeSeen`，写在 `Sources/MyMailCore/IMAP/IMAPConnection.swift`
- [X] T005 新增类型：`FolderRole.junk`、`Scope.other`、`UnreadCounts.other/otherByAccount`、`SpamSender`（contracts/core-api.md），写在 `Sources/MyMailCore/Service/MailService.swift`

---

## Phase 2: User Story 5 - 悬停不再闪烁 (Priority: P1)

- [X] T006 [US5] 链接地址提示改为覆盖在正文底部、不接收鼠标事件的浮层（research.md R107），写在 `Sources/inlook/Views/ReaderView.swift`

---

## Phase 3: User Story 1 - 全部标为已读 (Priority: P1)

- [X] T007 [P] [US1] 测试：当前视图（含搜索、主要/其它）未读 id 的统计；全部标为已读后本地立即已读、服务器收到按集合的 `UID STORE`（每批 ≤ 1000）；写回失败时同步不把邮件改回未读、下次同步补写，写在 `Tests/MyMailCoreTests/Service/MarkAllReadTests.swift`
- [X] T008 [US1] 存储：`unreadIDs(scope:query:)`、批量 `queueSeen(ids:)`，写在 `Sources/MyMailCore/Storage/MailStore.swift`
- [X] T009 [US1] 按文件夹批量写回 pending_seen（会话方法 + 同步中的补写改为批量），写在 `Sources/MyMailCore/Sync/AccountSession.swift` 与 `Sources/MyMailCore/Sync/SyncEngine.swift`
- [X] T010 [US1] 服务：`unreadIDs`、`markAllRead`，写在 `Sources/MyMailCore/Service/MailService.swift`（使 T007 通过）
- [X] T011 [US1] 界面：工具栏“全部标为已读”、⇧⌘A、确认框显示数量、无未读时禁用，写在 `Sources/inlook/InlookApp.swift` 与 `Sources/inlook/AppModel.swift`

---

## Phase 4: User Story 2 - 主要/其它与标为垃圾 (Priority: P1)

- [X] T012 [P] [US2] 分类测试：主要排除垃圾发件人；其它 = 垃圾箱 ∪ 垃圾发件人邮件；地址不区分大小写；搜索跟随分类；未读数分别统计（data-model.md 视图分类），写在 `Tests/MyMailCoreTests/Storage/TriageTests.swift`
- [X] T013 [P] [US2] 垃圾箱同步测试：各风格都能找到垃圾箱；首次同步先完成收件箱与已发送再同步垃圾箱；001 旧账号缺少垃圾箱时自动补上；没有垃圾箱时不报错，写在 `Tests/MyMailCoreTests/Sync/JunkSyncTests.swift`
- [X] T014 [P] [US2] 标为垃圾测试：有 MOVE 时用 `UID MOVE`；无 MOVE 有 UIDPLUS 时 COPY + \Deleted + UID EXPUNGE；离线时排队、下次同步补做；“不是垃圾”移回收件箱并移除发件人；只在用户操作时写服务器，写在 `Tests/MyMailCoreTests/Service/SpamTests.swift`
- [X] T015 [US2] 垃圾箱识别（research.md R102），写在 `Sources/MyMailCore/IMAP/FolderDiscovery.swift`
- [X] T016 [US2] 存储：垃圾发件人增删查、分类查询条件、分类未读数、`pending_move` 读写，写在 `Sources/MyMailCore/Storage/MailStore.swift` 与 `Sources/MyMailCore/Storage/SearchIndex.swift`（使 T012 通过）
- [X] T017 [US2] 同步：垃圾箱放在最后静默同步、只取最新 200 封不回填、旧账号自动发现垃圾箱、补做 pending_move，写在 `Sources/MyMailCore/Sync/SyncEngine.swift` 与 `Sources/MyMailCore/Sync/FolderSync.swift`（使 T013 通过）
- [X] T018 [US2] 服务：`markSpam`、`markNotSpam`、`spamSenders`、`removeSpamSender`，以及会话中的移动实现（research.md R103），写在 `Sources/MyMailCore/Service/MailService.swift` 与 `Sources/MyMailCore/Sync/AccountSession.swift`（使 T014 通过）
- [X] T019 [US2] 界面：列表顶部“主要/其它”分段控件与未读数（已发送视图隐藏），写在 `Sources/inlook/Views/MessageListView.swift` 与 `Sources/inlook/AppModel.swift`
- [X] T020 [US2] 界面：右键与“邮件”菜单的“标为垃圾邮件 / 不是垃圾邮件”（⇧⌘J），阅读区“来自垃圾箱”标签，写在 `Sources/inlook/Views/MessageListView.swift`、`Sources/inlook/InlookApp.swift`、`Sources/inlook/Views/ReaderView.swift`

---

## Phase 5: User Story 3 - 设置窗口 (Priority: P2)

- [X] T021 [US3] 设置窗口四页：通用、账号、存储、垃圾发件人，写在 `Sources/inlook/Views/SettingsView.swift`
- [X] T022 [US3] 远程图片默认显示，偏好 `blockRemoteImages`（data-model.md 偏好）控制阻止与中性提示条，写在 `Sources/inlook/Views/ReaderView.swift`
- [X] T023 [US3] 侧边栏去掉本地占用；注册 Settings 场景（⌘,），写在 `Sources/inlook/Views/SidebarView.swift` 与 `Sources/inlook/InlookApp.swift`

---

## Phase 6: User Story 4 - 更顺手的添加账号 (Priority: P2)

- [X] T024 [P] [US4] 测试：已知域名直接识别；MX 映射 Google（含 brown.edu 一类）、腾讯企业邮、网易企业邮、阿里、iCloud、Microsoft；未知回退 `imap.<域名>` 且标记为不确定；解析超时回退，写在 `Tests/MyMailCoreTests/Accounts/ServerDiscoveryTests.swift`
- [X] T025 [US4] 实现按域名与 MX 记录识别服务器（系统 dnssd，3 秒超时，可注入解析器），写在 `Sources/MyMailCore/Accounts/ServerDiscovery.swift`（使 T024 通过）
- [X] T026 [US4] 添加账号窗口：去掉邮箱类型、识别结果一句话、密码标签随识别变化、不确定时展开高级设置、错误提示在密码框下方且服务器原话折叠、修改输入清除提示、固定宽度，写在 `Sources/inlook/Views/AddAccountView.swift`

---

## Phase 7: Polish

- [X] T027 [P] 更新 `README.md`：主要/其它、全部已读、垃圾邮件、设置
- [X] T028 运行全部测试，构建应用并按 `specs/002-triage-settings/quickstart.md` 在演示数据上验收界面

---

## Dependencies & Execution Order

- Phase 1 阻塞所有故事；US5 独立；US1 依赖 T004、T005；US2 依赖 Phase 1；US3 的垃圾发件人页依赖 US2；US4 独立于其它故事。
- 每个故事内：测试 → 存储 → 同步/服务 → 界面。

## Implementation Strategy

先完成 Phase 1 与两个 P1 体验问题（US5、US1），再做 US2 分拣，最后 US3 设置与 US4 添加账号；每个阶段结束运行全部测试。
