import Foundation

/// What the AI may filter by (contracts/mcp-server.md §3.2).
struct AISearchQuery: Sendable {
    var accounts: [String]
    var query = ""
    var account: String?
    var folder: FolderRole?
    /// One archive folder (spec 009 contracts/ai-access.md).
    var folderID: Int64?
    var triage: MailCategory?
    var from: String?
    var to: String?
    var since: Date?
    var until: Date?
    var unread: Bool?
    var pinned: Bool?
    var limit = 20
    var cursor: Int64?

    enum MailCategory: String, Sendable { case primary, other }
}

struct AIMessageRow: Sendable {
    var id: Int64
    var accountID: String
    var folder: FolderRole
    var fromSpamSender: Bool
    var date: Date
    var fromName: String
    var fromAddress: String
    var to: String
    var subject: String
    var snippet: String
    var seen: Bool
    var hasAttachments: Bool
    var pinned: Bool
    var folderPath: [String] = []
    var dateUncertain = false

    /// “主要/其它” for inbox mail; nil elsewhere.
    var triage: String? {
        switch folder {
        case .inbox: return fromSpamSender ? "other" : "primary"
        case .junk: return "other"
        case .sent, .archive: return nil
        }
    }
}

struct AISearchResult: Sendable {
    var rows: [AIMessageRow]
    var total: Int
    var totalCapped: Bool
    var nextCursor: Int64?
}

struct AIFolderCount: Sendable {
    var folderID: Int64 = 0
    var path: [String] = []
    var accountID: String
    var role: FolderRole
    var total: Int
    var unread: Int
    var complete: Bool
}

/// AI queries on their own read-only connection, so they never wait behind the interface's queries on `MailStore`
/// (spec 008 research R806). Reuses the search index and its query semantics (`SearchIndex.pageQuery`).
actor AIMailReader {
    private let db: SQLiteDatabase
    static let totalCap = 10_000

    init(path: String) throws {
        db = try SQLiteDatabase(path: path, readOnly: true)
    }

    private static let columns = """
        m.id, f.account_id, f.role, \(MailStore.fromSpamSender), m.date, m.from_name, m.from_addr, m.to_list, m.subject,
        m.snippet, m.seen, m.has_attachments, EXISTS(SELECT 1 FROM mail_pin p WHERE p.message_id = m.id), f.path,
        COALESCE((SELECT a.date_uncertain FROM archive_message a WHERE a.message_id = m.id), 0)
        """

    func search(_ q: AISearchQuery) throws -> AISearchResult {
        guard !q.accounts.isEmpty else { return AISearchResult(rows: [], total: 0, totalCapped: false, nextCursor: nil) }
        var conditions = ["f.account_id IN (" + Array(repeating: "?", count: q.accounts.count).joined(separator: ",") + ")"]
        var args: [SQLValue] = q.accounts.map { .text($0) }
        if let account = q.account { conditions.append("f.account_id = ?"); args.append(.text(account)) }
        if let folder = q.folder { conditions.append("f.role = ?"); args.append(.text(folder.rawValue)) }
        if let folderID = q.folderID { conditions.append("f.id = ?"); args.append(.int(folderID)) }
        switch q.triage {
        case .primary?: conditions.append("f.role = 'inbox' AND NOT \(MailStore.fromSpamSender)")
        case .other?: conditions.append("(f.role = 'junk' OR (f.role = 'inbox' AND \(MailStore.fromSpamSender)))")
        case nil: break
        }
        if let from = q.from, !from.isEmpty {
            conditions.append("(m.from_addr LIKE ? ESCAPE '\\' OR m.from_name LIKE ? ESCAPE '\\')")
            let p = SQLValue.text("%" + SearchIndex.escapeLike(from) + "%")
            args += [p, p]
        }
        if let to = q.to, !to.isEmpty {
            conditions.append("(m.to_list LIKE ? ESCAPE '\\' OR m.cc_list LIKE ? ESCAPE '\\')")
            let p = SQLValue.text("%" + SearchIndex.escapeLike(to) + "%")
            args += [p, p]
        }
        // Ids are date-ordered (MailStore.sortKey), so date bounds become an id range the index can drive.
        if let since = q.since { conditions.append("m.id >= ?"); args.append(.int(MailStore.sortKey(date: since, uid: 0))) }
        if let until = q.until { conditions.append("m.id <= ?"); args.append(.int(MailStore.sortKey(date: until, uid: 1023))) }
        if let unread = q.unread { conditions.append("m.seen = ?"); args.append(.int(unread ? 0 : 1)) }
        if let pinned = q.pinned {
            conditions.append("m.id \(pinned ? "IN" : "NOT IN") (SELECT message_id FROM mail_pin)")
        }
        let scope = conditions.joined(separator: " AND ")
        var pageScope = scope
        var pageArgs = args
        if let cursor = q.cursor { pageScope += " AND m.id < ?"; pageArgs.append(.int(cursor)) }

        let page = SearchIndex.pageQuery(columns: Self.columns, scope: pageScope, scopeArgs: pageArgs,
                                         query: q.query, offset: 0, limit: q.limit + 1)
        var rows: [AIMessageRow] = []
        try db.query(page.sql, page.args) { r in
            let role = FolderRole(rawValue: r.text(2)) ?? .inbox
            rows.append(AIMessageRow(id: r.int(0), accountID: r.text(1), folder: role,
                                     fromSpamSender: r.int(3) != 0, date: Date(timeIntervalSince1970: r.double(4)),
                                     fromName: r.text(5), fromAddress: r.text(6), to: r.text(7), subject: r.text(8),
                                     snippet: r.text(9), seen: r.int(10) != 0, hasAttachments: r.int(11) != 0, pinned: r.int(12) != 0,
                                     folderPath: role == .archive ? r.text(13).components(separatedBy: archivePathSeparator) : [],
                                     dateUncertain: r.int(14) != 0))
        }
        let more = rows.count > q.limit
        rows = Array(rows.prefix(q.limit))

        let counting = SearchIndex.pageQuery(columns: "1", scope: scope, scopeArgs: args, query: q.query,
                                             offset: 0, limit: Self.totalCap + 1)
        let total = Int(try db.scalar("SELECT COUNT(*) FROM (\(counting.sql))", counting.args))
        return AISearchResult(rows: rows, total: min(total, Self.totalCap), totalCapped: total > Self.totalCap,
                              nextCursor: more ? rows.last?.id : nil)
    }

    /// Message and unread counts per folder, with whether history is complete (data-model.md Folder.phase).
    func folderCounts(accounts: [String]) throws -> [AIFolderCount] {
        guard !accounts.isEmpty else { return [] }
        var out: [AIFolderCount] = []
        let marks = Array(repeating: "?", count: accounts.count).joined(separator: ",")
        try db.query("""
            SELECT f.account_id, f.role, f.phase,
                   (SELECT COUNT(*) FROM message m WHERE m.folder_id = f.id),
                   (SELECT COUNT(*) FROM message m WHERE m.folder_id = f.id AND m.seen = 0), f.id, f.path
            FROM folder f WHERE f.account_id IN (\(marks)) ORDER BY f.account_id, f.role, f.path
            """, accounts.map { .text($0) }) { r in
            let role = FolderRole(rawValue: r.text(1)) ?? .inbox
            out.append(AIFolderCount(folderID: r.int(5), path: role == .archive ? r.text(6).components(separatedBy: archivePathSeparator) : [],
                                     accountID: r.text(0), role: role,
                                     total: Int(r.int(3)), unread: Int(r.int(4)), complete: r.text(2) == "complete"))
        }
        return out
    }

    func pinnedCounts(accounts: [String]) throws -> [String: Int] {
        guard !accounts.isEmpty else { return [:] }
        var out: [String: Int] = [:]
        let marks = Array(repeating: "?", count: accounts.count).joined(separator: ",")
        try db.query("""
            SELECT f.account_id, COUNT(*) FROM mail_pin p JOIN message m ON m.id = p.message_id JOIN folder f ON f.id = m.folder_id
            WHERE f.account_id IN (\(marks)) GROUP BY f.account_id
            """, accounts.map { .text($0) }) { out[$0.text(0)] = Int($0.int(1)) }
        return out
    }

    /// True while any folder the query could cover is still downloading older mail.
    func historyIncomplete(accounts: [String], folder: FolderRole?) throws -> Bool {
        guard !accounts.isEmpty else { return false }
        var sql = "SELECT COUNT(*) FROM folder WHERE phase != 'complete' AND account_id IN ("
            + Array(repeating: "?", count: accounts.count).joined(separator: ",") + ")"
        var args: [SQLValue] = accounts.map { .text($0) }
        if let folder { sql += " AND role = ?"; args.append(.text(folder.rawValue)) }
        return try db.scalar(sql, args) > 0
    }
}
