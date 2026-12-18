import Foundation
import Testing
@testable import MyMailCore

struct AttentionSyncTests {
    func eventually(_ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while try await !condition() {
            try #require(ContinuousClock.now < deadline, "条件未在 5 秒内完成")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func twentyIdleArrivalsAndTenWakeCyclesKeepOneListener() async throws {
        let server = FakeIMAPServer()
        let harness = try ServiceHarness(server)
        let a = try await harness.addAccount(server)
        await harness.service.startAutoRefresh()
        await harness.service.syncNow(a.id)
        try await eventually { server.activeIdleCount == 1 }
        var times: [Duration] = []
        for n in 1...20 {
            let start = ContinuousClock.now
            server.addMessage(MessageSpec(subject: "即时 \(n)"))
            try await eventually { try await harness.inboxPage().count == n }
            times.append(ContinuousClock.now - start)
            #expect(server.activeIdleCount <= 1)
        }
        times.sort()
        print("模拟 IDLE 20 封到列表 p95: \(times[18])")
        #expect(times[18] < .seconds(5))
        for _ in 0..<10 {
            await harness.service.suspendReception()
            #expect(server.activeIdleCount == 0)
            await harness.service.resumeReception()
            try await eventually { server.activeIdleCount == 1 }
        }
        await harness.service.removeAccount(a.id)
        #expect(server.activeIdleCount == 0)
        await harness.service.stopReception()
    }

    @Test func unsupportedServerFallsBackAndManualRefreshWorks() async throws {
        let server = FakeIMAPServer(options: .init(style: .icloud))
        let h = try ServiceHarness(server)
        let a = try await h.addAccount(server, provider: "icloud", host: "imap.mail.me.com")
        await h.service.startAutoRefresh()
        await h.service.syncNow(a.id)
        try await eventually { await h.service.status(a.id).reception.contains("不支持") }
        #expect(server.activeIdleCount == 0)
        server.addMessage(MessageSpec(subject: "轮询收信"))
        await h.service.syncNow(a.id)
        #expect(try await h.inboxPage().count == 1)
        await h.service.stopReception()
    }

    @Test func firstHistoryIsQuietResetIsQuietAndMovedPinsStayPinned() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 650)
        let h = try ServiceHarness(server)
        let a = try await h.addAccount(server)
        try await h.service.setNotificationDelivery(true)
        await h.service.syncNow(a.id)
        #expect(try await h.service.takeNotifications().isEmpty)
        server.addMessage(MessageSpec(subject: "唯一新信", fromAddress: "pin@example.com"))
        await h.service.syncNow(a.id)
        #expect(try await h.service.takeNotifications().first?.count == 1)
        let original = try #require(try await h.inboxPage().first { $0.subject == "唯一新信" })
        try await h.service.setPinned(original.id, true)
        try await h.service.markSpam(original.id)
        await h.service.syncNow(a.id)
        let junk = try #require(try await h.store.page(scope: .other(a.id), query: "", offset: 0, limit: 20).items.first)
        #expect(junk.pinnedAt != nil)
        try await h.service.markNotSpam(junk.id)
        await h.service.syncNow(a.id)
        let restored = try #require(try await h.inboxPage().first { $0.subject == "唯一新信" })
        #expect(restored.pinnedAt == junk.pinnedAt)
        #expect(try await h.store.takeNotifications(now: Date().addingTimeInterval(40)).isEmpty)
        server.changeUIDValidity()
        await h.service.syncNow(a.id)
        #expect(try await h.service.takeNotifications().isEmpty)
        #expect(try await h.inboxPage().allSatisfy { $0.pinnedAt == nil })
    }

    @Test func pendingNotificationsRecheckReadAndSpamBeforeClaiming() async throws {
        let server = FakeIMAPServer(), h = try ServiceHarness(FakeIMAPServer())
        let a = try await h.addAccount(server)
        var f = try await h.folder(a, .inbox)
        f.uidValidity = 1
        try await h.store.saveFolderState(f)
        try await h.store.setNotificationDelivery(true)
        try await h.store.establishArrivalBaseline(f)
        let rows = (1...20).map { NewMessage(uid: UInt32($0), messageID: nil, date: Date(), fromName: "", fromAddress: "sender\($0)@example.com", to: a.email, cc: "", subject: "测试", seen: false, size: 1, layout: nil, contentType: "text/plain") }
        try await h.store.insertArrivals(folder: f, messages: rows)
        let ids = try await h.store.idsForUIDs(folderID: f.id, [1])
        await h.service.setSeen(try #require(ids[1]), true)
        try await h.store.addSpamSender("sender2@example.com", at: Date())
        let batches = try await h.store.takeNotifications(now: Date())
        #expect(batches.count == 1)
        #expect(batches.first?.count == 18)
        #expect(batches.first?.message == nil)
    }
}
