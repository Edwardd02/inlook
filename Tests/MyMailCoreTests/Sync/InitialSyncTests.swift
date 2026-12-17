import Testing
@testable import MyMailCore

@Suite("首次同步")
struct InitialSyncTests {
    @Test func newestTwoHundredHeadersFirst() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 250)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)

        let firstHeaderFetch = try #require(server.commands("FETCH").first)
        #expect(firstHeaderFetch.hasPrefix("FETCH 51:250 (UID FLAGS INTERNALDATE RFC822.SIZE BODYSTRUCTURE BODY.PEEK[HEADER.FIELDS"))
        let newest = try await h.inboxPage(limit: 1)
        #expect(newest.first?.subject == "Message 250")
        #expect(try await h.store.messageCount(folderID: h.folder(account, .inbox).id) >= 200)
    }

    @Test func textIsDownloadedInBatchesOfFifty() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 120) { MessageSpec(subject: "M\($0)", text: "正文 \($0)") }
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)

        let textFetches = server.commands("UID FETCH").filter { $0.contains("BODY.PEEK[1]<0.524288>") }
        #expect(!textFetches.isEmpty)
        for cmd in textFetches {
            let set = String(cmd.split(separator: " ")[2])
            #expect(FakeIMAPServer.parseSet(set, max: 1000).count <= 50)
        }
        let inbox = try await h.folder(account, .inbox)
        #expect(try await h.store.messagesNeedingText(folderID: inbox.id, limit: 500).isEmpty)
        #expect(try await h.inboxPage(limit: 1).first?.snippet == "正文 120")
    }

    @Test func longTextIsTruncated() async throws {
        let server = FakeIMAPServer()
        server.addMessage(MessageSpec(subject: "大邮件", text: String(repeating: "长", count: 300_000)))
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        let item = try #require(try await h.inboxPage().first)
        #expect(try await h.store.message(id: item.id)?.bodyState == .truncated)
        #expect(item.snippet.hasPrefix("长长长"))
    }

    @Test func brokenStructureFallsBackToWholeMessage() async throws {
        let server = FakeIMAPServer()
        server.addMessage(MessageSpec(subject: "结构异常", text: "仍然可以读到", brokenStructure: true))
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        #expect(server.commands("UID FETCH").contains { $0.contains("BODY.PEEK[]") })
        let item = try #require(try await h.inboxPage().first)
        #expect(try await h.store.message(id: item.id)?.bodyState == .complete)
        #expect(item.snippet == "仍然可以读到")
    }

    @Test func folderPhases() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 10)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        let inbox = try await h.folder(account, .inbox)
        #expect(inbox.phase == .complete)
        #expect(inbox.maxUID == 10)
        #expect(inbox.uidValidity == 1000)
    }

    @Test func sentFolderIsSyncedToo() async throws {
        let server = FakeIMAPServer()
        server.addMessage(to: server.sentPath, MessageSpec(subject: "我发出的", to: "boss@example.com", seen: true))
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        let sent = try await h.store.page(scope: .folder(account.id, .sent), query: "", offset: 0, limit: 10).items
        #expect(sent.map(\.subject) == ["我发出的"])
        #expect(sent.first?.toDisplay == "boss@example.com")
    }

    @Test func emitsMessagesChanged() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 3)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        async let event = firstEvent(h.service) {
            if case .messagesChanged(let id) = $0 { return id == account.id }
            return false
        }
        await h.service.syncNow(account.id)
        #expect(await event != nil)
    }
}
