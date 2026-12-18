# 008 数据模型

本机数据库 schema v6 → **v7**。所有新表在 `Schema` 迁移中用 `CREATE TABLE IF NOT EXISTS` 建立；账号删除通过外键级联清理。不保存任何凭据或 AI 对话内容。

## AIAccessSettings（`ai_access`，单行）

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| id | INTEGER PK | 恒为 1（`CHECK(id=1)`） |
| enabled | INTEGER | 0/1，默认 0（FR-802） |
| can_read | INTEGER | 默认 1 |
| can_draft | INTEGER | 默认 0；`can_draft=1` 要求 `can_read=1` |
| can_move_junk | INTEGER | 默认 0；`can_move_junk=1` 要求 `can_read=1` |
| last_viewed_activity_at | REAL NULL | 用于“新操作数量”徽标（FR-822） |
| ever_enabled | INTEGER | 0/1，默认 0；曾开启过 AI 访问后为 1，侧边栏据此显示“AI 操作”入口（实施时补充） |

## AIAccessAccount（`ai_access_account`）

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| account_id | TEXT PK → account(id) ON DELETE CASCADE | 存在即表示开放；默认无行（全不选） |

**策略判定**（`AIAccessPolicy`，每次请求实时读取，不缓存跨请求结果）：

```text
请求 → enabled? ─否→ 拒绝「AI 访问未开启」
        │是
        ▼
     需要的权限已开? ─否→ 拒绝「未授予 起草/移入垃圾箱 权限」
        │是
        ▼
     涉及的账号/邮件/草稿 ∈ 开放范围? ─否→ 「未找到」（不区分不存在与未开放）
        │是
        ▼
       执行
```

## AIActivityBatch（`ai_batch`）

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| id | INTEGER PK | |
| created_at | REAL | |
| client_name | TEXT | 来自 `clientInfo.name`，截断 64 字符，仅显示用 |
| kind | TEXT | `CHECK(kind IN ('junk','draft'))` |

## AIActivityItem（`ai_item`）

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| id | INTEGER PK | |
| batch_id | INTEGER → ai_batch(id) ON DELETE CASCADE | |
| account_id | TEXT → account(id) ON DELETE CASCADE | |
| sender | TEXT | 规范化发件地址（与 `spam_sender.address` 同规则） |
| sender_name | TEXT | 快照，邮件删除后仍可显示 |
| subject | TEXT | 快照 |
| category | TEXT NULL | `junk` 项：`CHECK(category IN ('spam','marketing'))` |
| reason | TEXT NULL | AI 给出的理由，截断 280 字符 |
| source_folder_id | INTEGER NULL | 移动前所在文件夹（收件箱） |
| source_validity | INTEGER NULL | |
| source_uid | INTEGER NULL | |
| message_id_header | TEXT NULL | 用于在垃圾箱中重新定位（R810） |
| local_message_id | INTEGER NULL | 当前已知的本机邮件 ID；邮件被删时置空（不设外键级联，保留记录） |
| dest_validity / dest_uid | INTEGER NULL | `COPYUID` 映射，服务器支持时填写 |
| rule_added | INTEGER | 1 = 这次移动新增了垃圾发件人规则（R809） |
| draft_id | TEXT NULL | `draft` 项：关联的草稿 ID |
| state | TEXT | 见下方状态 |
| updated_at | REAL | |

索引：`(batch_id)`、`(account_id, sender)`、`(created_at)`。

### 移入垃圾箱项的状态

```text
          执行成功                      撤销成功
 ┌────────────────▶ done ─────────────────────────▶ undone
 │                   │  撤销时找不到邮件
 │ 离线/服务器失败    └───────────────▶ unrecoverable
 │                                         ▲
 ├────────────────▶ pending ──同步完成──▶ done
 │                     │  撤销（取消排队）
 │                     └──────────────────────▶ undone
 └─ 置顶/不在收件箱/越权 → 不建项，只在工具结果中返回 skipped 与原因
```

- `pending`：已写入现有 `pending_move` 队列；同步完成时由移动完成回调更新为 `done` 并填写映射。
- 用户在 inlook 里对同一邮件手动“不是垃圾邮件”时，相关项更新为 `undone`（FR-821 的“同步显示为已还原”），该发件人的 `rule_added` 置 0。
- 用户在设置中删除发件人规则时（实施时调整）：只把该发件人所有项的 `rule_added` 置 0，状态不变——邮件仍在垃圾箱，撤销仍可把它移回，但撤销不会再动这条已被用户处理过的规则。
- 账号没有垃圾箱时只记住发件人，项直接为 `done` 并以 `dest_validity = 0, dest_uid = 0` 标记“仅规则”；撤销只移除规则（若勾选）。
- 草稿项状态：`created` → `updated`（AI 再次修改）→ `user_edited`（用户打开/编辑后，AI 不能再改）或 `discarded`（用户丢弃）。

### 发件人规则移除条件（R809）

撤销某项时，满足以下之一才移除 `spam_sender` 中该地址：

1. 用户在撤销面板勾选“同时移除发件人规则”；或
2. 该地址的所有 `rule_added=1` 且未撤销的 AI 项都已撤销，并且 `rule_added=1` 的项至少有一个（即规则由 AI 新增，而非用户手动标记）。

## AIReadDay（`ai_read_day`）

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| day | TEXT | 本地日期 `YYYY-MM-DD` |
| client_name | TEXT | |
| request_kind | TEXT | `list_accounts` / `search` / `get_message` |
| requests | INTEGER | 次数累计 |
| messages | INTEGER | 返回邮件数累计 |

主键 `(day, client_name, request_kind)`。不保存查询词、邮件 ID。

## 草稿扩展（`compose_draft` 增列）

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| ai_client | TEXT NULL | 非空表示由 AI 起草，值为客户端名称（FR-815） |
| ai_editable | INTEGER NOT NULL DEFAULT 0 | 1 = AI 仍可修改；用户在 inlook 中打开该草稿即置 0（FR-816） |

AI 只能读取和修改 `ai_client IS NOT NULL AND ai_editable = 1` 的草稿；其余草稿对 AI 不存在。

## 保留与清理

- `ai_batch`（级联 `ai_item`）与 `ai_read_day` 保留 90 天；启动时和每天首次写入时删除过期行。
- 用户“清除记录”删除全部 AI 记录，不影响邮件、草稿和发件人规则本身。
- 账号删除：`ai_access_account`、`ai_item` 级联删除；空批次随后清理。

## 运行时实体（不落库）

- **MCPConnection**：每个套接字连接一个；记录协议时代（`legacy` 在收到 `initialize` 后确定）、旧时代协商的版本、最近的 `clientInfo`。新时代请求不依赖连接状态。
- **InFlightMoves**：以本机邮件 ID 为键的进行中集合，保证同一邮件并发请求只执行一次。
