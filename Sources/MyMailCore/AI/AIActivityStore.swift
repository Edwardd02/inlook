import Foundation

// MARK: - Values (spec 008 data-model.md)

/// data-model.md AIAccessSettings + AIAccessAccount.
public struct AIAccessSettings: Sendable, Equatable {
    public var enabled = false
    public var canRead = true
    public var canDraft = false
    public var canMoveJunk = false
    public var accounts: Set<String> = []
    public var lastViewedActivityAt: Date?
    /// True once AI access has been turned on; the sidebar then keeps showing “AI 操作”.
    public var everEnabled = false

    public init(enabled: Bool = false, canRead: Bool = true, canDraft: Bool = false, canMoveJunk: Bool = false,
                accounts: Set<String> = []) {
        self.enabled = enabled
        self.canRead = canRead
        self.canDraft = canDraft
        self.canMoveJunk = canMoveJunk
        self.accounts = accounts
    }

    /// Drafting and moving need reading (data-model.md AIAccessSettings.can_draft / can_move_junk).
    public var effectiveCanDraft: Bool { canRead && canDraft }
    public var effectiveCanMoveJunk: Bool { canRead && canMoveJunk }
}

public enum AIActivityKind: String, Sendable { case junk, draft }
public enum AIJunkCategory: String, Sendable, CaseIterable { case spam, marketing }

/// data-model.md AIActivityItem.state
public enum AIItemState: String, Sendable {
    case pending, done, undone, unrecoverable
    case created, updated
    case userEdited = "user_edited"
    case discarded

    /// A junk move that can still be undone.
    public var isUndoable: Bool { self == .pending || self == .done }
}

public struct AIActivityItem: Identifiable, Sendable, Equatable {
    public var id: Int64
    public var batchID: Int64
    public var accountID: String
    public var sender: String
    public var senderName: String
    public var subject: String
    public var category: AIJunkCategory?
    public var reason: String?
    public var state: AIItemState
    public var ruleAdded: Bool
    public var draftID: UUID?
    public var updatedAt: Date
}

public struct AIActivityBatch: Identifiable, Sendable, Equatable {
    public var id: Int64
    public var createdAt: Date
    public var clientName: String
    public var kind: AIActivityKind
    public var items: [AIActivityItem]
}

/// One row of the “最近访问” list: when a client last asked and how many messages it read today.
public struct AIRecentAccess: Sendable, Equatable, Identifiable {
    public var clientName: String
    public var lastAt: Date
    public var messagesToday: Int
    public var id: String { clientName }
}

public enum AIReadKind: String, Sendable { case listAccounts = "list_accounts", search, getMessage = "get_message" }

/// Where a junk move came from, captured before the message is moved (research R810).
struct AIJunkSource: Sendable {
    var messageID: Int64
    var accountID: String
    var folderID: Int64
    var validity: UInt32
    var uid: UInt32
    var messageIDHeader: String?
    var sender: String
    var senderName: String
    var subject: String
}

// MARK: - Store

extension MailStore {
    /// data-model.md 保留与清理: activity and read summaries are kept 90 days.
    static let aiRetention: TimeInterval = 90 * 24 * 3600
    static let aiReasonLimit = 280

    // MARK: Settings

    public func aiAccessSettings() throws -> AIAccessSettings {
        var s = AIAccessSettings()
        try db.query("SELECT enabled, can_read, can_draft, can_move_junk, last_viewed_activity_at, ever_enabled FROM ai_access WHERE id = 1") { r in
            s.enabled = r.int(0) != 0
            s.canRead = r.int(1) != 0
            s.canDraft = r.int(2) != 0
            s.canMoveJunk = r.int(3) != 0
            s.lastViewedActivityAt = r.isNull(4) ? nil : Date(timeIntervalSince1970: r.double(4))
            s.everEnabled = r.int(5) != 0
        }
        try db.query("SELECT a.account_id FROM ai_access_account a JOIN account c ON c.id = a.account_id") { s.accounts.insert($0.text(0)) }
        return s
    }

    /// Saves the switches; turning reading off also turns off drafting and moving.
    public func setAIAccess(enabled: Bool, canRead: Bool, canDraft: Bool, canMoveJunk: Bool) throws {
        try db.run("""
            UPDATE ai_access SET enabled = ?, can_read = ?, can_draft = ?, can_move_junk = ?,
                ever_enabled = MAX(ever_enabled, ?) WHERE id = 1
            """, [.int(enabled ? 1 : 0), .int(canRead ? 1 : 0), .int(canRead && canDraft ? 1 : 0),
                  .int(canRead && canMoveJunk ? 1 : 0), .int(enabled ? 1 : 0)])
    }

    public func setAIAccount(_ accountID: String, open: Bool) throws {
        if open {
            try db.run("INSERT OR IGNORE INTO ai_access_account(account_id) SELECT id FROM account WHERE id = ?", [.text(accountID)])
        } else {
            try db.run("DELETE FROM ai_access_account WHERE account_id = ?", [.text(accountID)])
        }
    }

    public func markAIActivityViewed(at date: Date) throws {
        try db.run("UPDATE ai_access SET last_viewed_activity_at = ? WHERE id = 1", [.double(date.timeIntervalSince1970)])
    }

    /// Write requests since the user last opened the activity log (FR-822).
    public func aiNewActivityCount() throws -> Int {
        Int(try db.scalar("""
            SELECT COUNT(*) FROM ai_batch WHERE created_at > COALESCE((SELECT last_viewed_activity_at FROM ai_access WHERE id = 1), 0)
            """))
    }

    // MARK: Read summaries (research R812)

    func recordAIRead(_ kind: AIReadKind, client: String, messages: Int, at date: Date) throws {
        try db.run("""
            INSERT INTO ai_read_day(day, client_name, request_kind, requests, messages, last_at) VALUES(?,?,?,1,?,?)
            ON CONFLICT(day, client_name, request_kind) DO UPDATE SET
                requests = requests + 1, messages = messages + excluded.messages, last_at = excluded.last_at
            """, [.text(Self.localDay(date)), .text(MCPClient.clean(client)), .text(kind.rawValue),
                  .int(Int64(messages)), .double(date.timeIntervalSince1970)])
    }

    public func aiRecentAccess(limit: Int = 5, now: Date = Date()) throws -> [AIRecentAccess] {
        var out: [AIRecentAccess] = []
        try db.query("""
            SELECT client_name, MAX(last_at), SUM(CASE WHEN day = ? THEN messages ELSE 0 END)
            FROM ai_read_day GROUP BY client_name ORDER BY MAX(last_at) DESC LIMIT ?
            """, [.text(Self.localDay(now)), .int(Int64(limit))]) { r in
            out.append(AIRecentAccess(clientName: r.text(0), lastAt: Date(timeIntervalSince1970: r.double(1)), messagesToday: Int(r.int(2))))
        }
        return out
    }

    static func localDay(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    // MARK: Activity log

    func insertAIBatch(_ kind: AIActivityKind, client: String, at date: Date) throws -> Int64 {
        try db.run("INSERT INTO ai_batch(created_at, client_name, kind) VALUES(?,?,?)",
                   [.double(date.timeIntervalSince1970), .text(MCPClient.clean(client)), .text(kind.rawValue)])
        return db.lastInsertRowID
    }

    /// Records a junk move about to happen: adds the sender rule if missing, in the same transaction.
    /// Returns the item id and whether the rule was new (research R809).
    func beginAIJunkItem(batch: Int64, source: AIJunkSource, category: AIJunkCategory, reason: String, at date: Date) throws -> (item: Int64, ruleAdded: Bool) {
        try db.transaction {
            let sender = Self.normalized(source.sender)
            let existed = try db.scalar("SELECT COUNT(*) FROM spam_sender WHERE address = ?", [.text(sender)]) > 0
            if !existed && !sender.isEmpty {
                try db.run("INSERT OR IGNORE INTO spam_sender(address, added_at) VALUES(?,?)", [.text(sender), .double(date.timeIntervalSince1970)])
            }
            try db.run("""
                INSERT INTO ai_item(batch_id, account_id, sender, sender_name, subject, category, reason, source_folder_id,
                    source_validity, source_uid, message_id_header, local_message_id, rule_added, state, updated_at)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,'pending',?)
                """, [.int(batch), .text(source.accountID), .text(sender), .text(source.senderName), .text(source.subject),
                      .text(category.rawValue), .text(String(reason.prefix(Self.aiReasonLimit))), .int(source.folderID),
                      .int(Int64(source.validity)), .int(Int64(source.uid)), .optional(source.messageIDHeader),
                      .int(source.messageID), .int(!existed && !sender.isEmpty ? 1 : 0), .double(date.timeIntervalSince1970)])
            return (db.lastInsertRowID, !existed && !sender.isEmpty)
        }
    }

    /// Called inside `finishMove`: the AI move of this message reached the server (data-model.md 状态).
    func completeAIMove(source: StoredMessage, mapping: UIDCopyMapping?) throws {
        let validity: SQLValue = mapping.map { .int(Int64($0.validity)) } ?? .null
        let uid: SQLValue = mapping.map { .int(Int64($0.destination)) } ?? .null
        try db.run("""
            UPDATE ai_item SET state = 'done', dest_validity = ?, dest_uid = ?, local_message_id = NULL, updated_at = ?
            WHERE local_message_id = ? AND state = 'pending'
            """, [validity, uid, .double(Date().timeIntervalSince1970), .int(source.summary.id)])
    }

    /// The account has no junk folder: only the sender rule applies, nothing moves (marked by dest_uid = 0).
    func completeAIRuleOnly(item: Int64) throws {
        try db.run("""
            UPDATE ai_item SET state = 'done', local_message_id = NULL, dest_validity = 0, dest_uid = 0, updated_at = ?
            WHERE id = ? AND state = 'pending'
            """,
                   [.double(Date().timeIntervalSince1970), .int(item)])
    }

    func aiItemState(_ id: Int64) throws -> AIItemState? {
        var state: AIItemState?
        try db.query("SELECT state FROM ai_item WHERE id = ?", [.int(id)]) { state = AIItemState(rawValue: $0.text(0)) }
        return state
    }

    func setAIItemState(_ ids: [Int64], _ state: AIItemState) throws {
        for id in ids {
            try db.run("UPDATE ai_item SET state = ?, updated_at = ? WHERE id = ?",
                       [.text(state.rawValue), .double(Date().timeIntervalSince1970), .int(id)])
        }
    }

    /// Everything undo needs to find the message again (research R810).
    struct AIUndoTarget: Sendable {
        var item: AIActivityItem
        var localMessageID: Int64?
        var messageIDHeader: String?
        var destValidity: UInt32?
        var destUID: UInt32?
    }

    func aiUndoTargets(_ ids: [Int64]) throws -> [AIUndoTarget] {
        var out: [AIUndoTarget] = []
        for id in ids {
            try db.query("SELECT \(Self.itemColumns), local_message_id, message_id_header, dest_validity, dest_uid FROM ai_item WHERE id = ?",
                         [.int(id)]) { r in
                out.append(AIUndoTarget(item: itemRow(r), localMessageID: r.optionalInt(11), messageIDHeader: r.optionalText(12),
                                        destValidity: r.optionalInt(13).map { UInt32(truncatingIfNeeded: $0) },
                                        destUID: r.optionalInt(14).map { UInt32(truncatingIfNeeded: $0) }))
            }
        }
        return out
    }

    /// The junk-folder copy of a moved message: by COPYUID mapping first, then by Message-ID.
    func junkCopy(accountID: String, validity: UInt32?, uid: UInt32?, messageIDHeader: String?) throws -> Int64? {
        guard let junk = try folders(accountID: accountID).first(where: { $0.role == .junk }) else { return nil }
        if let validity, let uid, junk.uidValidity == validity,
           let id = try idsForUIDs(folderID: junk.id, [uid])[uid] { return id }
        guard let header = messageIDHeader, !header.isEmpty else { return nil }
        var found: Int64?
        try db.query("SELECT id FROM message WHERE folder_id = ? AND message_id = ? ORDER BY id DESC LIMIT 1",
                     [.int(junk.id), .text(header)]) { found = $0.int(0) }
        return found
    }

    /// Whether undoing these items should also remove their senders' rules by default (research R809):
    /// the rule was added by AI and no other AI move of that sender would remain.
    public func aiDefaultRemovesRules(_ ids: [Int64]) throws -> Bool {
        let targets = try aiUndoTargets(ids).map(\.item).filter { $0.state.isUndoable }
        guard !targets.isEmpty else { return false }
        let chosen = Set(ids)
        for sender in Set(targets.map(\.sender)) where !sender.isEmpty {
            let added = try db.scalar("SELECT COUNT(*) FROM ai_item WHERE sender = ? AND rule_added = 1 AND state IN ('pending','done')",
                                      [.text(sender)])
            guard added > 0 else { return false }
            var others = 0
            try db.query("SELECT id FROM ai_item WHERE sender = ? AND state IN ('pending','done')", [.text(sender)]) {
                if !chosen.contains($0.int(0)) { others += 1 }
            }
            if others > 0 { return false }
        }
        return true
    }

    /// The user undid the message in inlook themselves (“不是垃圾邮件”): matching AI records become undone.
    func aiMessageRestoredByUser(_ m: StoredMessage) throws {
        let now = Date().timeIntervalSince1970
        try db.run("UPDATE ai_item SET state = 'undone', updated_at = ? WHERE local_message_id = ? AND state = 'pending'",
                   [.double(now), .int(m.summary.id)])
        guard m.summary.folderRole == .junk else { return }
        try db.run("""
            UPDATE ai_item SET state = 'undone', updated_at = ?
            WHERE account_id = ? AND state = 'done'
              AND ((dest_validity = ? AND dest_uid = ?) OR (message_id_header IS NOT NULL AND message_id_header = ?))
            """, [.double(now), .text(m.summary.accountID), .int(Int64(m.uidValidity)), .int(Int64(m.uid)), .optional(m.messageID)])
    }

    /// The user removed a sender rule in Settings; AI undo must not remove it again later.
    func aiSenderRuleRemovedByUser(_ address: String) throws {
        try db.run("UPDATE ai_item SET rule_added = 0 WHERE sender = ?", [.text(Self.normalized(address))])
    }

    public func aiActivity(limit: Int = 200) throws -> [AIActivityBatch] {
        var batches: [AIActivityBatch] = []
        var index: [Int64: Int] = [:]
        try db.query("SELECT id, created_at, client_name, kind FROM ai_batch ORDER BY created_at DESC, id DESC LIMIT ?", [.int(Int64(limit))]) { r in
            index[r.int(0)] = batches.count
            batches.append(AIActivityBatch(id: r.int(0), createdAt: Date(timeIntervalSince1970: r.double(1)), clientName: r.text(2),
                                           kind: AIActivityKind(rawValue: r.text(3)) ?? .junk, items: []))
        }
        guard !batches.isEmpty else { return [] }
        let ids = batches.map { String($0.id) }.joined(separator: ",")
        try db.query("SELECT \(Self.itemColumns) FROM ai_item WHERE batch_id IN (\(ids)) ORDER BY id") { r in
            let item = itemRow(r)
            if let i = index[item.batchID] { batches[i].items.append(item) }
        }
        return batches.filter { !$0.items.isEmpty }
    }

    private static let itemColumns = """
        id, batch_id, account_id, sender, sender_name, subject, category, reason, state, rule_added, draft_id
        """

    private func itemRow(_ r: SQLRow) -> AIActivityItem {
        AIActivityItem(id: r.int(0), batchID: r.int(1), accountID: r.text(2), sender: r.text(3), senderName: r.text(4),
                       subject: r.text(5), category: r.optionalText(6).flatMap(AIJunkCategory.init), reason: r.optionalText(7),
                       state: AIItemState(rawValue: r.text(8)) ?? .done, ruleAdded: r.int(9) != 0,
                       draftID: r.optionalText(10).flatMap(UUID.init), updatedAt: Date())
    }

    /// Drops records older than 90 days and batches left empty (e.g. after an account was removed).
    public func pruneAIRecords(now: Date = Date()) throws {
        let cutoff = now.addingTimeInterval(-Self.aiRetention)
        try db.transaction {
            try db.run("DELETE FROM ai_batch WHERE created_at < ?", [.double(cutoff.timeIntervalSince1970)])
            try db.run("DELETE FROM ai_batch WHERE NOT EXISTS (SELECT 1 FROM ai_item WHERE batch_id = ai_batch.id)")
            try db.run("DELETE FROM ai_read_day WHERE day < ?", [.text(Self.localDay(cutoff))])
        }
    }

    /// “清除全部记录”: the log and read summaries only; mail, drafts and sender rules stay.
    public func clearAIRecords() throws {
        try db.transaction {
            try db.run("DELETE FROM ai_batch")
            try db.run("DELETE FROM ai_read_day")
        }
    }

    // MARK: AI drafts (data-model.md 草稿扩展)

    func markAIDraft(_ id: UUID, client: String) throws {
        try db.run("UPDATE compose_draft SET ai_client = ?, ai_editable = 1 WHERE id = ?", [.text(MCPClient.clean(client)), .text(id.uuidString)])
    }

    /// (client, still editable by AI) for an AI draft; nil for drafts the AI did not create.
    func aiDraftMark(_ id: UUID) throws -> (client: String, editable: Bool)? {
        var out: (String, Bool)?
        try db.query("SELECT ai_client, ai_editable FROM compose_draft WHERE id = ? AND ai_client IS NOT NULL", [.text(id.uuidString)]) {
            out = ($0.text(0), $0.int(1) != 0)
        }
        return out
    }

    public func aiDraftClients() throws -> [UUID: String] {
        var out: [UUID: String] = [:]
        try db.query("SELECT id, ai_client FROM compose_draft WHERE ai_client IS NOT NULL") { r in
            if let id = UUID(uuidString: r.text(0)) { out[id] = r.text(1) }
        }
        return out
    }

    /// The user opened an AI draft: the AI can no longer change it (FR-816).
    func lockAIDraft(_ id: UUID) throws {
        guard try db.run("UPDATE compose_draft SET ai_editable = 0 WHERE id = ? AND ai_editable = 1", [.text(id.uuidString)]) > 0 else { return }
        try db.run("UPDATE ai_item SET state = 'user_edited', updated_at = ? WHERE draft_id = ? AND state IN ('created','updated')",
                   [.double(Date().timeIntervalSince1970), .text(id.uuidString)])
    }

    func aiDraftDiscarded(_ id: UUID) throws {
        try db.run("UPDATE ai_item SET state = 'discarded', updated_at = ? WHERE draft_id = ?",
                   [.double(Date().timeIntervalSince1970), .text(id.uuidString)])
    }

    func insertAIDraftItem(batch: Int64, draft: ComposeDraft, state: AIItemState, at date: Date) throws {
        let recipients = [draft.to, draft.cc].filter { !$0.isEmpty }.joined(separator: ", ")
        try db.run("""
            INSERT INTO ai_item(batch_id, account_id, sender, subject, draft_id, state, updated_at) VALUES(?,?,?,?,?,?,?)
            """, [.int(batch), .text(draft.accountID), .text(String(recipients.prefix(200))), .text(draft.subject),
                  .text(draft.id.uuidString), .text(state.rawValue), .double(date.timeIntervalSince1970)])
    }
}
