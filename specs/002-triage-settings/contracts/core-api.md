# Contract: MyMailCore 接口变化（002）

在 [001 core-api](../../001-mail-reader/contracts/core-api.md) 基础上新增或修改：

```swift
public enum FolderRole: String { case inbox, sent, junk }          // 新增 junk

public enum Scope: Hashable, Sendable {
    case allInboxes                       // = 全部账号的“主要”
    case folder(String, FolderRole)       // .inbox = 该账号的“主要”；.sent 不变
    case other(String?)                   // “其它”：nil = 全部账号
}

public struct UnreadCounts {             // 新增 other 字段
    public var total: Int; public var byAccount: [String: Int]          // 主要
    public var other: Int; public var otherByAccount: [String: Int]     // 其它
}

public struct SpamSender: Identifiable, Sendable { public var address: String; public var addedAt: Date }

extension MailService {
    public func unreadIDs(in scope: Scope, matching query: String) async -> [Int64]
    public func markAllRead(in scope: Scope, matching query: String) async -> Int   // 本地立即生效，后台批量写回
    public func markSpam(_ messageID: Int64) async throws        // 记录发件人 + 移到服务器垃圾箱（离线排队）
    public func markNotSpam(_ messageID: Int64) async throws     // 移除发件人；在垃圾箱则移回收件箱
    public func spamSenders() async -> [SpamSender]
    public func removeSpamSender(_ address: String) async
}

public enum ServerDiscovery {
    public struct Result { provider: Provider; host: String; port: Int; hostedBy: String?; confident: Bool }
    public static func discover(email: String, resolver: MXResolver = .system) async -> Result
    public static func mapping(forMX hosts: [String], domain: String) -> Result?
}
```

## IMAP 命令（在 001 子集上新增）

| 命令 | 场景 |
|---|---|
| `UID MOVE <uid> "<folder>"` | 服务器公布 MOVE 时：标为垃圾 / 不是垃圾 |
| `UID COPY <uid> "<folder>"` + `UID STORE <uid> +FLAGS.SILENT (\Deleted)` + `UID EXPUNGE <uid>` | 无 MOVE、有 UIDPLUS |
| `UID STORE <set> +FLAGS.SILENT (\Seen)` | 全部标为已读、批量补写（每批最多 1000 个 UID） |

所有服务器写操作只在用户明确操作（打开、标为已读/未读、全部标为已读、标为垃圾、不是垃圾）后发生。
