import Foundation

/// Moves junk and marketing mail for the AI and undoes it for the user (spec 008 FR-818～FR-821, research R808–R810).
/// The effect is the same as “标为垃圾”: the server junk folder plus a remembered sender; offline moves are queued.
public actor AIJunkService {
    let mail: MailService
    /// Messages being moved right now; a concurrent request for the same message is skipped (R808).
    private var inFlight = Set<Int64>()
    static let maxItems = 50

    init(mail: MailService) {
        self.mail = mail
    }

    public struct Undo: Sendable, Equatable {
        public var restored: Int
        public var unrecoverable: Int
        public var rulesRemoved: [String]
    }

    struct Request {
        var id: Int64
        var category: AIJunkCategory
        var reason: String
    }

    // MARK: move_to_junk (contracts/mcp-server.md §3.6)

    func move(_ args: ToolArguments, policy: AIAccessPolicy, client: MCPClient) async throws -> JSONValue {
        try args.allow(["items"])
        guard let list = args.values["items"]?.array, !list.isEmpty else {
            throw MCPError.invalidParams(L10n.tr("items 至少要有 1 封邮件"))
        }
        guard list.count <= Self.maxItems else {
            throw MCPError.invalidParams(L10n.tr("一次最多移动 50 封，请分批提交"))
        }
        var requests: [Request] = []
        for entry in list {
            let item = ToolArguments(entry.object ?? [:])
            guard entry.object != nil else { throw MCPError.invalidParams(L10n.tr("items 中的每一项都应是对象")) }
            try item.allow(["id", "category", "reason"])
            guard let id = try item.int("id") else { throw MCPError.invalidParams(L10n.tr("缺少 id")) }
            guard let c = try item.string("category"), let category = AIJunkCategory(rawValue: c) else {
                throw MCPError.invalidParams(L10n.tr("category 只能是 spam 或 marketing"))
            }
            let reason = (try item.string("reason") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            requests.append(Request(id: id, category: category, reason: reason))
        }
        return try await move(requests, policy: policy, client: client)
    }

    func move(_ requests: [Request], policy: AIAccessPolicy, client: MCPClient) async throws -> JSONValue {
        let store = mail.store
        var results: [JSONValue] = []
        var batch: Int64?
        var rules: [String] = []
        // Accounts with any change, and those where a message reached the server (refreshed to bring in the copy;
        // queued moves wait for the next sync, as with “标为垃圾”).
        var changed = Set<String>()
        var moved = Set<String>()
        var seen = Set<Int64>()
        var archived = false
        for request in requests {
            guard seen.insert(request.id).inserted else { continue }
            guard let m = try? await store.message(id: request.id), policy.allows(account: m.summary.accountID) else {
                results.append(Self.skipped(request.id, "not_found")); continue
            }
            if m.summary.folderRole == .archive { archived = true; results.append(Self.skipped(request.id, "archive")); continue }
            if m.summary.folderRole != .inbox { results.append(Self.skipped(request.id, "not_in_inbox")); continue }
            if m.summary.pinnedAt != nil { results.append(Self.skipped(request.id, "pinned")); continue }
            // Claim the message before any suspension point, so a concurrent request cannot claim it too.
            guard inFlight.insert(m.summary.id).inserted else { results.append(Self.skipped(request.id, "in_progress")); continue }
            defer { inFlight.remove(m.summary.id) }
            if (try? await store.hasPendingMove(m.summary.id)) ?? false {
                results.append(Self.skipped(request.id, "in_progress")); continue
            }
            let now = mail.env.now()
            if batch == nil { batch = try await store.insertAIBatch(.junk, client: client.name, at: now) }
            let source = AIJunkSource(messageID: m.summary.id, accountID: m.summary.accountID, folderID: m.folderID,
                                      validity: m.uidValidity, uid: m.uid, messageIDHeader: m.messageID,
                                      sender: m.summary.fromAddress, senderName: m.summary.fromName, subject: m.summary.subject)
            let begun = try await store.beginAIJunkItem(batch: batch!, source: source, category: request.category,
                                                        reason: request.reason, at: now)
            if begun.ruleAdded { rules.append(MailStore.normalized(m.summary.fromAddress)) }
            changed.insert(m.summary.accountID)
            switch await mail.moveMessage(m, to: .junk) {
            case .moved:
                moved.insert(m.summary.accountID)
                results.append(["id": .int(request.id), "status": "moved"])
            case .queued:
                results.append(["id": .int(request.id), "status": "pending",
                                "message": .string(L10n.tr("服务器暂时无法连接，恢复后完成"))])
            case .gone:
                // Deleted on the server meanwhile; the trigger marked the record unrecoverable.
                results.append(Self.skipped(request.id, "not_found"))
            case .noFolder:
                try await store.completeAIRuleOnly(item: begun.item)
                results.append(["id": .int(request.id), "status": "sender_rule_only",
                                "message": .string(L10n.tr("此账号没有垃圾箱，已记住发件人，邮件归入“其它”"))])
            }
        }
        for account in changed { mail.emit(.messagesChanged(account)) }
        for account in moved { await mail.refresh(account) }
        if batch != nil { mail.emit(.aiActivityChanged) }
        var out: [String: JSONValue] = ["results": .array(results), "sender_rules_added": JSONValue(rules),
                                        "note": .string(archived ? L10n.tr("用户可在 inlook 的 AI 操作记录中撤销。存档账号不支持移入垃圾箱。")
                                                                 : L10n.tr("用户可在 inlook 的 AI 操作记录中撤销。"))]
        out["batch"] = batch.map { .int($0) } ?? .null
        return .object(out)
    }

    static func skipped(_ id: Int64, _ reason: String) -> JSONValue {
        ["id": .int(id), "status": "skipped", "reason": .string(reason)]
    }

    // MARK: Undo (only from inlook's interface, FR-821)

    /// Moves the messages back to the inbox. `removeRules` removes the senders' junk rules too
    /// (the interface defaults it with `MailStore.aiDefaultRemovesRules`).
    public func undo(_ itemIDs: [Int64], removeRules: Bool) async throws -> Undo {
        let store = mail.store
        var result = Undo(restored: 0, unrecoverable: 0, rulesRemoved: [])
        var accounts = Set<String>()
        var moved = Set<String>()
        var senders = Set<String>()
        var synced = Set<String>()
        for target in try await store.aiUndoTargets(itemIDs) where target.item.state.isUndoable && target.item.category != nil {
            let item = target.item
            accounts.insert(item.accountID)
            if !item.sender.isEmpty { senders.insert(item.sender) }
            switch item.state {
            case .pending:
                // Still waiting for the server: cancel the queued move; the message never left the inbox.
                if let local = target.localMessageID { try await store.clearMove(messageID: local) }
                try await store.setAIItemState([item.id], .undone)
                result.restored += 1
            case _ where target.destUID == 0:
                // Sender rule only (the account has no junk folder): nothing to move back.
                try await store.setAIItemState([item.id], .undone)
                result.restored += 1
            default:
                var copy = try await store.junkCopy(accountID: item.accountID, validity: target.destValidity,
                                                    uid: target.destUID, messageIDHeader: target.messageIDHeader)
                if copy == nil, synced.insert(item.accountID).inserted {
                    // The moved copy may not have been downloaded yet.
                    await mail.syncNow(item.accountID)
                    copy = try await store.junkCopy(accountID: item.accountID, validity: target.destValidity,
                                                    uid: target.destUID, messageIDHeader: target.messageIDHeader)
                }
                let outcome: MailService.MoveOutcome? = if let copy, let m = try await store.message(id: copy) {
                    await mail.moveMessage(m, to: .inbox)
                } else { nil }
                if let outcome, outcome != .gone {
                    // Moved, or queued until the server is reachable again.
                    if outcome == .moved { moved.insert(item.accountID) }
                    try await store.setAIItemState([item.id], .undone)
                    result.restored += 1
                } else {
                    try await store.setAIItemState([item.id], .unrecoverable)
                    result.unrecoverable += 1
                }
            }
        }
        if removeRules {
            for sender in senders.sorted() {
                try await store.removeSpamSender(sender)
                try await store.aiSenderRuleRemovedByUser(sender)
                result.rulesRemoved.append(sender)
            }
        }
        for account in accounts { mail.emit(.messagesChanged(account)) }
        for account in moved { await mail.refresh(account) }
        mail.emit(.aiActivityChanged)
        return result
    }
}

extension MailStore {
    func hasPendingMove(_ messageID: Int64) throws -> Bool {
        try db.scalar("SELECT COUNT(*) FROM pending_move WHERE message_id = ?", [.int(messageID)]) > 0
    }
}
