import Foundation

/// Conditions that narrow a list or a search (spec 010 data-model.md MailFilter). All of them must hold.
public struct MailFilter: Hashable, Sendable {
    public var accountID: String?
    /// Inclusive.
    public var since: Date?
    /// Exclusive.
    public var before: Date?
    public var unreadOnly = false
    public var attachmentsOnly = false

    public init(accountID: String? = nil, since: Date? = nil, before: Date? = nil,
                unreadOnly: Bool = false, attachmentsOnly: Bool = false) {
        self.accountID = accountID
        self.since = since
        self.before = before
        self.unreadOnly = unreadOnly
        self.attachmentsOnly = attachmentsOnly
    }

    public var isEmpty: Bool { self == MailFilter() }

    /// Whole local days, both included; swapped when given in the wrong order.
    public mutating func setDays(from: Date, through: Date, calendar: Calendar = .current) {
        let first = calendar.startOfDay(for: min(from, through))
        let last = calendar.startOfDay(for: max(from, through))
        since = first
        before = calendar.date(byAdding: .day, value: 1, to: last)
    }

    /// Conditions over `m` and `f`, each starting with “AND”. `keeping` stays listed although it was just read (FR-1016).
    func condition(keeping: Int64? = nil) -> (sql: String, args: [SQLValue]) {
        var sql = ""
        var args: [SQLValue] = []
        if let accountID {
            sql += " AND f.account_id = ?"
            args.append(.text(accountID))
        }
        // Message ids are ordered by date, so a date range is also a range of the primary key (research R1004).
        if let since {
            sql += " AND m.id >= ? AND m.date >= ?"
            args += [.int(MailStore.sortKey(date: since, uid: 0)), .double(since.timeIntervalSince1970)]
        }
        if let before {
            // Ids that collided were moved up by at most 1024; the exact date condition decides.
            sql += " AND m.id <= ? AND m.date < ?"
            args += [.int(MailStore.sortKey(date: before, uid: 0) + 2048), .double(before.timeIntervalSince1970)]
        }
        if unreadOnly {
            if let keeping {
                sql += " AND (m.seen = 0 OR m.id = ?)"
                args.append(.int(keeping))
            } else {
                sql += " AND m.seen = 0"
            }
        }
        if attachmentsOnly { sql += " AND m.has_attachments = 1" }
        return (sql, args)
    }
}
