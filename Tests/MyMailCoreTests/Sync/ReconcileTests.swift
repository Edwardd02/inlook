import Foundation
import Testing
@testable import MyMailCore

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_765_000_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

@Suite("已读状态与删除的核对")
struct ReconcileTests {
    private func synced(_ count: Int, options: FakeIMAPServer.Options = .init(), clock: Clock = Clock())
        async throws -> (ServiceHarness, FakeIMAPServer, Account) {
        let server = FakeIMAPServer(options: options)
        server.addMessages(count: count)
        let h = try ServiceHarness(server, now: { clock.now })
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        return (h, server, account)
    }

    private func seen(_ h: ServiceHarness, uid: UInt32, _ account: Account) async throws -> Bool? {
        let inbox = try await h.folder(account, .inbox)
        guard let id = try await h.store.rawID(folderID: inbox.id, uid: uid) else { return nil }
        return try await h.store.message(id: id)?.summary.seen
    }

    @Test func readElsewhereShowsAsRead() async throws {
        let (h, server, account) = try await synced(10)
        server.setSeen(uid: 3, true)
        await h.service.syncNow(account.id)
        #expect(try await seen(h, uid: 3, account) == true)
        #expect(try await seen(h, uid: 4, account) == false)
    }

    @Test func recentDeletionDisappearsAtNextSync() async throws {
        let (h, server, account) = try await synced(10)
        server.remove(uid: 4)
        await h.service.syncNow(account.id)
        #expect(try await seen(h, uid: 4, account) == nil)
        #expect(try await h.store.messageCount(folderID: h.folder(account, .inbox).id) == 9)
    }

    @Test func olderDeletionWaitsForTheHourlyFullCheck() async throws {
        let clock = Clock()
        let (h, server, account) = try await synced(1200, clock: clock)
        server.remove(uid: 5) // outside the newest-1000 window
        clock.advance(600)
        await h.service.syncNow(account.id)
        #expect(try await seen(h, uid: 5, account) != nil)
        clock.advance(3600)
        await h.service.syncNow(account.id)
        #expect(try await seen(h, uid: 5, account) == nil)
        #expect(server.commands("UID SEARCH ALL").count >= 2)
    }

    @Test func failureDuringCheckDeletesNothing() async throws {
        let clock = Clock()
        let (h, server, account) = try await synced(10, clock: clock)
        server.remove(uid: 2)
        server.remove(uid: 7)
        var o = server.options
        o.dropOnMatch = "SEARCH"
        server.options = o
        clock.advance(7200)
        await h.service.syncNow(account.id)
        #expect(try await h.store.messageCount(folderID: h.folder(account, .inbox).id) == 10)
        if case .failed = await h.service.status(account.id).state {} else { Issue.record("应显示同步失败") }
    }

    @Test func condstoreAsksOnlyForChanges() async throws {
        var o = FakeIMAPServer.Options()
        o.condstore = true
        let clock = Clock()
        let (h, server, account) = try await synced(10, options: o, clock: clock)
        server.setSeen(uid: 2, true)
        clock.advance(60)
        await h.service.syncNow(account.id)
        #expect(server.commands("UID FETCH").contains { $0.contains("CHANGEDSINCE") })
        #expect(try await seen(h, uid: 2, account) == true)
    }

    @Test func mailboxResetIsResynced() async throws {
        let (h, server, account) = try await synced(5)
        server.changeUIDValidity()
        server.addMessage(MessageSpec(subject: "重置后"))
        await h.service.syncNow(account.id)
        let inbox = try await h.folder(account, .inbox)
        #expect(inbox.uidValidity == 1001)
        #expect(try await h.store.messageCount(folderID: inbox.id) == 6)
    }
}

extension ReconcileTests {
    @Test func recentDeletionNeedsSuccessfulFullSearch() async throws {
        let (h, server, account) = try await synced(3)
        server.remove(uid: 1)
        server.options = .init(dropOnMatch: "UID SEARCH ALL")
        await h.service.syncNow(account.id)
        #expect(try await h.inboxPage().count == 3)
        await h.service.syncNow(account.id)
        #expect(try await h.inboxPage().count == 2)
    }

    @Test func failureDuringFullFlagFetchDoesNotPurgeMessages() async throws {
        let clock = Clock()
        let (h, server, account) = try await synced(3, clock: clock)
        server.remove(uid: 1)
        server.options = .init(dropOnMatch: "UID FETCH 2:3 (UID FLAGS)")
        clock.advance(3601)
        await h.service.syncNow(account.id)
        #expect(try await h.inboxPage().count == 3)
    }

    @Test func automaticRefreshFindsMailWithoutManualSync() async throws {
        let server = FakeIMAPServer()
        let service = try MailService(directory: makeTempDirectory(), environment: MailEnvironment(
            transportFactory: server.transportFactory(), credentials: InMemoryCredentialStore(),
            availableDiskBytes: { _ in Int64.max }, pollInterval: .milliseconds(80)))
        let account = try await service.addAccount(AccountDraft(email: server.options.username, providerID: "gmail", host: "imap.gmail.com"),
                                                   password: server.options.password, startSync: false)
        server.addMessage(MessageSpec())
        await service.startAutoRefresh()
        await service.startAutoRefresh()
        let update = await firstEvent(service) {
            if case .messagesChanged(let id) = $0 { return id == account.id }
            return false
        }
        #expect(update != nil)
        #expect(await service.unreadCounts().total == 1)
    }
}
