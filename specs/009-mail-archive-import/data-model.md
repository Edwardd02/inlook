# Data Model: 009 导入历史邮件存档

schema v7 → v8。存档复用 `account`、`folder`、`message`、`message_body`、`attachment`、`mail_pin` 与全文索引；下面只列新增和变化的部分。所有新表的外键都 `ON DELETE CASCADE` 到 `account` 或 `message`，删除存档账号即删除其全部记录（R912）。

## 迁移 v7 → v8

两张表需要重建（SQLite 不能修改 CHECK/UNIQUE），沿用现有模式：`PRAGMA foreign_keys=OFF` → 事务内建新表、复制、删旧表、改名 → `PRAGMA foreign_keys=ON` → `PRAGMA foreign_key_check` 必须为空。旧数据全部为 IMAP 账号与三种角色文件夹，复制时补默认值。

### Account（变化）

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| kind | TEXT | 新增。`'imap'`（默认）或 `'archive'` |
| host、port、username、provider、auth | 原有 | `kind = 'imap'` 时规则不变（`port` 1–65535）。`kind = 'archive'` 时 `provider = 'archive'`、`host = ''`、`port = 0`、`username = ''`、`auth = 'password'`（不使用），钥匙串中没有任何条目 |
| email | TEXT | 存档：原邮箱地址（.olm 的 `Accounts/<账号>` 段，或用户填写），未知时为 `''` |
| display_name | TEXT | 存档：用户可改的名称，1–100 个字符，去掉首尾空白；默认取原邮箱地址，否则取来源文件名（不含扩展名） |

约束：`CHECK(kind IN ('imap','archive'))`、`CHECK(kind = 'archive' OR port BETWEEN 1 AND 65535)`；原 `UNIQUE(email, host)` 改为部分唯一索引 `account_imap_unique ON account(email, host) WHERE kind = 'imap'`（同一地址可以有多个存档）。

Swift：`Account.kind: AccountKind`（`.imap`/`.archive`），`isArchive` 便捷属性；`canSend` 对存档恒为 `false`。

### Folder（变化）

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| role | TEXT | 增加 `'archive'`：`CHECK(role IN ('inbox','sent','junk','archive'))` |
| parent_id | INTEGER | 新增，`REFERENCES folder(id) ON DELETE CASCADE`；仅存档文件夹使用，顶层为 NULL |
| path | TEXT | 存档：从顶层到本文件夹的名称，以 U+001F（单元分隔符）连接，保证名称中的 `/` 等字符不歧义 |
| display_name | TEXT | 存档：本层名称，原样保留（含特殊字符）；空名称显示为“（无名称）” |
| phase | TEXT | 存档恒为 `'complete'`；`uid_validity` 固定为 1，`uid_next` 为下一个可用 uid |

约束：原 `UNIQUE(account_id, role)` 改为部分唯一索引 `folder_role_unique ON folder(account_id, role) WHERE role != 'archive'`；新增 `folder_archive_path ON folder(account_id, path) WHERE role = 'archive'`（UNIQUE）。

Swift：`FolderRole` 增加 `.archive`。所有按角色枚举日常文件夹的地方（同步、统一收件箱、未读、通知、移动）只处理 `inbox/sent/junk`。

### Message（不变，用法说明）

存档邮件的 `uid` 为所在存档文件夹内从 1 递增的序号；`seen` 只在本机；`body_state = 3`（complete）；`text_parts` 为 NULL；`size` 为原件解压后字节数。同一封邮件在多个存档文件夹中各有一行。

## 新表

### Archive

一个存档账号的来源说明。

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| account_id | TEXT PK | → account(id)，该账号 `kind = 'archive'` |
| created_at | REAL | 建立时间 |
| sources | TEXT | 导入过的来源摘要（JSON 数组：格式、文件名、时间），只用于显示，最多保留 50 条 |

### ArchiveMessage

存档邮件的去重键与原件位置。

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| message_id | INTEGER PK | → message(id) |
| folder_id | INTEGER | → folder(id)，等于 message.folder_id |
| dedupe_key | TEXT | `m:`/`h:`/`r:` 前缀，规则见 research R906；≤ 1000 字符（过长的 Message-ID 改用 `h:`） |
| blob | TEXT | 原件 SHA-256（64 位小写十六进制） |
| date_uncertain | INTEGER | 0/1（R908） |
| source | TEXT | 来源位置，便于排查：`olm:<条目路径>`、`mbox:<文件名>#<序号>`、`eml:<相对路径>` |

约束：`UNIQUE(folder_id, dedupe_key)`；索引 `archive_message_blob ON archive_message(blob)`。

原件文件：`archives/<account_id>/<blob 前 2 位>/<blob>.eml.lzfse`。文件被 ≥ 1 行 `archive_message` 引用时有效；无引用的文件只会因写入后事务失败产生，在任务结束或继续时清理。

### ArchiveImport（导入任务）

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| id | INTEGER PK | |
| account_id | TEXT | → account(id) |
| source_path | TEXT | 来源的绝对路径（多个 .eml 时为 JSON 数组） |
| format | TEXT | `'olm'`/`'eml'`/`'mbox'` |
| source_mailbox | TEXT | .olm 中的 `Accounts/<账号>` 段；其它格式为 `''` |
| target_folder_id | INTEGER | 追加到已有存档的某个文件夹时使用（单个/多个 .eml）；否则 NULL |
| state | TEXT | 见下方状态 |
| total | INTEGER | 扫描时的估计总数 |
| processed | INTEGER | 已处理（成功 + 已存在 + 非邮件 + 失败） |
| imported、duplicates、skipped_non_mail、failed、date_uncertain | INTEGER | 计数，均 ≥ 0 |
| resume_after | INTEGER | 已提交到的位置：.olm/.eml 为排序后的条目序号，.mbox 为字节偏移 |
| bytes_needed | INTEGER | 确认时估算的空间 |
| started_at、finished_at | REAL | |
| error | TEXT | 整体失败的原因（界面语言） |

状态流转：

```text
running ──完成──▶ completed
running ──取消──▶ cancelled ──继续──▶ running
running ──应用退出/崩溃（启动时发现）──▶ interrupted ──继续──▶ running
running ──磁盘空间不足──▶ paused_disk ──空间足够后继续──▶ running
running ──来源无法读取（被移走、损坏）──▶ failed
```

同一存档同时只能有一个 `running` 任务；不同存档可以同时导入，但同一时间只执行一个（排队，顺序为开始时间）。

### ArchiveImportFailure（失败项）

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| id | INTEGER PK | |
| import_id | INTEGER | → archive_import(id) |
| location | TEXT | 同 ArchiveMessage.source 格式 |
| subject | TEXT | 能读出时的主题，≤ 200 字符，否则 `''` |
| reason | TEXT | 原因代码：`unreadable`、`not_mail`、`too_large`、`encrypted_entry`、`unsupported_compression`、`missing_attachment`、`write_failed` |
| raw_size | INTEGER | 原始内容字节数 |

失败项原始内容在“另存失败项”时按 `location` 重新从来源读取；来源已不可用时该项的“另存”不可用并说明原因（不在本机另存副本，避免为坏数据占空间）。保留到所属存档被删除，或用户在摘要中点“清除记录”。

## 范围（Scope）

`Scope` 新增：

- `.archive(accountID)`：该存档全部文件夹。
- `.archiveFolder(accountID, folderID)`：单个存档文件夹（不含子文件夹）。

搜索扩大规则（R909）：`.allInboxes` 且关键词非空时，条件为“原全部收件箱条件 OR `f.role = 'archive'`”。`MessageSummary` 增加 `archiveName: String?`（存档时为存档显示名），用于结果行标签。

## 删除规则

- 删除存档：删除 `account` 行（级联删除文件夹、邮件、正文、附件、索引、置顶、`archive*` 表、008 的 `ai_access_account` 与 `ai_item`），再删除 `archives/<account_id>/` 与附件缓存中属于这些邮件的目录。删除进行中该账号从侧边栏隐藏；数据库部分在一个事务内完成。
- 存档内不能删除、移动单封邮件；`pending_move`、`pending_seen`、`arrival_*`、`moved_attention` 不会出现存档邮件（写入这些表的入口对存档拒绝）。
- 清理缓存：只删 `Caches/MyMail/attachments`；存档原件不在缓存目录内。

## 存储用量

`StorageUsage` 增加 `archives: [ArchiveUsage]`，每项 = `archives/<account_id>/` 目录大小 + 该存档在数据库中的估算（`message_body` 压缩长度之和 + 邮件数 × 每封索引估算值）。估算值在性能测试中按实测校准，使 SC-907 的误差 < 5%。
