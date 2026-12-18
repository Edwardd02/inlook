import Foundation

/// Turns what the user typed into one SQL query over the two indexes (research.md R10–R11):
/// - 3+ characters → `fts_tri` (trigram: substring match in any language, case-insensitive);
/// - exactly two Chinese characters → `fts_bi` (adjacent-pair index);
/// - anything shorter → a scan of the short fields only (sender, recipients, subject).
/// Several space-separated terms must all match.
///
/// Message ids are date-ordered (`MailStore.sortKey`) and equal the index rowids, so the query is driven by
/// one index read newest-first (`ORDER BY rowid DESC`) and stops as soon as a page is full; the other terms
/// are checked per candidate with a rowid seek. Common words therefore cost no more than rare ones.
enum SearchIndex {
    static let shortTermNote = L10n.tr("关键词较短（少于 3 个字），只搜索发件人、收件人和主题")
    static let incompleteNote = L10n.tr("历史邮件仍在同步，结果可能不完整")

    enum Kind { case trigram, bigram, short }

    static func terms(_ query: String) -> [String] {
        Array(query.split(whereSeparator: { $0.isWhitespace }).map(String.init).prefix(8))
    }

    static func kind(of term: String) -> Kind {
        let scalars = term.unicodeScalars
        if scalars.count >= 3 { return .trigram }
        if scalars.count == 2 && scalars.allSatisfy(CJKBigrams.isCJK) { return .bigram }
        return .short
    }

    static func pageQuery(columns: String, scope: String, scopeArgs: [SQLValue], query: String,
                          offset: Int, limit: Int) -> (sql: String, args: [SQLValue], note: String?) {
        let all = terms(query)
        let tri = all.filter { kind(of: $0) == .trigram }
        let bi = all.filter { kind(of: $0) == .bigram }
        let short = all.filter { kind(of: $0) == .short }

        var from = "message m JOIN folder f ON f.id = m.folder_id"
        var conditions = [scope]
        var args: [SQLValue] = []
        var order = "m.id DESC"
        var driverArgs: [SQLValue] = []

        if !tri.isEmpty {
            from = "fts_tri JOIN message m ON m.id = fts_tri.rowid JOIN folder f ON f.id = m.folder_id"
            conditions.insert("fts_tri MATCH ?", at: 0)
            driverArgs = [.text(tri.map(phrase).joined(separator: " AND "))]
            order = "fts_tri.rowid DESC"
            for b in bi {
                conditions.append("EXISTS (SELECT 1 FROM fts_bi WHERE fts_bi MATCH ? AND fts_bi.rowid = m.id)")
                args.append(.text(phrase(b)))
            }
        } else if !bi.isEmpty {
            from = "fts_bi JOIN message m ON m.id = fts_bi.rowid JOIN folder f ON f.id = m.folder_id"
            conditions.insert("fts_bi MATCH ?", at: 0)
            driverArgs = [.text(bi.map(phrase).joined(separator: " AND "))]
            order = "fts_bi.rowid DESC"
        }
        let fields = ["m.subject", "m.from_name", "m.from_addr", "m.to_list", "m.cc_list"]
        for s in short {
            conditions.append("(" + fields.map { "\($0) LIKE ? ESCAPE '\\'" }.joined(separator: " OR ") + ")")
            args += Array(repeating: .text("%" + escapeLike(s) + "%"), count: fields.count)
        }
        let sql = "SELECT \(columns) FROM \(from) WHERE \(conditions.joined(separator: " AND ")) ORDER BY \(order) LIMIT ? OFFSET ?"
        return (sql, driverArgs + scopeArgs + args + [.int(Int64(limit)), .int(Int64(offset))],
                short.isEmpty ? nil : shortTermNote)
    }

    /// FTS5 phrase: the whole term in double quotes, inner quotes doubled, so operators are taken literally.
    static func phrase(_ term: String) -> String {
        "\"" + term.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
