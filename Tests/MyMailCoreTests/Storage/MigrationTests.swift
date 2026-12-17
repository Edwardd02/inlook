import Foundation
import Testing
@testable import MyMailCore

@Suite("数据库升级到 v2")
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
}
