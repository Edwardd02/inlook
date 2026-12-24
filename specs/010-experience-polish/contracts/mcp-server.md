# MCP Contract 变更: `move_to_junk`

补充 [008 §3.6](../../008-mcp-ai-access/contracts/mcp-server.md)，输入不变。

需要确认时（可移动邮件 ≥ 2 封，或同一客户端 60 秒内再次移动），不执行任何移动，返回：

```json
{ "batch": null,
  "awaiting_confirmation": true,
  "results": [
    { "id": 81234, "status": "awaiting_confirmation" },
    { "id": 81241, "status": "skipped", "reason": "pinned" } ],
  "sender_rules_added": [],
  "note": "尚未移动任何邮件。请告诉用户到 inlook 的“AI 操作”中查看影响范围并确认。" }
```

- 相同客户端、相同邮件的重复请求返回同样结果，不新增待确认项。
- 待确认项已满 20 个：工具失败 `unavailable`，说明先处理已有请求。
- 没有查询或确认待处理请求的工具；AI 可用 `search_messages` 查看邮件是否已在 `junk`。
- 用户关闭确认后，行为与 008 完全一致。
