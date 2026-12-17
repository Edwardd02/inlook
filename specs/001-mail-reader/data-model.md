# Data Model: inlook 邮件阅读器（第一版）

**Feature**: [spec.md](./spec.md) | **Research**: [research.md](./research.md) | **Date**: 2026-12-16

所有持久数据保存在一个本地 SQLite 数据库：`~/Library/Application Support/MyMail/mail.sqlite`（WAL 模式）。
凭据不进数据库，保存在钥匙串（见 R14）。附件和内嵌图片缓存在 `~/Library/Caches/MyMail/`（可随时清理，不属于持久数据）。

---

## 实体关系

```text
Account 1 ── 2 Folder（收件箱 inbox、已发送 sent）
Folder  1 ── * Message
Message 1 ── 0..1 MessageBody
Message 1 ── * Attachment
Message 1 ── 1 行 fts_tri、0..1 行 fts_bi（rowid = Message.id）
Account 1 ── 1 SyncStatus（仅内存，不持久化）
```

---

## Account（邮箱账号）— 表 `account`

| 字段 | 类型 | 说明 / 校验 |
|---|---|---|
| id | TEXT PK | UUID |
| email | TEXT | 必填，须包含一个 `@`，前后均非空 |
| display_name | TEXT | 默认等于 email |
| provider | TEXT | `gmail` / `qq` / `163` / `126` / `icloud` / `exmail` / `custom` |
| host | TEXT | 必填，不含协议前缀和空格 |
| port | INTEGER | 1–65535，默认 993 |
| username | TEXT | 默认等于 email |
| created_at | REAL | 时间戳 |

- 唯一约束：`(email, host)`，同一邮箱不能重复添加。
- 只有在 IMAP 验证成功（登录并能打开收件箱）后才写入（FR-004）。
- 删除账号时级联删除其文件夹、邮件、正文、附件记录和两张索引中的对应行，并删除钥匙串条目（FR-006）。

## Folder（文件夹）— 表 `folder`

| 字段 | 类型 | 说明 |
|---|---|---|
| id | INTEGER PK | |
| account_id | TEXT FK → account | |
| role | TEXT | `inbox` 或 `sent` |
| path | TEXT | 服务器上的原始名称（修改版 UTF-7，原样保存用于命令） |
| display_name | TEXT | 解码后的名称，如“已发送” |
| uid_validity | INTEGER | 服务器的 UIDVALIDITY |
| uid_next | INTEGER | 上次 SELECT 时的 UIDNEXT |
| highest_modseq | INTEGER NULL | 仅服务器支持 CONDSTORE 时使用 |
| max_uid | INTEGER | 本地已有的最大 UID（增量收信起点） |
| oldest_synced_uid | INTEGER NULL | 历史回填已到达的最小 UID（断点） |
| server_count | INTEGER | 服务器上的邮件总数（显示回填进度用） |
| phase | TEXT | 见下方状态机 |
| last_full_reconcile | REAL NULL | 上次完整核对的时间 |

- 唯一约束：`(account_id, role)`。
- **状态机 `phase`**：

```text
new ──头部优先完成──▶ backfilling ──回填到 UID 最小值──▶ complete
 ▲                       │                                   │
 └──── UIDVALIDITY 变化：清空本文件夹数据并回到 new ◀──────────┘
```

## Message（邮件）— 表 `message`

| 字段 | 类型 | 说明 |
|---|---|---|
| id | INTEGER PK | 也是两张索引表的 rowid |
| folder_id | INTEGER FK → folder | |
| uid | INTEGER | 服务器 UID，`(folder_id, uid)` 唯一 |
| message_id | TEXT NULL | 邮件头 Message-ID |
| date | REAL | 优先用服务器 INTERNALDATE，缺失时用 Date 头，用于排序 |
| from_name / from_addr | TEXT | 已解码 |
| to_list / cc_list | TEXT | 已解码的显示文本，如 `张三 <a@b.com>, ...` |
| subject | TEXT | 已解码；为空时界面显示“（无主题）” |
| snippet | TEXT | 正文前 160 个字符，空白已合并；正文未下载时为空 |
| seen | INTEGER | 0/1 |
| size | INTEGER | RFC822.SIZE（字节） |
| has_attachments | INTEGER | 0/1，有非内嵌附件即为 1 |
| body_state | INTEGER | 见下方状态机 |
| text_parts | TEXT NULL | 待下载的文字部件清单（JSON：部件编号、类型、字符集、传输编码、大小） |

- 索引：`(folder_id, date DESC)`、`(date DESC)`。
- **状态机 `body_state`**：

```text
0 未下载 ──后台下载文字──▶ 1 已完整
    │                      ▲
    ├──文字超过 512 KB──▶ 2 已截断 ──用户打开时补全──┘
    │
    └──下载或解析失败──▶ 3 失败（下次同步重试；用户打开时立即重试）
```

## PendingSeen（待同步的已读状态）— 表 `pending_seen`

| 字段 | 类型 | 说明 |
|---|---|---|
| message_id | INTEGER PK，关联 message | 邮件删除或文件夹重置时级联删除 |
| seen | INTEGER | 最新一次本机操作期望的状态，0 为未读，1 为已读 |

本机状态与待同步记录在同一事务内更新。收到服务器确认后，仅清除仍等于本次发送值的记录。网络失败时保留到下一次同步，未确认期间不以服务器旧值覆盖。发送前校验文件夹 UIDVALIDITY。表与待下载正文的局部索引通过 IF NOT EXISTS 兼容已有数据库。

## MessageBody（正文）— 表 `message_body`

| 字段 | 类型 | 说明 |
|---|---|---|
| message_id | INTEGER PK FK → message | |
| text_z | BLOB NULL | 纯文本正文（UTF-8），LZFSE 压缩 |
| html_z | BLOB NULL | HTML 正文（UTF-8），LZFSE 压缩 |

- 与 `message` 分开存放，避免列表查询读入大字段。

## Attachment（附件）— 表 `attachment`

| 字段 | 类型 | 说明 |
|---|---|---|
| id | INTEGER PK | |
| message_id | INTEGER FK → message | |
| part_id | TEXT | IMAP 部件编号，如 `2`、`1.2` |
| filename | TEXT | 已解码；缺失时显示“未命名附件” |
| mime_type | TEXT | 如 `application/pdf` |
| size | INTEGER | 编码后的大小（字节）；界面按约 3/4 估算并显示 |
| encoding | TEXT | `base64` / `quoted-printable` / `7bit` 等 |
| content_id | TEXT NULL | 用于替换正文中的 `cid:` |
| is_inline | INTEGER | 1 表示嵌入正文的图片，不在附件栏显示 |

- 内容不入库（FR-033），打开时按 `part_id` 下载到缓存目录。
- 另存时文件名去除 `/`、`:` 和控制字符，防止路径穿越。

## 全文索引（无内容 FTS5，只存索引）

| 表 | 分词 | 列 | 服务的查询 |
|---|---|---|---|
| `fts_tri` | trigram | subject, people（发件人+收件人+抄送）, body, attachments（附件名） | ≥ 3 个字 |
| `fts_bi` | unicode61，输入为预先拆好的中文两字组 | tokens | 恰好 2 个字且含汉字 |

- 写入时机：头信息入库时写入 subject、people、attachments；正文下载完成后删除旧行并重新写入，加上 body（FR-029：新邮件立即可搜）。
- 删除邮件时同步删除两张索引中的行（`contentless_delete=1`）。

## SyncStatus（同步状态，仅内存）

| 字段 | 说明 |
|---|---|
| state | `idle` / `syncing` / `paused` / `failed` |
| phase 文本 | 如“检查新邮件…”“下载正文 120/200” |
| backfill | 每个文件夹的已同步数 / 服务器总数 |
| last_success | 上次成功同步的时间 |
| error | `MailError`（中文说明 + 建议操作），仅 `failed` / `paused` 时有值 |

```text
idle ──轮询或 ⌘R──▶ syncing ──成功──▶ idle（更新 last_success）
                       ├──网络/认证/服务器错误──▶ failed ──下次轮询或 ⌘R──▶ syncing
                       └──磁盘空间不足──▶ paused ──空间恢复（每次轮询检查）──▶ syncing
```

- 一个账号的状态变化不影响其他账号（FR-014）。

## 规格需求与数据的对应

| 需求 | 落在哪里 |
|---|---|
| FR-005 凭据安全 | 钥匙串，`account` 表不含密码 |
| FR-010 全部历史、断点续传 | `folder.oldest_synced_uid`、`folder.phase` |
| FR-012 安全删除 | 仅在完整核对成功后删除 `message` 行 |
| FR-024 已读 | `message.seen`，交互连接发送 `UID STORE` |
| FR-026～FR-029 搜索 | `fts_tri`、`fts_bi`，短关键词扫描 `message` 的短字段 |
| FR-033 附件按需 | `attachment` 只存元数据 |
| FR-034 占用与进度 | 数据库文件大小 + 缓存目录大小；`folder.server_count` 与本地计数 |
