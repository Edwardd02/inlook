# Implementation Plan: 009 导入历史邮件存档

**Branch**: `master`（沿用项目约定，不新建功能分支） | **Date**: 2026-12-18 | **Spec**: [spec.md](./spec.md)

## Summary

把 .olm、.eml、.mbox 中的历史邮件导入为只在本机、只读的“存档账号”。存档直接复用现有的账号、文件夹、邮件、正文、附件与全文索引表，所以浏览、搜索、阅读、置顶、AI 读取都走已有路径，速度与日常邮件一致；只在入口处区分“存档不联网、不能移动或标垃圾”。

所有来源先统一成一封标准邮件：.eml、.mbox 本来就是；.olm 不保存邮件源码，由其 XML 字段与附件合成（UTF-8、base64）。然后交给现有 `MIMEParser` 解析，原件以 SHA-256 命名、LZFSE 压缩后存进 `Application Support/MyMail/archives/<账号 id>/`。同一封邮件出现在多个文件夹或重复导入时原件只存一份；删除存档就是删除这个目录，空间立即释放；附件打开时从原件取出，“清理缓存”不会删掉存档内容。

导入在后台 actor 中流式进行（.olm 用自写的只读 ZIP 解析，支持 ZIP64 与 Deflate），每 25 封或 0.5 秒一个事务提交，界面查询不排长队；可取消、可在强制退出后继续，去重键（Message-ID 优先）保证不重复。不引入第三方依赖。详见 [research.md](./research.md)。

## Technical Context

**Language/Version**: Swift 6（语言模式 v6），SwiftPM

**Primary Dependencies**: 仅系统框架：Foundation（`XMLParser`、`FileManager`）、Compression（`COMPRESSION_ZLIB` 解 Deflate，LZFSE 压缩原件）、CryptoKit（SHA-256）、SQLite3、AppKit/SwiftUI（打开面板、拖放、进度）；不引入 ZIP 或 OLM 库（research R903）

**Storage**: `mail.sqlite` schema v7 → v8：`account` 增加 `kind` 并放宽仅对 IMAP 有意义的约束；`folder` 增加 `parent_id`、允许 `role = 'archive'` 与同一账号多个存档文件夹；新增 `archive`、`archive_message`、`archive_import`、`archive_import_failure`（见 [data-model.md](./data-model.md)）。原件文件位于 `Application Support/MyMail/archives/`，不属于缓存

**Testing**: Swift Testing，核心测试先行：ZIP 解析（含 ZIP64、Deflate、UTF-8/CP437 文件名）、OLM XML → 邮件合成、mbox 分割、.eml 目录映射、去重、导入任务的取消与恢复、存档范围的查询与 AI 访问、迁移 v7→v8；合成 .olm 与真实格式邮件样本；性能测试（2 万封导入、10 万封混合搜索）

**Target Platform**: macOS 15+，未沙盒、Hardened Runtime

**Project Type**: macOS 原生桌面应用（新增核心模块 `MyMailCore/Archive` 与界面）

**Performance Goals**: 2 万封（含附件）.olm 在常见 Mac 上 15 分钟内导入完（SC-901，目标 ≥ 25 封/秒）；导入期间界面搜索 < 300 毫秒；10 万封（含 3 万存档）时搜索 < 300 毫秒、缓存首屏 < 2 秒（SC-905，原则 I）；取消 < 5 秒

**Constraints**: 存档永不联网；导入内存占用与单封邮件大小相关，与来源总大小无关（流式读取，单封上限 200 MiB）；原文件只读不改；磁盘空间不足时暂停并提示；新增界面文字提供简中、英、日

**Scale/Scope**: 单个来源 ≤ 数十 GB、数万封；存档账号数量不设上限；存档文件夹层级不设上限；3 种来源格式，1 个导入确认页、1 个进度/摘要界面、侧边栏存档分组、存储页与 AI 设置的小改动

## Constitution Check

*GATE: 已对照 [项目约定 v4.0.1](../../.specify/memory/constitution.md)，Phase 1 设计后复核通过。*

| 原则 | 本计划的做法 | 结论 |
| --- | --- | --- |
| I 快就是功能 | 存档复用同一套索引与分页，搜索性能与日常邮件一致；导入在后台，分批提交，批次之间让出存储 actor；正文导入时即解码，阅读不需要再解析；新增 10 万封混合搜索与导入期间搜索的性能测试 | 通过 |
| II 本地优先 | 存档从不联网，没有服务器配置与凭据；原件只在本机；导入不上传任何内容；存档默认不对 AI 开放，开放后沿用 008 的本机 AI 访问规则 | 通过 |
| III 少而精 | 对应用户的明确要求（spec 009）；不引入第三方依赖，ZIP 只实现读取与两种压缩方式；不做 .pst、联系人/日历、存档导出、加密 | 通过 |
| IV 状态透明 | 导入进度、取消、已中断、失败清单都可见并说明原因；单封失败不影响其它邮件；存档的已读只在本机；删除存档由用户明确发起、二次确认、原文件不受影响。原则 IV 的“服务器上已删除的邮件才可以从本地缓存中移除”约束同步缓存，不适用于用户删除自己导入的存档（R913） | 通过 |
| V 测试先行 | ZIP、OLM、mbox、.eml、去重、恢复、迁移、存档范围查询均先写测试；样本含 GBK/GB18030、RFC 2047/2231、Gmail/QQ/163 格式 | 通过 |
| 技术约束 | Swift/SwiftUI、macOS 15；存储在 Application Support、支持中文子串搜索；存档原件压缩、可通过删除存档控制占用；三种界面语言。“协议”一条已于 v4.0.1 补充“本机导入的只读存档、不连接服务器”（R913，用户同意） | 通过 |

无违反项，不需要 Complexity Tracking。

## Project Structure

### Documentation (this feature)

```text
specs/009-mail-archive-import/
├── spec.md
├── plan.md              # 本文件
├── research.md          # Phase 0：存储方式、OLM/ZIP/mbox/eml、去重、恢复、搜索范围
├── data-model.md        # Phase 1：v8 表结构、导入任务状态、去重键
├── quickstart.md        # Phase 1：验证步骤
├── contracts/
│   ├── import-formats.md   # 三种来源的识别、文件夹映射、字段映射、失败分类
│   ├── ui.md               # 导入入口、确认页、进度与摘要、侧边栏、存档操作、存储页
│   └── ai-access.md        # 008 MCP 工具对存档的增量约定
├── checklists/requirements.md
└── tasks.md             # 由 /speckit-tasks 生成
```

### Source Code (repository root)

```text
Sources/MyMailCore/Archive/
├── ZipReader.swift            # 只读 ZIP：中央目录、ZIP64、存储/Deflate 流式读取
├── OLMSource.swift            # 扫描 Accounts/…/com.microsoft.__Messages，逐封读 XML
├── OLMMessage.swift           # OPF 元素解析 → 标准邮件（multipart 合成）
├── MboxSource.swift           # 流式分割、>From 还原、状态头
├── EMLSource.swift            # 单个/多个文件与目录遍历、文件夹映射
├── ArchiveSource.swift        # 来源识别（扩展名 + 内容嗅探）、扫描结果、统一的 ImportItem 序列
├── ArchiveBlobStore.swift     # 原件内容寻址存储（SHA-256、LZFSE、原子写入、孤儿清理）
├── ArchiveDedupe.swift        # 去重键与日期不确定判断
├── ArchiveImporter.swift      # actor：任务、分批提交、进度、取消、恢复、失败项
└── ArchiveStore.swift         # MailStore 扩展：存档账号/文件夹/邮件/任务的读写与删除
Sources/MyMailCore/Compose/MIMEWriting.swift   # 从 OutgoingMIME 抽出的编码头与参数写法（两处共用）
Sources/MyMailCore/MIME/MIMEParser.swift       # 新增：按 part ID 取出一个部分的原始内容
Sources/MyMailCore/Storage/Schema.swift        # v8 迁移（重建 account、folder，新增存档表）
Sources/MyMailCore/Storage/MailStore.swift     # Scope 新增存档范围；搜索范围扩大规则（R909）
Sources/MyMailCore/Service/MailService.swift   # 存档分支：附件取自原件、已读只改本机、禁止移动；账号列表区分存档
Sources/MyMailCore/Service/ArchiveService.swift # 面向界面：扫描、开始/取消/继续导入、改名、删除、用量
Sources/MyMailCore/Sync/SyncEngine.swift        # 跳过存档账号
Sources/MyMailCore/AI/{AITools,AIMailReader,AIJunkService,AIDraftService}.swift  # 存档标记与拒绝写操作
Sources/inlook/
├── ArchiveController.swift    # 导入任务状态、进度推送、启动时恢复提示
└── Views/
    ├── ArchiveImportSheet.swift   # 确认页（邮箱/文件夹/数量/空间/目标）
    ├── ArchiveProgressView.swift  # 进度、取消、完成摘要、失败清单与另存
    └── ArchiveSidebarSection.swift # 存档分组、文件夹树、右键菜单（导入、改名、删除）
Sources/inlook/Views/{SidebarView,MessageListView,MessageRow,ReaderView,SettingsView,AISettingsView}.swift
Sources/inlook/InlookApp.swift                 # “文件 → 导入邮件存档…”菜单与拖放
Sources/MyMailCore/Resources/*.lproj/Localizable.strings
Tests/MyMailCoreTests/Archive/                 # ZIP、OLM、mbox、eml、去重、导入任务、存档查询、AI
Tests/MyMailCoreTests/Support/ArchiveFixtures.swift  # 合成 .olm / mbox / eml 目录生成器
Tests/MyMailCoreTests/Performance/ArchivePerformanceTests.swift
Tests/MyMailCoreTests/Storage/MigrationTests.swift   # v7 → v8
```

**Structure Decision**: 来源解析（ZIP、OLM、mbox、eml）都是不依赖数据库的纯函数或流，可单独测试；`ArchiveImporter` 只把统一的“导入项”写入存储，三种格式共用同一套去重、提交、恢复逻辑。存档与日常邮件共享表结构，差异集中在 `Account.kind` 与 `FolderRole.archive` 两个判断点，界面层只增加入口、确认、进度和侧边栏分组。

## Phase 0 / Phase 1 产出

- [research.md](./research.md)：R901–R914
- [data-model.md](./data-model.md)：v8 迁移、实体、导入任务状态、去重与删除规则
- [contracts/import-formats.md](./contracts/import-formats.md)、[contracts/ui.md](./contracts/ui.md)、[contracts/ai-access.md](./contracts/ai-access.md)
- [quickstart.md](./quickstart.md)

## 风险

| 风险 | 影响 | 应对 |
| --- | --- | --- |
| .olm 无公开规范，不同 Outlook 版本的元素或取值可能不同 | 个别字段缺失或解析失败 | 元素缺失时按 R904 的备选处理，不让整封失败；无法解析的进入失败清单并可另存原 XML；用户的真实导出文件作为手动验收的必需项 |
| 用户手上可能拿不到 .olm（新版 Outlook 不能导出整个邮箱） | P1 故事无法用真实数据验收 | .eml 与 .mbox 作为同一流程的另一入口（故事 3）；quickstart 中写明如何从新版 Outlook 拖出 .eml |
| .olm 中时间不带时区 | 若实际为本地时间，所有日期偏移 | 按三个独立来源一致的 UTC 解释；用真实文件与 Outlook 中显示的时间核对一封 |
| 合成邮件的附件以 base64 存储 | 存档比原始附件大约 1/3 | LZFSE 压缩；确认页按此估算空间；必要时后续改为附件单独存放 |
| 表重建迁移 | 升级失败会影响全部邮件 | 沿用已有重建模式，迁移测试覆盖含数据的 v7 库；迁移前后外键检查 |

## 验证

定向测试 → 全量 `swift test` → `swift build` → `scripts/build-app.sh` 打包 → 在演示副本（`local.inlook.demo`、独立 `MYMAIL_DATA_DIR`）上导入合成样本，检查确认页、进度、取消、恢复、摘要、侧边栏、搜索、阅读、附件、改名、删除 → 用户用自己的真实 .olm 或 .eml 按 quickstart 验收。
