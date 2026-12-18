# 契约：`inlook-mcp` ↔ inlook 主应用

## 位置与签名

- 可执行文件：`inlook.app/Contents/MacOS/inlook-mcp`，由 `scripts/build-app.sh` 从 SwiftPM 产物拷入，与主程序同一签名身份、Hardened Runtime。
- 不链接 MyMailCore、SQLite、libcurl；只依赖 `InlookBridge` 与系统框架。

## 套接字

- 路径：`~/Library/Application Support/MyMail/mcp.sock`（与数据库同目录；路径须 < 104 字节，超出时改用 `$TMPDIR/inlook-<uid>.sock` 并在两端以相同规则计算）。
- 由主应用在启动时创建并监听（即使 AI 访问关闭也监听，以便返回“未开启”说明）；退出时关闭并删除。
- 目录 0700，套接字 0600；`accept` 后 `getpeereid` 校验 uid，不符立即关闭。
- 同时连接上限 8；超出时对新连接写一条 JSON-RPC 错误（`-32603`，“连接过多”）后关闭。

## 帧格式

两个方向都是“一行一条 JSON 文本，以 `\n` 结尾”，与 stdio 相同；`inlook-mcp` 不解析内容，只做行转发。单行上限 4 MiB，超出时该连接返回 `-32600` 并丢弃该行。

## `inlook-mcp` 行为

1. 启动后尝试连接套接字。
2. 连接失败：由自身路径得到所在 `.app`，以不激活、隐藏方式启动它；每 250 毫秒重试，最长 15 秒。
3. 仍失败：对 stdin 已收到的每个带 `id` 的请求输出 JSON-RPC 错误 `-32603`，`message` 为“无法启动 inlook，请手动打开 inlook 后重试”，然后继续读取 stdin，下一条请求到来时重新走第 1 步。
4. 连接建立后双向转发；套接字断开（如用户退出 inlook）时，对未答复的请求输出 `-32603`“inlook 已退出”，下一条请求时重新连接/启动。
5. stdin 读到 EOF：关闭套接字并以 0 退出。
6. stdout 只写转发得到的行或上述错误；诊断信息写 stderr，不含邮件内容。

## 主应用一侧

- `MCPSocketServer` 每接受一个连接创建一个 `MCPServer`（保存协议时代与 clientInfo），请求在后台任务中处理，不在主线程执行。
- 设置变化、账号移除通过 `AIAccessPolicy` 即时生效；正在处理的请求按开始时的判定完成，下一条请求使用新设置。
- 应用退出：先停止接受新连接，等待进行中的写请求最多 5 秒，再关闭全部连接。
