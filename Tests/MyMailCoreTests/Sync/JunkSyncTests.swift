import Testing
@testable import MyMailCore

@Suite("垃圾箱静默同步")
struct JunkSyncTests {
    @Test(arguments: [FakeIMAPServer.FolderStyle.gmail, .gmailLocalized, .qq, .netease, .icloud])
    func junkFolderIsFoundForEveryStyle(style: FakeIMAPServer.FolderStyle) async throws {
        let server = FakeIMAPServer(options: .init(style: style))
        let folders = try await FolderDiscovery.discover(using: try await connectedClient(server))
        #expect(folders.junk?.path == server.junkPath)
        #expect(folders.junk?.role == .junk)
    }

    @Test func junkArrivesAfterPrimaryAndShowsInOther() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 3)
        server.addMessage(to: "[Gmail]/Spam", MessageSpec(subject: "中奖通知"))
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)

        let log = server.log
        let junkSelect = try #require(log.firstIndex { $0.hasPrefix("SELECT") && $0.contains("Spam") })
        let lastPrimaryText = try #require(log.lastIndex { $0.contains("BODY.PEEK[1]<0.524288>") && $0.hasPrefix("UID FETCH 1:3") })
        #expect(junkSelect > lastPrimaryText)
        #expect(try await h.store.page(scope: .other(nil), query: "", offset: 0, limit: 10).items.map(\.subject) == ["中奖通知"])
        #expect(try await h.inboxPage().count == 3)
        #expect(await h.service.status(account.id).state == .idle)
    }

    @Test func junkKeepsOnlyRecentMail() async throws {
        let server = FakeIMAPServer()
        server.addMessages(to: "[Gmail]/Spam", count: 250)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        let junk = try #require(try await h.store.folders(accountID: account.id).first { $0.role == .junk })
        #expect(junk.phase == .complete)
        #expect(try await h.store.messageCount(folderID: junk.id) == 200)
    }

    @Test func accountsFrom001GetTheirJunkFolder() async throws {
        let server = FakeIMAPServer()
        server.addMessage(to: "[Gmail]/Spam", MessageSpec(subject: "旧账号的垃圾"))
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        try await h.store.removeFolder(accountID: account.id, role: .junk) // as if added before 002
        await h.service.syncNow(account.id)
        #expect(try await h.store.page(scope: .other(nil), query: "", offset: 0, limit: 10).items.map(\.subject) == ["旧账号的垃圾"])
    }

    @Test func serverWithoutJunkFolder() async throws {
        let server = FakeIMAPServer(options: .init(noJunk: true))
        server.addMessages(count: 2)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        #expect(await h.service.status(account.id).state == .idle)
        #expect(try await h.store.page(scope: .other(nil), query: "", offset: 0, limit: 10).items.isEmpty)
    }
}
