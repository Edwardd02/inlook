# 契约：导入来源格式

inlook 接受的输入、如何识别、如何映射成存档文件夹与邮件、什么算失败。依据见 [research.md](../research.md) R903–R908。

## 1. 识别

按顺序判断，第一个命中的生效：

| 输入 | 判定 | 格式 |
| --- | --- | --- |
| 文件，扩展名 `.olm`（不分大小写） | 是 ZIP（文件末尾能找到结尾记录），且至少一个条目路径含 `/com.microsoft.__Messages/` | olm |
| 目录，扩展名 `.mbox` | 包内有名为 `mbox` 的文件 | mbox（Apple 邮件导出包） |
| 文件，扩展名 `.mbox` 或 `.mbx`，或无扩展名 | 前 5 字节为 `From ` | mbox |
| 文件，扩展名 `.eml` | 前 64 KiB 中能解析出至少一个 `From`/`Date`/`Subject`/`Message-ID` 头 | eml |
| 目录（其它） | 递归包含至少一个 `.eml`、`.mbox` 文件或 `.mbox` 包 | 目录（按内容分别处理） |

不满足时，确认页之前显示“无法识别此文件”，并说明支持的格式；扩展名为 `.pst` 时额外说明“暂不支持 Windows Outlook 的 .pst 文件”。`.olm` 是 ZIP 但没有邮件条目时说明“这个 .olm 中没有邮件”。不会建立空存档。

## 2. 扫描结果（确认页使用）

扫描只读元数据，不解析邮件内容：

| 格式 | 邮箱 | 文件夹与数量 | 空间估算 |
| --- | --- | --- | --- |
| olm | 每个 `Accounts/<账号>` 一项 | 由中央目录中 `message_NNNNN.xml` 条目路径统计，精确 | 邮件 XML 与附件条目的解压大小之和 × 1.4 |
| mbox | 一项（名称取文件名） | 每个 mbox 一个文件夹；数量 = 分隔行数，需顺序读取一遍（显示“正在统计…”） | 文件大小 × 1.1 |
| eml 目录 | 一项（名称取目录名） | 按目录层级统计 `.eml` 数，精确 | 文件大小之和 × 1.1 |
| 单个/多个 eml | 无 | 文件数，精确 | 文件大小之和 × 1.1 |

另显示非邮件内容数量（.olm 的 `Contacts.xml`、`Calendar.xml`、`Tasks.xml`、`Notes.xml`、`Groups.xml`、`Categories.xml` 各计 1 项）。所需空间 > 可用空间 − 1 GiB 时阻止开始（FR-902）。

## 3. 文件夹映射

| 格式 | 存档文件夹 |
| --- | --- |
| olm | `com.microsoft.__Messages/` 之后、文件名之前的每一段是一层文件夹，名称原样保留。每个 `Accounts/<账号>` 默认建一个存档；确认页可改为“合并到一个存档”，合并时每个账号成为一个顶层文件夹 |
| mbox 文件 | 一个以文件名（去扩展名）命名的顶层文件夹 |
| Apple 邮件 .mbox 包 | 同上，取包名；包嵌套时保留层级 |
| eml 目录 | 选中的目录本身是顶层文件夹；子目录是子文件夹；目录中的 `.mbox` 按 mbox 规则成为该层下的文件夹 |
| 单个/多个 eml | 用户在确认页选择的存档文件夹，默认新建“导入的邮件” |

同名同层的文件夹合并（追加导入时进入已有文件夹）。

## 4. 邮件字段

所有格式都在合成或读取后由 `MIMEParser` 解析，字段规则与日常邮件相同（主题、发件人、收件人、正文、附件、内嵌图片）。格式特有部分：

| 项目 | olm | mbox | eml |
| --- | --- | --- | --- |
| 原件 | 按 research R904 合成的 UTF-8 邮件 | 分隔行之后到下一分隔行之前，去掉一层 `>From ` 转义 | 文件全部内容 |
| 日期 | `OPFMessageCopySentTime`，按 UTC | `Date` 头 | `Date` 头 |
| 日期备选 | `OPFMessageCopyReceivedTime` | 分隔行时间 → `Received` | `Received` → 文件修改时间 |
| 已读 | `OPFMessageGetIsRead` 为 1/true/yes | `Status` 含 R，或 `X-Mozilla-Status` & 0x0001 | 同 mbox |
| 已标记 → 本机置顶 | `OPFMessageCopyGetFlagStatus` 非空且非 0/false | `X-Status` 含 F，或 `X-Mozilla-Status` & 0x0004 | 同 mbox |
| 无已读信息时 | 视为已读 | 视为已读 | 视为已读 |

## 5. 结果分类

每个来源项恰好计入一类：

| 类别 | 含义 |
| --- | --- |
| imported | 新增一行存档邮件 |
| duplicate | 同一存档文件夹中已有相同去重键 |
| skipped_non_mail | .olm 中的非邮件文件 |
| failed | 进入失败清单，原因代码：`unreadable`（XML/邮件头无法解析，或根本没有邮件头）、`too_large`（单封 > 200 MiB）、`encrypted_entry`、`unsupported_compression`、`write_failed` |

`date_uncertain` 是附加标记，不单独成类。.olm 附件条目不存在时邮件仍计入 imported（缺失的附件写成一段说明文字），另在失败清单中记一条 `missing_attachment`，标为“部分导入”，不计入 failed。完成摘要中 imported + duplicate + skipped_non_mail + failed = processed。

## 6. 读取保证

- 原文件只读打开，从不修改、移动或删除。
- 读取过程中来源被移走或截断：已提交的邮件保留，任务转为 `failed`，说明“找不到原文件，请把文件放回原处后继续”。
- 单封邮件的内存占用 ≤ 原件大小的约 3 倍；读取 .olm 与 .mbox 不把整个文件载入内存。
