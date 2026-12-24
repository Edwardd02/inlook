# Data Model: 第十轮

数据库结构不变（仍为 v8）。以下均为内存中的值，除非注明。

## MailFilter

| 字段 | 类型 | 规则 |
| --- | --- | --- |
| `accountID` | String? | 只在“全部收件箱”使用；可为存档 |
| `since` | Date? | 含；本机时区当天 0 点 |
| `before` | Date? | 不含；结束日次日 0 点。`since > before` 时由构造函数对调日期 |
| `unreadOnly` | Bool | 与 `keeping`（正在阅读的邮件）组合：该邮件即使已读也保留 |
| `attachmentsOnly` | Bool | `message.has_attachments = 1` |

## ListKey

`scope`、`query`、`filter`、`pinsCollapsed`。`displayedKey == currentKey` 才算加载完成。
状态：`loading` → `content` / `empty` / `failed`。

## DiscardedDraft

| 字段 | 规则 |
| --- | --- |
| `id`、`accountID`、`subject` | 界面可见 |
| 草稿内容、AI 标记（客户端、是否可改）、原 AI 记录状态 | 仅服务内部保留 |
| 附件 | `<数据目录>/Discarded/<id>/`；撤销移回 `Drafts/<id>/`，清除或下次启动删除 |

## AIJunkProposal

| 字段 | 规则 |
| --- | --- |
| `id` | 负数且递减，避免与 `ai_batch.id` 混淆 |
| `clientName`、`createdAt` | |
| `items` | 邮件 id、账号、发件人、主题、类别、理由（≤ 280） |
| `newSenders` | 规范化地址，不含已有规则和空地址 |
| `alsoFiled` | 这些发件人在所有账号收件箱中的其他邮件数 |

同时最多 20 个。偏好 `aiConfirmBatch.<数据目录>`（UserDefaults）缺省为开启。
