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
            INSERT INTO folder SELECT * FROM folder_old;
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
            #expect(try await store.schemaVersion() == 7)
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
