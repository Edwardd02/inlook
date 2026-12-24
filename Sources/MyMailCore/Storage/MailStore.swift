import Foundation

public enum FolderPhase: String, Sendable, Codable { case new, backfilling, complete }

/// data-model.md Message.body_state
public enum BodyState: Int, Sendable, Codable { case none = 0, complete = 1, truncated = 2, failed = 3 }

/// Persistent sync state of one folder (data-model.md Folder).
public struct FolderState: Sendable, Equatable {
    public var id: Int64
    public var accountID: String
    public var role: FolderRole
    public var path: String
    public var displayName: String
    public var uidValidity: UInt32
    public var uidNext: UInt32
    public var highestModSeq: UInt64?
    public var maxUID: UInt32
    public var oldestSyncedUID: UInt32?
    public var serverCount: Int
    public var phase: FolderPhase
    public var lastFullReconcile: Date?
    /// Archive folders only: the folder above this one (spec 009 data-model.md Folder.parent_id).
    public var parentID: Int64? = nil
}

/// A message as it arrives from the server's header fetch.
public struct NewMessage: Sendable {
    public var uid: UInt32
    public var messageID: String?
    public var date: Date
    public var fromName: String
    public var fromAddress: String
    public var to: String
    public var cc: String
    public var subject: String
    public var seen: Bool
    public var size: Int
    /// nil when BODYSTRUCTURE could not be parsed (fallback: download the whole message).
    public var layout: MessageLayout?
    public var contentType: String
    var replyContext: ReplyContext?
}

public struct PendingText: Sendable {
    public var messageID: Int64
    public var uid: UInt32
    public var size: Int
    public var textParts: [BodyPartInfo]?
}

public struct StoredMessage: Sendable {
    public var summary: MessageSummary
    public var folderID: Int64
    public var folderPath: String
    public var uidValidity: UInt32
    public var uid: UInt32
    public var to: String
    public var cc: String
    public var bodyState: BodyState
    public var textParts: [BodyPartInfo]?
    public var messageID: String?
    var replyContext: ReplyContext?
}

public struct AttachmentRecord: Sendable, Equatable {
    public var id: Int64
    public var messageID: Int64
    public var partID: String
    public var filename: String
    public var mimeType: String
    public var size: Int
    public var encoding: String
    public var contentID: String?
    public var isInline: Bool
}

/// The local cache: accounts, folders, messages, bodies, attachment metadata and the search index.
public actor MailStore {
    let db: SQLiteDatabase
    public nonisolated let path: String

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try self.init(path: directory.appendingPathComponent("mail.sqlite").path)
    }

    public init(path: String) throws {
        self.path = path
        db = try SQLiteDatabase(path: path)
        try Schema.create(in: db)
        // An interrupted submission may already have reached the server.
        try db.run("UPDATE compose_draft SET submission_state = 'uncertain' WHERE submission_state = 'submitting'")
        // An import still marked running was cut off by a quit, crash or power loss (spec 009 FR-908).
        try db.run("UPDATE archive_import SET state = 'interrupted' WHERE state = 'running'")
    }

    // MARK: Accounts

    public func insertAccount(_ a: Account) throws {
        do {
            try db.run("""
                INSERT INTO account(id, email, display_name, provider, host, port, username, created_at, auth, kind)
                VALUES(?,?,?,?,?,?,?,?,?,?)
                """, [.text(a.id), .text(a.email), .text(a.displayName), .text(a.provider), .text(a.host),
                      .int(Int64(a.port)), .text(a.username), .double(a.createdAt.timeIntervalSince1970),
                      .text(a.auth.rawValue), .text(a.kind.rawValue)])
        } catch let e as DatabaseError where e.isConstraint {
            throw MailError.invalidAccount(L10n.tr("这个邮箱已经添加过了"))
        }
    }

    public func accounts() throws -> [Account] {
        var out: [Account] = []
        try db.query("SELECT id, email, display_name, provider, host, port, username, created_at, auth, kind FROM account ORDER BY created_at") { r in
            out.append(Account(id: r.text(0), email: r.text(1), displayName: r.text(2), provider: r.text(3),
                               host: r.text(4), port: Int(r.int(5)), username: r.text(6),
                               createdAt: Date(timeIntervalSince1970: r.double(7)),
                               auth: AuthMethod(rawValue: r.text(8)) ?? .password,
                               kind: AccountKind(rawValue: r.text(9)) ?? .imap))
        }
        for i in out.indices { out[i].smtp = try smtpSettings(accountID: out[i].id) }
        return out
    }

    /// Changes how an account signs in (data-model.md Account.auth: password → google).
    public func setAuth(_ auth: AuthMethod, for accountID: String) throws {
        try db.run("UPDATE account SET auth = ? WHERE id = ?", [.text(auth.rawValue), .text(accountID)])
    }

    /// Removes the account and, by cascade and trigger, its folders, messages, bodies, attachments and index rows.
    public func deleteAccount(_ id: String) throws {
        _ = try deleteAccountAndDrafts(id)
    }

    // MARK: Folders

    static let folderColumns = """
        id, account_id, role, path, display_name, uid_validity, uid_next, highest_modseq, max_uid,
        oldest_synced_uid, server_count, phase, last_full_reconcile, parent_id
        """

    func folderRow(_ r: SQLRow) -> FolderState {
        FolderState(id: r.int(0), accountID: r.text(1), role: FolderRole(rawValue: r.text(2)) ?? .inbox,
                    path: r.text(3), displayName: r.text(4), uidValidity: UInt32(truncatingIfNeeded: r.int(5)),
                    uidNext: UInt32(truncatingIfNeeded: r.int(6)), highestModSeq: r.optionalInt(7).map { UInt64($0) },
                    maxUID: UInt32(truncatingIfNeeded: r.int(8)),
                    oldestSyncedUID: r.optionalInt(9).map { UInt32(truncatingIfNeeded: $0) },
                    serverCount: Int(r.int(10)), phase: FolderPhase(rawValue: r.text(11)) ?? .new,
                    lastFullReconcile: r.isNull(12) ? nil : Date(timeIntervalSince1970: r.double(12)),
                    parentID: r.optionalInt(13))
    }

    @discardableResult
    public func upsertFolder(accountID: String, role: FolderRole, path: String, displayName: String) throws -> FolderState {
        try db.run("""
            INSERT INTO folder(account_id, role, path, display_name) VALUES(?,?,?,?)
            ON CONFLICT(account_id, role) WHERE role != 'archive' DO UPDATE SET path = excluded.path, display_name = excluded.display_name
            """, [.text(accountID), .text(role.rawValue), .text(path), .text(displayName)])
        var out: FolderState?
        try db.query("SELECT \(Self.folderColumns) FROM folder WHERE account_id = ? AND role = ?",
                     [.text(accountID), .text(role.rawValue)]) { out = folderRow($0) }
        guard let out else { throw DatabaseError(code: 1, message: "folder missing after upsert") }
        return out
    }

    public func folders(accountID: String) throws -> [FolderState] {
        var out: [FolderState] = []
        try db.query("SELECT \(Self.folderColumns) FROM folder WHERE account_id = ? ORDER BY role", [.text(accountID)]) {
            out.append(folderRow($0))
        }
        return out
    }

    /// Removes a folder and its local mail (used when the server no longer has it; tests simulate 001 accounts).
    public func removeFolder(accountID: String, role: FolderRole) throws {
        _ = try db.transaction {
            try db.run("DELETE FROM folder WHERE account_id = ? AND role = ?", [.text(accountID), .text(role.rawValue)])
        }
    }

    public func allFolders() throws -> [FolderState] {
        var out: [FolderState] = []
        try db.query("SELECT \(Self.folderColumns) FROM folder") { out.append(folderRow($0)) }
        return out
    }

    public func folder(id: Int64) throws -> FolderState? {
        var out: FolderState?
        try db.query("SELECT \(Self.folderColumns) FROM folder WHERE id = ?", [.int(id)]) { out = folderRow($0) }
        return out
    }

    public func saveFolderState(_ f: FolderState) throws {
        try db.run("""
            UPDATE folder SET path = ?, display_name = ?, uid_validity = ?, uid_next = ?, highest_modseq = ?, max_uid = ?,
                oldest_synced_uid = ?, server_count = ?, phase = ?, last_full_reconcile = ?
            WHERE id = ?
            """, [.text(f.path), .text(f.displayName), .int(Int64(f.uidValidity)), .int(Int64(f.uidNext)),
                  f.highestModSeq.map { .int(Int64(bitPattern: $0)) } ?? .null, .int(Int64(f.maxUID)),
                  f.oldestSyncedUID.map { .int(Int64($0)) } ?? .null, .int(Int64(f.serverCount)),
                  .text(f.phase.rawValue), f.lastFullReconcile.map { .double($0.timeIntervalSince1970) } ?? .null,
                  .int(f.id)])
    }

    /// The server reset the mailbox (UIDVALIDITY changed): drop everything local and start over.
    public func resetFolder(id: Int64, uidValidity: UInt32) throws {
        try db.transaction {
            try db.run("DELETE FROM moved_attention WHERE folder_id=?", [.int(id)])
            try db.run("DELETE FROM arrival_baseline WHERE folder_id=?", [.int(id)])
            try db.run("DELETE FROM message WHERE folder_id = ?", [.int(id)])
            try db.run("""
                UPDATE folder SET uid_validity = ?, uid_next = 0, highest_modseq = NULL, max_uid = 0,
                    oldest_synced_uid = NULL, server_count = 0, phase = 'new', last_full_reconcile = NULL
                WHERE id = ?
                """, [.int(Int64(uidValidity)), .int(id)])
        }
    }

    // MARK: Messages

    /// Inserts new messages (existing `(folder, uid)` pairs are skipped). Returns how many were added.
    @discardableResult
    public func insertMessages(folderID: Int64, _ messages: [NewMessage], trackArrivals: Bool = false) throws -> Int {
        guard !messages.isEmpty else { return 0 }
        let encoder = JSONEncoder()
        let currentFolder = try folder(id: folderID)
        let sent = currentFolder?.role == .sent
        return try db.transaction {
            var inserted = 0
            let floor = trackArrivals ? try db.scalar("SELECT max_uid FROM arrival_baseline WHERE folder_id=?", [.int(folderID)]) : Int64.max
            let notify = try trackArrivals && (db.scalar("SELECT enabled FROM attention_settings WHERE id=1") == 1)
            for m in messages {
                let hasAttachments = m.layout.map(\.hasVisibleAttachments) ?? (m.contentType == "multipart/mixed")
                let noText = m.layout.map { $0.textParts.isEmpty } ?? false
                let textParts = try m.layout.map { String(decoding: try encoder.encode($0.textParts), as: UTF8.self) }
                if try db.scalar("SELECT COUNT(*) FROM message WHERE folder_id = ? AND uid = ?",
                                 [.int(folderID), .int(Int64(m.uid))]) > 0 { continue }
                let context = try m.replyContext.map { try VersionedJSON.encode($0, using: encoder) }
                // The id is a date-ordered key, so the search indexes (rowid = id) can be read newest-first.
                var id = Self.sortKey(date: m.date, uid: m.uid)
                var attempts = 0
                while true {
                    do {
                        try db.run("""
                            INSERT INTO message(id, folder_id, uid, message_id, date, from_name, from_addr, to_list, cc_list,
                                subject, seen, size, has_attachments, body_state, text_parts, reply_context)
                            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                            """, [.int(id), .int(folderID), .int(Int64(m.uid)), .optional(m.messageID), .double(m.date.timeIntervalSince1970),
                                  .text(m.fromName), .text(m.fromAddress), .text(m.to), .text(m.cc), .text(m.subject),
                                  .int(m.seen ? 1 : 0), .int(Int64(m.size)), .int(hasAttachments ? 1 : 0),
                                  .int(Int64(noText ? BodyState.complete.rawValue : BodyState.none.rawValue)),
                                  .optional(textParts), .optional(context)])
                        break
                    } catch let e as DatabaseError where e.isConstraint && attempts < 1024 {
                        id += 1 // another message has exactly this key
                        attempts += 1
                    }
                }
                try indexAddresses(id: id, fromName: m.fromName, from: m.fromAddress, to: m.to, cc: m.cc, sent: sent)
                var moved = false
                try db.query("SELECT pinned_at FROM moved_attention WHERE folder_id=? AND validity=? AND uid=?",
                    [.int(folderID), .int(Int64(currentFolder?.uidValidity ?? 0)), .int(Int64(m.uid))]) { row in
                    moved = true
                    if !row.isNull(0) { try db.run("INSERT OR REPLACE INTO mail_pin VALUES(?,?)", [.int(id), .double(row.double(0))]) }
                }
                if moved {
                    try db.run("DELETE FROM moved_attention WHERE folder_id=? AND validity=? AND uid=?", [.int(folderID), .int(Int64(currentFolder?.uidValidity ?? 0)), .int(Int64(m.uid))])
                }
                if notify && !moved && Int64(m.uid) > floor && !m.seen {
                    try db.run("INSERT OR IGNORE INTO arrival_pending VALUES(?)", [.int(id)])
                }
                inserted += 1
                if let layout = m.layout { try insertAttachments(messageID: id, layout.attachments) }
                try writeIndex(messageID: id, body: "")
            }
            if trackArrivals, let newest = messages.map(\.uid).max() {
                try db.run("UPDATE arrival_baseline SET max_uid=MAX(max_uid,?) WHERE folder_id=?", [.int(Int64(newest)), .int(folderID)])
            }
            return inserted
        }
    }

    /// Milliseconds since 1970 × 1024 + low bits of the UID: unique in practice and ordered by date.
    static func sortKey(date: Date, uid: UInt32) -> Int64 {
        let ms = Int64(max(0, min(date.timeIntervalSince1970, 8_000_000_000)) * 1000)
        return ms * 1024 + Int64(uid & 1023)
    }

    func insertAttachments(messageID: Int64, _ parts: [BodyPartInfo]) throws {
        // SQLite recycles ids after deletion. Allocate a fresh range in MIME order for the cache.
        let base = Int64.random(in: 1...(Int64.max - Int64(parts.count)))
        for (index, p) in parts.enumerated() {
            let name = (p.filename?.isEmpty ?? true) ? BodyPartInfo.defaultFilename(forMimeType: p.mimeType) : p.filename!
            let id = base + Int64(index)
            try db.run("""
                INSERT INTO attachment(id, message_id, part_id, filename, mime_type, size, encoding, content_id, is_inline)
                VALUES(?,?,?,?,?,?,?,?,?)
                """, [.int(id), .int(messageID), .text(p.partID), .text(name), .text(p.mimeType), .int(Int64(p.size)),
                      .text(p.encoding), .optional(p.contentID), .int(p.isInline ? 1 : 0)])
        }
    }

    /// Rewrites both index rows for a message from what is stored (subject, people, attachment names) plus `body`.
    func writeIndex(messageID: Int64, body: String) throws {
        var subject = "", people = ""
        try db.query("SELECT subject, from_name || ' ' || from_addr || ' ' || to_list || ' ' || cc_list FROM message WHERE id = ?",
                     [.int(messageID)]) { r in
            subject = r.text(0)
            people = r.text(1)
        }
        var names: [String] = []
        try db.query("SELECT filename FROM attachment WHERE message_id = ? AND is_inline = 0", [.int(messageID)]) {
            names.append($0.text(0))
        }
        let attachments = names.joined(separator: " ")
        let indexedBody = body.count > 100_000 ? String(body.prefix(100_000)) : body
        try db.run("DELETE FROM fts_tri WHERE rowid = ?", [.int(messageID)])
        try db.run("DELETE FROM fts_bi WHERE rowid = ?", [.int(messageID)])
        try db.run("INSERT INTO fts_tri(rowid, subject, people, body, attachments) VALUES(?,?,?,?,?)",
                   [.int(messageID), .text(subject), .text(people), .text(indexedBody), .text(attachments)])
        let bigrams = CJKBigrams.tokens(subject + " " + people + " " + indexedBody + " " + attachments)
        if !bigrams.isEmpty {
            try db.run("INSERT INTO fts_bi(rowid, tokens) VALUES(?,?)", [.int(messageID), .text(bigrams)])
        }
    }

    /// Messages whose text has not been downloaded yet, newest first (data-model.md Message.body_state = 0).
    public func messagesNeedingText(folderID: Int64, limit: Int) throws -> [PendingText] {
        var out: [PendingText] = []
        let decoder = JSONDecoder()
        try db.query("SELECT id, uid, size, text_parts FROM message WHERE folder_id = ? AND body_state = 0 ORDER BY uid DESC LIMIT ?",
                     [.int(folderID), .int(Int64(limit))]) { r in
            let parts = r.optionalText(3).flatMap { try? decoder.decode([BodyPartInfo].self, from: Data($0.utf8)) }
            out.append(PendingText(messageID: r.int(0), uid: UInt32(truncatingIfNeeded: r.int(1)), size: Int(r.int(2)), textParts: parts))
        }
        return out
    }

    public typealias TextUpdate = (messageID: Int64, text: String?, html: String?, state: BodyState)

    /// Stores the decoded text (LZFSE-compressed), updates snippet, state and index. When the message was
    /// downloaded whole (fallback), `attachments` replaces the attachment list.
    public func saveText(messageID: Int64, text: String?, html: String?, state: BodyState,
                         attachments: [BodyPartInfo]? = nil) throws {
        try db.transaction {
            try writeText((messageID, text, html, state), attachments: attachments)
        }
    }

    func saveText(for original: StoredMessage, text: String?, html: String?, state: BodyState,
                  attachments: [BodyPartInfo]? = nil) throws {
        try withOriginalMessage(original) { id in
            try writeText((id, text, html, state), attachments: attachments)
        }
    }

    /// Same as `saveText` for many messages in one transaction (used by sync batches).
    public func saveTexts(_ updates: [TextUpdate]) throws {
        guard !updates.isEmpty else { return }
        try db.transaction {
            for u in updates { try writeText(u) }
        }
    }

    func writeText(_ u: TextUpdate, attachments: [BodyPartInfo]? = nil) throws {
        if let attachments {
            try db.run("DELETE FROM attachment WHERE message_id = ?", [.int(u.messageID)])
            try insertAttachments(messageID: u.messageID, attachments)
            try db.run("UPDATE message SET has_attachments = ? WHERE id = ?",
                       [.int(attachments.contains { !$0.isInline } ? 1 : 0), .int(u.messageID)])
        }
        let plain: String = {
            if let t = u.text, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return t }
            return u.html.map(HTMLText.toPlainText) ?? ""
        }()
        try db.run("INSERT OR REPLACE INTO message_body(message_id, text_z, html_z) VALUES(?,?,?)",
                   [.int(u.messageID), .optional(try Self.compress(u.text)), .optional(try Self.compress(u.html))])
        try db.run("UPDATE message SET snippet = ?, body_state = ? WHERE id = ?",
                   [.text(HTMLText.snippet(from: plain)), .int(Int64(u.state.rawValue)), .int(u.messageID)])
        try writeIndex(messageID: u.messageID, body: plain)
    }

    public func markBodyState(messageID: Int64, _ state: BodyState) throws {
        try db.run("UPDATE message SET body_state = ? WHERE id = ?", [.int(Int64(state.rawValue)), .int(messageID)])
    }

    static func compress(_ s: String?) throws -> [UInt8]? {
        guard let s, !s.isEmpty else { return nil }
        return [UInt8](try (Data(s.utf8) as NSData).compressed(using: .lzfse) as Data)
    }

    static func decompress(_ b: [UInt8]?) -> String? {
        guard let b, !b.isEmpty, let d = try? (Data(b) as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    public func applyFlags(folderID: Int64, seen: [UInt32: Bool]) throws {
        guard !seen.isEmpty else { return }
        try db.transaction {
            for (uid, s) in seen {
                try db.run("UPDATE message SET seen = ? WHERE folder_id = ? AND uid = ? AND seen <> ? AND id NOT IN (SELECT message_id FROM pending_seen)",
                           [.int(s ? 1 : 0), .int(folderID), .int(Int64(uid)), .int(s ? 1 : 0)])
            }
        }
    }

    public func deleteMessages(folderID: Int64, uids: [UInt32]) throws {
        guard !uids.isEmpty else { return }
        try db.transaction {
            for uid in uids {
                try db.run("DELETE FROM message WHERE folder_id = ? AND uid = ?", [.int(folderID), .int(Int64(uid))])
            }
        }
    }

    /// All local UIDs of a folder, ascending.
    public func localUIDs(folderID: Int64) throws -> [UInt32] {
        var out: [UInt32] = []
        try db.query("SELECT uid FROM message WHERE folder_id = ? ORDER BY uid", [.int(folderID)]) {
            out.append(UInt32(truncatingIfNeeded: $0.int(0)))
        }
        return out
    }

    public func newestUIDs(folderID: Int64, limit: Int) throws -> [UInt32] {
        var out: [UInt32] = []
        try db.query("SELECT uid FROM message WHERE folder_id = ? ORDER BY uid DESC LIMIT ?", [.int(folderID), .int(Int64(limit))]) {
            out.append(UInt32(truncatingIfNeeded: $0.int(0)))
        }
        return out
    }

    public func rawID(folderID: Int64, uid: UInt32) throws -> Int64? {
        var out: Int64?
        try db.query("SELECT id FROM message WHERE folder_id = ? AND uid = ?", [.int(folderID), .int(Int64(uid))]) { out = $0.int(0) }
        return out
    }

    public func idsForUIDs(folderID: Int64, _ uids: [UInt32]) throws -> [UInt32: Int64] {
        var out: [UInt32: Int64] = [:]
        for uid in uids { if let id = try rawID(folderID: folderID, uid: uid) { out[uid] = id } }
        return out
    }

    func pendingBodyCount(folderID: Int64) throws -> Int {
        Int(try db.scalar("SELECT COUNT(*) FROM message WHERE folder_id = ? AND body_state = 0", [.int(folderID)]))
    }

    public func messageCount(folderID: Int64) throws -> Int {
        Int(try db.scalar("SELECT COUNT(*) FROM message WHERE folder_id = ?", [.int(folderID)]))
    }

    public func setSeen(messageID: Int64, _ seen: Bool) throws {
        try db.run("UPDATE message SET seen = ? WHERE id = ?", [.int(seen ? 1 : 0), .int(messageID)])
    }

    func queueSeen(messageID: Int64, seen: Bool) throws {
        try db.transaction {
            try setSeen(messageID: messageID, seen)
            // Archive mail is read or unread on this Mac only; there is no server to tell (spec 009 FR-911).
            try db.run("INSERT OR REPLACE INTO pending_seen(message_id, seen) SELECT ?, ? WHERE NOT EXISTS (SELECT 1 FROM archive_message WHERE message_id = ?)",
                       [.int(messageID), .int(seen ? 1 : 0), .int(messageID)])
        }
    }

    func pendingSeen(folderID: Int64) throws -> [Int64] {
        var ids: [Int64] = []
        try db.query("""
            SELECT p.message_id FROM pending_seen p JOIN message m ON m.id = p.message_id
            WHERE m.folder_id = ?
            """, [.int(folderID)]) { ids.append($0.int(0)) }
        return ids
    }

    func desiredSeen(_ id: Int64) throws -> Bool? {
        var seen: Bool?
        try db.query("SELECT seen FROM pending_seen WHERE message_id = ?", [.int(id)]) { seen = $0.int(0) != 0 }
        return seen
    }

    func acknowledgeSeen(_ id: Int64, _ seen: Bool) throws {
        // A later toggle may have arrived during the network request.
        try db.run("DELETE FROM pending_seen WHERE message_id = ? AND seen = ?", [.int(id), .int(seen ? 1 : 0)])
    }

    // MARK: Reading

    static let summaryColumns = """
        m.id, f.account_id, f.role, m.date, m.from_name, m.from_addr, m.to_list, m.subject, m.snippet, m.seen, m.has_attachments
        """

    func summaryRow(_ r: SQLRow) -> MessageSummary {
        MessageSummary(id: r.int(0), accountID: r.text(1), folderRole: FolderRole(rawValue: r.text(2)) ?? .inbox,
                       date: Date(timeIntervalSince1970: r.double(3)), fromName: r.text(4), fromAddress: r.text(5),
                       toDisplay: r.text(6), subject: r.text(7), snippet: r.text(8),
                       seen: r.int(9) != 0, hasAttachments: r.int(10) != 0)
    }

    public func message(id: Int64) throws -> StoredMessage? {
        var out: StoredMessage?
        try db.query("""
            SELECT \(Self.summaryColumns), m.folder_id, f.path, m.uid, m.cc_list, m.body_state, m.text_parts, f.uid_validity,
                   m.message_id, m.reply_context
            FROM message m JOIN folder f ON f.id = m.folder_id WHERE m.id = ?
            """, [.int(id)]) { r in
            let parts = r.optionalText(16).flatMap { try? JSONDecoder().decode([BodyPartInfo].self, from: Data($0.utf8)) }
            out = StoredMessage(summary: summaryRow(r), folderID: r.int(11), folderPath: r.text(12), uidValidity: UInt32(truncatingIfNeeded: r.int(17)),
                                uid: UInt32(truncatingIfNeeded: r.int(13)), to: r.text(6), cc: r.text(14),
                                bodyState: BodyState(rawValue: Int(r.int(15))) ?? .none, textParts: parts,
                                messageID: r.optionalText(18),
                                replyContext: r.optionalText(19).flatMap { try? VersionedJSON<ReplyContext>.decode($0) })
        }
        if out != nil {
            try db.query("SELECT created_at FROM mail_pin WHERE message_id=?", [.int(id)]) { out?.summary.pinnedAt = Date(timeIntervalSince1970: $0.double(0)) }
        }
        return out
    }

    /// A mailbox reset can reuse the local row ID while a header or body fetch is in flight.
    private func withOriginalMessage(_ message: StoredMessage, write: (Int64) throws -> Void) throws {
        try db.transaction {
            let matches = try db.scalar("""
                SELECT 1 FROM message m JOIN folder f ON f.id = m.folder_id
                WHERE m.id = ? AND m.uid = ? AND f.id = ? AND f.account_id = ? AND f.path = ? AND f.uid_validity = ?
                """, [.int(message.summary.id), .int(Int64(message.uid)), .int(message.folderID),
                      .text(message.summary.accountID), .text(message.folderPath), .int(Int64(message.uidValidity))])
            guard matches == 1 else { throw MailError.messageNotFound }
            try write(message.summary.id)
        }
    }

    func saveReplyContext(_ context: ReplyContext, for message: StoredMessage) throws {
        try withOriginalMessage(message) { id in
            try db.run("UPDATE message SET reply_context = ? WHERE id = ?",
                       [.text(try VersionedJSON.encode(context)), .int(id)])
        }
    }

    public func body(messageID: Int64) throws -> (text: String?, html: String?) {
        var out: (String?, String?) = (nil, nil)
        try db.query("SELECT text_z, html_z FROM message_body WHERE message_id = ?", [.int(messageID)]) { r in
            out = (Self.decompress(r.blob(0)), Self.decompress(r.blob(1)))
        }
        return out
    }

    private func attachmentRow(_ r: SQLRow) -> AttachmentRecord {
        AttachmentRecord(id: r.int(0), messageID: r.int(1), partID: r.text(2), filename: r.text(3), mimeType: r.text(4),
                         size: Int(r.int(5)), encoding: r.text(6), contentID: r.optionalText(7), isInline: r.int(8) != 0)
    }

    public func attachments(messageID: Int64) throws -> [AttachmentRecord] {
        var out: [AttachmentRecord] = []
        try db.query("""
            SELECT id, message_id, part_id, filename, mime_type, size, encoding, content_id, is_inline
            FROM attachment WHERE message_id = ? ORDER BY id
            """, [.int(messageID)]) { out.append(attachmentRow($0)) }
        return out
    }

    public func attachment(id: Int64) throws -> AttachmentRecord? {
        var out: AttachmentRecord?
        try db.query("""
            SELECT id, message_id, part_id, filename, mime_type, size, encoding, content_id, is_inline
            FROM attachment WHERE id = ?
            """, [.int(id)]) { out = attachmentRow($0) }
        return out
    }

    /// Inbox mail whose sender is on the spam list (data-model.md 视图分类).
    static let fromSpamSender = "lower(trim(m.from_addr)) IN (SELECT address FROM spam_sender)"

    /// SQL condition (over `m`, `f`) selecting a scope: 主要 excludes spam senders; 其它 is junk ∪ spam senders.
    static func scopeCondition(_ scope: Scope) -> (sql: String, args: [SQLValue]) {
        switch scope {
        case .allInboxes:
            return ("f.role = 'inbox' AND NOT \(fromSpamSender)", [])
        case .folder(let accountID, .inbox):
            return ("f.account_id = ? AND f.role = 'inbox' AND NOT \(fromSpamSender)", [.text(accountID)])
        case .folder(let accountID, let role):
            return ("f.account_id = ? AND f.role = ?", [.text(accountID), .text(role.rawValue)])
        case .other(let accountID):
            let base = "(f.role = 'junk' OR (f.role = 'inbox' AND \(fromSpamSender)))"
            if let accountID { return ("f.account_id = ? AND \(base)", [.text(accountID)]) }
            return (base, [])
        case .archive(let accountID):
            return ("f.account_id = ? AND f.role = 'archive'", [.text(accountID)])
        case .archiveFolder(let accountID, let folderID):
            return ("f.account_id = ? AND f.role = 'archive' AND f.id = ?", [.text(accountID), .int(folderID)])
        }
    }

    /// Searching 全部收件箱 also searches every archive (spec 009 research R909); browsing it does not.
    /// Choosing an account in the filter widens it too, so an archive can be picked there (spec 010 FR-1013).
    static func scopeCondition(_ scope: Scope, query: String, filter: MailFilter = MailFilter(),
                               keeping: Int64? = nil) -> (sql: String, args: [SQLValue]) {
        var c = scopeCondition(scope)
        if case .allInboxes = scope, !SearchIndex.terms(query).isEmpty || filter.accountID != nil {
            c.sql = "((\(c.sql)) OR f.role = 'archive')"
        }
        let extra = filter.condition(keeping: keeping)
        return (c.sql + extra.sql, c.args + extra.args)
    }

    /// One page of messages in a scope, newest first, filtered by the search query (FR-026～FR-030, FR-105).
    public func page(scope: Scope, query: String, offset: Int, limit: Int, excludingPinned: Bool = false,
                     filter: MailFilter = MailFilter(), keeping: Int64? = nil) throws -> MessagePage {
        let c = Self.scopeCondition(scope, query: query, filter: filter, keeping: keeping)
        let pinnedQuery = SearchIndex.pageQuery(columns: Self.summaryColumns + ", (SELECT created_at FROM mail_pin WHERE message_id=m.id)",
            scope: c.sql + " AND m.id IN (SELECT message_id FROM mail_pin)", scopeArgs: c.args,
            query: query, offset: 0, limit: Int(Int32.max))
        var pins: [MessageSummary] = []
        try db.query(pinnedQuery.sql, pinnedQuery.args) { row in
            var summary = summaryRow(row)
            summary.pinnedAt = Date(timeIntervalSince1970: row.double(11))
            pins.append(summary)
        }
        pins.sort { $0.pinnedAt == $1.pinnedAt ? $0.id > $1.id : $0.pinnedAt! > $1.pinnedAt! }
        let count = pins.count
        var items = excludingPinned ? [] : Array(pins.dropFirst(max(0, offset)).prefix(max(0, limit)))
        let ordinaryOffset = excludingPinned ? offset : max(0, offset - count)
        let q = SearchIndex.pageQuery(columns: Self.summaryColumns, scope: c.sql + " AND m.id NOT IN (SELECT message_id FROM mail_pin)", scopeArgs: c.args,
                                      query: query, offset: ordinaryOffset, limit: max(1, limit - items.count + 1))
        var ordinary: [MessageSummary] = []
        try db.query(q.sql, q.args) { ordinary.append(summaryRow($0)) }
        let morePins = !excludingPinned && offset + items.count < count
        items += ordinary
        let hasMore = morePins || items.count > limit
        items = Array(items.prefix(max(0, limit)))
        return MessagePage(items: items, hasMore: hasMore, searchNote: q.note, pinnedCount: count)
    }

    /// Ids of every unread message in the scope and search (FR-101), for “全部标为已读”.
    public func unreadIDs(scope: Scope, query: String, filter: MailFilter = MailFilter()) throws -> [Int64] {
        let c = Self.scopeCondition(scope, query: query, filter: filter)
        let q = SearchIndex.pageQuery(columns: "m.id", scope: c.sql + " AND m.seen = 0", scopeArgs: c.args,
                                      query: query, offset: 0, limit: Int(Int32.max))
        var ids: [Int64] = []
        try db.query(q.sql, q.args) { ids.append($0.int(0)) }
        return ids
    }

    /// Unread counts for 主要 and 其它, per account and in total (FR-110).
    public func unreadCounts() throws -> UnreadCounts {
        var primary: [String: Int] = [:]
        var other: [String: Int] = [:]
        try db.query("""
            SELECT f.account_id,
                   SUM(CASE WHEN f.role = 'inbox' AND NOT \(Self.fromSpamSender) THEN 1 ELSE 0 END),
                   SUM(CASE WHEN f.role = 'junk' OR (f.role = 'inbox' AND \(Self.fromSpamSender)) THEN 1 ELSE 0 END)
            FROM message m JOIN folder f ON f.id = m.folder_id
            WHERE m.seen = 0 AND f.role IN ('inbox', 'junk') GROUP BY f.account_id
            """) { r in
            if r.int(1) > 0 { primary[r.text(0)] = Int(r.int(1)) }
            if r.int(2) > 0 { other[r.text(0)] = Int(r.int(2)) }
        }
        return UnreadCounts(total: primary.values.reduce(0, +), byAccount: primary,
                            other: other.values.reduce(0, +), otherByAccount: other)
    }

    /// Marks many messages read locally and queues the server write-back in one transaction (FR-103).
    public func queueSeen(messageIDs ids: [Int64], seen: Bool) throws {
        guard !ids.isEmpty else { return }
        try db.transaction {
            for id in ids {
                try db.run("UPDATE message SET seen = ? WHERE id = ?", [.int(seen ? 1 : 0), .int(id)])
                try db.run("INSERT OR REPLACE INTO pending_seen(message_id, seen) SELECT ?, ? WHERE NOT EXISTS (SELECT 1 FROM archive_message WHERE message_id = ?)",
                           [.int(id), .int(seen ? 1 : 0), .int(id)])
            }
        }
    }

    /// Pending read-flag writes of a folder: uid and desired value (data-model.md PendingSeen).
    func pendingSeenUIDs(folderID: Int64) throws -> [(id: Int64, uid: UInt32, seen: Bool)] {
        var out: [(Int64, UInt32, Bool)] = []
        try db.query("""
            SELECT p.message_id, m.uid, p.seen FROM pending_seen p JOIN message m ON m.id = p.message_id
            WHERE m.folder_id = ?
            """, [.int(folderID)]) { out.append(($0.int(0), UInt32(truncatingIfNeeded: $0.int(1)), $0.int(2) != 0)) }
        return out
    }

    // MARK: Spam senders (data-model.md SpamSender)

    static func normalized(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public func addSpamSender(_ address: String, at date: Date) throws {
        let a = Self.normalized(address)
        guard !a.isEmpty else { return }
        try db.run("INSERT OR IGNORE INTO spam_sender(address, added_at) VALUES(?,?)", [.text(a), .double(date.timeIntervalSince1970)])
    }

    public func removeSpamSender(_ address: String) throws {
        try db.run("DELETE FROM spam_sender WHERE address = ?", [.text(Self.normalized(address))])
    }

    public func spamSenders() throws -> [SpamSender] {
        var out: [SpamSender] = []
        try db.query("SELECT address, added_at FROM spam_sender ORDER BY added_at DESC") {
            out.append(SpamSender(address: $0.text(0), addedAt: Date(timeIntervalSince1970: $0.double(1))))
        }
        return out
    }

    public func isSpamSender(_ address: String) throws -> Bool {
        try db.scalar("SELECT COUNT(*) FROM spam_sender WHERE address = ?", [.text(Self.normalized(address))]) > 0
    }

    // MARK: Pending moves (data-model.md PendingMove)

    public func queueMove(messageID: Int64, to target: FolderRole) throws {
        try db.run("INSERT OR REPLACE INTO pending_move(message_id, target) VALUES(?,?)", [.int(messageID), .text(target.rawValue)])
    }

    public func clearMove(messageID: Int64) throws {
        try db.run("DELETE FROM pending_move WHERE message_id = ?", [.int(messageID)])
    }

    public func pendingMoves(accountID: String) throws -> [(messageID: Int64, target: FolderRole)] {
        var out: [(Int64, FolderRole)] = []
        try db.query("""
            SELECT p.message_id, p.target FROM pending_move p JOIN message m ON m.id = p.message_id
            JOIN folder f ON f.id = m.folder_id WHERE f.account_id = ?
            """, [.text(accountID)]) { out.append(($0.int(0), FolderRole(rawValue: $0.text(1)) ?? .junk)) }
        return out
    }

    public func deleteMessage(id: Int64) throws {
        try db.run("DELETE FROM message WHERE id = ?", [.int(id)])
    }

    public nonisolated func databaseBytes() -> Int64 {
        [path, path + "-wal", path + "-shm"].reduce(Int64(0)) { sum, p in
            sum + ((try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int64) ?? 0)
        }
    }

    // MARK: Test helpers

    func schemaVersion() throws -> Int { Int(try db.scalar("PRAGMA user_version")) }

    /// Caps the database file so the next large write fails with SQLITE_FULL.
    func limitDatabaseGrowth(extraPages: Int) throws {
        let pages = try db.scalar("PRAGMA page_count")
        try db.execute("PRAGMA max_page_count = \(pages + Int64(extraPages))")
    }

    func rowCount(_ table: String) throws -> Int {
        Int(try db.scalar("SELECT COUNT(*) FROM \(table)"))
    }

    func ftsRowIDs(matching term: String) throws -> [Int64] {
        var out: [Int64] = []
        try db.query("SELECT rowid FROM fts_tri WHERE fts_tri MATCH ? ORDER BY rowid",
                     [.text("\"" + term.replacingOccurrences(of: "\"", with: "\"\"") + "\"")]) { out.append($0.int(0)) }
        return out
    }

    func bigramRowIDs(matching term: String) throws -> [Int64] {
        var out: [Int64] = []
        try db.query("SELECT rowid FROM fts_bi WHERE fts_bi MATCH ? ORDER BY rowid",
                     [.text("\"" + term + "\"")]) { out.append($0.int(0)) }
        return out
    }

    func storedBodyBytes(messageID: Int64) throws -> Int {
        Int(try db.scalar("SELECT IFNULL(length(text_z), 0) + IFNULL(length(html_z), 0) FROM message_body WHERE message_id = ?",
                          [.int(messageID)]))
    }
}
