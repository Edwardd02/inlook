# Tasks: 009 导入历史邮件存档

**Input**: `specs/009-mail-archive-import/` 中的 [spec.md](./spec.md)、[plan.md](./plan.md)、[research.md](./research.md)、[data-model.md](./data-model.md)、[contracts/](./contracts/)、[quickstart.md](./quickstart.md)

**Tests**: 项目约定原则 V 要求 MIME 解码、本地存储与核心规则测试先行，因此每个故事都含测试任务，须先写、先失败，再实现。

**Organization**: 按用户故事分阶段，顺序 US1 → US2 → US3 → US4。US1（导入 .olm）与 US2（阅读和搜索存档）同为 P1，合起来是 MVP；US2 的测试直接用存储接口写入存档邮件，不依赖 US1 的界面。US3（.eml/.mbox）与 US4（重复导入与管理）复用 Phase 2 的导入管线。

## Format: `[ID] [P?] [Story] Description`

- **[P]**：可并行（不同文件、不依赖未完成任务）
- **[Story]**：所属用户故事（US1–US4）

---

## Phase 1: Setup

- [x] T001 建立 `Sources/MyMailCore/Archive/` 与 `Tests/MyMailCoreTests/Archive/` 目录；在 `Package.swift` 确认 `MyMailCore` 可链接 Compression 与 CryptoKit（系统框架，无新依赖）
- [x] T002 [P] 新建测试样本生成器 `Tests/MyMailCoreTests/Support/ArchiveFixtures.swift`：在临时目录生成合成 .olm（ZIP，含 `Accounts/<地址>/com.microsoft.__Messages/<文件夹>/message_NNNNN.xml`、附件条目、`Contacts.xml`/`Calendar.xml`，可选 Deflate 或存储、可选 ZIP64、可选中文文件夹名）、mbox 文件、Apple 邮件 .mbox 包、含子目录的 .eml 目录；邮件内容复用现有 MIME 测试中的 Gmail/QQ/163/GBK/RFC 2231 样本（research R914）

---

## Phase 2: Foundational（所有故事的前提）

**⚠️ 本阶段完成前不开始任何用户故事**

### 测试（先写）

- [x] T003 [P] 在 `Tests/MyMailCoreTests/Storage/MigrationTests.swift` 增加 v7 → v8 迁移测试：含数据的 v7 库升级后账号、文件夹、邮件、正文、附件、置顶、草稿、AI 记录全部保留且 `PRAGMA foreign_key_check` 为空；旧账号 `data-model.md` Account.kind 为 `'imap'`；同一 `data-model.md` Account.email 可建多个存档但 IMAP 账号仍唯一（Account 部分唯一索引）；存档账号允许 `data-model.md` Account.port 为 0 而 IMAP 账号仍要求 1–65535；同一存档可有多个 `data-model.md` Folder.role = `'archive'` 文件夹，`data-model.md` Folder.path 在存档内唯一，日常账号每种角色仍唯一；删除存档账号级联清除 `data-model.md` Folder.parent_id 子树、`data-model.md` ArchiveMessage.message_id、`data-model.md` ArchiveImport.account_id、`data-model.md` ArchiveImportFailure.import_id 关联行
- [x] T004 [P] 在 `Tests/MyMailCoreTests/Archive/ArchiveBlobStoreTests.swift` 写测试：按 SHA-256 命名、写入后可读回原字节、LZFSE 压缩、同内容重复写入只有一个文件、原子写入（中途失败不留半个文件）、孤儿文件清理只删除未被 `data-model.md` ArchiveMessage.blob 引用的文件（research R902、R907）
- [x] T005 [P] 在 `Tests/MyMailCoreTests/Archive/ArchiveDedupeTests.swift` 写去重键测试：有 Message-ID → `m:`（去尖括号与空白，区分大小写）；无 Message-ID 有发件人与日期 → `h:`；都没有 → `r:` 原件哈希；超长 Message-ID 改用 `h:`，使 `data-model.md` ArchiveMessage.dedupe_key ≤ 1000 字符；日期不确定判定与备选顺序（早于 1980、晚于导入时刻 2 天、缺失、无法解析）对应 `data-model.md` ArchiveMessage.date_uncertain（research R906、R908）
- [x] T006 [P] 在 `Tests/MyMailCoreTests/Archive/ArchiveImporterTests.swift` 用一个测试用的内存来源写导入管线测试：每项恰好计入 imported/duplicate/skipped_non_mail/failed 之一且总和等于 `data-model.md` ArchiveImport.processed；同一来源导入两次第二次新增 0；同一邮件进入两个文件夹时两行 `message` 共用一个原件；单项解析失败不影响其余并写入 `data-model.md` ArchiveImportFailure.reason；分批提交（每 25 项或 0.5 秒，见 research R907）且进度写入 `data-model.md` ArchiveImport.resume_after；取消在 5 秒内生效、状态为 `cancelled`；从 `resume_after` 继续后最终结果与一次完成相同；启动时 `running` 变为 `interrupted`；磁盘不足时转 `paused_disk`；同一存档同时只允许一个 `running` 任务（`data-model.md` ArchiveImport.state 流转）；导入的邮件 `data-model.md` Folder.phase 为 complete、`message.body_state` 为 complete、`seen` 来自来源
- [x] T007 [P] 在 `Tests/MyMailCoreTests/Archive/ArchiveAccountTests.swift` 写测试：存档账号 `canSend == false`、没有钥匙串条目；`SyncEngine` 刷新、自动收信、IDLE、`flushPendingWrites` 都跳过存档；统一收件箱、`unreadCounts`、`takeNotifications`、Dock 总数不含存档邮件（FR-909、SC-906）；`data-model.md` Account.display_name 去首尾空白、1–100 字符

### 实现

- [x] T008 在 `Sources/MyMailCore/Storage/Schema.swift` 实现 v8 迁移（version = 8）：重建 `account`（新增 `data-model.md` Account.kind，CHECK `kind = 'archive' OR port BETWEEN 1 AND 65535`，部分唯一索引 `account_imap_unique`），重建 `folder`（`data-model.md` Folder.role 增加 `'archive'`、新增 `data-model.md` Folder.parent_id、部分唯一索引 `folder_role_unique` 与 `folder_archive_path`），新建 `archive`（`data-model.md` Archive.account_id、Archive.sources）、`archive_message`（`data-model.md` ArchiveMessage.folder_id + ArchiveMessage.dedupe_key 唯一、ArchiveMessage.blob 索引、ArchiveMessage.date_uncertain 0/1）、`archive_import`（`data-model.md` ArchiveImport.format、ArchiveImport.state 取值、各计数 ≥ 0）、`archive_import_failure`（`data-model.md` ArchiveImportFailure.reason 取值、ArchiveImportFailure.subject ≤ 200）；沿用关闭外键 + 事务内复制的重建方式，结束后检查外键
- [x] T009 [P] 在 `Sources/MyMailCore/Accounts/Account.swift` 增加 `AccountKind` 与 `Account.kind`/`isArchive`（编解码兼容旧数据默认 `.imap`），在 `Sources/MyMailCore/Compose/ComposeService.swift` 使存档 `canSend` 恒为 false；在 `Sources/MyMailCore/Service/MailService.swift` 的 `FolderRole` 增加 `.archive`，并检查所有 `switch` 与按角色枚举的地方只对日常角色生效
- [x] T010 在 `Sources/MyMailCore/Storage/MailStore.swift` 读写账号与文件夹时带上 `kind`、`parent_id`；`accounts()` 返回全部账号，新增 `mailAccounts()` 只返回 IMAP 账号；在 `Sources/MyMailCore/Sync/SyncEngine.swift` 与 `MailService` 的刷新、自动收信、写回待发标记等循环改用日常账号（T007）
- [x] T011 [P] 实现 `Sources/MyMailCore/Archive/ArchiveBlobStore.swift`：内容寻址路径 `archives/<账号 id>/<前 2 位>/<sha256>.eml.lzfse`、临时文件 + 原子改名、读取解压、按账号统计目录大小、孤儿清理（T004）
- [x] T012 [P] 实现 `Sources/MyMailCore/Archive/ArchiveDedupe.swift`：去重键与日期不确定判定（T005，research R906、R908）
- [x] T013 实现 `Sources/MyMailCore/Archive/ArchiveSource.swift`：统一的 `ImportItem`（原件字节或“非邮件”标记、文件夹路径、来源位置、可选已读/已标记/备选日期）与 `ArchiveSourceReader` 协议（扫描结果、从某位置起的异步序列、按位置重读单项供“另存失败项”）；格式识别入口（具体格式在各故事中实现）
- [x] T014 实现 `Sources/MyMailCore/Archive/ArchiveStore.swift`（`MailStore` 扩展）：建立存档账号与 `data-model.md` Archive.sources 记录（最多 50 条）、按路径查找或建立存档文件夹（`data-model.md` Folder.path 以 U+001F 连接、Folder.display_name 原样、文件夹内 uid 递增）、一批导入项在一个事务内写入 `message`/`message_body`/`attachment`/`archive_message`/全文索引/地址索引/置顶（已标记 → 置顶，置顶时间取邮件日期，research R910）并更新任务计数；任务与失败项读写；启动时把 `running` 改为 `interrupted`
- [x] T015 实现 `Sources/MyMailCore/Archive/ArchiveImporter.swift`（actor）：读取来源 → `MIMEParser` 解析 → 去重 → 先写原件再分批提交（每 25 项或 0.5 秒）→ 进度事件；取消、继续、磁盘不足暂停（`DiskGuard`）、来源不可读转 `failed`、结束时孤儿清理；同一时间只执行一个任务，其余排队（T006，research R907）
- [x] T016 新建 `Sources/MyMailCore/Service/ArchiveService.swift`：面向界面的 `scan(urls)`、`startImport`、`cancelImport`、`resumeImport`、`imports(accountID)`、`failures(importID)`，以及 `MailEvent` 新增 `archiveImportProgress`、`archiveImportFinished`；`MailService` 启动时调用中断标记并恢复排队

**Checkpoint**：用测试来源可以把邮件导入存档账号，日常账号的同步、未读、通知完全不受影响。

---

## Phase 3: User Story 1 - 把 Outlook 导出的整个邮箱导入成存档 (Priority: P1) 🎯 MVP

**Goal**：选中 .olm → 确认页 → 后台导入 → 侧边栏出现与 Outlook 文件夹一致的存档。

**Independent Test**：导入合成 .olm（多文件夹、中英文、附件、内嵌图片、联系人与日历），对比文件夹、数量、内容、附件与跳过计数（quickstart 手动验收 1–3、5–6）。

### 测试（先写）

- [x] T017 [P] [US1] 在 `Tests/MyMailCoreTests/Archive/ZipReaderTests.swift` 写测试：读中央目录、存储与 Deflate 条目流式读出原字节、ZIP64（条目数、偏移、大小超过 32 位）、UTF-8 标志与无标志时 UTF-8/CP437 文件名、加密条目报 `encrypted_entry`、未知压缩方式报 `unsupported_compression`、截断文件报错而不崩溃（research R903）
- [x] T018 [P] [US1] 在 `Tests/MyMailCoreTests/Archive/OLMMessageTests.swift` 写测试：OPF 元素映射为标准邮件的各个头（contracts/import-formats.md §4）；`OPFMessageCopySentTime` 按 UTC 解释，缺失时用 `ReceivedTime`；`FromAddresses` 优先、缺失用 `SenderAddress`；HTML 转义正确还原；纯文本 + HTML 成 `multipart/alternative`；`OPFAttachmentContentID` 非空的附件进入 `multipart/related` 且阅读时内嵌图片显示；普通附件 base64 且文件名 RFC 2231 编码；中文主题与名称经 `MIMEParser` 往返一致；`OPFMessageGetIsRead` 与 `OPFMessageCopyGetFlagStatus` 取值规则（research R904）；缺少附件条目时邮件仍生成并报 `missing_attachment`
- [x] T019 [P] [US1] 在 `Tests/MyMailCoreTests/Archive/OLMSourceTests.swift` 写测试：识别规则（contracts/import-formats.md §1，非 Outlook ZIP、没有邮件的 .olm、.pst 的说明）；扫描结果按邮箱、文件夹层级给出精确数量、非邮件项数与空间估算（§2）；多邮箱分别建存档与合并为一个存档两种映射（§3）；`message_NNNNN.xml` 以外的条目不当作邮件；导入合成 .olm 后存档文件夹树与数量正确

### 实现

- [x] T020 [P] [US1] 实现 `Sources/MyMailCore/Archive/ZipReader.swift`：结尾记录与 ZIP64 结尾记录定位、中央目录解析、按条目随机读取、存储/Deflate（Compression `COMPRESSION_ZLIB` 流式）、文件名解码（T017）
- [x] T021 [P] [US1] 从 `Sources/MyMailCore/Compose/OutgoingMIME.swift` 抽出 RFC 2047 编码词、地址行、RFC 2231 文件名参数、base64 折行写法到 `Sources/MyMailCore/Compose/MIMEWriting.swift`，`OutgoingMIME` 改为调用它（现有发信测试必须全部保持通过）
- [x] T022 [US1] 实现 `Sources/MyMailCore/Archive/OLMMessage.swift`：`XMLParser` 解析单个 `<emails><email>`，按 research R904 合成 UTF-8 标准邮件（加 `X-Inlook-Archive-Source: olm`），输出已读、已标记、备选日期（T018）
- [x] T023 [US1] 实现 `Sources/MyMailCore/Archive/OLMSource.swift`：识别、扫描（多邮箱、文件夹树、数量、非邮件项、空间）、按排序后的条目序号产出 `ImportItem`、按位置重读单项（T019）
- [x] T024 [US1] 在 `Sources/MyMailCore/Service/ArchiveService.swift` 接入 .olm：新建存档（名称默认值按 `data-model.md` Account.display_name）、选择的邮箱、分别/合并映射、空间不足（可用 − 1 GiB）时拒绝开始（FR-902）
- [x] T025 [P] [US1] 新建 `Sources/inlook/ArchiveController.swift`：持有扫描结果、进行中的任务与进度、完成摘要，订阅导入事件；在 `Sources/inlook/AppModel.swift` 创建并启动
- [x] T026 [US1] 新建 `Sources/inlook/Views/ArchiveImportSheet.swift`：来源信息、邮箱勾选与文件夹树、跳过项说明、导入目标（新建名称 / 已有存档、分别/合并）、空间与不足时的说明、“开始导入”（contracts/ui.md §2）；在 `Sources/inlook/InlookApp.swift` 加“文件 → 导入邮件存档…”（⇧⌘I）与打开面板，在 `Sources/inlook/Views/SidebarView.swift` 底部加“导入存档”按钮
- [x] T027 [US1] 新建 `Sources/inlook/Views/ArchiveSidebarSection.swift`：“存档”分组、存档标题与“存档”标签、可展开的文件夹树（显示邮件数）、导入中的进度行；`Sources/inlook/AppModel.swift` 的 `SidebarItem` 增加 `.archive(accountID)` 与 `.archiveFolder(accountID, folderID)`（contracts/ui.md §4）
- [x] T028 [US1] 新建 `Sources/inlook/Views/ArchiveProgressView.swift`：进度面板（已处理/总数、当前文件夹、预计剩余时间、取消与“正在停止…”）与完成摘要（各类数量），完成时自动出现一次（contracts/ui.md §3）
- [x] T029 [P] [US1] 在三个 `Sources/MyMailCore/Resources/*.lproj/Localizable.strings` 中加入本故事的新文字（简中、英、日），`L10nTests` 通过

**Checkpoint**：.olm 可完整导入并在侧边栏看到存档，日常使用不受影响。

---

## Phase 4: User Story 2 - 在 inlook 里阅读和搜索存档 (Priority: P1) 🎯 MVP

**Goal**：存档像普通邮箱一样可浏览、搜索、阅读、看附件、置顶、回复转发，全部离线可用，并按设置供 AI 读取。

**Independent Test**：在存档中搜索、阅读、预览与另存附件，检查不影响日常未读与统一收件箱；断网重复一遍；AI 客户端读取存档（quickstart 手动验收 6–8、12）。

### 测试（先写）

- [x] T030 [P] [US2] 在 `Tests/MyMailCoreTests/Archive/ArchiveQueryTests.swift` 写测试：`Scope.archive`、`Scope.archiveFolder` 只返回对应邮件；“全部收件箱”无关键词时不含存档、有关键词时包含存档且 `MessageSummary.archiveName` 有值（data-model“范围”，research R909）；选中存档时只搜该存档；存档与日常邮件混合时按日期倒序
- [x] T031 [P] [US2] 在 `Tests/MyMailCoreTests/Archive/ArchiveReadingTests.swift` 写测试：打开存档邮件不联网（无会话也能读）；GBK/GB18030/RFC 2047 正文与主题正确；附件与内嵌图片从原件按 part ID 取出，清理附件缓存后仍可再次取出；`setSeen` 只改本机、不写 `pending_seen`、不改变账号状态；`markSpam`/`markNotSpam`/`moveMessage` 对存档邮件拒绝（FR-911）；置顶与取消置顶可用；`data-model.md` ArchiveMessage.date_uncertain 透传到详情
- [x] T032 [P] [US2] 在 `Tests/MyMailCoreTests/Compose/ArchiveReplyTests.swift` 写测试：回复/回复全部/转发存档邮件时发件账号取当前选中的可发信账号，否则第一个可发信账号；回复全部排除存档原地址；没有可发信账号时报“存档不能发信”说明（research R911）
- [x] T033 [P] [US2] 在 `Tests/MyMailCoreTests/AI/AIArchiveTests.swift` 写测试（contracts/ai-access.md）：存档默认不开放；开放后 `list_accounts` 带 `archive: true` 与文件夹 `folder_id`/`path`；`search_messages` 支持 `folder: "archive"` 与 `folder_id`，未开放的 `folder_id` → `not_found`；`get_message` 读存档不联网；`create_draft` 回复存档邮件使用日常账号、`account` 指向存档 → `unsupported`；`move_to_junk` 对存档逐项 `skipped`/`archive`，不加发件人规则、不写记录

### 实现

- [x] T034 [US2] 在 `Sources/MyMailCore/Storage/MailStore.swift` 实现存档范围：`Scope` 新增两种情况、`scopeCondition` 与搜索扩大规则、摘要列带出存档显示名；`MailService.messages`、`historyIncomplete` 支持新范围（T030）
- [x] T035 [US2] 在 `Sources/MyMailCore/MIME/MIMEParser.swift` 增加“按 part ID 取出该部分原始内容”；在 `Sources/MyMailCore/Service/MailService.swift` 让存档邮件的 `message`、`attachmentFile` 从原件取（结果仍放入附件缓存），`setSeen` 只改本机，`markSpam`/`markNotSpam`/`moveMessage` 拒绝存档（T031）
- [x] T036 [US2] 在 `Sources/MyMailCore/Compose/ComposeService.swift` 与 `Sources/inlook/AppModel+Compose.swift` 实现存档邮件的回复/转发发件账号规则与无可发信账号时的说明（T032）
- [x] T037 [US2] 在 `Sources/MyMailCore/AI/AITools.swift`、`AIMailReader.swift`、`AIDraftService.swift`、`AIJunkService.swift` 实现 contracts/ai-access.md 的增量（含工具描述补充），并同步更新 `docs/mcp-setup.md`（T033）
- [x] T038 [US2] 界面：`Sources/inlook/Views/MessageListView.swift` 与 `MessageRow.swift` 显示存档标题与“存档 · 名称”标签、“日期不确定”；`Sources/inlook/Views/ReaderView.swift` 与右键菜单对存档隐藏“标为垃圾/不是垃圾/移动/删除”，保留置顶、已读/未读、回复、转发、附件；`Sources/inlook/Views/AISettingsView.swift` 账号列表中存档带“存档”标签（contracts/ui.md §5、§7）
- [x] T039 [P] [US2] 补齐本故事新文字的三种语言翻译

**Checkpoint**：存档可读可搜，断网可用，AI 按设置可读存档但不能改动它。MVP 完成。

---

## Phase 5: User Story 3 - 导入零散的 .eml 和 .mbox (Priority: P2)

**Goal**：.eml（单个、多个、目录）、.mbox 文件与 Apple 邮件 .mbox 包导入同一个存档；拖放等同菜单导入。

**Independent Test**：分别导入单个 .eml、多个 .eml、含子目录的 .eml 目录、.mbox 文件、.mbox 包，检查文件夹映射与去重（quickstart 手动验收 10）。

### 测试（先写）

- [x] T040 [P] [US3] 在 `Tests/MyMailCoreTests/Archive/MboxSourceTests.swift` 写测试：按“文件开头或空行后的 `From ` 行”分割、正文中 `From ` 不误切、`>From`/`>>From` 去掉一层、忽略 `Content-Length`、跨 64 KiB 块边界的分隔行、`Status`/`X-Status`/`X-Mozilla-Status` 已读与已标记、分隔行日期作为备选、Apple 邮件包与无扩展名 Thunderbird 文件识别、按字节偏移继续（contracts/import-formats.md、research R905）
- [x] T041 [P] [US3] 在 `Tests/MyMailCoreTests/Archive/EMLSourceTests.swift` 写测试：目录映射（选中目录为顶层、子目录为子文件夹、目录中的 .mbox 成为该层文件夹）、跳过隐藏文件与 `.DS_Store`、扩展名不分大小写、单个与多个 .eml 进入所选文件夹（默认“导入的邮件”）、超过 200 MiB 报 `too_large`、不是邮件的 .eml 报 `unreadable`、文件修改时间作为最后的日期备选

### 实现

- [x] T042 [P] [US3] 实现 `Sources/MyMailCore/Archive/MboxSource.swift`（流式分割、转义还原、状态头、扫描计数、偏移继续、按位置重读）
- [x] T043 [P] [US3] 实现 `Sources/MyMailCore/Archive/EMLSource.swift`（文件与目录遍历、文件夹映射、扫描、按排序后的序号继续、按位置重读）
- [x] T044 [US3] 在 `Sources/MyMailCore/Service/ArchiveService.swift` 接入两种格式与混合目录；确认页支持“导入到已有存档”与目标文件夹选择（`data-model.md` ArchiveImport.target_folder_id）
- [x] T045 [US3] 拖放：`Sources/inlook/Views/SidebarView.swift` 与 `ArchiveSidebarSection.swift` 接受文件/目录拖入（拖到存档上预选该存档），存档右键“导入到此存档…”（contracts/ui.md §1）
- [x] T046 [P] [US3] 补齐本故事新文字的三种语言翻译

**Checkpoint**：三种格式都能进入同一存档且互相去重。

---

## Phase 6: User Story 4 - 放心地反复导入和管理存档 (Priority: P2)

**Goal**：重复导入不重复、中断可继续、失败可查可另存；存档可改名、删除并释放空间；存储页单列存档。

**Independent Test**：同一文件导入两次、重叠来源先后导入、导入中强制退出后重开继续；改名与删除存档并核对空间（quickstart 手动验收 3–5、9、11）。

### 测试（先写）

- [x] T047 [P] [US4] 在 `Tests/MyMailCoreTests/Archive/ArchiveLifecycleTests.swift` 写测试：两份重叠 30% 的来源先后导入无重复无遗漏（SC-903）；模拟进程中断（任务停在中途、留下孤儿原件）后重开为 `interrupted`，继续后数量与一次完成相同且孤儿被清理（SC-904）；来源被移走时转 `failed` 并保留已导入邮件；失败项按位置重读原始内容，来源不可用时报不可用；重命名遵守 `data-model.md` Account.display_name 规则；删除存档在一个事务内删除全部记录（含 008 的 `ai_access_account`、`ai_item`）并删除原件目录与附件缓存；正在导入时删除先取消导入
- [x] T048 [P] [US4] 在 `Tests/MyMailCoreTests/Archive/ArchiveStorageTests.swift` 写测试：`StorageUsage.archives` 每项 = 原件目录大小 + 数据库估算；删除后实际减少量与显示值误差 < 5%（SC-907）；`clearCache` 后存档邮件数量不变、附件仍可打开（FR-914）

### 实现

- [x] T049 [US4] 在 `Sources/MyMailCore/Archive/ArchiveStore.swift` 与 `Sources/MyMailCore/Service/ArchiveService.swift` 实现重命名、删除（后台执行、删除中隐藏、先取消进行中的导入）、失败项另存、清除失败记录、存档用量估算（T047、T048，research R912）
- [x] T050 [US4] 界面：侧边栏存档的“已中断/已取消/空间不足”状态行与“继续导入”；失败清单表格、“另存原始内容…”“清除记录”；存档右键“重命名…”（内联编辑）、“上次导入结果”、“删除存档…”确认框（文字见 contracts/ui.md §3、§6）；修改 `Sources/inlook/Views/ArchiveSidebarSection.swift` 与 `ArchiveProgressView.swift`
- [x] T051 [US4] 在 `Sources/inlook/Views/SettingsView.swift` 存储页加入存档占用列表与“存档不是缓存”说明（contracts/ui.md §7）
- [x] T052 [P] [US4] 补齐本故事新文字的三种语言翻译

**Checkpoint**：所有用户故事完成。

---

## Phase 7: Polish & Cross-Cutting

- [x] T053 [P] 新建 `Tests/MyMailCoreTests/Performance/ArchivePerformanceTests.swift`：2 万封含附件的合成 .olm 导入速度 ≥ 25 封/秒（SC-901）；导入进行中界面搜索 p95 < 300 毫秒；7 万日常 + 3 万存档时搜索 p95 < 300 毫秒、首屏 < 2 秒（SC-905）；记录单封最大内存
- [x] T054 [P] 更新 `README.md`（新增“导入历史邮件存档”一节：支持格式、如何从旧版/新版 Outlook 导出、存档的限制与删除）与 `specs/roadmap.md` 状态
- [ ] T055 全量 `swift test`、`swift build`、`scripts/build-app.sh` 打包；在演示副本上按 quickstart 手动验收 1–12 并记录结果（不碰日常使用的 inlook）
- [ ] T056 用户用自己的真实 .olm 或 .eml 按 quickstart“真实数据验收”核对数量、内容、日期与已读/旗标，结果填入 quickstart 记录表

---

## Dependencies & Execution Order

- **Phase 1 → Phase 2**：T002 的样本生成器被大部分测试使用。
- **Phase 2 阻塞所有故事**。T008（迁移）→ T009/T010 → T014 → T015 → T016；T011、T012、T013 可与 T009/T010 并行。
- **US1（Phase 3）**：T020、T021 并行 → T022 → T023 → T024；界面 T025 → T026/T027 → T028。
- **US2（Phase 4）**：只依赖 Phase 2（测试直接用 `ArchiveStore` 写入）；可与 US1 并行。T034 → T038；T035、T036、T037 互相独立。
- **US3（Phase 5）**：依赖 Phase 2；T045 依赖 US1 的 T026/T027。
- **US4（Phase 6）**：依赖 Phase 2；界面 T050 依赖 US1 的 T027/T028。
- **Polish**：T053 依赖 US1 的 .olm 导入；T055 在所有故事之后；T056 由用户完成。

## Parallel Example

```text
# Phase 2 测试一起写：
T003 MigrationTests  ·  T004 ArchiveBlobStoreTests  ·  T005 ArchiveDedupeTests  ·  T006 ArchiveImporterTests  ·  T007 ArchiveAccountTests

# US1 测试一起写，再并行实现底层：
T017 ZipReaderTests  ·  T018 OLMMessageTests  ·  T019 OLMSourceTests
T020 ZipReader  ·  T021 MIMEWriting 抽取

# US2 的四组测试互不相干：
T030 ArchiveQueryTests  ·  T031 ArchiveReadingTests  ·  T032 ArchiveReplyTests  ·  T033 AIArchiveTests

# US3 两种格式并行：
T042 MboxSource  ·  T043 EMLSource
```

## Implementation Strategy

1. **MVP = Phase 1 + 2 + US1 + US2**：能导入 .olm，并在 inlook 里像普通邮箱一样读、搜、看附件，AI 可按设置读取。到此即可让用户用真实 .olm 试用。
2. 若用户拿不到 .olm，可把 US3（.eml/.mbox）提前到 US1 之后、US2 之前，用拖出的 .eml 验收同一管线。
3. US4 补齐长期使用的可靠性与管理（中断继续的界面、失败清单、改名、删除、用量）。
4. 每个故事结束时运行全量测试并在演示副本上检查该故事的独立验收。

## Phase 8: Convergence

> **2026-12-19 搁置**：用户决定 spec 009 暂不继续。T055、T056 与本阶段 T057–T063 保留为未完成，恢复时从这里接着做。

- [ ] T057 在 `Sources/inlook/Views/AttachmentBar.swift` 让阅读区的附件可拖到访达或其他应用（经 `MailService.attachmentFile` 取文件，存档邮件从原件取出、离线可用） per FR-910 (partial)
- [ ] T058 在 `Sources/inlook/Views/ArchiveImportSheet.swift` 与 `Sources/MyMailCore/Service/ArchiveService.swift` 支持导入到已有存档时选择已有目标文件夹，并写入 `data-model.md` ArchiveImport.target_folder_id per FR-902 (partial)
- [ ] T059 改正 `README.md`“导入历史邮件存档”与 `specs/009-mail-archive-import/quickstart.md`“真实数据验收”中新版 Outlook 的导出说明：新版不能全选拖出 .eml，只能用“文件 → 另存为...”逐封存（已在新版 Outlook 实测） per FR-901 (contradicts)
- [ ] T060 在 `Sources/inlook/Views/MessageRow.swift` 为日期不确定的存档邮件显示“日期不确定”标记（需要摘要带出 `data-model.md` ArchiveMessage.date_uncertain） per T038 / contracts/ui.md (partial)
- [ ] T061 在 `Sources/inlook/Views/ArchiveSidebarSection.swift` 把存档“重命名…”改为侧边栏内联编辑，或在 `contracts/ui.md` 记录保留弹窗的取舍 per T050 (partial)
- [ ] T062 在 `Tests/MyMailCoreTests/Performance/ArchivePerformanceTests.swift` 补齐 2 万封含附件 .olm 的导入速度测试，以及 7 万日常 + 3 万存档时搜索 p95 < 300 毫秒、首屏 < 2 秒的测试 per SC-901、SC-905 (partial)
- [ ] T063 让 `specs/009-mail-archive-import/data-model.md` 的 `MessageSummary.archiveName` 与实现一致：要么在摘要中加入该字段，要么在 data-model 中改写为“界面按账号取存档名称” per data-model.md 范围 (unrequested)
