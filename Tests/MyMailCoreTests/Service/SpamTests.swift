import Testing
@testable import MyMailCore

@Suite("标为垃圾 / 不是垃圾")
struct SpamTests {
    private func synced(_ specs: [MessageSpec], options: FakeIMAPServer.Options = .init(),
                        host: String = "imap.gmail.com") async throws -> (ServiceHarness, FakeIMAPServer, Account) {
        let server = FakeIMAPServer(options: options)
        for s in specs { server.addMessage(s) }
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server, host: host)
        await h.service.syncNow(account.id)
        return (h, server, account)
    }

    private func id(_ h: ServiceHarness, _ subject: String, _ scope: Scope = .allInboxes) async throws -> Int64 {
        try #require(try await h.store.page(scope: scope, query: "", offset: 0, limit: 100).items.first { $0.subject == subject }?.id)
    }

    private func subjects(_ h: ServiceHarness, _ scope: Scope) async throws -> [String] {
        try await h.store.page(scope: scope, query: "", offset: 0, limit: 100).items.map(\.subject).sorted()
    }

    @Test func markSpamMovesOnServerAndClassifiesTheSender() async throws {
        let (h, server, account) = try await synced([
            MessageSpec(subject: "广告一", fromAddress: "ads@shop.com"),
            MessageSpec(subject: "广告二", fromAddress: "ads@shop.com"),
            MessageSpec(subject: "朋友", fromAddress: "friend@x.com"),
        ])
        try await h.service.markSpam(try await id(h, "广告一"))
        #expect(try await subjects(h, .allInboxes) == ["朋友"])
        #expect(try await subjects(h, .other(nil)).contains("广告二"))
        #expect(server.commands("UID MOVE").first?.hasSuffix(#""[Gmail]/Spam""#) == true)
        #expect(server.subjects(in: "[Gmail]/Spam") == ["广告一"])
        #expect(await h.service.spamSenders().map(\.address) == ["ads@shop.com"])
        await h.service.syncNow(account.id)
        #expect(try await subjects(h, .other(nil)) == ["广告一", "广告二"])
    }

    @Test func withoutMoveUsesCopyAndExpungesOnlyThatMessage() async throws {
        let (h, server, _) = try await synced([MessageSpec(subject: "推销", fromAddress: "x@y.com"), MessageSpec(subject: "正常")],
                                              options: .init(style: .netease), host: "imap.163.com")
        try await h.service.markSpam(try await id(h, "推销"))
        #expect(server.commands("UID MOVE").isEmpty)
        #expect(!server.commands("UID COPY").isEmpty)
        let expunge = try #require(server.commands("UID EXPUNGE").first)
        #expect(expunge == "UID EXPUNGE 1")
        #expect(server.subjects(in: "INBOX") == ["正常"])
        #expect(server.subjects(in: "&V4NXPpCuTvY-") == ["推销"])
    }

    @Test func offlineMarkIsQueuedAndRedoneAtNextSync() async throws {
        let (h, server, account) = try await synced([MessageSpec(subject: "广告", fromAddress: "ads@shop.com")])
        var o = server.options
        o.dropOnMatch = "UID MOVE"
        server.options = o
        try await h.service.markSpam(try await id(h, "广告"))
        #expect(try await subjects(h, .other(nil)) == ["广告"])     // sender rule applies at once
        #expect(server.subjects(in: "INBOX") == ["广告"])
        #expect(try await h.store.pendingMoves(accountID: account.id).count == 1)
        await h.service.syncNow(account.id)
        #expect(server.subjects(in: "INBOX").isEmpty)
        #expect(try await h.store.pendingMoves(accountID: account.id).isEmpty)
        #expect(try await subjects(h, .other(nil)) == ["广告"])
    }

    @Test func notSpamMovesBackAndForgetsTheSender() async throws {
        let server = FakeIMAPServer()
        server.addMessage(to: "[Gmail]/Spam", MessageSpec(subject: "误判", fromAddress: "boss@work.com"))
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        try await h.store.addSpamSender("boss@work.com", at: .now)
        try await h.service.markNotSpam(try await id(h, "误判", .other(nil)))
        #expect(server.commands("UID MOVE").first?.hasSuffix(#""INBOX""#) == true)
        #expect(await h.service.spamSenders().isEmpty)
        await h.service.syncNow(account.id)
        #expect(try await subjects(h, .allInboxes) == ["误判"])
        #expect(try await subjects(h, .other(nil)).isEmpty)
    }

    @Test func notSpamForInboxMailOnlyForgetsTheSender() async throws {
        let (h, server, _) = try await synced([MessageSpec(subject: "周报", fromAddress: "team@x.com")])
        try await h.store.addSpamSender("team@x.com", at: .now)
        try await h.service.markNotSpam(try await id(h, "周报", .other(nil)))
        #expect(server.commands("UID MOVE").isEmpty)
        #expect(try await subjects(h, .allInboxes) == ["周报"])
    }

    @Test func plainSyncNeverMovesAnything() async throws {
        let (h, server, account) = try await synced([MessageSpec(subject: "a"), MessageSpec(subject: "b")])
        try await h.store.addSpamSender("sender@example.com", at: .now)
        await h.service.syncNow(account.id)
        #expect(server.log.allSatisfy { !$0.contains("MOVE") && !$0.contains("COPY") && !$0.contains("EXPUNGE") })
    }
}
