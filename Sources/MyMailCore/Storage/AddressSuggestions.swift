import Foundation

public struct AddressSuggestion: Identifiable, Sendable, Equatable {
    public var address: String
    public var name: String
    public var id: String { address }
    public var formatted: String { Mailbox(name: name, email: address).editable }
}

extension MailStore {
    /// Build old metadata in bounded batches so startup and reads can interleave.
    func buildAddressIndex() async {
        do {
            while try indexAddressBatch() > 0 {
                if Task.isCancelled { return }
                await Task.yield()
            }
        } catch { /* No message data is changed; rebuilding resumes on the next launch. */ }
    }
    @discardableResult
    func indexAddressBatch() throws -> Int {
        var rows: [(Int64, String, String, String, String, String)] = []
        try db.query("""
            SELECT m.id,m.from_name,m.from_addr,m.to_list,m.cc_list,f.role FROM message m JOIN folder f ON f.id=m.folder_id
            WHERE NOT EXISTS(SELECT 1 FROM address_indexed i WHERE i.message_id=m.id) LIMIT 500
            """) { rows.append(($0.int(0), $0.text(1), $0.text(2), $0.text(3), $0.text(4), $0.text(5))) }
        try db.transaction {
            for r in rows {
                try indexAddresses(id: r.0, fromName: r.1, from: r.2, to: r.3, cc: r.4, sent: r.5 == "sent")
            }
        }
        return rows.count
    }
    func indexAddresses(id: Int64, fromName: String, from: String, to: String, cc: String, sent: Bool) throws {
        var people = Mailbox.list(to, incoming: true) ?? []
        people += Mailbox.list(cc, incoming: true) ?? []
        for p in people {
            try db.run("INSERT OR REPLACE INTO address_source(message_id,address,name,sent) VALUES(?,?,?,?)", [.int(id), .text(p.email.lowercased()), .text(p.name), .int(sent ? 1 : 0)])
        }
        if Mailbox.validEmail(from) {
            try db.run("INSERT OR IGNORE INTO address_source(message_id,address,name,sent) VALUES(?,?,?,0)", [.int(id), .text(from.lowercased()), .text(fromName)])
        }
        try db.run("INSERT OR IGNORE INTO address_indexed VALUES(?)", [.int(id)])
    }
    func recordSentAddresses(_ draft: ComposeDraft, messageID: String, at date: Date) throws {
        let recipients = try Recipients(draft)
        for p in recipients.to + recipients.cc {
            try db.run("INSERT OR IGNORE INTO address_sent(account_id,message_id,address,name,date) VALUES(?,?,?,?,?)", [.text(draft.accountID), .text(messageID), .text(p.email.lowercased()), .text(p.name), .double(date.timeIntervalSince1970)])
        }
    }
    public func addressSuggestions(_ query: String, accountID: String) throws -> [AddressSuggestion] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !term.isEmpty else { return [] }
        let pattern = "%" + SearchIndex.escapeLike(term) + "%"
        var result: [AddressSuggestion] = []
        try db.query("""
            WITH source AS (
                SELECT s.address,s.name,s.sent,m.date,f.account_id FROM address_source s
                JOIN message m ON m.id=s.message_id JOIN folder f ON f.id=m.folder_id
                WHERE f.role!='junk' AND NOT EXISTS(SELECT 1 FROM spam_sender WHERE address=lower(m.from_addr))
                UNION ALL
                SELECT s.address,s.name,1,s.date,s.account_id FROM address_sent s
                WHERE NOT EXISTS(SELECT 1 FROM message m JOIN folder f ON f.id=m.folder_id
                    WHERE f.account_id=s.account_id AND f.role='sent' AND m.message_id=s.message_id)
            )
            SELECT address,MAX(name) FROM source
            WHERE (lower(name) LIKE ? ESCAPE '\\' OR address LIKE ? ESCAPE '\\')
                AND NOT EXISTS(SELECT 1 FROM spam_sender b WHERE b.address=source.address)
                AND NOT EXISTS(SELECT 1 FROM account a WHERE lower(a.email)=source.address)
            GROUP BY address
            ORDER BY CASE WHEN SUM(CASE WHEN account_id=? THEN sent ELSE 0 END)>0 THEN 0
                          WHEN SUM(sent)>0 THEN 1 ELSE 2 END,
                     SUM(sent) DESC,MAX(date) DESC,address LIMIT 10
            """, [.text(pattern), .text(pattern), .text(accountID)]) {
                result.append(AddressSuggestion(address: $0.text(0), name: $0.text(1)))
            }
        return result
    }
}

extension MailService {
    public func addressSuggestions(_ query: String, accountID: String) async -> [AddressSuggestion] {
        do { return try await store.addressSuggestions(query, accountID: accountID) }
        catch { return [] }
    }
}
