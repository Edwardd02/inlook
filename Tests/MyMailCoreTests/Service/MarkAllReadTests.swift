import Testing
@testable import MyMailCore

@Suite("全部标为已读")
struct MarkAllReadTests {
    private func synced(_ specs: [MessageSpec], options: FakeIMAPServer.Options = .init())
        async throws -> (ServiceHarness, FakeIMAPServer, Account) {
        let server = FakeIMAPServer(options: options)
        for s in specs { server.addMessage(s) }
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        return (h, server, account)
    }

    @Test func countFollowsViewAndSearch() async throws {
        let specs = (1...4).map { MessageSpec(subject: "周报 \($0)") } + (1...2).map { MessageSpec(subject: "会议 \($0)") }
            + [MessageSpec(subject: "会议 已读", seen: true)]
        let (h, _, _) = try await synced(specs)
        #expect(await h.service.unreadIDs(in: .allInboxes, matching: "").count == 6)
        #expect(await h.service.unreadIDs(in: .allInboxes, matching: "会议").count == 2)
        #expect(await h.service.unreadIDs(in: .other(nil), matching: "").isEmpty)
    }

    @Test func marksLocallyAtOnceAndWritesBackInBatches() async throws {
        let (h, server, _) = try await synced((1...1200).map { MessageSpec(subject: "M\($0)") })
        let n = await h.service.markAllRead(in: .allInboxes, matching: "")
        #expect(n == 1200)
        #expect(await h.service.unreadCounts().total == 0) // local, before the server write finishes
        await h.service.flushPendingWrites()
        #expect(server.uids().allSatisfy { server.isSeen(uid: $0) })
        let stores = server.commands("UID STORE").filter { $0.contains(#"+FLAGS.SILENT (\Seen)"#) }
        #expect(stores.count >= 2)
        for cmd in stores {
            #expect(FakeIMAPServer.parseSet(String(cmd.split(separator: " ")[2]), max: 10_000).count <= 1000)
        }
    }

    @Test func onlySearchResultsAreMarked() async throws {
        let (h, server, _) = try await synced([MessageSpec(subject: "发票 A"), MessageSpec(subject: "周报 B")])
        #expect(await h.service.markAllRead(in: .allInboxes, matching: "发票") == 1)
        await h.service.flushPendingWrites()
        #expect(try await h.inboxPage().filter { !$0.seen }.map(\.subject) == ["周报 B"])
        #expect(server.uids().filter { server.isSeen(uid: $0) }.count == 1)
    }

    @Test func failedWriteIsRetriedAndNeverReverted() async throws {
        let (h, server, account) = try await synced((1...5).map { MessageSpec(subject: "M\($0)") })
        var o = server.options
        o.dropOnMatch = "UID STORE"
        server.options = o
        _ = await h.service.markAllRead(in: .allInboxes, matching: "")
        await h.service.flushPendingWrites()       // fails: connection dropped
        #expect(!server.isSeen(uid: 1))
        await h.service.syncNow(account.id)       // flags on server still unread: must not flip back
        #expect(try await h.inboxPage().allSatisfy(\.seen))
        #expect(server.uids().allSatisfy { server.isSeen(uid: $0) })
    }

    @Test func nothingToMark() async throws {
        let (h, server, _) = try await synced([MessageSpec(seen: true)])
        #expect(await h.service.markAllRead(in: .allInboxes, matching: "") == 0)
        await h.service.flushPendingWrites()
        #expect(server.commands("UID STORE").isEmpty)
    }
}
