import Foundation
import Testing
@testable import MyMailCore

@Suite("邮件筛选")
struct FilterTests {
    let store: MailStore
    let a: Account
    let b: Account
    let day: TimeInterval = 86_400
    let start = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_765_000_000))

    init() async throws {
        store = try MailStore(directory: makeTempDirectory())
        a = try AccountDraft(email: "me@gmail.com", providerID: "gmail", host: "imap.gmail.com").validated()
        b = try AccountDraft(email: "me@qq.com", providerID: "qq", host: "imap.qq.com").validated()
        try await store.insertAccount(a)
        try await store.insertAccount(b)
        let pdf = BodyPartInfo(partID: "2", type: "application", subtype: "pdf", parameters: [:], contentID: nil,
                               encoding: "base64", size: 10, disposition: "attachment", filename: "a.pdf")
        func msg(_ uid: UInt32, _ subject: String, _ date: Date, seen: Bool = false, file: Bool = false) -> NewMessage {
            NewMessage(uid: uid, messageID: nil, date: date, fromName: "", fromAddress: "x@x.com", to: "me", cc: "", subject: subject,
                       seen: seen, size: 1, layout: MessageLayout(textParts: [], attachments: file ? [pdf] : []), contentType: "text/plain")
        }
        let inboxA = try await store.upsertFolder(accountID: a.id, role: .inbox, path: "INBOX", displayName: "")
        let inboxB = try await store.upsertFolder(accountID: b.id, role: .inbox, path: "INBOX", displayName: "")
        try await store.insertMessages(folderID: inboxA.id, [
            msg(1, "报销 第一天零点", start), msg(2, "报销 第一天末尾", start.addingTimeInterval(day - 0.001), seen: true, file: true),
            msg(3, "第二天零点", start.addingTimeInterval(day), file: true)])
        try await store.insertMessages(folderID: inboxB.id, [
            msg(1, "报销 前一天", start.addingTimeInterval(-0.001)), msg(2, "乙第一天", start.addingTimeInterval(3600), file: true)])
    }

    private func list(_ f: MailFilter, _ q: String = "", scope: Scope = .allInboxes, keeping: Int64? = nil) async throws -> [String] {
        try await store.page(scope: scope, query: q, offset: 0, limit: 50, filter: f, keeping: keeping).items.map(\.subject)
    }

    @Test func daysIncludeBothEndsInEitherOrder() async throws {
        var f = MailFilter()
        f.setDays(from: start.addingTimeInterval(5000), through: start.addingTimeInterval(100))
        #expect(try await list(f) == ["报销 第一天末尾", "乙第一天", "报销 第一天零点"])
        f.setDays(from: start.addingTimeInterval(day), through: start)
        #expect(try await list(f).count == 4)
        #expect(try await list(f, "报销") == ["报销 第一天末尾", "报销 第一天零点"])
    }

    @Test func conditionsCombineWithEachOtherAndKeywords() async throws {
        #expect(try await list(MailFilter(accountID: b.id)) == ["乙第一天", "报销 前一天"])
        #expect(try await list(MailFilter(attachmentsOnly: true)) == ["第二天零点", "报销 第一天末尾", "乙第一天"])
        #expect(try await list(MailFilter(unreadOnly: true, attachmentsOnly: true)) == ["第二天零点", "乙第一天"])
        #expect(try await list(MailFilter(accountID: a.id, unreadOnly: true), "报销") == ["报销 第一天零点"])
        #expect(MailFilter().isEmpty && !MailFilter(unreadOnly: true).isEmpty)
    }

    @Test func messageBeingReadStaysInUnread() async throws {
        let read = try #require(try await store.page(scope: .allInboxes, query: "第一天末尾", offset: 0, limit: 1).items.first)
        #expect(try await list(MailFilter(unreadOnly: true)).contains(read.subject) == false)
        #expect(try await list(MailFilter(unreadOnly: true), keeping: read.id).contains(read.subject))
        // It must still satisfy the other conditions.
        #expect(try await list(MailFilter(accountID: b.id, unreadOnly: true), keeping: read.id).contains(read.subject) == false)
    }

    @Test func unreadIDsAndPinsFollowTheFilter() async throws {
        #expect(try await store.unreadIDs(scope: .allInboxes, query: "", filter: MailFilter(accountID: a.id)).count == 2)
        #expect(try await store.unreadIDs(scope: .allInboxes, query: "", filter: MailFilter(attachmentsOnly: true)).count == 2)
        let id = try #require(try await store.page(scope: .allInboxes, query: "前一天", offset: 0, limit: 1).items.first?.id)
        try await store.setPinned(id, true)
        let page = try await store.page(scope: .allInboxes, query: "", offset: 0, limit: 1, filter: MailFilter(accountID: a.id))
        #expect(page.pinnedCount == 0 && page.hasMore)
        #expect(try await store.page(scope: .allInboxes, query: "", offset: 0, limit: 50, filter: MailFilter(accountID: b.id)).pinnedCount == 1)
    }
}
