# Research: 009 导入历史邮件存档

本文件解决计划中的未知项。每条按“决定 / 理由 / 考虑过的其它做法”记录。

## R901 存档放在哪里：复用现有账号、文件夹、邮件表

**决定**：存档账号是 `account` 表中 `kind = 'archive'` 的一行；存档文件夹是 `folder` 表中 `role = 'archive'` 的行（带 `parent_id` 与完整路径）；存档邮件是普通 `message` 行。另加三张存档专用表：`archive`（来源说明）、`archive_message`（去重键、原件位置）、`archive_import` / `archive_import_failure`（导入任务与失败项）。

**理由**：搜索索引（`fts_tri`/`fts_bi`，rowid = message.id）、列表分页、阅读、置顶、地址联想、008 的 AI 只读查询都按 `message`/`folder` 工作。复用后存档自动获得“秒开、秒搜”（原则 I），只需在少数入口区分“存档不能联网、不能移动”。统一收件箱、Dock 未读数、新邮件通知都按 `role = 'inbox'` 计算，`role = 'archive'` 天然不进入，满足 FR-909 而无需额外判断。

**考虑过的其它做法**：
- 独立的 `archive_*` 表 + 独立索引：搜索、列表、阅读、AI 都要再写一份，违反少而精，且混合搜索要合并两套排序。
- 每个存档一个独立 SQLite 文件：删除时释放空间最干净，但跨库搜索与分页复杂、FTS 要分别查询再合并，性能目标难保证。

**代价**：`account` 与 `folder` 的 CHECK/UNIQUE 约束需要重建表（SQLite 不能改约束），沿用 v1→v2、v4→v5 的重建方式（关闭外键、事务内复制）。

## R902 邮件原件如何保存：统一转成标准邮件，按内容寻址存为压缩文件

**决定**：所有来源先变成一封标准 RFC 822 邮件（.eml、.mbox 本来就是；.olm 由字段合成，见 R904），再交给现有 `MIMEParser` 解析出摘要、正文、附件清单。原件经 LZFSE 压缩后写入 `Application Support/MyMail/archives/<账号 id>/<sha256 前 2 位>/<sha256>.eml.lzfse`；`message_body` 存解码后的正文（与日常邮件一样），附件在打开时从原件按 part 取出、解码并放入现有附件缓存。

**理由**：
- 只有一条解析与阅读路径，GBK/GB18030、RFC 2047/2231 等中文编码全部复用已测过的解码（原则 V）。
- 按内容寻址：同一封邮件出现在多个文件夹、或两次导入重叠时，原件只存一份（FR-906）。
- 原件放文件而不是数据库：数 GB 的附件不会撑大 `mail.sqlite` 与 WAL；删除存档就是删除一个目录，空间立即释放（SC-907）；“清理缓存”只清 `Caches/MyMail/attachments`，存档原件不受影响（FR-914）。
- 附件缓存可随时清掉，因为能从原件重新取出，无需网络（FR-910）。

**考虑过的其它做法**：原件存进 SQLite BLOB（数据库膨胀、删除后需 VACUUM 才释放空间）；导入时把附件全部解出另存（文件数量翻倍，同一附件在多封邮件中重复时更难去重）。

**已知代价**：.olm 合成邮件时附件为 base64，比原始字节大约三分之一，LZFSE 能收回一部分；确认页的空间估算按此计算。

## R903 读取 .olm：自写只读 ZIP 解析，不引入依赖

**事实**（来源：olm-convert、OLMReader 的解析代码与其 `emails.xsd`；微软未公开规范）：
- .olm 是 ZIP 压缩包。邮件为 `Accounts/<账号>/com.microsoft.__Messages/<文件夹>/…/message_NNNNN.xml`，子文件夹是嵌套的路径段；一个 .olm 可含多个 `Accounts/<账号>`。
- 联系人、日历、任务、便笺、分组、类别分别是 `Contacts.xml`、`Calendar.xml`、`Tasks.xml`、`Notes.xml`、`Groups.xml`、`Categories.xml`。
- 附件是压缩包中的独立条目，由邮件 XML 中的 `OPFAttachmentURL` 指向。

**决定**：在 `MyMailCore/Archive/ZipReader.swift` 实现只读 ZIP：读中央目录（含 ZIP64 结尾记录与扩展字段，.olm 常超过 4 GB）、按条目随机读取、支持“存储”（0）与 Deflate（8）两种方式，Deflate 用系统 Compression 框架的 `COMPRESSION_ZLIB`（即原始 DEFLATE）流式解压。文件名按 UTF-8 标志位解码，无标志时先试 UTF-8、失败再按 CP437。加密条目、其它压缩方式记为失败项。

**理由**：macOS SDK 没有公开的 ZIP 读取 API；libarchive 在系统中存在但 SDK 不提供头文件；解压到临时目录（`ditto`/`unzip`）需要再占一倍磁盘并失去逐条进度与取消。只读、两种压缩方式的 ZIP 解析约 300 行，可用合成样本完整测试（原则 III：优先平台能力，不引入第三方依赖）。

**考虑过的其它做法**：ZIPFoundation 等第三方库（需在计划中论证依赖；我们只需它的一小部分）；调用 `/usr/bin/unzip -p` 逐条读取（每条一个进程，2 万封时太慢，也难以区分错误）。

## R904 .olm 邮件 XML → 标准邮件

**事实**：每个 `message_NNNNN.xml` 根元素为 `<emails>`，内含一个 `<email>`。元素名（均来自上述来源，原样引用）：
- 主题 `OPFMessageCopySubject`；Message-ID `OPFMessageCopyMessageID`；`OPFMessageCopyInReplyTo`、`OPFMessageCopyReferences`、`OPFMessageCopyThreadTopic`
- 时间 `OPFMessageCopySentTime`、`OPFMessageCopyReceivedTime`，格式 `yyyy-MM-ddTHH:mm:ss`，不带时区，两份解析代码与一份格式笔记都按 UTC 处理
- 发件人 `OPFMessageCopyFromAddresses`（以及 `OPFMessageCopySenderAddress`）；收件人 `OPFMessageCopyToAddresses`、`OPFMessageCopyCCAddresses`、`OPFMessageCopyBCCAddresses`、`OPFMessageCopyReplyToAddresses`；其子元素 `emailAddress` 带属性 `OPFContactEmailAddressAddress`、`OPFContactEmailAddressName`
- 正文 `OPFMessageCopyBody`（纯文本）、`OPFMessageCopyHTMLBody`（HTML，以转义文本存在 XML 中）
- 已读 `OPFMessageGetIsRead`；旗标 `OPFMessageCopyGetFlagStatus`（取值格式未公开）
- 附件 `OPFMessageCopyAttachmentList` / `messageAttachment`，属性 `OPFAttachmentName`、`OPFAttachmentContentType`、`OPFAttachmentContentID`（非空即内嵌图片）、`OPFAttachmentURL`、`OPFAttachmentContentFileSize`
- **.olm 不保存原始邮件源码和完整邮件头。**

**决定**：用 Foundation `XMLParser` 逐条解析（单封邮件 XML 很小），合成一封 UTF-8 标准邮件：`Message-ID`、`Date`（按 UTC 解释）、`From`、`To`、`Cc`、`Bcc`、`Reply-To`、`Subject`（RFC 2047）、`In-Reply-To`、`References`；正文为 `multipart/alternative`（纯文本 + HTML），有内嵌图片时外包 `multipart/related`（按 `Content-ID` 关联），有附件时外包 `multipart/mixed`，附件 base64。合成邮件头另加 `X-Inlook-Archive-Source: olm`，以便日后识别。编码头的写法从 `OutgoingMIME` 中抽出共用函数，不复制代码。

- 已读：值为 `1`/`true`/`yes`（不区分大小写）视为已读；缺失或无法识别时视为已读（存档不计未读，旧邮件全部加粗只是噪音）。
- 旗标：非空且不为 `0`/`false` 时视为“已标记”，对应 inlook 的本机置顶（见 R910）。
- 时间：优先 `SentTime`，缺失用 `ReceivedTime`；都缺失则标为“日期不确定”（R908）。
- 发件人：优先 `FromAddresses` 第一个地址，缺失时用 `SenderAddress`。
- 跳过的内容：`Contacts.xml` 等非邮件文件按条目计数（FR-905）。
- 值的实际取值（已读、旗标）要用真实导出样本核对，列入 quickstart 的手动验收与风险。

**考虑过的其它做法**：不合成邮件、直接把字段写库（阅读、附件、AI 都要为 .olm 另写一条路径）。

## R905 读取 .mbox 与 .eml

**决定**：
- **.mbox**：流式逐行读取（按 64 KiB 块，不整体载入），在“文件开头或空行之后、以 `From ` 开头的行”处分割；正文中的 `>From `、`>>From ` 去掉一层 `>`（mboxrd 规则，对 mboxo 也无害）；忽略 `Content-Length` 头。接受 `.mbox` 文件、Apple“邮件”导出的 `.mbox` 包（包内的 `mbox` 文件）、以及无扩展名但首行以 `From ` 开头的文件（Thunderbird）。分隔行中的日期在邮件缺少 `Date` 时作为备选时间。
- **.eml**：一个文件一封邮件，整体读取；单个文件超过 200 MiB 记为失败项（“邮件过大”），避免一次读入撑爆内存。目录递归遍历，跳过隐藏文件与 `.DS_Store`，扩展名不分大小写。
- 已读与旗标：读取 `Status`/`X-Status`（含 `R` 为已读、`X-Status` 含 `F` 为已标记）和 `X-Mozilla-Status`（位 `0x0001` 已读、`0x0004` 已标记）；都没有时视为已读。

**理由**：这三种头覆盖 Apple 邮件、Thunderbird 与常见导出工具；分割规则是各实现的共同子集。

**考虑过的其它做法**：用 `Content-Length` 分割（mboxcl2）——很多导出工具写错或不写，反而切坏邮件。

## R906 去重

**决定**：每封导入的邮件算一个去重键：
1. 有 Message-ID：`m:` + 去掉尖括号与空白后的 Message-ID（区分大小写，原样比较）。
2. 没有 Message-ID 但有日期与发件人：`h:` + SHA-256（规范化后的发件人地址、日期到秒、主题、正文前 4096 个字符）。
3. 以上都不够：`r:` + 原件 SHA-256（只与完全相同的原件判重，宁可保留不可丢失）。

在 `archive_message` 上建 `UNIQUE(folder_id, dedupe_key)`：同一存档文件夹里键相同就跳过（计为“已存在”）；不同文件夹里键相同则各自新建一行 `message`，共用同一份原件文件（R902）。

**理由**：重新导入同一文件时文件夹相同 → 新增 0 封（SC-903）；同一封邮件同时在“收件箱”和“项目”里时两边都看得到，原件只存一份（FR-906）。只比较同一存档内（存档 id 隐含于 folder）。

**考虑过的其它做法**：整个存档内只保留一份（同一邮件只能出现在一个文件夹，违背“各文件夹可见”）；只用原件哈希（同一封邮件来自 .olm 与 .eml 时字节不同，会重复）。

## R907 导入任务、取消与崩溃恢复

**决定**：
- 导入由 `ArchiveImporter`（actor）在后台执行：读取与解析在它自己的任务中进行；每 25 封或 0.5 秒提交一次 `MailStore` 事务（实现时实测：每 200 封一批会让导入期间的搜索 p95 达到约 1 秒，改为 25 封后约 90 毫秒，导入速度不变，约 150 封/秒）（先写原件文件，再在一个事务内插入 `message`、`message_body`、`attachment`、`archive_message`、索引并更新任务进度）。批次之间 `MailStore` 可以处理界面查询，界面不排长队（原则 I）。
- 原件文件写入采用“临时文件 + 原子改名”；内容寻址使重复写入无害。
- 任务表记录 `resume_after`（来源中已提交到第几项，.olm/.eml 为排序后的条目序号，.mbox 为字节偏移）。取消：在两封邮件之间检查，最多完成当前批次后停止（< 5 秒，SC-904），状态为“已取消”。崩溃或断电：启动时把“进行中”的任务改为“已中断”。继续：从 `resume_after` 往后读；即使重读到已提交的邮件，去重键也会跳过，因此不会重复或半写入（FR-908）。
- 孤儿原件（写了文件但事务未提交）：任务结束或继续时扫描该存档目录，删除未被 `archive_message` 引用的文件。

**理由**：数据库事务保证邮件要么完整可见、要么不存在；文件先写、记录后写，最坏只留下可回收的孤儿文件，不会出现“记录在、原件丢”。

## R908 日期不确定

**决定**：日期缺失、无法解析、早于 1980-01-01 或晚于导入时刻 2 天以上时，依次尝试：.olm 的 `ReceivedTime` → mbox 分隔行时间 → 第一个 `Received:` 头的时间 → .eml 文件修改时间；都不可用时用导入时刻。此类邮件 `archive_message.date_uncertain = 1`，列表与阅读页显示“日期不确定”提示，并在完成摘要中计数。

## R909 搜索如何“一同出现”

**事实**：inlook 的搜索作用于当前选中的范围（全部收件箱 / 某账号收件箱 / 已发送 / 其它），没有跨范围的“全部邮件”。

**决定**：
- 选中“全部收件箱”并输入关键词时，范围扩大为“全部收件箱 + 所有存档”，存档结果在行上显示“存档 · 名称”标签；不输入关键词时“全部收件箱”仍只显示收件箱。
- 选中某个存档（或存档中的文件夹）时只搜该存档（或该文件夹）。
- 结果仍按日期倒序；旧日期的存档邮件自然排在后面。

**理由**：满足 FR-910“同一搜索框、结果标明存档、选中存档仅搜该存档”，又不改变日常浏览“全部收件箱”的含义。

## R910 旗标、已读、置顶

**决定**：存档邮件的已读状态只在本机，用户可切换，不触发任何服务器写入（FR-911）。来源中的“已标记”转为 inlook 本机置顶（inlook 没有单独的旗标概念，置顶是唯一的“标记”）；置顶时间按邮件日期，保证置顶区内的顺序稳定。

## R911 回复与转发

**决定**：存档邮件的“回复 / 回复全部 / 转发”沿用 004/007 的起草流程，但发件账号取“当前选中的可发信日常账号，否则第一个可发信账号”，写信窗口里可切换；回复全部时，排除列表中加入存档的原邮箱地址（存档中“我”的地址）。没有可发信账号时按钮可点但显示说明“需要先添加一个可以发信的账号”。

## R912 删除存档与存储用量

**决定**：删除存档先在数据库中删除账号（级联删除文件夹、邮件、正文、附件记录、索引、置顶；AI 操作记录按 008 现有外键级联删除），再删除 `archives/<账号 id>/` 目录与该存档的附件缓存；邮件很多时在后台进行，侧边栏显示“正在删除”。存储页列出每个存档的占用 =（原件目录大小）+（该存档邮件在数据库中的估算占用：正文压缩长度 + 索引按邮件数估算）。

## R913 宪法中的技术约束

**发现**：v4.0.0 的“技术约束 · 协议”只描述 IMAP/SMTP 账号。存档账号读取用户本机文件、从不联网，不违反任何原则，但约束条文没有覆盖这种账号来源。

**决定**：建议一次 PATCH 修订（v4.0.1，措辞补充），在“协议”条末尾加一句：“另可从用户本机的邮件导出文件（.olm、.eml、.mbox）建立只读存档账号；存档不连接任何服务器。” 需用户同意后再改（Governance）。原则 IV“服务器上已删除的邮件才可以从本地缓存中移除”约束的是同步缓存；删除存档是用户明确发起、且原文件仍在用户手中，不属于该条范围，计划中注明。

## R914 测试样本

**决定**：
- .olm：没有公开的真实样本，测试用代码生成合成 .olm（按 R903/R904 的目录与元素名，含多账号、中文文件夹名、内嵌图片、附件、联系人/日历文件、缺字段邮件、ZIP64 与 Deflate 条目）。真实导出文件只用于用户的手动验收，不进仓库。
- .mbox/.eml：用现有 MIME 测试中的真实格式样本（Gmail、QQ、163、GBK、RFC 2231 文件名）拼成 mbox 与目录。
- 性能：生成 2 万封（含附件）合成 .olm 测导入时间；在 7 万封日常 + 3 万封存档的库上测搜索 p95。
