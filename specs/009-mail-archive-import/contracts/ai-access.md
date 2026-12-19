# 契约：存档与 AI 访问（对 008 的增量）

在 [008 contracts/mcp-server.md](../../008-mcp-ai-access/contracts/mcp-server.md) 的基础上，只列变化。协议、权限开关、错误格式不变。实现后同步更新 `docs/mcp-setup.md`。

## 开放规则（FR-915）

- 存档账号出现在“设置 → AI 访问”的账号列表中，默认不勾选；只有勾选后 AI 才能看到。
- 存档只受“读取邮件”权限影响；“起草”“移入垃圾箱”的开关不让 AI 对存档做任何写操作。

## `list_accounts`

每个账号增加 `"archive": boolean`。存档账号：

```json
{ "account": "b7…", "email": "me@school.edu", "name": "学校邮箱", "archive": true,
  "folders": [ {"folder": "archive", "folder_id": 412, "path": ["Inbox", "Projects"], "total": 830} ],
  "pinned": 2, "can_send": false,
  "sync": { "state": "idle", "history_complete": true } }
```

- 存档的 `folders` 列出每个存档文件夹：`folder` 恒为 `"archive"`，`folder_id` 为整数，`path` 为从顶层起的名称数组（文件夹名来自用户自己的邮箱导出，不是外部发件人写的，所以不放进 `untrusted`）。不返回 `unread`。
- 存档的 `sync.state` 恒为 `"idle"`、`history_complete` 恒为 `true`、没有 `last_success`。

## `search_messages`

- `folder` 枚举增加 `"archive"`：只查存档邮件。新增可选参数 `folder_id`（整数）：只查该存档文件夹，必须属于已开放的存档，否则 `not_found`。
- 不传 `folder` 时，范围是所有已开放账号的全部文件夹，包括存档（与 008 一致：“省略 = 全部文件夹”）。
- 结果中的存档邮件：`folder` 为 `"archive"`，增加 `"archive": true`、`"folder_path": [...]`；`triage` 为 null；`date_uncertain` 为 true 时出现该字段。

## `get_message`

与日常邮件相同；正文与附件清单来自本机原件，不联网。存档邮件增加 `"archive": true`、`"folder_path"`，`date_uncertain` 为 true 时出现该字段。

## `create_draft`

- `kind` 为 `reply`/`reply_all`/`forward` 且 `source_id` 是存档邮件时：允许并要求传 `account`（一个 `can_send: true` 且已开放的日常账号）；不传时使用第一个已开放且可发信的日常账号；都没有时返回 `isError: true`、`{"error":"unsupported"}`，说明“存档不能发信，请先开放一个可以发信的账号”。
- `account` 指向存档账号时：`unsupported`，说明“存档账号不能发信”。
- 其它规则（引用、签名、记录、可撤销）不变。

## `move_to_junk`

存档邮件逐项返回 `{"id": …, "status": "skipped", "reason": "archive"}`，并在结果的 `note` 中说明“存档账号不支持移入垃圾箱”。不添加发件人规则，不写入 AI 操作记录。

## 读取记录

读取存档计入“最近访问”的读取概况，与日常账号相同。

## 工具定义文字

`search_messages` 与 `list_accounts` 的 `description` 补充一句：“Archive accounts are read-only local copies of old mail; they cannot send or move mail.” `move_to_junk` 补充：“Messages in archive accounts are skipped.”
