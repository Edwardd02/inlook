import Foundation
import Testing
@testable import MyMailCore

@Suite("回复存档邮件")
struct ArchiveReplyTests {
    @Test func repliesUseAMailAccountAndSkipTheOldAddress() async throws {
        let h = try ArchiveHarness()
        let daily = try await h.harness.addAccount(h.server)
        let id = try await h.service.importTestArchive([("收件箱", ArchiveFixtures.message(
            subject: "通知", id: "n@x", from: "老师 <t@school.edu>",
            extraHeaders: ["To: me@school.edu", "Cc: classmate@school.edu"]))])
        try await h.store.renameArchive(id, to: "学校")
        let db = try SQLiteDatabase(path: h.store.path)
        try db.run("UPDATE account SET email = 'me@school.edu' WHERE id = ?", [.text(id)])
        let m = try #require(try await h.messages(id).first)

        let reply = try await h.service.compose(kind: .replyAll, accountID: id, sourceID: m.id)
        #expect(reply.accountID == daily.id)
        #expect(reply.to.contains("t@school.edu"))
        #expect(reply.cc.contains("classmate@school.edu") && !reply.cc.contains("me@school.edu") && !reply.to.contains("me@school.edu"))
        let forward = try await h.service.compose(kind: .forward, sourceID: m.id)
        #expect(forward.accountID == daily.id && forward.subject == "Fwd: 通知")
    }

    @Test func noMailAccountExplainsArchivesCannotSend() async throws {
        let h = try ArchiveHarness()
        let id = try await h.service.importTestArchive([("收件箱", ArchiveFixtures.message(subject: "x", id: "x@x"))])
        let m = try #require(try await h.messages(id).first)
        await #expect(throws: ComposeError.archiveCannotSend) { _ = try await h.service.compose(kind: .reply, sourceID: m.id) }
    }
}
