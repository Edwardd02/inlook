import Foundation
import Testing
@testable import MyMailCore

@Suite("阅读存档邮件")
struct ArchiveReadingTests {
    static let gbkSubject = "=?GBK?B?" + Data([0xC4, 0xE3, 0xBA, 0xC3]).base64EncodedString() + "?=" // 你好

    func richMessage() -> String {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 9, 9]).base64EncodedString()
        let pdf = Data("%PDF 存档".utf8).base64EncodedString()
        let body = Data([0xD5, 0xFD, 0xCE, 0xC4]).base64EncodedString() // 正文 in GBK
        return """
        From: =?UTF-8?B?\(Data("王老师".utf8).base64EncodedString())?= <t@school.edu>\r
        To: me@school.edu\r
        Subject: \(Self.gbkSubject)\r
        Date: Wed, 26 May 2021 17:55:40 +0000\r
        Message-ID: <rich@school.edu>\r
        MIME-Version: 1.0\r
        Content-Type: multipart/mixed; boundary="m"\r
        \r
        --m\r
        Content-Type: multipart/related; boundary="r"\r
        \r
        --r\r
        Content-Type: text/html; charset=GBK\r
        Content-Transfer-Encoding: base64\r
        \r
        \(body)\r
        --r\r
        Content-Type: image/png\r
        Content-ID: <logo>\r
        Content-Disposition: inline\r
        Content-Transfer-Encoding: base64\r
        \r
        \(png)\r
        --r--\r
        --m\r
        Content-Type: application/pdf; name="成绩.pdf"\r
        Content-Disposition: attachment; filename*=UTF-8''%E6%88%90%E7%BB%A9.pdf\r
        Content-Transfer-Encoding: base64\r
        \r
        \(pdf)\r
        --m--\r

        """.replacingOccurrences(of: "<html-placeholder>", with: "")
    }

    @Test func readsOfflineWithChineseAndAttachments() async throws {
        let h = try ArchiveHarness()
        let id = try await h.service.importTestArchive([("收件箱", richMessage())])
        let summary = try #require(try await h.messages(id).first)
        #expect(summary.subject == "你好" && summary.fromName == "王老师")
        let connections = h.server.connectionCount
        let detail = try await h.service.message(summary.id)
        #expect(detail.archiveName == "旧邮箱" && !detail.dateUncertain)
        #expect((detail.html ?? detail.text ?? "").contains("正文"))
        let file = try #require(detail.attachments.first)
        #expect(file.filename == "成绩.pdf")
        let url = try await h.service.attachmentFile(file.id)
        #expect(try Data(contentsOf: url) == Data("%PDF 存档".utf8))
        // Again after the cache is cleared: still from the original.
        try FileManager.default.removeItem(at: url)
        #expect(try Data(contentsOf: try await h.service.attachmentFile(file.id)) == Data("%PDF 存档".utf8))
        #expect(h.server.connectionCount == connections)
    }

    @Test func readStateIsLocalAndServerActionsAreRefused() async throws {
        let h = try ArchiveHarness()
        let id = try await h.service.importTestArchive([("收件箱", ArchiveFixtures.message(subject: "a", id: "a@x", extraHeaders: ["Status: O"]))])
        let m = try #require(try await h.messages(id).first)
        await h.service.setSeen(m.id, true)
        #expect(try await h.messages(id).first?.seen == true)
        #expect(try await h.store.rowCount("pending_seen") == 0)
        #expect(await h.service.status(id) == SyncStatus())
        await #expect(throws: MailError.archiveReadOnly) { try await h.service.markSpam(m.id) }
        await #expect(throws: MailError.archiveReadOnly) { try await h.service.markNotSpam(m.id) }
        let stored = try #require(try await h.store.message(id: m.id))
        #expect(await h.service.moveMessage(stored, to: .junk) == .noFolder)
        #expect(try await h.store.rowCount("spam_sender") == 0)
        try await h.service.setPinned(m.id, true)
        #expect(try await h.messages(id).first?.pinnedAt != nil)
    }

    @Test func uncertainDateReachesTheReader() async throws {
        let h = try ArchiveHarness()
        let id = try await h.service.importTestArchive([("收件箱", ArchiveFixtures.message(subject: "无日期", id: "d@x", date: "Thu, 1 Jan 1970 00:00:00 +0000"))])
        let m = try #require(try await h.messages(id).first)
        #expect(try await h.service.message(m.id).dateUncertain)
        #expect(await h.latestImport(id)?.dateUncertain == 1)
    }
}
