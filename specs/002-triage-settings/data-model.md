# Data Model: inlook 第二轮

**Feature**: [spec.md](./spec.md) | **Research**: [research.md](./research.md)

在 001 的数据模型（[../001-mail-reader/data-model.md](../001-mail-reader/data-model.md)）基础上的变化。数据库 `user_version` 从 1 升到 2。

## Folder（修改）

| 字段 | 变化 |
|---|---|
| role | 取值增加 `junk`：`inbox` / `sent` / `junk`；唯一约束 `(account_id, role)` 不变 |

- 迁移：`user_version < 2` 时重建 `folder` 表以放宽 `role` 的 CHECK 约束，数据原样复制。
- 垃圾箱文件夹不做历史回填：首次同步取最新 200 封后 `phase` 直接为 `complete`。

## SpamSender（新增）— 表 `spam_sender`

| 字段 | 类型 | 说明 |
|---|---|---|
| address | TEXT PK | 发件人地址，小写、去首尾空白 |
| added_at | REAL | 加入时间 |

- 对所有账号生效；只保存在本机。

## PendingMove（新增）— 表 `pending_move`

| 字段 | 类型 | 说明 |
|---|---|---|
| message_id | INTEGER PK FK → message（级联删除） | 要移动的邮件 |
| target | TEXT | `junk` 或 `inbox` |

- 用户操作时若无法立即完成服务器移动则写入；同步时按目标补做，成功后删除本行和本地原邮件行。

## PendingSeen（001 已有，用法扩展）

- “全部标为已读”批量写入；同步与后台任务按文件夹批量写回。

## 视图分类（计算，不存储）

| 分类 | 条件 |
|---|---|
| 主要 | `folder.role = 'inbox'` 且 `lower(from_addr)` 不在 `spam_sender` |
| 其它 | `folder.role = 'junk'`，或 `folder.role = 'inbox'` 且 `lower(from_addr)` 在 `spam_sender` |

## 偏好（应用层，UserDefaults）

| 键 | 默认 | 说明 |
|---|---|---|
| `blockRemoteImages` | false | 打开邮件时是否默认阻止远程图片（FR-113） |
