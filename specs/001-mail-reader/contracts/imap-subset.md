# Contract: inlook 使用的 IMAP 命令子集

**Feature**: [../spec.md](../spec.md) | **Research**: [../research.md](../research.md) R3–R9

客户端只发送下表中的命令。测试用的 `FakeIMAPServer` 必须实现同一子集，并按本文件的响应格式回复。
标记 *可选* 的命令只在服务器公布相应能力时使用。

## 连接与认证

| 顺序 | 命令 | 期望响应 | 失败处理 |
|---|---|---|---|
| 1 | （TLS 连接 993 端口，读取问候） | `* OK ...` | 20 秒未就绪 → `MailError.timeout` |
| 2 | `ID ("name" "inlook" "version" "<版本>" "vendor" "inlook")` | `OK`（`BAD`/`NO` 时忽略） | 忽略失败 |
| 3 | `LOGIN "<用户名>" "<密码>"` | `OK` | `NO` → `MailError.authenticationFailed`（附服务器原文） |
| 4 | `CAPABILITY` | `* CAPABILITY ...` | 失败时按“无可选能力”处理 |
| 5 | `LIST "" "*"` | `* LIST (<属性>) "<分隔符>" <名称>` | 失败 → `MailError.server` |
| 5' | *可选* `XLIST "" "*"`（LIST 未给出 `\Sent` 且公布 XLIST 时） | `* XLIST (...) ...` | 退回按名称识别 |

- 字符串参数一律用带引号形式，转义 `\` 与 `"`；含非 ASCII 字符的密码使用字面量 `{n}` 形式发送。
- 日志记录命令时，`LOGIN` 行替换为 `LOGIN *** ***`。

## 打开文件夹

| 命令 | 期望响应 | 用途 |
|---|---|---|
| `SELECT "<path>"` | `* <n> EXISTS`、`* OK [UIDVALIDITY <v>]`、`* OK [UIDNEXT <u>]`、*可选* `[HIGHESTMODSEQ <m>]` | 同步与标记已读都用 SELECT |
| *可选* `SELECT "<path>" (CONDSTORE)` | 同上，含 HIGHESTMODSEQ | 服务器公布 CONDSTORE 时 |

- `SELECT` 返回 `NO` 且文本含 “Unsafe Login” 时：重新发送 `ID`，再重试一次 `SELECT`。

## 取邮件

| 命令 | 用途 |
|---|---|
| `FETCH <a>:<b> (UID FLAGS INTERNALDATE RFC822.SIZE BODYSTRUCTURE BODY.PEEK[HEADER.FIELDS (FROM TO CC SUBJECT DATE MESSAGE-ID CONTENT-TYPE)])` | 首次同步：按序号取最新 200 封 |
| `UID FETCH <u1>:<u2> (同上)` | 历史回填、增量收信（`<max+1>:*`，结果须过滤掉 UID ≤ max 的行） |
| `UID FETCH <uid列表> (UID BODY.PEEK[<part>]<0.524288> ...)` | 下载文字部件（每批 50 封） |
| `UID FETCH <uid> (UID BODY.PEEK[<part>])` | 打开邮件时补全被截断的正文；下载附件或内嵌图片 |
| `UID FETCH <uid列表> (UID BODY.PEEK[])` | 后备方案：BODYSTRUCTURE 无法解析且邮件 < 2 MB |
| `UID FETCH 1:* (UID FLAGS) (CHANGEDSINCE <modseq>)` | *可选*：CONDSTORE 增量同步标志 |
| `UID FETCH <最新1000封范围> (UID FLAGS)` | 无 CONDSTORE 时每次轮询 |
| `UID SEARCH ALL` | 完整核对：取服务器上全部 UID（启动时、每 60 分钟） |

### FETCH 响应解析要求

- 必须支持：原子、带引号字符串（含 `\` 转义）、字面量 `{n}\r\n` 与 `~{n}`、嵌套括号列表、`NIL`。
- 数据项名称中的方括号部分必须作为整体解析，如 `BODY[HEADER.FIELDS (FROM TO)]`、`BODY[1.2]<0>`。
- 同一响应中数据项顺序不固定；服务器可能主动推送不含 `BODY` 的 `FETCH`（标志变化），应忽略或用于更新标志。
- `BODYSTRUCTURE` 必须解析出每个叶子部件的：部件编号、类型/子类型、参数（charset、name）、传输编码、大小、
  Content-ID、Content-Disposition（含 filename 参数）。

## 修改服务器

| 命令 | 唯一允许的场景 |
|---|---|
| `UID STORE <uid> +FLAGS.SILENT (\Seen)` | 用户打开邮件 |
| `UID STORE <uid> -FLAGS.SILENT (\Seen)` | 用户标为未读 |

第一版**不发送**任何其他修改服务器状态的命令（不 EXPUNGE、不 MOVE、不 COPY、不 APPEND、不 DELETE）。

## 结束

| 命令 | 说明 |
|---|---|
| `LOGOUT` | 正常结束时发送，5 秒内无响应直接断开 |

## 服务器兼容性矩阵（来自 R4 的实测）

| 能力 | Gmail | QQ | 163 | iCloud |
|---|---|---|---|---|
| ID | ✓（推荐） | ✓ | ✓（**必须**） | — |
| SPECIAL-USE | ✓（LIST 属性） | ✗ | ✓ | 登录后确认 |
| XLIST | ✓ | ✓ | ✓ | ✗ |
| IDLE | ✓ | ✓ | 登录后确认 | 登录后确认 |
| CONDSTORE | 登录后确认 | 登录后确认 | 登录后确认 | 登录后确认 |

“登录后确认”表示登录前未公布，实现必须以登录后的 `CAPABILITY` 为准，不能写死。
