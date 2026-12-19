import Foundation

/// data-model.md ArchiveImport.state
public enum ArchiveImportState: String, Codable, Sendable, Hashable {
    case running, completed, cancelled, interrupted
    case pausedDisk = "paused_disk"
    case failed

    /// The job stopped early and can be continued from where it was.
    public var canResume: Bool { self == .cancelled || self == .interrupted || self == .pausedDisk || self == .failed }
}

/// One import job as the interface shows it (data-model.md ArchiveImport).
public struct ArchiveImportStatus: Sendable, Equatable, Identifiable {
    public var id: Int64
    public var accountID: String
    public var format: ArchiveFormat
    public var sourceName: String
    public var state: ArchiveImportState
    public var total: Int
    public var processed: Int
    public var imported: Int
    public var duplicates: Int
    public var skippedNonMail: Int
    public var failed: Int
    /// Imported with a problem (an .olm attachment that was missing); listed in the failure list.
    public var partial: Int
    public var dateUncertain: Int
    public var startedAt: Date
    public var finishedAt: Date?
    public var error: String?
    /// The folder being read now (memory only, from progress events).
    public var currentFolder: String?
}

/// One entry of the failure list (data-model.md ArchiveImportFailure).
public struct ArchiveFailure: Sendable, Equatable, Identifiable {
    public var id: Int64
    public var importID: Int64
    public var location: String
    public var subject: String
    public var reason: ArchiveFailureReason
    public var rawSize: Int
}

/// A message ready to be written: parsed, deduplicated by key, its original already stored as `blob`.
struct ArchiveRecord: Sendable {
    var folderPath: [String]
    var dedupeKey: String
    var blob: String
    var messageID: String?
    var date: Date
    var dateUncertain: Bool
    var fromName: String
    var fromAddress: String
    var to: String
    var cc: String
    var subject: String
    var seen: Bool
    var flagged: Bool
    var size: Int
    var text: String?
    var html: String?
    var attachments: [BodyPartInfo]
    var replyContext: ReplyContext
    var source: String
}

struct ArchiveFailureEntry: Sendable {
    var location: String
    var subject: String
    var reason: ArchiveFailureReason
    var size: Int
}

/// What one transaction adds to a job.
struct ArchiveBatch: Sendable {
    var records: [ArchiveRecord] = []
    var failures: [ArchiveFailureEntry] = []
    var nonMail = 0
    var processed = 0
    var position: Int64 = 0
    var isEmpty: Bool { records.isEmpty && failures.isEmpty && nonMail == 0 && processed == 0 }
}

/// A job's stored definition, enough to reopen its source.
struct ArchiveJob: Sendable {
    var id: Int64
    var accountID: String
    var format: ArchiveFormat
    var urls: [URL]
    var options: ArchiveImportOptions
    var resumeAfter: Int64
    var state: ArchiveImportState
}

/// Separator of archive folder names in `folder.path` (data-model.md Folder.path).
let archivePathSeparator = "\u{1F}"

extension MailStore {
    // MARK: Archive accounts

    /// Creates an archive account and its archive row in one transaction.
    func createArchive(_ account: Account) throws {
        precondition(account.isArchive)
        try db.transaction {
            try insertAccount(account)
            try db.run("INSERT INTO archive(account_id, created_at) VALUES(?,?)",
                       [.text(account.id), .double(account.createdAt.timeIntervalSince1970)])
        }
    }

    /// data-model.md Account.display_name: trimmed, 1–100 characters.
    static func validArchiveName(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...100).contains(n.count) ? n : nil
    }

    func renameArchive(_ accountID: String, to name: String) throws {
        guard let n = Self.validArchiveName(name) else { throw MailError.invalidAccount(L10n.tr("名称需要 1 到 100 个字符")) }
        try db.run("UPDATE account SET display_name = ? WHERE id = ? AND kind = 'archive'", [.text(n), .text(accountID)])
    }

    /// Adds a line to data-model.md Archive.sources (the latest 50 are kept).
    func appendArchiveSource(_ accountID: String, format: ArchiveFormat, name: String, at date: Date) throws {
        var list: [[String: String]] = []
        try db.query("SELECT sources FROM archive WHERE account_id = ?", [.text(accountID)]) {
            list = (try? JSONDecoder().decode([[String: String]].self, from: Data($0.text(0).utf8))) ?? []
        }
        list.append(["format": format.rawValue, "name": name, "at": ISO8601DateFormatter().string(from: date)])
        let text = String(decoding: try JSONEncoder().encode(Array(list.suffix(50))), as: UTF8.self)
        try db.run("UPDATE archive SET sources = ? WHERE account_id = ?", [.text(text), .text(accountID)])
    }

    // MARK: Archive folders

    func archiveFolders(accountID: String) throws -> [FolderState] {
        var out: [FolderState] = []
        try db.query("SELECT \(Self.folderColumns) FROM folder WHERE account_id = ? AND role = 'archive' ORDER BY path",
                     [.text(accountID)]) { out.append(folderRow($0)) }
        return out
    }

    func archiveFolderCounts(accountID: String) throws -> [Int64: Int] {
        var out: [Int64: Int] = [:]
        try db.query("""
            SELECT f.id, COUNT(m.id) FROM folder f LEFT JOIN message m ON m.folder_id = f.id
            WHERE f.account_id = ? AND f.role = 'archive' GROUP BY f.id
            """, [.text(accountID)]) { out[$0.int(0)] = Int($0.int(1)) }
        return out
    }

    /// Finds or creates the folder at `path` and every folder above it. Call inside a transaction.
    func ensureArchiveFolder(accountID: String, path: [String]) throws -> FolderState {
        precondition(!path.isEmpty)
        var parent: Int64?
        var found: FolderState?
        for depth in 1...path.count {
            let key = path.prefix(depth).joined(separator: archivePathSeparator)
            var existing: FolderState?
            try db.query("SELECT \(Self.folderColumns) FROM folder WHERE account_id = ? AND role = 'archive' AND path = ?",
                         [.text(accountID), .text(key)]) { existing = folderRow($0) }
            if existing == nil {
                let name = path[depth - 1].isEmpty ? L10n.tr("（无名称）") : path[depth - 1]
                try db.run("""
                    INSERT INTO folder(account_id, role, path, display_name, uid_validity, uid_next, phase, parent_id)
                    VALUES(?, 'archive', ?, ?, 1, 1, 'complete', ?)
                    """, [.text(accountID), .text(key), .text(name), parent.map { .int($0) } ?? .null])
                try db.query("SELECT \(Self.folderColumns) FROM folder WHERE id = last_insert_rowid()") { existing = folderRow($0) }
            }
            parent = existing?.id
            found = existing
        }
        return found!
    }

    // MARK: Writing imported mail

    /// Writes one batch in a single transaction: new messages with their bodies, attachments, index rows and dedupe
    /// records, the failures, and the job's counters and resume position. Returns (imported, duplicates).
    func commitArchiveBatch(_ batch: ArchiveBatch, importID: Int64, accountID: String) throws -> (imported: Int, duplicates: Int) {
        try db.transaction {
            var folders: [String: FolderState] = [:]
            var nextUID: [Int64: Int64] = [:]
            var imported = 0, duplicates = 0, uncertain = 0
            let encoder = JSONEncoder()
            for r in batch.records {
                let key = r.folderPath.joined(separator: archivePathSeparator)
                let folder: FolderState
                if let f = folders[key] { folder = f } else {
                    folder = try ensureArchiveFolder(accountID: accountID, path: r.folderPath)
                    folders[key] = folder
                }
                if try db.scalar("SELECT COUNT(*) FROM archive_message WHERE folder_id = ? AND dedupe_key = ?",
                                 [.int(folder.id), .text(r.dedupeKey)]) > 0 {
                    duplicates += 1
                    continue
                }
                let uid: Int64
                if let next = nextUID[folder.id] { uid = next } else {
                    uid = max(1, try db.scalar("SELECT uid_next FROM folder WHERE id = ?", [.int(folder.id)]))
                }
                nextUID[folder.id] = uid + 1
                let context = try VersionedJSON.encode(r.replyContext, using: encoder)
                var id = Self.sortKey(date: r.date, uid: UInt32(truncatingIfNeeded: uid))
                var attempts = 0
                while true {
                    do {
                        try db.run("""
                            INSERT INTO message(id, folder_id, uid, message_id, date, from_name, from_addr, to_list, cc_list,
                                subject, seen, size, has_attachments, body_state, text_parts, reply_context)
                            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,0,?,NULL,?)
                            """, [.int(id), .int(folder.id), .int(uid), .optional(r.messageID), .double(r.date.timeIntervalSince1970),
                                  .text(r.fromName), .text(r.fromAddress), .text(r.to), .text(r.cc), .text(r.subject),
                                  .int(r.seen ? 1 : 0), .int(Int64(r.size)), .int(Int64(BodyState.complete.rawValue)), .text(context)])
                        break
                    } catch let e as DatabaseError where e.isConstraint && attempts < 1_000_000 {
                        // Many messages without a date share one timestamp; step past the taken keys.
                        id += attempts < 1024 ? 1 : 1024
                        attempts += 1
                    }
                }
                try writeText((id, r.text, r.html, .complete), attachments: r.attachments)
                try indexAddresses(id: id, fromName: r.fromName, from: r.fromAddress, to: r.to, cc: r.cc, sent: false)
                try db.run("INSERT INTO archive_message(message_id, folder_id, dedupe_key, blob, date_uncertain, source) VALUES(?,?,?,?,?,?)",
                           [.int(id), .int(folder.id), .text(r.dedupeKey), .text(r.blob), .int(r.dateUncertain ? 1 : 0), .text(r.source)])
                if r.flagged {
                    try db.run("INSERT OR REPLACE INTO mail_pin(message_id, created_at) VALUES(?,?)",
                               [.int(id), .double(r.date.timeIntervalSince1970)])
                }
                imported += 1
                if r.dateUncertain { uncertain += 1 }
            }
            for (folderID, uid) in nextUID {
                try db.run("UPDATE folder SET uid_next = ?, max_uid = ?, server_count = (SELECT COUNT(*) FROM message WHERE folder_id = ?) WHERE id = ?",
                           [.int(uid), .int(uid - 1), .int(folderID), .int(folderID)])
            }
            var failed = 0
            for f in batch.failures {
                try db.run("INSERT INTO archive_import_failure(import_id, location, subject, reason, raw_size) VALUES(?,?,?,?,?)",
                           [.int(importID), .text(f.location), .text(String(f.subject.prefix(200))), .text(f.reason.rawValue), .int(Int64(f.size))])
                if f.reason != .missingAttachment { failed += 1 }
            }
            try db.run("""
                UPDATE archive_import SET processed = processed + ?, imported = imported + ?, duplicates = duplicates + ?,
                    skipped_non_mail = skipped_non_mail + ?, failed = failed + ?, date_uncertain = date_uncertain + ?,
                    resume_after = MAX(resume_after, ?)
                WHERE id = ?
                """, [.int(Int64(batch.processed)), .int(Int64(imported)), .int(Int64(duplicates)), .int(Int64(batch.nonMail)),
                      .int(Int64(failed)), .int(Int64(uncertain)), .int(batch.position), .int(importID)])
            return (imported, duplicates)
        }
    }

    // MARK: Import jobs

    func createImport(accountID: String, format: ArchiveFormat, urls: [URL], mailbox: String, options: ArchiveImportOptions,
                      total: Int, bytesNeeded: Int64, at date: Date) throws -> Int64 {
        let paths = String(decoding: try JSONEncoder().encode(urls.map(\.path)), as: UTF8.self)
        let opts = String(decoding: try JSONEncoder().encode(options), as: UTF8.self)
        try db.run("""
            INSERT INTO archive_import(account_id, source_path, format, source_mailbox, state, total, bytes_needed, started_at, options)
            VALUES(?,?,?,?,'running',?,?,?,?)
            """, [.text(accountID), .text(paths), .text(format.rawValue), .text(mailbox), .int(Int64(total)),
                  .int(bytesNeeded), .double(date.timeIntervalSince1970), .text(opts)])
        return try db.scalar("SELECT last_insert_rowid()")
    }

    private static let importColumns = """
        id, account_id, format, source_path, state, total, processed, imported, duplicates, skipped_non_mail, failed,
        date_uncertain, started_at, finished_at, error,
        (SELECT COUNT(*) FROM archive_import_failure x WHERE x.import_id = archive_import.id AND x.reason = 'missing_attachment'),
        source_mailbox
        """

    private func importRow(_ r: SQLRow) -> ArchiveImportStatus {
        let paths = (try? JSONDecoder().decode([String].self, from: Data(r.text(3).utf8))) ?? []
        let mailbox = r.text(16)
        let name: String
        if !mailbox.isEmpty { name = mailbox }
        else if paths.count == 1, let p = paths.first { name = URL(fileURLWithPath: p).lastPathComponent }
        else { name = L10n.tr("\(paths.count) 个文件") }
        return ArchiveImportStatus(id: r.int(0), accountID: r.text(1), format: ArchiveFormat(rawValue: r.text(2)) ?? .eml,
                                   sourceName: name, state: ArchiveImportState(rawValue: r.text(4)) ?? .failed,
                                   total: Int(r.int(5)), processed: Int(r.int(6)), imported: Int(r.int(7)),
                                   duplicates: Int(r.int(8)), skippedNonMail: Int(r.int(9)), failed: Int(r.int(10)),
                                   partial: Int(r.int(15)), dateUncertain: Int(r.int(11)),
                                   startedAt: Date(timeIntervalSince1970: r.double(12)),
                                   finishedAt: r.isNull(13) ? nil : Date(timeIntervalSince1970: r.double(13)),
                                   error: r.optionalText(14))
    }

    func importStatus(_ id: Int64) throws -> ArchiveImportStatus? {
        var out: ArchiveImportStatus?
        try db.query("SELECT \(Self.importColumns) FROM archive_import WHERE id = ?", [.int(id)]) { out = importRow($0) }
        return out
    }

    /// The jobs of one archive (all archives when nil), newest first.
    func imports(accountID: String? = nil) throws -> [ArchiveImportStatus] {
        var out: [ArchiveImportStatus] = []
        if let accountID {
            try db.query("SELECT \(Self.importColumns) FROM archive_import WHERE account_id = ? ORDER BY started_at DESC, id DESC",
                         [.text(accountID)]) { out.append(importRow($0)) }
        } else {
            try db.query("SELECT \(Self.importColumns) FROM archive_import ORDER BY started_at DESC, id DESC") { out.append(importRow($0)) }
        }
        return out
    }

    func archiveJob(_ id: Int64) throws -> ArchiveJob? {
        var out: ArchiveJob?
        try db.query("SELECT id, account_id, format, source_path, options, resume_after, state FROM archive_import WHERE id = ?", [.int(id)]) { r in
            let paths = (try? JSONDecoder().decode([String].self, from: Data(r.text(3).utf8))) ?? []
            let options = (try? JSONDecoder().decode(ArchiveImportOptions.self, from: Data(r.text(4).utf8))) ?? ArchiveImportOptions()
            out = ArchiveJob(id: r.int(0), accountID: r.text(1), format: ArchiveFormat(rawValue: r.text(2)) ?? .eml,
                             urls: paths.map { URL(fileURLWithPath: $0) }, options: options, resumeAfter: r.int(5),
                             state: ArchiveImportState(rawValue: r.text(6)) ?? .failed)
        }
        return out
    }

    /// Jobs waiting to run, oldest first (one runs at a time).
    func runningImportIDs() throws -> [Int64] {
        var out: [Int64] = []
        try db.query("SELECT id FROM archive_import WHERE state = 'running' ORDER BY started_at, id") { out.append($0.int(0)) }
        return out
    }

    func setImportState(_ id: Int64, _ state: ArchiveImportState, error: String? = nil, at date: Date) throws {
        let finished: SQLValue = state == .running ? .null : .double(date.timeIntervalSince1970)
        try db.run("UPDATE archive_import SET state = ?, error = ?, finished_at = ? WHERE id = ?",
                   [.text(state.rawValue), .optional(error), finished, .int(id)])
    }

    func setImportTotal(_ id: Int64, _ total: Int) throws {
        try db.run("UPDATE archive_import SET total = ? WHERE id = ?", [.int(Int64(total)), .int(id)])
    }

    /// At launch: a job still marked running was cut off by a quit, crash or power loss (FR-908).
    @discardableResult
    func markInterruptedImports() throws -> Int {
        try db.run("UPDATE archive_import SET state = 'interrupted' WHERE state = 'running'")
        return Int(try db.scalar("SELECT changes()"))
    }

    func failures(importID: Int64) throws -> [ArchiveFailure] {
        var out: [ArchiveFailure] = []
        try db.query("SELECT id, import_id, location, subject, reason, raw_size FROM archive_import_failure WHERE import_id = ? ORDER BY id",
                     [.int(importID)]) { r in
            out.append(ArchiveFailure(id: r.int(0), importID: r.int(1), location: r.text(2), subject: r.text(3),
                                      reason: ArchiveFailureReason(rawValue: r.text(4)) ?? .unreadable, rawSize: Int(r.int(5))))
        }
        return out
    }

    func clearFailures(importID: Int64) throws {
        try db.run("DELETE FROM archive_import_failure WHERE import_id = ?", [.int(importID)])
    }

    // MARK: Originals

    /// Every original an archive's messages refer to.
    func referencedBlobs(accountID: String) throws -> Set<String> {
        var out = Set<String>()
        try db.query("""
            SELECT DISTINCT a.blob FROM archive_message a JOIN folder f ON f.id = a.folder_id WHERE f.account_id = ?
            """, [.text(accountID)]) { out.insert($0.text(0)) }
        return out
    }

    /// Where a stored archive message's original is, and whether its date is uncertain.
    func archiveOrigin(messageID: Int64) throws -> (accountID: String, blob: String, dateUncertain: Bool)? {
        var out: (String, String, Bool)?
        try db.query("""
            SELECT f.account_id, a.blob, a.date_uncertain FROM archive_message a JOIN folder f ON f.id = a.folder_id
            WHERE a.message_id = ?
            """, [.int(messageID)]) { out = ($0.text(0), $0.text(1), $0.int(2) != 0) }
        return out
    }

    func archiveMessageCount(accountID: String) throws -> Int {
        Int(try db.scalar("SELECT COUNT(*) FROM message m JOIN folder f ON f.id = m.folder_id WHERE f.account_id = ?", [.text(accountID)]))
    }

    /// Database share of an archive (data-model.md 存储用量): compressed bodies plus an index estimate per message.
    func archiveDatabaseEstimate(accountID: String) throws -> Int64 {
        try db.scalar("""
            SELECT IFNULL(SUM(IFNULL(length(b.text_z), 0) + IFNULL(length(b.html_z), 0)), 0) + COUNT(m.id) * \(Self.archiveIndexBytesPerMessage)
            FROM message m JOIN folder f ON f.id = m.folder_id LEFT JOIN message_body b ON b.message_id = m.id
            WHERE f.account_id = ?
            """, [.text(accountID)])
    }

    /// Index, summary and address rows per message, measured in ArchivePerformanceTests.
    static let archiveIndexBytesPerMessage = 2_600
}
