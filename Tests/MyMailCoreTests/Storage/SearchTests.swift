import Foundation
import Testing
@testable import MyMailCore

@Suite("搜索")
struct SearchTests {
    struct World {
        let store: MailStore
        let acc1: Account
        let acc2: Account
        var ids: [String: Int64] = [:]
    }

    /// Two accounts; account 1 has an inbox and a sent folder.
    private func world() async throws -> World {
        let store = try MailStore(directory: makeTempDirectory())
        let acc1 = try AccountDraft(email: "me@gmail.com", providerID: "gmail", host: "imap.gmail.com").validated()
        let acc2 = try AccountDraft(email: "me@qq.com", providerID: "qq", host: "imap.qq.com").validated()
        try await store.insertAccount(acc1)
        try await store.insertAccount(acc2)
        let inbox1 = try await store.upsertFolder(accountID: acc1.id, role: .inbox, path: "INBOX", displayName: "收件箱")
        let sent1 = try await store.upsertFolder(accountID: acc1.id, role: .sent, path: "Sent", displayName: "已发送")
        let inbox2 = try await store.upsertFolder(accountID: acc2.id, role: .inbox, path: "INBOX", displayName: "收件箱")
        var w = World(store: store, acc1: acc1, acc2: acc2)
        let base = Date(timeIntervalSince1970: 1_765_000_000)
        let budget = BodyPartInfo(partID: "2", type: "application", subtype: "vnd.ms-excel", parameters: [:], contentID: nil,
                                  encoding: "base64", size: 100, disposition: "attachment", filename: "季度预算.xlsx")
        let rows: [(String, Int64, UInt32, String, String, String, [BodyPartInfo])] = [
            ("365", inbox1.id, 1, "Microsoft365 账单", "Billing", "本月费用已扣款", []),
            ("reimburse", inbox1.id, 2, "报销流程", "财务部", "请提交报销单和发票", []),
            ("report", inbox1.id, 3, "Weekly Report", "Alice", "The QUARTERLY numbers are in", []),
            ("meeting", inbox1.id, 4, "会议", "张三", "无关内容", [budget]),
            ("sent", sent1.id, 1, "报销确认", "Me", "已经提交", []),
            ("other", inbox2.id, 1, "报销问题", "李四", "QQ 邮箱里的一封信", []),
        ]
        for (i, r) in rows.enumerated() {
            let m = NewMessage(uid: r.2, messageID: nil, date: base.addingTimeInterval(Double(i) * 60), fromName: r.4,
                               fromAddress: "\(r.0)@example.com", to: "me@example.com", cc: "", subject: r.3, seen: false,
                               size: 100, layout: MessageLayout(textParts: [], attachments: r.6), contentType: "text/plain")
            try await store.insertMessages(folderID: r.1, [m])
            let id = try await store.page(scope: .allInboxes, query: "", offset: 0, limit: 100).items.first?.id
            let anyID = try #require(try await store.rawID(folderID: r.1, uid: r.2) ?? id)
            try await store.saveText(messageID: anyID, text: r.5, html: nil, state: .complete)
            w.ids[r.0] = anyID
        }
        return w
    }

    private func search(_ w: World, _ q: String, scope: Scope = .allInboxes) async throws -> (keys: Set<String>, note: String?) {
        let page = try await w.store.page(scope: scope, query: q, offset: 0, limit: 100)
        let reverse = Dictionary(uniqueKeysWithValues: w.ids.map { ($0.value, $0.key) })
        return (Set(page.items.compactMap { reverse[$0.id] }), page.searchNote)
    }

    @Test func substringOfAWord() async throws {
        let w = try await world()
        #expect(try await search(w, "365").keys == ["365"])
    }

    @Test func twoChineseCharacters() async throws {
        let w = try await world()
        let r = try await search(w, "报销")
        #expect(r.keys == ["reimburse", "other"]) // 收件箱范围：不含已发送
        #expect(r.note == nil)
    }

    @Test func threeOrMoreChineseCharacters() async throws {
        let w = try await world()
        #expect(try await search(w, "报销单").keys == ["reimburse"]) // 只在正文中
    }

    @Test func allTermsMustMatch() async throws {
        let w = try await world()
        #expect(try await search(w, "报销 发票").keys == ["reimburse"])
        #expect(try await search(w, "报销   李四").keys == ["other"])
    }

    @Test func englishIsCaseInsensitive() async throws {
        let w = try await world()
        #expect(try await search(w, "quarterly").keys == ["report"])
        #expect(try await search(w, "WEEKLY").keys == ["report"])
    }

    @Test func shortLatinTermsSearchPeopleAndSubjectWithANote() async throws {
        let w = try await world()
        let r = try await search(w, "Al")
        #expect(r.keys == ["report"])
        #expect(r.note?.contains("关键词较短") == true)
    }

    @Test func singleCharacter() async throws {
        let w = try await world()
        let r = try await search(w, "会")
        #expect(r.keys == ["meeting"])
        #expect(r.note != nil)
    }

    @Test func scopeFollowsTheSelectedFolder() async throws {
        let w = try await world()
        #expect(try await search(w, "报销", scope: .folder(w.acc1.id, .sent)).keys == ["sent"])
        #expect(try await search(w, "报销", scope: .folder(w.acc2.id, .inbox)).keys == ["other"])
    }

    @Test func attachmentNamesAreSearchable() async throws {
        let w = try await world()
        #expect(try await search(w, "季度预算").keys == ["meeting"])
    }

    @Test func emptyQueryListsEverything() async throws {
        let w = try await world()
        #expect(try await search(w, "  ").keys.count == 5)
    }

    @Test func deletedMessagesDisappear() async throws {
        let w = try await world()
        let inbox = try #require(try await w.store.folders(accountID: w.acc1.id).first { $0.role == .inbox })
        try await w.store.deleteMessages(folderID: inbox.id, uids: [2])
        #expect(try await search(w, "报销单").keys.isEmpty)
    }

    @Test func specialCharactersAreHarmless() async throws {
        let w = try await world()
        for q in ["\"", "%", "_", "\\", "a\"b", "OR", "NEAR(", "*", "报\"销"] {
            _ = try await search(w, q)
        }
    }
}
