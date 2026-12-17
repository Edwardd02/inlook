import Foundation
import Testing
@testable import MyMailCore

@Suite("主要/其它分拣")
struct TriageTests {
    struct World {
        let store: MailStore
        let account: Account
        let other: Account
    }

    private func world() async throws -> World {
        let store = try MailStore(directory: makeTempDirectory())
        let a = try AccountDraft(email: "me@gmail.com", providerID: "gmail", host: "imap.gmail.com").validated()
        let b = try AccountDraft(email: "me@qq.com", providerID: "qq", host: "imap.qq.com").validated()
        try await store.insertAccount(a)
        try await store.insertAccount(b)
        let inbox = try await store.upsertFolder(accountID: a.id, role: .inbox, path: "INBOX", displayName: "收件箱")
        let junk = try await store.upsertFolder(accountID: a.id, role: .junk, path: "[Gmail]/Spam", displayName: "Spam")
        let inboxB = try await store.upsertFolder(accountID: b.id, role: .inbox, path: "INBOX", displayName: "收件箱")
        func msg(_ uid: UInt32, _ subject: String, from: String) -> NewMessage {
            NewMessage(uid: uid, messageID: nil, date: Date(timeIntervalSince1970: 1_765_000_000 + Double(uid)), fromName: "",
                       fromAddress: from, to: "me", cc: "", subject: subject, seen: false, size: 1,
                       layout: MessageLayout(textParts: [], attachments: []), contentType: "text/plain")
        }
        try await store.insertMessages(folderID: inbox.id, [msg(1, "朋友来信", from: "friend@x.com"),
                                                            msg(2, "同事报销", from: "colleague@x.com"),
                                                            msg(3, "促销报销券", from: " Promo@Shop.COM ")])
        try await store.insertMessages(folderID: junk.id, [msg(1, "中奖通知", from: "lottery@scam.example")])
        try await store.insertMessages(folderID: inboxB.id, [msg(1, "促销二号", from: "promo@shop.com")])
        return World(store: store, account: a, other: b)
    }

    private func subjects(_ w: World, _ scope: Scope, _ q: String = "") async throws -> Set<String> {
        Set(try await w.store.page(scope: scope, query: q, offset: 0, limit: 100).items.map(\.subject))
    }

    @Test func junkFolderIsOtherNotPrimary() async throws {
        let w = try await world()
        #expect(try await subjects(w, .allInboxes) == ["朋友来信", "同事报销", "促销报销券", "促销二号"])
        #expect(try await subjects(w, .other(nil)) == ["中奖通知"])
        #expect(try await subjects(w, .other(w.other.id)).isEmpty)
    }

    @Test func spamSenderMovesMailToOtherAcrossAccountsIgnoringCase() async throws {
        let w = try await world()
        try await w.store.addSpamSender("PROMO@shop.com", at: Date())
        #expect(try await subjects(w, .allInboxes) == ["朋友来信", "同事报销"])
        #expect(try await subjects(w, .other(nil)) == ["中奖通知", "促销报销券", "促销二号"])
        #expect(try await subjects(w, .folder(w.account.id, .inbox)) == ["朋友来信", "同事报销"])
        #expect(try await subjects(w, .other(w.other.id)) == ["促销二号"])
        #expect(try await w.store.spamSenders().map(\.address) == ["promo@shop.com"])
    }

    @Test func searchFollowsTheTab() async throws {
        let w = try await world()
        try await w.store.addSpamSender("promo@shop.com", at: Date())
        #expect(try await subjects(w, .allInboxes, "报销") == ["同事报销"])
        #expect(try await subjects(w, .other(nil), "报销") == ["促销报销券"])
    }

    @Test func unreadCountsAreSplit() async throws {
        let w = try await world()
        try await w.store.addSpamSender("promo@shop.com", at: Date())
        let c = try await w.store.unreadCounts()
        #expect(c.total == 2 && c.byAccount[w.account.id] == 2 && c.byAccount[w.other.id] == nil)
        #expect(c.other == 3 && c.otherByAccount[w.account.id] == 2 && c.otherByAccount[w.other.id] == 1)
    }

    @Test func removingTheSenderRestoresPrimary() async throws {
        let w = try await world()
        try await w.store.addSpamSender("promo@shop.com", at: Date())
        try await w.store.removeSpamSender(" Promo@Shop.com")
        #expect(try await subjects(w, .allInboxes).count == 4)
        #expect(try await w.store.spamSenders().isEmpty)
    }
}
