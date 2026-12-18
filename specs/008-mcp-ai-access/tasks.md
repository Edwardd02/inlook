# Tasks: 008 让 AI 通过 MCP 查阅、起草与清理邮件

**Input**: `specs/008-mcp-ai-access/` 中的 [spec.md](./spec.md)、[plan.md](./plan.md)、[research.md](./research.md)、[data-model.md](./data-model.md)、[contracts/](./contracts/)、[quickstart.md](./quickstart.md)

**Tests**: 项目约定原则 V 要求协议解析、本地存储与核心规则测试先行，因此每个故事都含测试任务，并须先写、先失败，再实现。

**Organization**: 按用户故事分阶段。执行顺序按依赖调整为 US4 → US2 → US1 → US3：US4 提供接入与开关（其它故事手动验收的前提），US2 提供查找与读取（US1 清理垃圾时 AI 需要先读），US1 是用户最看重的能力，US3 起草最后。US1、US2 同为 P1，三者合起来构成 MVP。

## Format: `[ID] [P?] [Story] Description`

- **[P]**：可并行（不同文件、不依赖未完成任务）
- **[Story]**：所属用户故事（US1–US4）

---

## Phase 1: Setup

- [x] T001 在 `Package.swift` 新增 `InlookBridge` 库目标（`Sources/InlookBridge`）、`inlook-mcp` 可执行目标（`Sources/inlook-mcp`，仅依赖 `InlookBridge`）与 `InlookBridgeTests` 测试目标；`MyMailCore` 依赖 `InlookBridge`；建立空的 `Sources/MyMailCore/AI/` 与 `Tests/MyMailCoreTests/AI/` 目录
- [x] T002 修改 `scripts/build-app.sh`：把 SwiftPM 产物 `inlook-mcp` 拷入 `inlook.app/Contents/MacOS/`，并在整体签名前以同一身份签名（contracts/bridge.md “位置与签名”）

---

## Phase 2: Foundational（所有故事的前提）

**⚠️ 本阶段完成前不开始任何用户故事**

### 测试（先写）

- [x] T003 [P] 在 `Tests/MyMailCoreTests/Storage/MigrationTests.swift` 增加 v6 → v7 迁移测试：新表与默认行存在，`data-model.md` AIAccessSettings.enabled 默认 0、AIAccessSettings.can_read 默认 1、AIAccessSettings.can_draft 与 AIAccessSettings.can_move_junk 默认 0；compose_draft 新列 `data-model.md` 草稿扩展.ai_client 为空、草稿扩展.ai_editable 为 0；删除账号级联清除 `data-model.md` AIAccessAccount.account_id 与 AIActivityItem.account_id 行
- [x] T004 [P] 在 `Tests/MyMailCoreTests/AI/MCPProtocolTests.swift` 写协议样本测试：新时代缺 `_meta` 字段 → `-32602`；不支持版本 → `-32022` 及 `data.supported`；`server/discover` 结果字段（`resultType`、`supportedVersions`、`ttlMs`、`cacheScope`、serverInfo）；旧时代 `initialize` 版本回显与回退到 `2025-11-25`、`ping`、`notifications/initialized` 不应答；未知方法 `-32601`；`notifications/cancelled` 后不再输出（contracts/mcp-server.md §1–2）
- [x] T005 [P] 在 `Tests/MyMailCoreTests/AI/AIAccessPolicyTests.swift` 写权限矩阵测试：开关 × 账号 × 三项权限的允许/拒绝；未开放账号与不存在一律 `not_found`；`data-model.md` AIAccessSettings.can_draft / AIAccessSettings.can_move_junk 在 AIAccessSettings.can_read 关闭时视为关闭；设置修改对下一次判定立即生效
- [x] T006 [P] 在 `Tests/InlookBridgeTests/LineFramerTests.swift` 写帧测试：按 `\n` 切分、跨读缓冲拼接、单行 4 MiB 上限、UTF-8 中文完整；以及套接字路径超过 104 字节时回退到 `$TMPDIR/inlook-<uid>.sock` 的规则（contracts/bridge.md）

### 实现

- [x] T007 在 `Sources/MyMailCore/Storage/Schema.swift` 实现 v7 迁移：建立 `ai_access`、`ai_access_account`、`ai_batch`、`ai_item`、`ai_read_day` 表及索引，`compose_draft` 增加 `ai_client`、`ai_editable` 列；字段与约束按 `data-model.md`：AIAccessSettings.id（恒为 1）、AIAccessSettings.enabled / can_read / can_draft / can_move_junk（默认值）、AIAccessAccount.account_id（级联）、AIActivityBatch.kind（junk/draft）、AIActivityItem.batch_id 与 AIActivityItem.account_id（级联）、AIActivityItem.category（spam/marketing）、AIActivityItem.local_message_id（不级联，可置空）、AIActivityItem.state、AIReadDay.day + AIReadDay.client_name + AIReadDay.request_kind（主键）、草稿扩展.ai_client（可空）、草稿扩展.ai_editable（默认 0）
- [x] T008 [P] 实现 `Sources/MyMailCore/AI/JSONValue.swift`：可编解码的 JSON 值类型，输出单行（无内嵌换行）
- [x] T009 实现 `Sources/MyMailCore/AI/MCPProtocol.swift` 与 `Sources/MyMailCore/AI/MCPServer.swift`：JSON-RPC 2.0 解析、错误码、双时代分发（每连接记录时代与 clientInfo）、`server/discover`、`initialize`、`ping`、取消；工具与提示模板通过注册表接入（research R801、R802）
- [x] T010 实现 `Sources/MyMailCore/AI/AIAccessPolicy.swift`：从 `ai_access` / `ai_access_account` 实时读取并判定，拒绝原因用 `L10n.tr` 输出；`data-model.md` AIAccessSettings 依赖规则由此处统一执行
- [x] T011 [P] 实现 `Sources/InlookBridge/LineFramer.swift` 与 `Sources/InlookBridge/BridgeSocket.swift`：行帧读写、套接字路径计算、`AF_UNIX` 连接与监听、`getpeereid` uid 校验、目录 0700 / 文件 0600、残留套接字检测（research R805）
- [x] T012 实现 `Sources/MyMailCore/AI/MCPSocketServer.swift`：接受连接（上限 8）、每连接一个 `MCPServer`、后台处理请求、退出时停止接受并等待写请求最多 5 秒（contracts/bridge.md “主应用一侧”）
- [x] T013 实现 `Sources/inlook-mcp/main.swift`：stdin ↔ 套接字逐行转发；连接失败时由自身路径定位所在 `.app` 并以不激活、隐藏方式启动，250 毫秒重试最长 15 秒；失败与断开时对未答复请求输出 `-32603`；stdin EOF 退出；stdout 只写合法消息（contracts/bridge.md “inlook-mcp 行为”，research R804）
- [x] T014 [P] 在 `Tests/InlookBridgeTests/BridgeEndToEndTests.swift` 写端到端测试：以管道启动构建出的 `inlook-mcp`，连接测试用套接字服务端完成往返；服务端不存在时在超时后返回 `-32603`；stdin 关闭后进程退出
- [x] T015 实现 `Sources/inlook/AIAccessController.swift`：应用启动时启动 `MCPSocketServer`（AI 访问关闭时仍监听以返回说明），退出时关闭并删除套接字；在 `Sources/inlook/InlookApp.swift`、`Sources/inlook/MenuPruner.swift` 的启动与 `applicationShouldTerminate` 中接入

**Checkpoint**：AI 客户端可连上 inlook，并收到“AI 访问未开启”。

---

## Phase 3: User Story 4 - 几步完成接入并随时掌控 (Priority: P2)

**Goal**：设置页开启 AI 访问、选择账号与权限、复制接入配置；未运行时自动启动；显示最近访问。

**Independent Test**：全新安装从关闭开始，按设置页说明接入两种 AI 客户端，用 `list_accounts` 验证开关、账号范围与即时生效（quickstart 步骤 1、2、9、10）。

### 测试（先写）

- [x] T016 [P] [US4] 在 `Tests/MyMailCoreTests/AI/ListAccountsToolTests.swift` 写测试：只返回开放账号；字段含文件夹未读/总数、置顶数、`can_send`、同步状态与 `history_complete`（contracts/mcp-server.md §3.1）；关闭开关后下一次调用即被拒绝
- [x] T017 [P] [US4] 在 `Tests/MyMailCoreTests/AI/AIReadLogTests.swift` 写读取概况测试：按 `data-model.md` AIReadDay.day / AIReadDay.client_name / AIReadDay.request_kind 累计 AIReadDay.requests 与 AIReadDay.messages，不保存查询词或邮件 ID；客户端名称按 `data-model.md` AIActivityBatch.client_name 截断 64 字符；超过 90 天的行被清理

### 实现

- [x] T018 [US4] 在 `Sources/MyMailCore/AI/AITools.swift` 实现 `list_accounts` 工具（`readOnlyHint: true`，结构化结果 + 等价文本块）并注册到 `MCPServer`
- [x] T019 [US4] 实现 `Sources/MyMailCore/AI/AIActivityStore.swift` 中的读取概况记录、查询与 90 天清理（research R812）
- [x] T020 [US4] 实现 `Sources/inlook/Views/AIAccessSettings.swift` 并在 `Sources/inlook/Views/SettingsView.swift` 增加“AI 访问”标签页：总开关与数据去向说明、账号复选框、三项权限及依赖关系、三种可复制接入方式（路径取当前包内 `inlook-mcp`，非“应用程序”位置时提示）、最近访问列表、“清除全部记录”二次确认（contracts/ui.md、research R811）；修改即写入 `data-model.md` AIAccessSettings 与 AIAccessAccount
- [x] T021 [P] [US4] 在三个 `Sources/MyMailCore/Resources/*.lproj/Localizable.strings` 补齐 US4 及 Phase 2 新增文字（简中、English、日本語），并在 `Tests/MyMailCoreTests/Localization/` 现有完整性测试中通过

**Checkpoint**：用户可在 2 分钟内接入一个 AI 客户端并看到账号列表（SC-801、SC-802）。

---

## Phase 4: User Story 2 - 让 AI 查阅和总结邮件 (Priority: P1)

**Goal**：AI 可按条件查找、分页列出、读取全文，包括垃圾箱，且不改变已读；提供“总结邮件”提示模板。

**Independent Test**：只开“读取”，在 AI 客户端按日期、发件人、关键词、文件夹、未读、置顶查询并请求总结；inlook 未读数与 Dock 不变（quickstart 步骤 3、4）。

### 测试（先写）

- [x] T022 [P] [US2] 在 `Tests/MyMailCoreTests/AI/SearchMessagesToolTests.swift` 写测试：各筛选条件组合、日期端点、`limit` 1–50、`next_cursor` 翻页无重复无遗漏、`total`、`history_complete`、垃圾箱可查、来自邮件的文字只出现在 `untrusted` 内（contracts/mcp-server.md §3.2，research R807）
- [x] T023 [P] [US2] 在 `Tests/MyMailCoreTests/AI/GetMessageToolTests.swift` 写测试：HTML 转纯文本、不含远程资源与 `cid:` 替换、正文按 16,000 字符分段且拼接后与原文一致、附件清单、未下载正文按需补全（用 `FakeIMAPServer` 确认只发 `BODY.PEEK`）、读取前后本机未读状态与未读计数不变（contracts/mcp-server.md §3.3，SC-804、SC-806）
- [x] T024 [P] [US2] 在 `Tests/MyMailCoreTests/Performance/AIQueryPerformanceTests.swift` 写性能测试：十万封数据上 AI 查找第一页 < 1 秒，同时界面搜索仍 < 300 毫秒（SC-805）

### 实现

- [x] T025 [US2] 实现 `Sources/MyMailCore/AI/AIMailReader.swift`：只读 SQLite 连接，复用 `SearchIndex.pageQuery` 拼装，支持 AI 筛选条件与游标分页（research R806）；必要时在 `Sources/MyMailCore/Storage/Database.swift` 增加只读打开方式
- [x] T026 [US2] 在 `Sources/MyMailCore/AI/AITools.swift` 实现 `search_messages` 与 `get_message`（`get_message` 经 `MailService.message` 取正文后用 `HTMLText` 转文本），每次调用写入读取概况
- [x] T027 [US2] 实现 `Sources/MyMailCore/AI/AIPrompts.swift` 的 `summarize_mail` 模板与 `prompts/list`、`prompts/get`，文字随界面语言（contracts/mcp-server.md §4）；同时编写 `instructions` 文案
- [x] T028 [P] [US2] 在三个 `Localizable.strings` 补齐 US2 新增文字（提示模板、`instructions`、错误说明）

**Checkpoint**：AI 能完成“总结今天的邮件”，不改变任何已读状态。

---

## Phase 5: User Story 1 - 让 AI 把垃圾和营销邮件清出收件箱 (Priority: P1) 🎯 用户最看重

**Goal**：AI 直接移入服务器垃圾箱并记住发件人；inlook 有操作记录，可逐封或整批撤销。

**Independent Test**：开“读取 + 移入垃圾箱”，用“清理垃圾邮件”模板处理测试收件箱，检查服务器垃圾箱、发件人规则、置顶保护、记录与撤销（quickstart 步骤 5、6、7）。

### 测试（先写）

- [x] T029 [P] [US1] 在 `Tests/MyMailCoreTests/AI/MoveToJunkToolTests.swift` 写测试（`FakeIMAPServer`）：移入服务器垃圾箱并新增发件人规则；`items` 超过 50 → `-32602`；置顶、不在收件箱、未开放、存档逐封 `skipped` 与原因；同一发件人一批只加一次规则；并发重复请求只执行一次；离线时进入现有排队、结果为 `pending`，恢复后 `done`；`data-model.md` AIActivityItem.category 只接受 spam/marketing、AIActivityItem.reason 截断 280 字符、AIActivityBatch.kind 为 junk
- [x] T030 [P] [US1] 在 `Tests/MyMailCoreTests/AI/AIJunkUndoTests.swift` 写撤销测试：按 `COPYUID` 映射、按 `Message-ID`、排队未完成三种定位方式（research R810，`data-model.md` AIActivityItem.dest_validity / AIActivityItem.dest_uid / AIActivityItem.message_id_header）；找不到时 `data-model.md` AIActivityItem.state 为 unrecoverable；发件人规则移除条件按 `data-model.md`“发件人规则移除条件”与 AIActivityItem.rule_added（用户原有规则不被移除、批内部分撤销不移除、勾选强制移除）；用户手动“不是垃圾邮件”或删除规则后对应项变为 undone

### 实现

- [x] T031 [US1] 实现 `Sources/MyMailCore/AI/AIJunkService.swift`：校验与逐封结果、进行中集合、调用 `MailService` 移动逻辑并记录 `data-model.md` AIActivityItem 源位置、映射与 AIActivityItem.rule_added；撤销复用 `markNotSpam` 的移动部分但由本服务决定是否移除规则（research R808、R809）
- [x] T032 [US1] 在 `Sources/MyMailCore/Service/MailService.swift` 与 `Sources/MyMailCore/Storage/MailStore.swift` 增加所需钩子：移动完成（含排队完成）回调以更新 `data-model.md` AIActivityItem.state 与映射；“不是垃圾邮件”、删除发件人规则时通知 `AIActivityStore`；不改变现有手动操作的行为
- [x] T033 [US1] 在 `Sources/MyMailCore/AI/AIActivityStore.swift` 实现批次与操作项的写入、查询、状态更新、90 天清理与“清除全部记录”
- [x] T034 [US1] 在 `Sources/MyMailCore/AI/AITools.swift` 实现 `move_to_junk`（注解 `destructiveHint: false`、`idempotentHint: true`），在 `Sources/MyMailCore/AI/AIPrompts.swift` 增加 `clean_junk` 模板
- [x] T035 [US1] 实现 `Sources/inlook/Views/AIActivityView.swift`：批次列表、类别与理由、状态、逐封/整批撤销面板（“同时移除发件人规则”默认值按规则来源）、进度与失败重试；在 `Sources/inlook/Views/SidebarView.swift` 增加“AI 操作”入口及新操作数量徽标（`data-model.md` AIAccessSettings.last_viewed_activity_at），设置页按钮也可进入（contracts/ui.md）
- [x] T036 [P] [US1] 在三个 `Localizable.strings` 补齐 US1 新增文字

**Checkpoint**：MVP 完成——接入、查阅、清理与撤销全部可用（SC-803、SC-808、SC-809）。

---

## Phase 6: User Story 3 - 让 AI 起草邮件，我来决定发送 (Priority: P2)

**Goal**：AI 起草新邮件、回复、回复全部、转发，存入 inlook 草稿并标记；用户打开后锁定；没有任何发信能力。

**Independent Test**：开“读取 + 起草”，让 AI 起草四类草稿并尝试修改已打开的草稿（quickstart 步骤 8）。

### 测试（先写）

- [x] T037 [P] [US3] 在 `Tests/MyMailCoreTests/AI/DraftToolsTests.swift` 写测试：四类草稿的收件人、主题前缀、引用、签名与手动起草一致；字段校验（新邮件需 `to` 与 `subject`、正文 ≤ 100,000 字符、地址格式）；`data-model.md` 草稿扩展.ai_client 记录客户端名称、草稿扩展.ai_editable 初始为 1；用户打开后 `update_draft` 返回 `draft_locked`；AI 读不到用户自己的草稿；发件账号未开放或不能发信时拒绝；每次创建/修改写入 `data-model.md` AIActivityBatch.kind 为 draft 的批次；工具列表中不存在任何发送、删除类工具（SC-804、SC-807）

### 实现

- [x] T038 [US3] 在 `Sources/MyMailCore/Storage/DraftStore.swift` 支持 `data-model.md` 草稿扩展.ai_client / 草稿扩展.ai_editable 的读写与“用户打开即置 0”；在 `Sources/inlook/ComposeModel.swift` 打开草稿时调用
- [x] T039 [US3] 在 `Sources/MyMailCore/AI/AITools.swift` 实现 `create_draft`、`update_draft`，复用 `ComposeService` / `Reply` 的回复与转发规则和 007 签名；创建后通过事件刷新草稿列表，不打开窗口
- [x] T040 [US3] 在 `Sources/inlook/Views/DraftListView.swift` 为 AI 草稿显示「AI」标签与悬停提示；`AIActivityView` 中草稿项可点击打开并显示状态（contracts/ui.md）
- [x] T041 [P] [US3] 在三个 `Localizable.strings` 补齐 US3 新增文字

**Checkpoint**：四个用户故事全部可独立验证。

---

## Phase 7: Polish & 验收

- [x] T042 全量 `swift test`、`swift build`，运行 `scripts/build-app.sh` 并检查 `codesign --verify --deep --strict build/inlook.app` 与包内 `inlook-mcp` 签名
- [x] T043 [P] 更新 `README.md`：AI 访问的开启方式、接入配置、能做与不能做的事、数据去向说明；在 `specs/roadmap.md` 把 MCP 方向标为 008 已实施
- [x] T044 隔离界面验收（使用演示数据副本，不触碰用户正在运行的 inlook）：设置页、操作记录、撤销面板、草稿标签在三种语言下显示正常（2026-12-18：设置页、操作记录、撤销面板三语言通过，并经打包后的 inlook-mcp 以新旧两种协议端到端驱动；演示账号不能发信，草稿“AI”标签只有自动测试覆盖，留待 T045 实机查看）
- [ ] T045 用户按 [quickstart.md](./quickstart.md) 用专用测试邮箱和两种 AI 客户端（一个 2026-07-28、一个仍用 `initialize`）完成真实环境验收，记录客户端名称与协议版本

---

## Dependencies & Execution Order

- **Phase 1 → Phase 2**：T001 先于一切；T002 可在 T013 完成后验证。
- **Phase 2 内**：T003–T006 测试先行；T007 依赖 T003；T009 依赖 T004、T008；T010 依赖 T005、T007；T012 依赖 T009–T011；T013 依赖 T011；T014 依赖 T013；T015 依赖 T012。
- **故事顺序**：US4（Phase 3）→ US2（Phase 4）→ US1（Phase 5）→ US3（Phase 6）。US2 的工具不依赖 US4 的界面，可在 Phase 2 后与 US4 并行开发；US1 的自动测试只依赖 Phase 2 与 T025，手动验收需要 US4 与 US2；US3 只依赖 Phase 2 与 T025。
- **同文件串行**：`AITools.swift`（T018、T026、T034、T039）、`AIActivityStore.swift`（T019、T033）、`AIPrompts.swift`（T027、T034）、三个 `Localizable.strings`（T021、T028、T036、T041）须按顺序修改。

## Parallel Opportunities

- Phase 2：T003、T004、T005、T006 可同时编写；T008 与 T011 可同时实现。
- Phase 3–6 的测试任务（T016、T017、T022、T023、T024、T029、T030、T037）彼此独立，可在 Phase 2 完成后一起编写。
- Phase 2 完成后，US2 实现（T025–T027）与 US4 界面（T020）可由不同人并行。

```text
并行示例（Phase 2 完成后）：
  A: T022 + T023 → T025 → T026            （查阅）
  B: T016 + T017 → T018 → T019 → T020     （接入与设置）
  C: T029 + T030（先写测试，等待 T025 后实现 T031–T035）
```

## Implementation Strategy

1. **MVP**：Phase 1 → Phase 2 → US4 → US2 → US1。完成后即可在 AI 客户端里接入、总结邮件、清理垃圾与营销邮件，并在 inlook 中撤销。到此暂停，由用户试用并反馈。
2. **增量**：再完成 US3 起草。
3. **收尾**：Phase 7 全量测试、打包签名、文档、隔离界面验收；真实邮箱与真实 AI 客户端验收（T045）由用户完成，模拟结果不能替代。
