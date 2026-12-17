# Implementation Plan: inlook 004 写信与回复

**日期** 2026-12-17 · **状态** 计划草案 · **拟用分支** `004-compose-mail` · [功能规格](spec.md)

## Summary

从最短的日常操作开始。按 ⌘N 写新邮件，点“回复”就在原文下输入。两处共用同一个纯文本编辑器、一份草稿模型和一条发送路径。回复全部、转发放进回复旁的菜单，抄送和密送按需展开。

发信直连所选账号的邮件服务。只有点“发送”才提交。草稿留在本机，默认关闭窗口就保存。首轮不做富文本工具栏、二次确认、倒计时、签名、模板、定时发送或自动重发。

## Technical Context

| 项目 | 选择 |
| --- | --- |
| 平台 | macOS 15+，Swift 6，SwiftUI 与少量 AppKit。沿用 SwiftPM、MyMailCore、inlook 和两个现有测试目标 |
| 网络 | 通过系统 libcurl 提交 SMTP，增加一个很小的 C 接口处理可变参数。复用原有 IMAP 客户端读取原信和处理已发送副本 |
| 数据 | 现有 SQLite 从 v3 增量升级到 v4。草稿附件保存在 Application Support 下，避开可清空的收件缓存 |
| 认证 | 复用账号会话里的钥匙串密码或 Google 短期令牌。账号配置、日志、草稿均不存凭据 |
| 交互 | 唤起空白编辑器不依赖网络。文件复制、编码和提交不占用主线程。原有缓存可读 ≤ 2 秒、十万封搜索 < 300 毫秒的目标保持不变 |
| 验证 | Swift Testing、模拟 SMTP 与 IMAP、本机临时数据目录和人工双邮箱验收。自动测试不发真实邮件 |

## Constitution Check

按[项目约定 v2.1.0](../../.specify/memory/constitution.md)在选型前评估，并按下述设计复核。

| 原则 | 设计前检查 | 设计后结论 |
| --- | --- | --- |
| I 快就是功能 | 发信不能拖慢读信 | 邮件提交单独执行，只有补头和存副本短时间使用 IMAP。回归启动和搜索基线 |
| II 本地优先 | 不引入中转服务 | 直连服务商，强制 TLS，授权沿用 003，草稿和附件只存本机 |
| III 少而精 | 第一版仅收读搜，本轮有明确写信需求 | 一个编辑器、一个草稿入口。使用系统库，无新增下载依赖 |
| IV 状态透明 | 已提交的邮件不能保证撤销 | **待确认下方窄例外**。失败、结果未知和副本失败有不同提示，均不自动重发 |
| V 测试先行 | 增加发件编码、存储和提交边界 | 每一阶段先写失败测试，再实现；用三个独立的用户场景验收 |

### 原则 IV 拟议补充

> 用户明确点击“发送”时，允许向所选账号的发件服务提交当前邮件，并为此次发送保存一份已发送副本。提交成功后不承诺撤销。其他服务器写操作仍遵循原规则。

这是待审阅的修订文本，尚未修改项目约定。实施前按项目治理流程确认并记录变更。该例外不授权后台重发、自动发信或删除服务器邮件。

## Project Structure

- [research.md](research.md) 记录传输、服务商、回信和副本策略。
- [data-model.md](data-model.md) 定义草稿、附件、原信关系和升级路径。
- [contracts/core-api.md](contracts/core-api.md) 定义服务调用与结果。[contracts/ui.md](contracts/ui.md) 定义窗口、焦点和提示。
- [quickstart.md](quickstart.md) 给出自动化与手动验收步骤。

| 代码位置 | 计划改动 |
| --- | --- |
| `Package.swift`、`Sources/CSMTP/` | 新建只链接系统 curl 的 C 目标，暴露一次提交函数，使用内存凭据和文件流 |
| `Sources/MyMailCore/Compose/` | 新增草稿类型、地址解析、回复预填、MIME 写出、SMTP 配置与提交适配器 |
| `Sources/MyMailCore/Service/`、`Sync/`、`IMAP/`、`MIME/` | 扩展 MailService 与 MailEnvironment。AccountSession 复用认证，FolderSync 补头，IMAPConnection 支持副本写入 |
| `Sources/MyMailCore/Storage/` | 在 Schema、MailStore 增加迁移、草稿读写、附件清理与回复上下文 |
| `Sources/inlook/` | InlookApp、AppModel 接入写信窗口及草稿选择。新增 ComposeModel、ComposeView、DraftListView，调整 ReaderView、SidebarView 和退出处理 |
| `Tests/MyMailCoreTests/`、`Tests/InlookTests/` | 复用邮件样本、临时库和 FakeIMAPServer。新增模拟提交、编码往返、生命周期与焦点测试 |

## 实施顺序

| 故事 | 需求 | 验收 |
| --- | --- | --- |
| US1 新建和发送 | FR-301、FR-302、FR-303、FR-304、FR-308、FR-309 | SC-301、SC-302、SC-303、SC-305 |
| US2 回复和转发 | FR-302、FR-305、FR-306 | SC-301、SC-302 |
| US3 本机草稿 | FR-307、FR-308、FR-309 | SC-304、SC-305 |

1. **先打通一封新邮件（US1）**。以 Google 和一个密码账号为样例，先验证地址、附件、密送和提交结果，再接入 ⌘N、账号切换和已发送副本。做到能从测试账号发出一封带中文附件的信，并且对方只收到一次。
2. **接入阅读区（US2）**。扩充原信头字段，补齐旧信回信地址。复用新建编辑器实现行内回复、回复全部和独立转发。用两账号核对实际收件名单，确认切换邮件不会把回复挂到另一封信下。
3. **完成跨窗口与重启恢复（US3）**。第一步就使用稳定草稿 ID 和本机附件目录，本步补齐自动保存、草稿列表、关闭与退出时的最终保存。完成离线编辑、丢弃和发出后的清理验收。
4. **发布前复核**。执行 [验收流程](quickstart.md)，核对实际支持的账号配置及“已发送”份数，更新 README 的收信版说明。未实测的服务商保持明确标注。

## Complexity Tracking

唯一需要调整的项目原则是用户主动发信的不可撤销性。延迟提交无法撤回已接受的邮件，还会引入倒计时和待发送队列，因此不采用。本轮仅编写计划，任务拆分与实现另行进行。
