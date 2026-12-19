import Foundation
import Testing
@testable import MyMailCore

@Suite("数据库升级")
struct MigrationTests {
    /// Builds a database exactly as 001 left it: folder.role limited to inbox/sent, user_version 1.
    private func makeV1(at path: String) throws -> (accountID: String, folderID: Int64) {
        let db = try SQLiteDatabase(path: path)
        try Schema.create(in: db)
        try db.execute("""
            PRAGMA foreign_keys=OFF;
            DROP TABLE IF EXISTS spam_sender;
            DROP TABLE IF EXISTS pending_move;
            CREATE TABLE folder_old AS SELECT * FROM folder;
            DROP TABLE folder;
            \(Schema.folderTableSQL(name: "folder", roles: ["inbox", "sent"]))
            INSERT INTO folder SELECT id,account_id,role,path,display_name,uid_validity,uid_next,highest_modseq,max_uid,oldest_synced_uid,server_count,phase,last_full_reconcile FROM folder_old;
            DROP TABLE folder_old;
            PRAGMA foreign_keys=ON;
            PRAGMA user_version = 1;
            """)
        try db.run("INSERT INTO account(id, email, display_name, provider, host, port, username, created_at) VALUES('a','me@x.com','me','custom','imap.x.com',993,'me',0)")
        try db.run("INSERT INTO folder(account_id, role, path, display_name) VALUES('a','inbox','INBOX','收件箱')")
        let folderID = db.lastInsertRowID
        try db.run("INSERT INTO message(id, folder_id, uid, date, subject) VALUES(42, ?, 7, 0, '旧邮件')", [.int(folderID)])
        return ("a", folderID)
    }

    @Test func upgradesKeepingDataAndAllowsJunk() async throws {
        let path = makeTempDirectory().appendingPathComponent("mail.sqlite").path
        let (accountID, folderID) = try makeV1(at: path)
        let store = try MailStore(path: path)
        #expect(try await store.folder(id: folderID)?.path == "INBOX")
        #expect(try await store.rawID(folderID: folderID, uid: 7) == 42)
        let junk = try await store.upsertFolder(accountID: accountID, role: .junk, path: "Junk", displayName: "垃圾邮件")
        #expect(junk.role == .junk)
        #expect(try await store.schemaVersion() == Schema.version)
        try await store.deleteAccount(accountID) // cascades still work after the rebuild
        #expect(try await store.rowCount("message") == 0)
    }

    @Test func freshDatabaseIsAlreadyCurrent() async throws {
        let store = try MailStore(directory: makeTempDirectory())
        #expect(try await store.schemaVersion() == Schema.version)
        #expect(try await store.rowCount("spam_sender") == 0)
        #expect(try await store.rowCount("pending_move") == 0)
    }

    // MARK: v2 → v3（data-model.md Account.auth）

    /// Builds a v2 database: account table without the `auth` column.
    private func makeV2(at path: String) throws {
        let db = try SQLiteDatabase(path: path)
        try Schema.create(in: db)
        try db.execute("""
            PRAGMA foreign_keys=OFF;
            CREATE TABLE account_old AS SELECT id, email, display_name, provider, host, port, username, created_at FROM account;
            DROP TABLE account;
            CREATE TABLE account(
                id TEXT PRIMARY KEY, email TEXT NOT NULL, display_name TEXT NOT NULL, provider TEXT NOT NULL,
                host TEXT NOT NULL, port INTEGER NOT NULL CHECK(port BETWEEN 1 AND 65535), username TEXT NOT NULL,
                created_at REAL NOT NULL, UNIQUE(email, host));
            DROP TABLE account_old;
            PRAGMA foreign_keys=ON;
            PRAGMA user_version = 2;
            """)
        try db.run("INSERT INTO account(id, email, display_name, provider, host, port, username, created_at) VALUES('old','me@gmail.com','me','gmail','imap.gmail.com',993,'me@gmail.com',0)")
    }

    @Test func v2AccountsBecomePasswordAccounts() async throws {
        let path = makeTempDirectory().appendingPathComponent("mail.sqlite").path
        try makeV2(at: path)
        let store = try MailStore(path: path)
        #expect(try await store.schemaVersion() == Schema.version)
        let accounts = try await store.accounts()
        #expect(accounts.map(\.auth) == [.password])
        try await store.setAuth(.google, for: "old")
        #expect(try await store.accounts().first?.auth == .google)
    }

    @Test func authRejectsUnknownValues() async throws {
        let path = makeTempDirectory().appendingPathComponent("mail.sqlite").path
        try makeV2(at: path)
        _ = try MailStore(path: path)
        let db = try SQLiteDatabase(path: path)
        #expect(throws: (any Error).self) {
            try db.run("UPDATE account SET auth = 'magic' WHERE id = 'old'")
        }
    }

    @Test func googleAccountsRoundTrip() async throws {
        let store = try MailStore(directory: makeTempDirectory())
        var a = try AccountDraft(email: "x@gmail.com", providerID: "gmail", host: "imap.gmail.com").validated()
        a.auth = .google
        try await store.insertAccount(a)
        #expect(try await store.accounts().first?.auth == .google)
    }

    // MARK: v3 → v4

    private func makeV3(at path: String) throws {
        let db = try SQLiteDatabase(path: path)
        try Schema.create(in: db)
        try db.execute("""
            DROP TABLE compose_draft;
            ALTER TABLE message DROP COLUMN reply_context;
            INSERT INTO account(id, email, display_name, provider, host, port, username, created_at, auth)
              VALUES('a', 'me@gmail.com', 'Me', 'gmail', 'imap.gmail.com', 993, 'me@gmail.com', 0, 'google');
            INSERT INTO folder(id, account_id, role, path, display_name, uid_validity, max_uid, phase)
              VALUES(1, 'a', 'inbox', 'INBOX', '收件箱', 12, 42, 'complete');
            INSERT INTO message(id, folder_id, uid, date, subject, message_id)
              VALUES(7, 1, 42, 0, '保留邮件', '<42@test>');
            INSERT INTO fts_tri(rowid, subject) VALUES(7, '保留邮件');
            INSERT INTO pending_seen(message_id, seen) VALUES(7, 1);
            PRAGMA user_version = 3;
            """)
    }

    @Test func v3RetainsSyncStateMailAndIndexOnRepeatedOpen() async throws {
        let path = makeTempDirectory().appendingPathComponent("mail.sqlite").path
        try makeV3(at: path)
        for _ in 0..<2 {
            let store = try MailStore(path: path)
            #expect(try await store.schemaVersion() == Schema.version)
            #expect(try await store.accounts().first?.auth == .google)
            let folder = try #require(try await store.folder(id: 1))
            #expect(folder.maxUID == 42 && folder.uidValidity == 12 && folder.phase == .complete)
            #expect(try await store.rawID(folderID: 1, uid: 42) == 7)
            let message = try #require(try await store.message(id: 7))
            #expect(message.messageID == "<42@test>")
            #expect(message.replyContext == nil)
            #expect(try await store.ftsRowIDs(matching: "保留邮件") == [7])
            #expect(try await store.rowCount("pending_seen") == 1)
            #expect(try await store.rowCount("compose_draft") == 0)
        }
    }

    @Test func v3MigrationFailureRollsBackSchemaAndVersion() throws {
        let path = makeTempDirectory().appendingPathComponent("mail.sqlite").path
        try makeV3(at: path)
        let db = try SQLiteDatabase(path: path)
        try db.execute("CREATE TABLE compose_draft(unrelated TEXT)")
        #expect(throws: DatabaseError.self) { try Schema.create(in: db) }
        #expect(try db.scalar("PRAGMA user_version") == 3)
        #expect(try db.scalar("SELECT COUNT(*) FROM pragma_table_info('message') WHERE name = 'reply_context'") == 0)
    }

    // MARK: v6 → v7（spec 008 data-model.md）

    /// Builds a v6 database: no AI tables and no AI columns on compose_draft.
    private func makeV6(at path: String) throws {
        let db = try SQLiteDatabase(path: path)
        try Schema.create(in: db)
        try db.execute("""
            DROP TRIGGER ai_item_message_gone;
            DROP TABLE ai_read_day; DROP TABLE ai_item; DROP TABLE ai_batch;
            DROP TABLE ai_access_account; DROP TABLE ai_access;
            ALTER TABLE compose_draft DROP COLUMN ai_editable;
            ALTER TABLE compose_draft DROP COLUMN ai_client;
            INSERT INTO account(id, email, display_name, provider, host, port, username, created_at, auth)
              VALUES('a', 'me@x.com', 'Me', 'custom', 'imap.x.com', 993, 'me@x.com', 0, 'password');
            INSERT INTO folder(id, account_id, role, path, display_name, uid_validity, max_uid, phase)
              VALUES(1, 'a', 'inbox', 'INBOX', '收件箱', 12, 42, 'complete');
            INSERT INTO message(id, folder_id, uid, date, subject) VALUES(7, 1, 42, 0, '保留邮件');
            INSERT INTO spam_sender(address, added_at) VALUES('ads@shop.com', 0);
            PRAGMA user_version = 6;
            """)
    }

    @Test func v6GainsAIStorageOffByDefaultKeepingMail() async throws {
        let path = makeTempDirectory().appendingPathComponent("mail.sqlite").path
        try makeV6(at: path)
        for _ in 0..<2 {
            let store = try MailStore(path: path)
            #expect(try await store.schemaVersion() == Schema.version)
            let settings = try await store.aiAccessSettings()
            #expect(settings == AIAccessSettings())
            #expect(!settings.enabled && settings.canRead && !settings.canDraft && !settings.canMoveJunk && settings.accounts.isEmpty)
            #expect(try await store.message(id: 7)?.summary.subject == "保留邮件")
            #expect(try await store.spamSenders().map(\.address) == ["ads@shop.com"])
            #expect(try await store.rowCount("ai_batch") == 0)
            #expect(try await store.aiDraftClients().isEmpty)
        }
    }

    @Test func aiRecordsFollowAccountsAndMessages() async throws {
        let path = makeTempDirectory().appendingPathComponent("mail.sqlite").path
        try makeV6(at: path)
        let store = try MailStore(path: path)
        try await store.setAIAccount("a", open: true)
        try await store.setAIAccount("missing", open: true) // unknown accounts are ignored
        #expect(try await store.aiAccessSettings().accounts == ["a"])
        let batch = try await store.insertAIBatch(.junk, client: "Claude", at: .now)
        let source = AIJunkSource(messageID: 7, accountID: "a", folderID: 1, validity: 12, uid: 42, messageIDHeader: nil,
                                  sender: "Promo@Shop.com", senderName: "Shop", subject: "保留邮件")
        let begun = try await store.beginAIJunkItem(batch: batch, source: source, category: .marketing, reason: String(repeating: "很", count: 400), at: .now)
        #expect(begun.ruleAdded)
        #expect(try await store.spamSenders().map(\.address).contains("promo@shop.com"))
        let item = try #require(try await store.aiActivity().first?.items.first)
        #expect(item.reason?.count == 280)
        #expect(item.state == .pending)
        // A pending message that vanishes can no longer be undone.
        try await store.deleteMessage(id: 7)
        #expect(try await store.aiItemState(begun.item) == .unrecoverable)
        // Removing the account removes its records.
        try await store.deleteAccount("a")
        #expect(try await store.rowCount("ai_item") == 0)
        #expect(try await store.rowCount("ai_access_account") == 0)
        try await store.pruneAIRecords()
        #expect(try await store.rowCount("ai_batch") == 0)
    }

    @Test func v6MigrationFailureRollsBack() throws {
        let path = makeTempDirectory().appendingPathComponent("mail.sqlite").path
        try makeV6(at: path)
        let db = try SQLiteDatabase(path: path)
        try db.execute("CREATE TABLE ai_batch(unrelated TEXT)")
        #expect(throws: DatabaseError.self) { try Schema.create(in: db) }
        #expect(try db.scalar("PRAGMA user_version") == 6)
        #expect(try db.scalar("SELECT COUNT(*) FROM pragma_table_info('compose_draft') WHERE name = 'ai_client'") == 0)
    }
}

// MARK: v7 → v8（spec 009 data-model.md）

@Suite("数据库升级：存档")
struct ArchiveMigrationTests {
    /// Builds a v7 database: account and folder in their v7 shape, no archive tables, with mail, pins, drafts and AI records.
    private func makeV7(at path: String) throws {
        let db = try SQLiteDatabase(path: path)
        try Schema.create(in: db)
        try db.execute("""
            PRAGMA foreign_keys=OFF;
            DROP TABLE archive_import_failure; DROP TABLE archive_import; DROP TABLE archive_message; DROP TABLE archive;
            DROP INDEX account_imap_unique; DROP INDEX folder_role_unique; DROP INDEX folder_archive_path; DROP INDEX folder_parent;
            DROP TABLE account;
            CREATE TABLE account(
                id TEXT PRIMARY KEY, email TEXT NOT NULL, display_name TEXT NOT NULL, provider TEXT NOT NULL,
                host TEXT NOT NULL, port INTEGER NOT NULL CHECK(port BETWEEN 1 AND 65535), username TEXT NOT NULL,
                created_at REAL NOT NULL, auth \(Schema.authColumnSQL), UNIQUE(email, host));
            DROP TABLE folder;
            \(Schema.folderTableSQL(name: "folder", roles: ["inbox", "sent", "junk"]))
            PRAGMA foreign_keys=ON;
            INSERT INTO account(id, email, display_name, provider, host, port, username, created_at, auth)
              VALUES('a', 'me@x.com', 'Me', 'custom', 'imap.x.com', 993, 'me@x.com', 0, 'password');
            INSERT INTO folder(id, account_id, role, path, display_name, uid_validity, max_uid, phase)
              VALUES(1, 'a', 'inbox', 'INBOX', '收件箱', 12, 42, 'complete');
            INSERT INTO folder(id, account_id, role, path, display_name) VALUES(2, 'a', 'junk', 'Junk', '垃圾邮件');
            INSERT INTO message(id, folder_id, uid, date, subject) VALUES(7, 1, 42, 0, '保留邮件');
            INSERT INTO message_body(message_id, text_z) VALUES(7, NULL);
            INSERT INTO attachment(id, message_id, part_id, filename, mime_type) VALUES(99, 7, '2', 'a.pdf', 'application/pdf');
            INSERT INTO mail_pin(message_id, created_at) VALUES(7, 5);
            INSERT INTO compose_draft(id, account_id, kind, revision, updated_at, payload, submission_state)
              VALUES('d1', 'a', 'new', 0, 0, '{}', 'editable');
            INSERT INTO ai_access_account(account_id) VALUES('a');
            PRAGMA user_version = 7;
            """)
    }

    @Test func v7KeepsEverythingAndGainsArchiveRules() async throws {
        let path = makeTempDirectory().appendingPathComponent("mail.sqlite").path
        try makeV7(at: path)
        for _ in 0..<2 {
            let store = try MailStore(path: path)
            #expect(try await store.schemaVersion() == Schema.version)
            let accounts = try await store.accounts()
            #expect(accounts.map(\.kind) == [.imap])
            #expect(try await store.folder(id: 1)?.uidValidity == 12)
            #expect(try await store.message(id: 7)?.summary.pinnedAt != nil)
            #expect(try await store.attachments(messageID: 7).map(\.id) == [99])
            #expect(try await store.rowCount("compose_draft") == 1)
            #expect(try await store.rowCount("ai_access_account") == 1)
            let db = try SQLiteDatabase(path: path)
            var broken = false
            try db.query("PRAGMA foreign_key_check") { _ in broken = true }
            #expect(!broken)
        }
    }

    @Test func archiveRulesApplyOnlyToArchives() async throws {
        let path = makeTempDirectory().appendingPathComponent("mail.sqlite").path
        try makeV7(at: path)
        let store = try MailStore(path: path)
        // Two archives may share an address; port 0 is fine for archives only.
        try await store.createArchive(.archive(id: "r1", name: "学校", email: "me@x.com", createdAt: .now))
        try await store.createArchive(.archive(id: "r2", name: "学校 2", email: "me@x.com", createdAt: .now))
        await #expect(throws: (any Error).self) {
            try await store.insertAccount(Account(id: "bad", email: "z@x.com", displayName: "z", provider: "custom", host: "imap.x.com",
                                                  port: 0, username: "z", createdAt: .now))
        }
        await #expect(throws: MailError.self) {
            try await store.insertAccount(Account(id: "dup", email: "me@x.com", displayName: "dup", provider: "custom", host: "imap.x.com",
                                                  port: 993, username: "me", createdAt: .now))
        }
        // Many archive folders per account, unique by path; daily roles stay one per account.
        let (a, b) = try await store.withArchiveFolders("r1", [["收件箱"], ["收件箱", "项目"]])
        #expect(b.parentID == a.id)
        let again = try await store.withArchiveFolders("r1", [["收件箱"]]).0
        #expect(again.id == a.id)
        await #expect(throws: (any Error).self) {
            let db = try SQLiteDatabase(path: path)
            try db.run("INSERT INTO folder(account_id, role, path, display_name) VALUES('a', 'inbox', 'INBOX2', 'x')")
        }
        // Deleting an archive removes its folder tree and archive rows.
        let job = try await store.createImport(accountID: "r1", format: .eml, urls: [URL(fileURLWithPath: "/tmp/x.eml")], mailbox: "",
                                               options: ArchiveImportOptions(), total: 1, bytesNeeded: 0, at: .now)
        _ = try await store.commitArchiveBatch(ArchiveBatch(failures: [ArchiveFailureEntry(location: "eml:/tmp/x.eml", subject: "", reason: .unreadable, size: 1)],
                                                            processed: 1, position: 1), importID: job, accountID: "r1")
        try await store.deleteAccount("r1")
        #expect(try await store.archiveFolders(accountID: "r1").isEmpty)
        #expect(try await store.rowCount("archive_import") == 0)
        #expect(try await store.rowCount("archive_import_failure") == 0)
        #expect(try await store.rowCount("archive") == 1)
    }
}

extension MailStore {
    /// Test helper: ensures the given archive folder paths and returns the first two.
    func withArchiveFolders(_ accountID: String, _ paths: [[String]]) throws -> (FolderState, FolderState) {
        let folders = try db.transaction { try paths.map { try ensureArchiveFolder(accountID: accountID, path: $0) } }
        return (folders[0], folders.count > 1 ? folders[1] : folders[0])
    }
}
