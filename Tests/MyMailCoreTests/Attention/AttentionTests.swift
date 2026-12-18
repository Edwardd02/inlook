import Foundation
import Testing
@testable import MyMailCore

struct AttentionTests {
    @Test func pinsSurviveRestartRespectScopeAndDoNotChangeReadState() async throws {
        let h = try ServiceHarness(FakeIMAPServer())
        let a = try await h.addAccount(FakeIMAPServer())
        let folder = try await h.folder(a, .inbox)
        try await h.store.insertMessages(folderID: folder.id, (1...230).map {
            NewMessage(uid: UInt32($0), messageID: nil, date: Date(timeIntervalSince1970: Double($0)), fromName: "联系人", fromAddress: "person@example.com", to: a.email, cc: "", subject: "邮件 \($0)", seen: false, size: 10, layout: nil, contentType: "text/plain")
        })
        let ids = try await h.store.idsForUIDs(folderID: folder.id, [1, 2])
        let first = try #require(ids[1]), second = try #require(ids[2])
        try await h.store.setPinned(first, true, at: Date(timeIntervalSince1970: 10))
        try await h.store.setPinned(second, true, at: Date(timeIntervalSince1970: 11))
        let reopened = try MailStore(directory: h.directory)
        let page = try await reopened.page(scope: .allInboxes, query: "", offset: 0, limit: 10)
        #expect(page.items.prefix(2).map(\.id) == [second, first])
        #expect(page.pinnedCount == 2)
        #expect(page.items.first?.seen == false)
        let collapsed = try await reopened.page(scope: .allInboxes, query: "", offset: 0, limit: 10, excludingPinned: true)
        #expect(!collapsed.items.contains { $0.pinnedAt != nil })
        #expect(collapsed.pinnedCount == 2)
        #expect(try await reopened.page(scope: .allInboxes, query: "邮件 230", offset: 0, limit: 10).pinnedCount == 0)
        try await reopened.resetFolder(id: folder.id, uidValidity: 999)
        #expect(try await reopened.page(scope: .allInboxes, query: "", offset: 0, limit: 10).pinnedCount == 0)
    }

    @Test func moreThanOnePageOfPinsDoesNotHideOrDuplicateNormalMail() async throws {
        let server = FakeIMAPServer()
        server.addMessages(count: 260)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        let originals = try await h.inboxPage()
        for (index, item) in originals.prefix(220).enumerated() {
            try await h.store.setPinned(item.id, true, at: Date(timeIntervalSince1970: Double(index)))
        }
        let first = try await h.store.page(scope: .allInboxes, query: "", offset: 0, limit: 200)
        let next = try await h.store.page(scope: .allInboxes, query: "", offset: 200, limit: 200)
        #expect(first.items.count == 200)
        #expect(first.items.allSatisfy { $0.pinnedAt != nil })
        #expect(next.items.count == 60)
        #expect(Set((first.items + next.items).map(\.id)).count == 260)
        let folded = try await h.store.page(scope: .allInboxes, query: "", offset: 0, limit: 200, excludingPinned: true)
        #expect(folded.items.count == 40)
        #expect(folded.pinnedCount == 220)
        #expect(!folded.hasMore)
    }

    @Test func notificationBaselinePersistsAndOnlyQueuesNewUnreadPrimary() async throws {
        let h = try ServiceHarness(FakeIMAPServer())
        let a = try await h.addAccount(FakeIMAPServer())
        var f = try await h.folder(a, .inbox)
        f.uidValidity = 5; f.maxUID = 100
        try await h.store.saveFolderState(f)
        try await h.store.setNotificationDelivery(true)
        try await h.store.establishArrivalBaseline(f)
        func mail(_ uid: UInt32, seen: Bool = false) -> NewMessage {
            NewMessage(uid: uid, messageID: nil, date: Date(), fromName: "私密发件人", fromAddress: "sender@example.com", to: a.email, cc: "", subject: "私密主题", seen: seen, size: 1, layout: nil, contentType: "text/plain")
        }
        try await h.store.insertArrivals(folder: f, messages: [mail(90), mail(101), mail(102, seen: true)])
        let reopened = try MailStore(directory: h.directory)
        let batches = try await reopened.takeNotifications(now: Date(timeIntervalSince1970: 100))
        #expect(batches.count == 1)
        #expect(batches.first?.count == 1)
        #expect(batches.first?.message?.uid == 101)
        #expect(try await reopened.takeNotifications(now: Date(timeIntervalSince1970: 101)).isEmpty)
        try await reopened.insertArrivals(folder: f, messages: [mail(101), mail(103)])
        #expect(try await reopened.takeNotifications(now: Date(timeIntervalSince1970: 110)).isEmpty)
        #expect(try await reopened.takeNotifications(now: Date(timeIntervalSince1970: 131)).first?.count == 1)
        try await reopened.setNotificationDelivery(false)
        try await reopened.insertArrivals(folder: f, messages: [mail(104)])
        try await reopened.setNotificationDelivery(true)
        #expect(try await reopened.takeNotifications(now: Date(timeIntervalSince1970: 200)).isEmpty)
    }
}
