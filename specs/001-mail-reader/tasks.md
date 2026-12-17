---

description: "Task list for inlook 邮件阅读器（第一版）"
---

# Tasks: inlook 邮件阅读器（第一版）

**Input**: Design documents from `/specs/001-mail-reader/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/（imap-subset.md、core-api.md、ui.md）, quickstart.md

**Tests**: 包含测试任务。宪法原则 V（核心逻辑测试先行，不可协商）要求 IMAP、MIME、存储与搜索、同步逻辑先写测试再实现；
界面部分按 quickstart.md 手动验收，不生成自动化界面测试。

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

## Path Conventions

单一 SwiftPM 包（见 plan.md 的 Project Structure）：
核心库 `Sources/MyMailCore/`，界面 `Sources/inlook/`，测试 `Tests/MyMailCoreTests/`，打包脚本 `scripts/`。

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: 建立可编译、可测试、可打包的空工程

- [X] T001 创建 `Package.swift`：swift-tools-version 6.0、Swift 6 语言模式、平台 macOS 15；目标 `MyMailCore`（库，链接系统 `sqlite3`）、`inlook`（可执行，依赖 `MyMailCore`）、`MyMailCoreTests`（测试，资源 `.copy("Fixtures")`）
- [X] T002 按 plan.md 建立目录骨架并放入最小占位源文件，使 `swift build` 与 `swift test` 通过：`Sources/MyMailCore/{IMAP,MIME,Storage,Sync,Accounts,Service}/`、`Sources/inlook/Views/`、`Tests/MyMailCoreTests/{Fixtures/eml,Fixtures/transcripts,Support,IMAP,MIME,Storage,Sync,Service,Accounts,Performance}/`
- [X] T003 [P] 创建 `Resources/Info.plist`：CFBundleIdentifier `local.mymail.app`、CFBundleExecutable `inlook`、LSMinimumSystemVersion `15.0`、CFBundleDevelopmentRegion `zh_CN`、版本 0.1
- [X] T004 [P] 创建 `scripts/build-app.sh`：release 构建，组装 `build/inlook.app`（可执行文件、Info.plist 和 inlook.icns），优先用 “Apple Development” 证书签名，找不到证书时临时签名并打印提示（research.md R14）

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: 所有用户故事共用的协议层、解码层、存储层、错误与账号模型、服务骨架和应用外壳

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

### Tests for Foundational（先写，确认失败后再实现）⚠️

- [X] T005 [P] IMAP 分词测试：原子、带 `\` 转义的引号字符串、字面量 `{n}` 与 `~{n}`、嵌套列表、`NIL`、方括号整体解析（`BODY[HEADER.FIELDS (FROM TO)]`、`BODY[1.2]<0>`），见 contracts/imap-subset.md「FETCH 响应解析要求」，写在 `Tests/MyMailCoreTests/IMAP/IMAPTokenizerTests.swift`
- [X] T006 [P] FETCH 响应解析测试：UID/FLAGS/INTERNALDATE/RFC822.SIZE/BODY[...] 任意顺序、服务器主动推送的仅标志 FETCH，写在 `Tests/MyMailCoreTests/IMAP/FetchResponseTests.swift`
- [X] T007 [P] BODYSTRUCTURE 解析测试：单部件、mixed 内嵌 alternative、带 RFC 2231 文件名的附件、带 Content-ID 的内嵌图片、message/rfc822；校验部件编号（`1`、`1.2`）与文字部件选择，写在 `Tests/MyMailCoreTests/IMAP/BodyStructureTests.swift`
- [X] T008 [P] 连接层测试（脚本化内存传输）：问候、带标签的 OK/NO/BAD、跨数据块的字面量读取、超时看门狗、日志中 `LOGIN` 打码为 `LOGIN *** ***`、非 ASCII 密码用字面量发送，写在 `Tests/MyMailCoreTests/IMAP/IMAPConnectionTests.swift`
- [X] T009 [P] 字符集与传输编码测试：UTF-8、GB2312/GBK/GB18030、Big5、ISO-8859-1、宽松 base64、quoted-printable 软换行，写在 `Tests/MyMailCoreTests/MIME/DecodingTests.swift`
- [X] T010 [P] 头部解码测试：RFC 2047 B/Q、相邻同字符集编码词合并（多字节汉字被拆开的情况）、编码词与普通文本混排、未编码的 8 位 GBK 头、RFC 2231 分段文件名、引号内 RFC 2047 文件名、地址解析（`"张三" <a@b.com>`、裸地址），写在 `Tests/MyMailCoreTests/MIME/HeaderDecodingTests.swift`
- [X] T011 [P] HTML 转文本与摘要测试：去除 style/script/head、换行规则、实体（含 `&#x..;`）、160 字摘要与空白合并（data-model.md Message.snippet），写在 `Tests/MyMailCoreTests/MIME/HTMLTextTests.swift`
- [X] T012 [P] 手工构造 12 封以上基础样本邮件，按 Gmail、QQ/Foxmail（GBK + base64 头）、163（GB2312 + quoted-printable）、Outlook、Apple Mail（RFC 2231）、Big5、嵌套 multipart 含内嵌图片、格式损坏（缺结束边界、坏 base64）等真实格式编写，放在 `Tests/MyMailCoreTests/Fixtures/eml/`（不得使用任何真实用户邮件）
- [X] T013 [P] 样本工厂：组合“字符集 × 头部编码方式 × 传输编码 × 客户端风格”生成至少 50 封变体邮件并给出期望的标题、发件人、附件名（SC-004 自动化部分），写在 `Tests/MyMailCoreTests/Support/FixtureFactory.swift`
- [X] T014 MIME 解析测试：对 T012、T013 的全部样本校验纯文本/HTML 选取、附件清单、内嵌图片 `cid:` 替换、标题/发件人/附件名无乱码；模糊测试（随机截断、随机字节扰动）保证不崩溃（SC-008），写在 `Tests/MyMailCoreTests/MIME/MIMEParserTests.swift`（依赖 T012、T013）
- [X] T015 [P] 数据库与表结构测试：临时目录建库、WAL、重复建表幂等、删除账号级联删除文件夹/邮件/正文/附件/两张索引行，写在 `Tests/MyMailCoreTests/Storage/SchemaTests.swift`
- [X] T016 [P] 存储读写测试：按 `(folder_id, uid)` 幂等插入（data-model.md Message.uid）、正文 LZFSE 压缩往返（data-model.md MessageBody.text_z、MessageBody.html_z）、附件只存元数据（data-model.md Attachment）、`body_state` 合法转换（data-model.md Message.body_state）、插入与删除时同步写入/移除 `fts_tri`、`fts_bi` 行，写在 `Tests/MyMailCoreTests/Storage/MailStoreTests.swift`
- [X] T017 [P] 账号模型测试：校验规则（data-model.md Account.email、Account.host、Account.port、Account.username）、`(email, host)` 唯一、按邮箱域名识别服务商（gmail.com、qq.com、foxmail.com、163.com、126.com、icloud.com），写在 `Tests/MyMailCoreTests/Accounts/AccountTests.swift`
- [X] T018 [P] 测试支撑：内存假服务器，实现 contracts/imap-subset.md 的全部命令，可配置能力（SPECIAL-USE、XLIST、CONDSTORE、ID）、文件夹命名风格（Gmail/QQ/163/iCloud），可注入故障（认证失败、未开启 IMAP、“Unsafe Login”、中途断线、UIDVALIDITY 变化、超时），并记录收到的命令供断言，写在 `Tests/MyMailCoreTests/Support/FakeIMAPServer.swift`

### Implementation for Foundational

- [X] T019 [P] 网络抽象 `Transport` 协议与基于 Network 框架的 TLS 实现（连接超时 20 秒，research.md R9），写在 `Sources/MyMailCore/IMAP/Transport.swift`
- [X] T020 [P] 实现 IMAP 分词器，写在 `Sources/MyMailCore/IMAP/IMAPTokenizer.swift`（使 T005 通过）
- [X] T021 实现 IMAP 连接：标签管理、含字面量的响应读取、命令超时（普通 60 秒、大块下载 300 秒）、字符串转义与非 ASCII 字面量、`LOGIN` 日志打码，写在 `Sources/MyMailCore/IMAP/IMAPConnection.swift`（依赖 T019、T020；使 T008 通过）
- [X] T022 [P] 实现 FETCH 数据项解析，写在 `Sources/MyMailCore/IMAP/FetchResponse.swift`（依赖 T020；使 T006 通过）
- [X] T023 [P] 实现 BODYSTRUCTURE 解析、文字部件选择、附件与内嵌图片提取（research.md R6），写在 `Sources/MyMailCore/IMAP/BodyStructure.swift`（依赖 T020；使 T007 通过）
- [X] T024 [P] 实现字符集转换（GB2312/GBK 按 GB18030 解码，其余经 IANA 名称转换，失败时依次回退 UTF-8、GB18030、有损 UTF-8），写在 `Sources/MyMailCore/MIME/Charset.swift`
- [X] T025 [P] 实现 base64 与 quoted-printable 宽松解码，写在 `Sources/MyMailCore/MIME/TransferDecoding.swift`
- [X] T026 实现 RFC 2047/2231 头部解码与地址解析，写在 `Sources/MyMailCore/MIME/HeaderDecoding.swift`（依赖 T024、T025；使 T009、T010 通过）
- [X] T027 [P] 实现 HTML 转文本、HTML 转义、链接识别、摘要生成，写在 `Sources/MyMailCore/MIME/HTMLText.swift`（使 T011 通过）
- [X] T028 [P] 实现日期解析（INTERNALDATE 与 RFC 2822，含括号注释和多种格式），写在 `Sources/MyMailCore/MIME/DateParsing.swift`
- [X] T029 实现 MIME 解析器：换行规范化、头/体拆分、multipart 递归、文字与附件分类、`cid:` 替换为 data URI，写在 `Sources/MyMailCore/MIME/MIMEParser.swift`（依赖 T024–T028；使 T014 通过）
- [X] T030 [P] 实现错误类型与中文文字（每种错误的 userMessage 与 advice 逐字采用 contracts/ui.md「错误信息对照表」），写在 `Sources/MyMailCore/Service/MailError.swift`
- [X] T031 实现 SQLite 封装：打开、WAL、预编译语句与参数绑定、事务、`SQLITE_FULL` 时回滚并抛出 `MailError.diskFull`，写在 `Sources/MyMailCore/Storage/Database.swift`（依赖 T030）
- [X] T032 实现建表：`account`（data-model.md Account.id、Account.email、Account.provider、Account.host、Account.port、Account.username，唯一 `(email, host)`）、`folder`（data-model.md Folder.role、Folder.phase、Folder.oldest_synced_uid 等，唯一 `(account_id, role)`）、`message`（data-model.md Message.uid、Message.date、Message.seen、Message.has_attachments、Message.body_state，唯一 `(folder_id, uid)`，索引 `(folder_id, date DESC)`、`(date DESC)`）、`message_body`、`attachment`、两张无内容 FTS5 表 `fts_tri`（trigram）与 `fts_bi`（unicode61），均 `contentless_delete=1`，外键级联删除，写在 `Sources/MyMailCore/Storage/Schema.swift`（依赖 T031；使 T015 通过）
- [X] T033 [P] 实现中文两字组拆分（只拆连续汉字段，输出空格分隔的相邻两字组合），写在 `Sources/MyMailCore/Storage/CJKBigrams.swift`
- [X] T034 实现存储读写：账号/文件夹/邮件头/正文（LZFSE，data-model.md MessageBody.text_z、MessageBody.html_z）/附件元数据（data-model.md Attachment.part_id、Attachment.is_inline）的增删改查；邮件写入、正文到达、删除时维护 `fts_tri`（subject、people、body、attachments）与 `fts_bi`；`Message.date` 优先 INTERNALDATE（data-model.md Message.date）；有非内嵌附件时置位（data-model.md Message.has_attachments），写在 `Sources/MyMailCore/Storage/MailStore.swift`（依赖 T032、T033；使 T016 通过）
- [X] T035 [P] 实现账号模型：`Account`、`AccountDraft`（校验与默认值见 data-model.md Account.email、Account.host、Account.port、Account.username、Account.display_name）、`Provider` 预设（Gmail 排第一，其次 QQ、163、126、iCloud、腾讯企业邮箱、其他 IMAP 邮箱；每项含服务器地址、密码框标签与中文获取说明，见 contracts/ui.md「添加账号」）、按域名识别服务商，写在 `Sources/MyMailCore/Accounts/Account.swift`（使 T017 通过）
- [X] T036 [P] 实现凭据存储：`CredentialStore` 协议、钥匙串实现（service `MyMail.IMAP`、account 为账号 ID）、测试用内存实现，写在 `Sources/MyMailCore/Accounts/Keychain.swift`
- [X] T037 实现服务骨架：`MailService` actor、公开 `init(directory:)` 与供测试注入传输工厂/凭据存储/磁盘检查/时钟的内部初始化器、`events` 异步流、`accounts()`、`providers()`、`provider(forEmail:)`，以及 contracts/core-api.md 中的全部值类型（`Scope`、`FolderRole`、`PageRequest`、`MessagePage`、`MessageSummary`、`MessageDetail`、`AttachmentInfo`、`UnreadCounts`、`StorageUsage`、`MailEvent`），写在 `Sources/MyMailCore/Service/MailService.swift`（依赖 T034–T036）
- [X] T038 实现应用外壳：`@main` 应用、三栏 `NavigationSplitView` 空白界面（侧边栏/列表/“选择一封邮件阅读”）、`AppModel` 持有 `MailService` 并订阅 `events`，写在 `Sources/inlook/InlookApp.swift` 与 `Sources/inlook/AppModel.swift`（依赖 T037）

**Checkpoint**: `swift test` 全部通过，`scripts/build-app.sh` 能生成并打开空白的 inlook.app

---

## Phase 3: User Story 1 - 添加邮箱并阅读邮件 (Priority: P1) 🎯 MVP

**Goal**: 用户添加 Gmail 或其他 IMAP 邮箱后，很快看到收件箱和已发送的最新邮件，能安全地阅读正文、查看和保存附件，打开即标为已读

**Independent Test**: 用一个真实 Gmail 账号（应用专用密码）完成添加，确认收件箱列表几秒内出现、能阅读邮件和附件、远程图片默认被阻止、“已发送”可查看（quickstart.md「US1」1～9）

### Tests for User Story 1 ⚠️

> **NOTE: Write these tests FIRST, ensure they FAIL before implementation**

- [X] T039 [P] [US1] 修改版 UTF-7 解码测试（`&XfJT0ZAB-` → “已发送”、`&-` → `&`、纯 ASCII 原样），写在 `Tests/MyMailCoreTests/IMAP/ModifiedUTF7Tests.swift`
- [X] T040 [P] [US1] 文件夹识别测试（用 FakeIMAPServer）：LIST 的 `\Sent` 属性（Gmail/163 风格）、仅 XLIST（QQ 风格）、按名称回退（`Sent Messages`、`已发送`、本地化的 `[Gmail]/已发邮件`），产出 data-model.md Folder.role 与 Folder.path、Folder.display_name，写在 `Tests/MyMailCoreTests/IMAP/FolderDiscoveryTests.swift`
- [X] T041 [P] [US1] 添加账号测试：`ID` 在 `LOGIN` 之前发送；`SELECT` 返回 “Unsafe Login” 时重发 `ID` 并重试一次；认证失败映射为按服务商区分建议的 `authenticationFailed` 且账号和凭据均未保存；成功时保存账号与凭据并建立收件箱、已发送两个文件夹（data-model.md Folder.role），写在 `Tests/MyMailCoreTests/Service/AddAccountTests.swift`
- [X] T042 [P] [US1] 首次同步测试：按序号取最新 200 封头信息（contracts/imap-subset.md「取邮件」第一行）、随后按每批 50 封下载文字部件 `BODY.PEEK[<part>]<0.524288>`、超过 512 KB 标记已截断（data-model.md Message.body_state = 2）、BODYSTRUCTURE 无法解析且小于 2 MB 时整封下载、文件夹进入 backfilling（data-model.md Folder.phase）、发出 `messagesChanged` 事件，写在 `Tests/MyMailCoreTests/Sync/InitialSyncTests.swift`
- [X] T043 [P] [US1] 阅读测试：`message(id)` 返回详情；正文未下载或已截断时经交互连接补全；`cid:` 已替换；`attachmentFile` 按部件编号下载到缓存并返回地址；`setSeen` 发送 `UID STORE <uid> +FLAGS.SILENT (\Seen)` 与 `-FLAGS.SILENT`，且除此之外不发送任何修改服务器的命令，写在 `Tests/MyMailCoreTests/Service/ReadMessageTests.swift`

### Implementation for User Story 1

- [X] T044 [P] [US1] 实现修改版 UTF-7 解码，写在 `Sources/MyMailCore/IMAP/ModifiedUTF7.swift`（使 T039 通过）
- [X] T045 [US1] 实现文件夹识别（LIST 属性 → XLIST → 名称匹配，research.md R4），写在 `Sources/MyMailCore/IMAP/FolderDiscovery.swift`（依赖 T044；使 T040 通过）
- [X] T046 [US1] 实现账号会话：每账号一条同步连接 + 一条按需建立、空闲 2 分钟关闭的交互连接；连接流程 问候 → `ID` → `LOGIN` → `CAPABILITY`；“Unsafe Login” 重试；LOGOUT 5 秒超时，写在 `Sources/MyMailCore/Sync/AccountSession.swift`
- [X] T047 [US1] 实现单文件夹首次同步（头部优先 200 封 → 最新正文，research.md R5 第 1～2 步、R6），写入 data-model.md Message.text_parts、Message.body_state、Folder.max_uid、Folder.uid_validity，写在 `Sources/MyMailCore/Sync/FolderSync.swift`（依赖 T045、T046；使 T042 通过）
- [X] T048 [US1] 实现同步引擎的账号级编排（依次同步收件箱、已发送，发出 `status` 与 `messagesChanged` 事件），写在 `Sources/MyMailCore/Sync/SyncEngine.swift`（依赖 T047）
- [X] T049 [US1] 在 `MailService` 中实现 `addAccount`（先验证再保存，FR-004）、`refresh`、`messages(in:matching:page:)`（本故事只需空查询、按时间倒序分页 200 条）、`unreadCounts`、`message`、`attachmentFile`、`setSeen`（本地立即生效、后台经交互连接同步），写在 `Sources/MyMailCore/Service/MailService.swift`（依赖 T048；使 T041、T043 通过）
- [X] T050 [P] [US1] 实现添加账号面板：类型选择（Gmail 第一）、邮箱地址输入后自动识别服务商、随类型变化的密码框标签、中文获取说明、可折叠的高级设置（服务器/端口/用户名）、“验证并添加”与验证中状态、面板内错误显示，写在 `Sources/inlook/Views/AddAccountView.swift`（contracts/ui.md「添加账号」）
- [X] T051 [P] [US1] 实现侧边栏基础版：全部收件箱与每个账号的收件箱、已发送，未读数（为 0 不显示），底部“＋ 添加账号”，写在 `Sources/inlook/Views/SidebarView.swift`
- [X] T052 [P] [US1] 实现邮件行：未读圆点与加粗、发件人（已发送视图显示“致：收件人”）、时间格式（今天/昨天/今年/更早）、附件图标、空主题显示“（无主题）”（data-model.md Message.subject）、两行摘要，写在 `Sources/inlook/Views/MessageRow.swift`
- [X] T053 [US1] 实现邮件列表：按范围分页加载、滚动到底加载下一页、以邮件 ID 保持选中、事件到达时只刷新当前页，写在 `Sources/inlook/Views/MessageListView.swift`（依赖 T052）
- [X] T054 [P] [US1] 实现邮件网页视图：关闭邮件脚本、在最前面注入 CSP（默认只允许 `data:` 图片与内联样式，允许远程时放开图片/样式/字体）、链接一律用默认浏览器打开、应用注入的隔离脚本上报悬停链接地址、HTML 邮件白底、纯文本跟随深色模式（research.md R13），写在 `Sources/inlook/Views/MailWebView.swift`
- [X] T055 [P] [US1] 实现附件栏：文件名与约略大小（data-model.md Attachment.size）、点击打开（显示下载状态）、“存储…”保存面板且文件名去除 `/`、`:` 与控制字符（data-model.md Attachment.filename），写在 `Sources/inlook/Views/AttachmentBar.swift`
- [X] T056 [US1] 实现阅读区：主题、发件人/收件人/抄送/时间、远程图片横幅与“显示图片”（仅当前邮件）、附件栏、正文网页视图、加载中与失败重试、底部悬停链接状态栏，写在 `Sources/inlook/Views/ReaderView.swift`（依赖 T054、T055）
- [X] T057 [US1] 接线：选中邮件即打开并调用 `setSeen(true)`、首次启动无账号时自动弹出添加账号面板、侧边栏选择切换范围、`messagesChanged` 刷新列表与未读数，更新 `Sources/inlook/AppModel.swift` 与 `Sources/inlook/InlookApp.swift`（依赖 T049–T056）

**Checkpoint**: User Story 1 可独立演示：按 quickstart.md「US1」逐条验收通过（MVP）

---

## Phase 4: User Story 2 - 即时搜索邮件 (Priority: P2)

**Goal**: 搜索框边输入边出结果，支持中文、子串、数字和多关键词，离线可用，范围跟随当前视图

**Independent Test**: 在已有邮件的账号中按 quickstart.md「US2」1～6 搜索并断网复测；自动化部分为 `swift test --filter Search`

### Tests for User Story 2 ⚠️

- [X] T058 [P] [US2] 搜索语义测试：≥ 3 字走 `fts_tri` 子串（“365” 命中 “Microsoft365”）、2 个汉字走 `fts_bi`（“报销”）、1 字与 2 个拉丁字符只搜发件人/收件人/主题并返回 `searchNote`、多关键词取交集、英文大小写不敏感、范围（全部收件箱 / 某账号收件箱 / 已发送）、附件名可搜、新写入的邮件立即可搜、删除后搜不到，写在 `Tests/MyMailCoreTests/Storage/SearchTests.swift`
- [X] T059 [P] [US2] 性能测试：生成 10 万封合成中英文邮件，常见查询（3 字以上、2 个汉字、多关键词）第一页 p95 < 300 毫秒（SC-003），写在 `Tests/MyMailCoreTests/Performance/SearchPerformanceTests.swift`

### Implementation for User Story 2

- [X] T060 [US2] 实现查询规划：按空格拆词、逐词选择索引路径、拼接范围条件、按时间倒序分页、短关键词说明（research.md R11），写在 `Sources/MyMailCore/Storage/SearchIndex.swift`（使 T058、T059 通过）
- [X] T061 [US2] 在 `MailService.messages(in:matching:page:)` 中接入查询规划；当范围内任一文件夹 data-model.md Folder.phase 不是 complete 时，`searchNote` 返回“历史邮件仍在同步，结果可能不完整”，写在 `Sources/MyMailCore/Service/MailService.swift`（依赖 T060）
- [X] T062 [US2] 实现搜索界面：列表顶部搜索框（占位文字“搜索发件人、主题、正文”）、输入即查询并取消过期查询、`searchNote` 提示条、无结果文字“没有找到包含“xxx”的邮件”、清空后恢复全部，写在 `Sources/inlook/Views/MessageListView.swift` 与 `Sources/inlook/AppModel.swift`

**Checkpoint**: User Stories 1 与 2 均可独立工作；性能测试通过

---

## Phase 5: User Story 3 - 多账号统一收件箱与透明同步 (Priority: P3)

**Goal**: 多账号统一查看；后台补齐全部历史、定期收新邮件、同步他处的已读与删除；每个账号的状态与错误随时可见，互不影响；可安全删除账号；磁盘不足时安全暂停

**Independent Test**: 按 quickstart.md「US3」1～6 及边界情况抽查验收；自动化部分为 `swift test --filter Sync`

### Tests for User Story 3 ⚠️

- [X] T063 [P] [US3] 增量收信测试：`UID FETCH <max+1>:*` 并过滤 UID ≤ max 的行，更新 data-model.md Folder.max_uid，写在 `Tests/MyMailCoreTests/Sync/IncrementalSyncTests.swift`
- [X] T064 [P] [US3] 历史回填测试：按 UID 从新到旧，头信息每批 500、正文每批 50；每批后持久化 data-model.md Folder.oldest_synced_uid；中途断线后从断点继续；回填完成后 Folder.phase 变为 complete；发出 `backfillProgress` 事件（总数取自 data-model.md Folder.server_count），写在 `Tests/MyMailCoreTests/Sync/BackfillTests.swift`
- [X] T065 [P] [US3] 标志与删除核对测试：有 CONDSTORE 时用 `CHANGEDSINCE`（data-model.md Folder.highest_modseq）；无 CONDSTORE 时每次轮询核对最新 1000 封；完整核对只在 `UID SEARCH ALL` 收到 OK 后才删除本地多余邮件；核对中途断线不删除任何数据；UIDVALIDITY 变化时清空该文件夹并回到 new（data-model.md Folder.uid_validity、Folder.phase）；data-model.md Folder.last_full_reconcile 超过 60 分钟才再次完整核对，写在 `Tests/MyMailCoreTests/Sync/ReconcileTests.swift`
- [X] T066 [P] [US3] 磁盘保护测试（注入可用空间）：低于 500 MB 时暂停并上报 `diskFull`；`SQLITE_FULL` 回滚当前批次且已有数据完好；空间恢复后下次轮询自动继续，写在 `Tests/MyMailCoreTests/Sync/DiskGuardTests.swift`
- [X] T067 [P] [US3] 错误隔离测试：两个账号连接两个假服务器，其中一个认证失败/断线/超时，另一个照常同步；每种故障映射为 contracts/ui.md 对照表中的 `MailError`，写在 `Tests/MyMailCoreTests/Sync/ErrorIsolationTests.swift`
- [X] T068 [P] [US3] 删除账号测试：本地账号、文件夹、邮件、正文、附件记录、两张索引中的行和凭据全部清除；服务器只收到 `LOGOUT` 之类的非修改命令，写在 `Tests/MyMailCoreTests/Service/RemoveAccountTests.swift`

### Implementation for User Story 3

- [X] T069 [US3] 在单文件夹同步中加入增量收信、历史回填（断点续传）、标志与删除核对、UIDVALIDITY 重置（research.md R5 第 3～4 步、R7），写在 `Sources/MyMailCore/Sync/FolderSync.swift`（使 T063–T065 通过）
- [X] T070 [P] [US3] 实现磁盘检查：`volumeAvailableCapacityForImportantUsage`，阈值 500 MB，可注入以便测试，写在 `Sources/MyMailCore/Sync/DiskGuard.swift`
- [X] T071 [US3] 扩展同步引擎：每 3 分钟轮询、`refresh(nil)` 立即收取全部账号、启动时与每 60 分钟完整核对、账号间相互隔离、同步状态机 idle/syncing/paused/failed（data-model.md SyncStatus）、磁盘不足暂停与恢复，写在 `Sources/MyMailCore/Sync/SyncEngine.swift`（依赖 T069、T070；使 T066、T067 通过）
- [X] T072 [US3] 在 `MailService` 中实现 `removeAccount`、`storageUsage`（数据库 + WAL + 缓存）、`clearCache`，以及缓存超过 500 MB 时按最近最少使用清理（research.md R15），写在 `Sources/MyMailCore/Service/MailService.swift`（使 T068 通过）
- [X] T073 [US3] 完善侧边栏：每个账号的状态行（同步中文字与进度、“已同步 HH:mm”、“⚠ 原因”悬停/点击显示完整说明与建议、“⏸ 磁盘空间不足”）、回填进度、账号右键菜单（立即收信、删除账号…二次确认并说明“只删除本机数据，不影响服务器上的邮件”）、底部“本地占用”与“清理缓存”，以及窗口工具栏的“收信”按钮（同步中显示进度指示，US3 场景 4），写在 `Sources/inlook/Views/SidebarView.swift` 与 `Sources/inlook/InlookApp.swift`
- [X] T074 [P] [US3] 在全部收件箱视图中，每行用小字标注所属账号（只有一个账号时不显示），写在 `Sources/inlook/Views/MessageRow.swift`

**Checkpoint**: All user stories 1～3 可独立工作；quickstart.md「US3」验收通过

---

## Phase 6: User Story 4 - 键盘高效操作 (Priority: P4)

**Goal**: 不用鼠标完成收信、浏览、标为未读、搜索

**Independent Test**: 只用键盘完成 quickstart.md「US4」流程（SC-009）

### Implementation for User Story 4

- [X] T075 [US4] 在邮件列表获得焦点时处理 J/↓ 下一封、K/↑ 上一封、U 切换已读/未读（调用 `setSeen`），写在 `Sources/inlook/Views/MessageListView.swift`
- [X] T076 [US4] 实现全局快捷键：⌘F 与 /（输入框内除外）聚焦搜索框、搜索框内 Esc 清空并回到列表、⌘R 立即收信、⇧⌘N 添加账号（contracts/ui.md「键盘快捷键」），写在 `Sources/inlook/InlookApp.swift` 与 `Sources/inlook/AppModel.swift`

**Checkpoint**: 全部 4 个用户故事完成

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: 影响多个故事的质量要求与最终验收

- [X] T077 [P] 编写中文 `README.md`：功能、构建（`swift test`、`scripts/build-app.sh`）、各邮箱获取授权码/应用专用密码的方法、数据存放位置
- [X] T078 [P] 隐私审计：确认任何日志都不含密码（`LOGIN` 打码、`os.Logger` 隐私标注）、除用户邮件服务器外无其他网络请求，审计结果记录在 `specs/001-mail-reader/checklists/privacy.md`
- [X] T079 性能验收：冷启动到可浏览 ≤ 2 秒（SC-002）、10 万封数据库下常驻内存 < 200 MB、列表滚动流畅，测量方法与结果记录在 `specs/001-mail-reader/checklists/performance.md`
- [ ] T080 按 `specs/001-mail-reader/quickstart.md` 完整执行自动化测试与手动验收（含 SC-004 人工核对、SC-011 占用比例），结果记录在 `specs/001-mail-reader/checklists/acceptance.md`

---

2026-12-17 进度记录见[隐私检查](checklists/privacy.md)、[性能测量](checklists/performance.md)和[验收记录](checklists/acceptance.md)。T079 为本机启动、内存与滚动抽查，未测逐帧帧率。T080 的真实账号、抓包和占用比例仍待验证。

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: 无依赖，立即开始
- **Foundational (Phase 2)**: 依赖 Setup；阻塞所有用户故事
- **US1 (Phase 3)**: 依赖 Foundational
- **US2 (Phase 4)**: 依赖 Foundational；自动化测试可独立进行（直接向存储写入测试数据），界面验收需要 US1 提供真实邮件
- **US3 (Phase 5)**: 依赖 US1（在首次同步之上增加回填、增量与核对，并扩展同一批文件）
- **US4 (Phase 6)**: 依赖 US1（列表与阅读）和 US2（搜索框）
- **Polish (Phase 7)**: 依赖所有用户故事

### User Story Dependencies

- **US1 (P1)**: Foundational 完成后即可开始，不依赖其他故事
- **US2 (P2)**: Foundational 完成后即可开始核心部分；界面部分在 US1 之后
- **US3 (P3)**: 在 US1 之后（共用 `FolderSync.swift`、`SyncEngine.swift`、`SidebarView.swift`）
- **US4 (P4)**: 在 US1、US2 之后

### Within Each User Story

- 测试先写并确认失败（编译失败也算失败；可先建空类型让测试能编译）再实现
- 模型与解析 → 存储 → 同步 → 服务 → 界面 → 接线
- 完成一个故事并通过其独立验收，再进入下一优先级

### Parallel Opportunities

- Setup：T003、T004 可并行
- Foundational 测试：T005–T013、T015–T018 可并行（T014 依赖样本 T012、T013）
- Foundational 实现：T019、T020、T024、T025、T027、T028、T030、T033、T035、T036 可并行；T022、T023 在 T020 后并行
- US1：测试 T039–T043 并行；界面 T050、T051、T052、T054、T055 可与核心 T044–T049 并行
- US2：T058、T059 并行；核心 T060–T061 可与 US1 的界面任务并行
- US3：测试 T063–T068 并行；T070、T074 可与其他实现并行

---

## Parallel Example: User Story 1

```bash
# 同时编写 US1 的全部测试：
Task: "修改版 UTF-7 解码测试 in Tests/MyMailCoreTests/IMAP/ModifiedUTF7Tests.swift"
Task: "文件夹识别测试 in Tests/MyMailCoreTests/IMAP/FolderDiscoveryTests.swift"
Task: "添加账号测试 in Tests/MyMailCoreTests/Service/AddAccountTests.swift"
Task: "首次同步测试 in Tests/MyMailCoreTests/Sync/InitialSyncTests.swift"
Task: "阅读测试 in Tests/MyMailCoreTests/Service/ReadMessageTests.swift"

# 核心实现进行的同时，并行编写互不相干的界面文件：
Task: "添加账号面板 in Sources/inlook/Views/AddAccountView.swift"
Task: "邮件行 in Sources/inlook/Views/MessageRow.swift"
Task: "邮件网页视图 in Sources/inlook/Views/MailWebView.swift"
Task: "附件栏 in Sources/inlook/Views/AttachmentBar.swift"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. 完成 Phase 1: Setup
2. 完成 Phase 2: Foundational（关键，阻塞所有故事）
3. 完成 Phase 3: User Story 1
4. **停下来验收**：用真实 Gmail 账号按 quickstart.md「US1」验收
5. 此时已能“添加邮箱、看最新邮件、安全阅读、看附件”，可以先用起来

### Incremental Delivery

1. Setup + Foundational → 基础就绪
2. + US1 → 验收 → 可用的最小产品
3. + US2 → 验收 → 加上秒搜
4. + US3 → 验收 → 多账号、全部历史、透明同步
5. + US4 → 验收 → 键盘操作
6. Polish → 隐私、性能、完整验收

### Parallel Team Strategy

单人开发时按优先级顺序进行，在每个阶段内利用 [P] 任务批量推进；有协作者时，
Foundational 完成后一人做 US1 核心与界面、一人做 US2 的搜索核心与性能测试。

---

## Notes

- [P] tasks = different files, no dependencies
- [Story] label maps task to specific user story for traceability
- 宪法原则 V：核心逻辑的测试必须先于实现；界面以 quickstart.md 手动验收
- 测试样本与录制对话中不得出现任何真实用户的邮件内容或凭据
- 第一版对服务器唯一的写操作是 `\Seen` 标志（contracts/imap-subset.md「修改服务器」），任何任务不得引入其他写操作
- 每完成一个任务或一组逻辑相关的任务可以提交一次；在每个 Checkpoint 停下来独立验收
