# Contract: MyMailCore 对界面层提供的接口

**Feature**: [../spec.md](../spec.md) | **Data model**: [../data-model.md](../data-model.md)

界面层（`inlook` 可执行目标）只能通过本文件列出的接口访问核心层（`MyMailCore` 库），
不得直接访问数据库、网络或钥匙串。以下为接口形状（Swift 签名示意），实现阶段可以调整命名，但语义必须保持。

## MailService（actor，应用内唯一实例）

```swift
public actor MailService {
    public init(directory: URL)                       // 数据库与缓存所在目录

    // 账号
    public func accounts() -> [Account]
    public func providers() -> [Provider]             // 预设服务商及中文获取授权码说明（FR-001～FR-003）
    public func provider(forEmail: String) -> Provider?
    public func addAccount(_ draft: AccountDraft, password: String) async throws -> Account
        // 先验证（连接、ID、LOGIN、SELECT INBOX），成功后才保存账号和钥匙串条目（FR-004、FR-005）
    public func removeAccount(_ id: Account.ID) async // 删除本地数据与凭据，不修改服务器（FR-006）

    // 同步
    public func refresh(_ id: Account.ID? = nil)      // nil 表示全部账号；正在同步的账号忽略重复请求
    public nonisolated var events: AsyncStream<MailEvent> { get }

    // 列表与搜索
    public func messages(in scope: Scope, matching query: String,
                         page: PageRequest) async -> MessagePage   // FR-016、FR-026～FR-030
    public func unreadCounts() async -> UnreadCounts                // FR-025

    // 阅读
    public func message(_ id: Message.ID) async throws -> MessageDetail
        // 正文缺失或被截断时自动通过交互连接下载（body_state 状态机）
    public func attachmentFile(_ id: Attachment.ID) async throws -> URL
        // 下载到缓存目录并返回文件地址（FR-023、FR-033）
    public func setSeen(_ id: Message.ID, _ seen: Bool) async       // 本地立即生效，后台同步到服务器（FR-024）

    // 存储
    public func storageUsage() async -> StorageUsage                // FR-034
    public func clearCache() async
}
```

## 值类型

```swift
public enum Scope: Hashable {
    case allInboxes                      // “全部收件箱”
    case folder(Account.ID, FolderRole)  // 某账号的收件箱或已发送
}
public enum FolderRole: String { case inbox, sent }

public struct PageRequest { public var offset: Int; public var limit: Int = 200 }

public struct MessagePage {
    public var items: [MessageSummary]
    public var hasMore: Bool
    public var searchNote: String?       // 如“关键词较短，只搜索发件人和主题”“历史邮件仍在同步，结果可能不完整”
}

public struct MessageSummary: Identifiable, Hashable {
    public var id: Message.ID
    public var accountID: Account.ID
    public var folderRole: FolderRole
    public var date: Date
    public var fromName: String, fromAddress: String
    public var toDisplay: String         // 已发送视图显示收件人
    public var subject: String           // 空字符串由界面显示为“（无主题）”
    public var snippet: String
    public var seen: Bool
    public var hasAttachments: Bool
}

public struct MessageDetail {
    public var summary: MessageSummary
    public var to: String, cc: String
    public var html: String?             // 已替换 cid:，未注入 CSP（由界面按 allowRemote 注入）
    public var text: String?
    public var attachments: [AttachmentInfo]   // 只含非内嵌附件
    public var hasRemoteContent: Bool
}

public struct AttachmentInfo: Identifiable, Hashable {
    public var id: Attachment.ID
    public var filename: String
    public var mimeType: String
    public var approximateSize: Int      // 字节
}

public struct UnreadCounts { public var total: Int; public var byAccount: [Account.ID: Int] }

public struct StorageUsage { public var databaseBytes: Int64; public var cacheBytes: Int64 }
```

## 事件

```swift
public enum MailEvent: Sendable {
    case status(Account.ID, SyncStatus)  // 见 data-model.md 的 SyncStatus 状态机
    case messagesChanged(Account.ID)     // 有新邮件、正文到达、标志变化或删除；界面据此刷新当前页
    case backfillProgress(Account.ID, FolderRole, synced: Int, total: Int)
}
```

## 错误

```swift
public enum MailError: Error, Sendable {
    case authenticationFailed(serverMessage: String, provider: String)
    case imapDisabled(provider: String)
    case cannotConnect(host: String, underlying: String)
    case timeout
    case connectionLost
    case server(String)
    case messageNotFound
    case diskFull(availableBytes: Int64)
    case credentialsMissing

    public var userMessage: String { get }   // 中文：发生了什么
    public var advice: String { get }        // 中文：用户该怎么做
}
```

每个错误的中文文字见 [ui.md 的错误信息对照表](./ui.md#错误信息对照表)。

## 保证

- 所有方法都不会阻塞主线程；`messages(in:matching:page:)` 只访问本地数据库，不触发网络。
- `messages` 在 10 万封邮件的数据库上，第一页的 p95 耗时 < 300 毫秒（SC-003）。
- 核心层不保存、不记录、不返回密码明文；`Account` 不包含密码字段。
