import Foundation
import Testing
@testable import MyMailCore

@Suite("存档占用")
struct ArchiveStorageTests {
    @Test func usageIsOriginalsPlusDatabaseEstimate() async throws {
        let h = try ArchiveHarness()
        let dir = h.file("占用")
        let body = String(repeating: "历史邮件正文 ", count: 400)
        for i in 0..<200 {
            try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "第\(i)封", id: "s\(i)@x", body: body + "\(i)").utf8),
                                      to: dir.appendingPathComponent("收件箱/\(i).eml"))
        }
        let id = try await h.importArchive([dir])
        let usage = try #require(await h.service.storageUsage().archives.first { $0.accountID == id })
        #expect(usage.messageCount == 200)
        #expect(usage.originalBytes == h.service.archiveBlobs.size(account: id) && usage.originalBytes > 0)
        #expect(usage.databaseBytes > 0)
        #expect(await h.service.storageUsage().total >= usage.originalBytes)
    }

    @Test func clearingTheCacheKeepsArchives() async throws {
        let h = try ArchiveHarness()
        let pdf = Data("%PDF 存档附件".utf8).base64EncodedString()
        let raw = """
        Subject: 带附件\r
        From: a@x.com\r
        Message-ID: <att@x>\r
        Date: Tue, 18 Mar 2008 12:00:00 +0000\r
        Content-Type: multipart/mixed; boundary="b"\r
        \r
        --b\r
        Content-Type: text/plain; charset=utf-8\r
        \r
        正文\r
        --b\r
        Content-Type: application/pdf; name="a.pdf"\r
        Content-Disposition: attachment; filename="a.pdf"\r
        Content-Transfer-Encoding: base64\r
        \r
        \(pdf)\r
        --b--\r

        """
        let id = try await h.service.importTestArchive([("收件箱", raw)])
        let m = try #require(try await h.messages(id).first)
        let file = try #require(try await h.service.message(m.id).attachments.first)
        _ = try await h.service.attachmentFile(file.id)
        await h.service.clearCache()
        #expect(try await h.messages(id).count == 1)
        #expect(try Data(contentsOf: try await h.service.attachmentFile(file.id)) == Data("%PDF 存档附件".utf8))
    }
}
