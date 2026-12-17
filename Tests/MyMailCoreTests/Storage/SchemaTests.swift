import Foundation
import Testing
@testable import MyMailCore

@Suite("数据库与表结构")
struct SchemaTests {
    @Test func createsAllTablesWithWAL() throws {
        let db = try SQLiteDatabase(path: makeTempDirectory().appendingPathComponent("t.sqlite").path)
        try Schema.create(in: db)
        var names = Set<String>()
        try db.query("SELECT name FROM sqlite_master WHERE type = 'table'") { names.insert($0.text(0)) }
        for t in ["account", "folder", "message", "message_body", "attachment", "fts_tri", "fts_bi", "compose_draft"] {
            #expect(names.contains(t), "缺少表 \(t)")
        }
        var mode = ""
        try db.query("PRAGMA journal_mode") { mode = $0.text(0) }
        #expect(mode == "wal")
    }

    @Test func creatingTwiceIsIdempotent() throws {
        let db = try SQLiteDatabase(path: makeTempDirectory().appendingPathComponent("t.sqlite").path)
        try Schema.create(in: db)
        try Schema.create(in: db)
    }

    @Test func deletingAccountCascadesEverywhere() async throws {
        let store = try MailStore(directory: makeTempDirectory())
        let account = try AccountDraft(email: "me@gmail.com", providerID: "gmail", host: "imap.gmail.com").validated()
        try await store.insertAccount(account)
        let folder = try await store.upsertFolder(accountID: account.id, role: .inbox, path: "INBOX", displayName: "收件箱")
        let layout = MessageLayout(
            textParts: [BodyPartInfo(partID: "1", type: "text", subtype: "plain", parameters: ["charset": "utf-8"], contentID: nil, encoding: "base64", size: 10, disposition: nil, filename: nil)],
            attachments: [BodyPartInfo(partID: "2", type: "application", subtype: "pdf", parameters: [:], contentID: nil, encoding: "base64", size: 100, disposition: "attachment", filename: "发票.pdf")])
        try await store.insertMessages(folderID: folder.id, [NewMessage.sample(uid: 1, subject: "项目周报", layout: layout)])
        let id = try #require(try await store.messagesNeedingText(folderID: folder.id, limit: 10).first?.messageID)
        try await store.saveText(messageID: id, text: "报销系统上线", html: nil, state: .complete)

        try await store.deleteAccount(account.id)

        for table in ["account", "folder", "message", "message_body", "attachment"] {
            #expect(try await store.rowCount(table) == 0, "\(table) 未清空")
        }
        #expect(try await store.ftsRowIDs(matching: "项目周").isEmpty)
        #expect(try await store.bigramRowIDs(matching: "报销").isEmpty)
    }
}

extension NewMessage {
    static func sample(uid: UInt32, subject: String = "Hello", seen: Bool = false,
                       date: Date = Date(timeIntervalSince1970: 1_765_000_000),
                       layout: MessageLayout? = nil) -> NewMessage {
        NewMessage(uid: uid, messageID: "<\(uid)@test>", date: date, fromName: "王小明", fromAddress: "xm@example.com",
                   to: "me@example.com", cc: "", subject: subject, seen: seen, size: 1000,
                   layout: layout, contentType: layout == nil ? "text/plain" : "multipart/mixed")
    }
}
