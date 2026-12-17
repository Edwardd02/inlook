import Testing
@testable import MyMailCore

@Suite("历史回填")
struct BackfillTests {
    @Test func everythingArrivesNewestFirstInBatches() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 650)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)

        let inbox = try await h.folder(account, .inbox)
        #expect(try await h.store.messageCount(folderID: inbox.id) == 650)
        #expect(inbox.phase == .complete)
        #expect(inbox.oldestSyncedUID == 1)
        #expect(try await h.store.messagesNeedingText(folderID: inbox.id, limit: 1000).isEmpty)

        let headerFetches = server.commands("UID FETCH").filter { $0.contains("BODYSTRUCTURE") }
        for cmd in headerFetches {
            let set = String(cmd.split(separator: " ")[2])
            #expect(FakeIMAPServer.parseSet(set, max: 10_000).count <= 500)
        }
        // the newest 200 came by sequence number; the remaining 450 fit in one backfill batch
        let order = headerFetches.map { String($0.split(separator: " ")[2]) }
        #expect(order.first == "1:450")
    }

    @Test func resumesFromCheckpointAfterInterruption() async throws {
        var o = FakeIMAPServer.Options()
        o.dropOnMatch = "BODYSTRUCTURE"
        o.dropAfterMatches = 2 // head (1) and first backfill batch (2) succeed; the second batch drops
        let server = FakeIMAPServer(options: o)
        server.addMessages(count: 1200)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)

        var inbox = try await h.folder(account, .inbox)
        #expect(inbox.phase == .backfilling)
        #expect(inbox.oldestSyncedUID == 501)
        #expect(try await h.store.messageCount(folderID: inbox.id) == 700)
        if case .failed(.connectionLost) = await h.service.status(account.id).state {} else {
            Issue.record("断线应显示为连接中断")
        }

        await h.service.syncNow(account.id)
        inbox = try await h.folder(account, .inbox)
        #expect(inbox.phase == .complete)
        #expect(try await h.store.messageCount(folderID: inbox.id) == 1200)
        #expect(server.commands("UID FETCH 501:1000 (UID FLAGS INTERNALDATE").count == 1) // not fetched again
        #expect(await h.service.status(account.id).lastSuccess != nil)
    }

    @Test func reportsProgress() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 300)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        async let done = firstEvent(h.service) {
            if case .backfillProgress(let id, .inbox, let synced, let total) = $0 {
                return id == account.id && synced == 300 && total == 300
            }
            return false
        }
        await h.service.syncNow(account.id)
        #expect(await done != nil)
    }
}

extension BackfillTests {
    @Test func interruptedLastTextBatchIsFullyResumed() async throws {
        var options = FakeIMAPServer.Options()
        options.dropOnMatch = "BODY.PEEK[1]<"
        options.dropAfterMatches = 4
        let server = FakeIMAPServer(options: options)
        server.addMessages(count: 650)
        let h = try ServiceHarness(server)
        let a = try await h.addAccount(server)
        await h.service.syncNow(a.id)
        let f = try await h.folder(a, .inbox)
        #expect(f.phase == .backfilling)
        #expect(try await h.store.messagesNeedingText(folderID: f.id, limit: 500).count == 450)
        await h.service.syncNow(a.id)
        #expect(try await h.folder(a, .inbox).phase == .complete)
        #expect(try await h.store.messagesNeedingText(folderID: f.id, limit: 1).isEmpty)
    }

    @Test func startupChecksOldDeletionsEvenAfterQuickRestart() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 1002)
        let h = try ServiceHarness(server)
        let a = try await h.addAccount(server)
        await h.service.syncNow(a.id)
        server.remove(uid: 1)
        let restarted = try MailService(directory: h.directory, environment: h.service.env)
        await restarted.syncNow(a.id)
        let f = try await h.folder(a, .inbox)
        #expect(try await h.store.rawID(folderID: f.id, uid: 1) == nil)
    }
}
