# 004 技术决策

## R301 提交邮件

项目的 `NetworkTransport` 在建立连接时直接启用 TLS。它适合原有 IMAP，但不能直接处理 587 端口上先协商再升级 TLS 的流程。选用 macOS 系统 libcurl 的 SMTP 支持，保留现有 IMAP 客户端。

在本机使用 macOS 15 部署目标完成最小编译、链接及选项检查。实际链接 `/usr/lib/libcurl.4.dylib`，运行库 8.7.1 声明支持 smtp、smtps，接受强制 TLS、XOAUTH2 及 bearer 选项。该检查未连接服务器，仍需在最低支持版本验证握手和收尾响应。

- 只封装 C 可变参数调用和文件读取。Swift 层负责账号、收件人、编码和结果分类。用单独的后台队列运行阻塞调用，不从命令行启动 curl。
- 465 使用隐式 TLS。587 强制 STARTTLS，验证证书和主机名，协商失败即停止。禁用明文回退、协议调试输出和自动重发。
- 用所选账号作为信封发件人，三个地址栏去重后合成信封收件人。任一地址被拒即中止，不允许悄悄只发给部分人。
- 依据 SMTP 最终响应判断提交结果。连接失败、提交内容前失败或收到明确拒绝为未发出。内容可能已交完却未获最终答复为结果未知。只有 DATA 结束后的肯定答复才算已发出，不能把前面收件人阶段的 250 当成成功。用本地脚本化服务器验证 C 适配器对这些边界的映射。

依据：[RFC 5321](https://www.rfc-editor.org/rfc/rfc5321.html) · [RFC 8314](https://www.rfc-editor.org/rfc/rfc8314.html) · [强制 TLS](https://curl.se/libcurl/c/CURLOPT_USE_SSL.html) · [收件人拒绝策略](https://curl.se/libcurl/c/CURLOPT_MAIL_RCPT_ALLOWFAILS.html) · [响应码](https://curl.se/libcurl/c/CURLINFO_RESPONSE_CODE.html)

## R302 账号与服务商

按已保存的账号配置选发件服务。只在服务商和收件服务器与预设一致时套用预设，避免凭据发往猜测地址。保留现有 Google 登录；不要求用户为了写信重新添加账号。

| 账号 | 目标配置 | 验证重点 |
| --- | --- | --- |
| Gmail、Google 托管域名 | smtp.gmail.com，465 | 复用 GoogleTokenProvider 和现有 mail.google.com 权限，使用 XOAUTH2。应用专用密码账号沿用密码方式 |
| QQ、腾讯企业邮 | smtp.qq.com、smtp.exmail.qq.com，465 | 用授权码，分别核对发件许可和自动留副本行为 |
| 网易 163、126 | smtp.163.com、smtp.126.com，465 | 两种账号分开验证，不混用登录名 |
| iCloud | smtp.mail.me.com，587，强制 STARTTLS | 发件用户名使用完整邮箱地址，使用 App 专用密码 |
| 自定义 IMAP、改过服务器的预设账号 | 不根据 MX 或 IMAP 主机名推断 SMTP | 未配置可信发件端点时明确提示仅能收信。首轮不增加独立的发件服务器设置页 |

Google 和 iCloud 为官方配置。QQ 和网易列为待实机验证的预设，在验证前不宣称已兼容。账号缺少发信权限时保留内容，允许切换发件人；不因单次 SMTP 拒绝就注销收件会话。

参考：[Google 服务器设置](https://developers.google.com/workspace/gmail/imap/imap-smtp) · [Google XOAUTH2](https://developers.google.com/workspace/gmail/imap/xoauth2-protocol) · [iCloud 设置](https://support.apple.com/en-us/102525) · [国内服务商端点参考](https://help.qince.com/sys/bb1a)

## R303 已发送副本

Gmail 由服务端自动保存，发送后只刷新原有“已发送”，不执行 APPEND。其他预设按实测分成自动保存与客户端保存两类，不能因为刷新慢就盲目追加。

对需客户端保存的账号，复用 FolderDiscovery 已确定的 sent 路径。用本次 Message-ID 检查目标文件夹，已有则刷新，否则通过 IMAP APPEND 写入同一份邮件并设置已读。扩展已有 literal 发送逻辑，按编码文件的字节数声明长度并分块写入。副本操作失败只提醒一次，不再提交 SMTP。未知策略在实测前不主动追加，不能承诺副本已保存。

依据：[Gmail 已发邮件建议](https://support.google.com/mail/answer/78892?hl=en) · [IMAP APPEND](https://www.rfc-editor.org/rfc/rfc9051.html#section-6.3.12)

## R304 邮件格式和回复

- 从 To、Cc 和 Reply-To 原始头字段解析邮箱列表，尊重引号和显示名中的逗号。先拆地址再解码显示名。拒绝地址、主题、文件名中的换行注入。地址使用普通互联网邮箱格式，中文显示名和主题用 UTF-8 编码。
- 回复优先采用有效 Reply-To，否则用 From。回复全部依次处理回复对象、原 To、原 Cc，按邮箱去重，排除所有已添加账号的地址。转发清空三栏。Bcc 只参与信封投递，不序列化进发出的内容。
- 纯文本用 UTF-8、CRLF。附件用 multipart/mixed，文件流式 Base64 编码，中文文件名用扩展参数。每次提交生成新的 Message-ID。回复用原 Message-ID 填 In-Reply-To，按原引用链追加父 ID；没有合法 ID 时不伪造。转发不继承线程头。
- 发送前生成一份临时邮件文件。传输层负责 SMTP 行首点转义，存副本沿用未转义的原文件。完成后清理临时文件，草稿附件独立保存。

依据：[RFC 5322](https://www.rfc-editor.org/rfc/rfc5322.html) · [MIME](https://www.rfc-editor.org/rfc/rfc2045.html) · [中文邮件头](https://www.rfc-editor.org/rfc/rfc2047.html) · [文件名参数](https://www.rfc-editor.org/rfc/rfc2231.html)
