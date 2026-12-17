import Testing
@testable import MyMailCore

@Suite("增量收信")
struct IncrementalSyncTests {
    @Test func newMailSinceLastSync() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 5)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        server.addMessages(count: 3) { MessageSpec(subject: "新邮件 \($0)") }
        await h.service.syncNow(account.id)

        #expect(server.commands("UID FETCH 6:* (UID FLAGS INTERNALDATE").count == 1)
        let inbox = try await h.folder(account, .inbox)
        #expect(inbox.maxUID == 8)
        #expect(try await h.store.messageCount(folderID: inbox.id) == 8)
        #expect(try await h.inboxPage(limit: 1).first?.subject == "新邮件 3")
    }

    @Test func noNewMailDoesNotDuplicate() async throws {
        // `UID FETCH 6:*` returns the last message when nothing is newer; it must be ignored.
        let server = FakeIMAPServer()
        server.addMessages(count: 5)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        await h.service.syncNow(account.id)
        #expect(try await h.store.messageCount(folderID: h.folder(account, .inbox).id) == 5)
    }
}
