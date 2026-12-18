import Foundation

public struct MailNotificationTarget: Codable, Sendable, Equatable {
    public let accountID: String
    public let folderID: Int64
    public let validity: UInt32
    public let uid: UInt32
}
public struct MailNotificationBatch: Sendable, Equatable {
    public let accountID: String
    public let accountName: String
    public let count: Int
    public let message: MailNotificationTarget?
}

extension MailStore {
    public func setPinned(_ id: Int64, _ pinned: Bool, at date: Date = Date()) throws {
        guard try message(id: id) != nil else { throw MailError.messageNotFound }
        if pinned {
            try db.run("INSERT INTO mail_pin(message_id,created_at) VALUES(?,?) ON CONFLICT(message_id) DO NOTHING", [.int(id), .double(date.timeIntervalSince1970)])
        } else { try db.run("DELETE FROM mail_pin WHERE message_id=?", [.int(id)]) }
    }

    /// Only server-provided COPYUID proves the destination identity; never guess by subject or sender.
    func finishMove(_ source: StoredMessage, to folder: FolderState, mapping: UIDCopyMapping?) throws {
        try db.transaction {
            if let mapping, mapping.source == source.uid {
                var pin: Double?
                try db.query("SELECT created_at FROM mail_pin WHERE message_id=?", [.int(source.summary.id)]) { pin = $0.double(0) }
                try db.run("INSERT OR REPLACE INTO moved_attention(folder_id,validity,uid,pinned_at) VALUES(?,?,?,?)",
                    [.int(folder.id), .int(Int64(mapping.validity)), .int(Int64(mapping.destination)), pin.map(SQLValue.double) ?? .null])
                // A concurrent destination sync may already have inserted the known copy.
                if let current = try self.folder(id: folder.id), current.uidValidity == mapping.validity,
                   let id = try idsForUIDs(folderID: folder.id, [mapping.destination])[mapping.destination] {
                    if let pin { try db.run("INSERT OR REPLACE INTO mail_pin VALUES(?,?)", [.int(id), .double(pin)]) }
                    try db.run("DELETE FROM arrival_pending WHERE message_id=?", [.int(id)])
                }
            }
            // An AI junk move of this message is now done (spec 008 data-model.md 状态).
            try completeAIMove(source: source, mapping: mapping)
            try db.run("DELETE FROM message WHERE id=?", [.int(source.summary.id)])
        }
    }

    func setNotificationDelivery(_ enabled: Bool) throws {
        try db.transaction {
            let old = try db.scalar("SELECT enabled FROM attention_settings WHERE id=1") == 1
            if old != enabled { try db.run("DELETE FROM arrival_pending") }
            try db.run("UPDATE attention_settings SET enabled=? WHERE id=1", [.int(enabled ? 1 : 0)])
        }
    }

    /// Initial head/upgrade establishes the watermark once, never rewinds it during backfill.
    func establishArrivalBaseline(_ folder: FolderState) throws {
        guard folder.role == .inbox else { return }
        try db.run("""
            INSERT INTO arrival_baseline(folder_id,validity,max_uid) VALUES(?,?,?)
            ON CONFLICT(folder_id) DO UPDATE SET validity=excluded.validity,max_uid=excluded.max_uid
            WHERE arrival_baseline.validity != excluded.validity
            """, [.int(folder.id), .int(Int64(folder.uidValidity)), .int(Int64(folder.maxUID))])
    }

    func insertArrivals(folder: FolderState, messages: [NewMessage]) throws {
        try establishArrivalBaseline(folder)
        _ = try insertMessages(folderID: folder.id, messages, trackArrivals: folder.role == .inbox)
    }

    /// Consumed before handing to the OS: durable at-most-once even if the app exits during delivery.
    func takeNotifications(now: Date) throws -> [MailNotificationBatch] {
        guard try db.scalar("SELECT enabled FROM attention_settings WHERE id=1") == 1 else { return [] }
        return try db.transaction {
            try db.run("""
                DELETE FROM arrival_pending WHERE message_id IN (
                    SELECT m.id FROM message m JOIN folder f ON f.id=m.folder_id
                    WHERE m.seen=1 OR f.role!='inbox' OR \(Self.fromSpamSender))
                """)
            var accounts: [(String, String)] = []
            try db.query("""
                SELECT DISTINCT a.id,CASE WHEN a.display_name='' THEN a.email ELSE a.display_name END
                FROM arrival_pending p JOIN message m ON m.id=p.message_id JOIN folder f ON f.id=m.folder_id
                JOIN account a ON a.id=f.account_id LEFT JOIN arrival_delivery d ON d.account_id=a.id
                WHERE d.last_at IS NULL OR d.last_at<=?
                """, [.double(now.timeIntervalSince1970 - 30)]) { accounts.append(($0.text(0), $0.text(1))) }
            var result: [MailNotificationBatch] = []
            for (accountID, name) in accounts {
                var targets: [MailNotificationTarget] = []
                try db.query("""
                    SELECT f.id,f.uid_validity,m.uid FROM arrival_pending p JOIN message m ON m.id=p.message_id
                    JOIN folder f ON f.id=m.folder_id WHERE f.account_id=?
                    """, [.text(accountID)]) { targets.append(MailNotificationTarget(accountID: accountID, folderID: $0.int(0), validity: UInt32($0.int(1)), uid: UInt32($0.int(2)))) }
                guard !targets.isEmpty else { continue }
                result.append(MailNotificationBatch(accountID: accountID, accountName: name, count: targets.count, message: targets.count == 1 ? targets[0] : nil))
                try db.run("DELETE FROM arrival_pending WHERE message_id IN (SELECT m.id FROM message m JOIN folder f ON f.id=m.folder_id WHERE f.account_id=?)", [.text(accountID)])
                try db.run("INSERT INTO arrival_delivery(account_id,last_at) VALUES(?,?) ON CONFLICT(account_id) DO UPDATE SET last_at=excluded.last_at", [.text(accountID), .double(now.timeIntervalSince1970)])
            }
            return result
        }
    }

    func notificationMessage(_ target: MailNotificationTarget) throws -> MessageSummary? {
        guard let f = try folder(id: target.folderID), f.accountID == target.accountID, f.uidValidity == target.validity,
              let id = try idsForUIDs(folderID: f.id, [target.uid])[target.uid] else { return nil }
        return try message(id: id)?.summary
    }
}
