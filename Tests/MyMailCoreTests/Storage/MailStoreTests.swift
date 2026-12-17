import Foundation
import Testing
@testable import MyMailCore

@Suite("存储读写")
struct MailStoreTests {
    private func setUp() async throws -> (MailStore, Account, FolderState) {
        let store = try MailStore(directory: makeTempDirectory())
        let account = try AccountDraft(email: "me@gmail.com", providerID: "gmail", host: "imap.gmail.com").validated()
        try await store.insertAccount(account)
        let folder = try await store.upsertFolder(accountID: account.id, role: .inbox, path: "INBOX", displayName: "收件箱")
        return (store, account, folder)
    }

    private let pdfLayout = MessageLayout(
        textParts: [BodyPartInfo(partID: "1", type: "text", subtype: "plain", parameters: ["charset": "utf-8"], contentID: nil, encoding: "base64", size: 10, disposition: nil, filename: nil)],
        attachments: [
            BodyPartInfo(partID: "2", type: "application", subtype: "pdf", parameters: [:], contentID: nil, encoding: "base64", size: 4000, disposition: "attachment", filename: "发票.pdf"),
            BodyPartInfo(partID: "3", type: "image", subtype: "png", parameters: [:], contentID: "logo@x", encoding: "base64", size: 400, disposition: "inline", filename: "logo.png"),
        ])

    @Test func insertIsIdempotentPerFolderAndUID() async throws {
        let (store, _, folder) = try await setUp()
        #expect(try await store.insertMessages(folderID: folder.id, [.sample(uid: 5)]) == 1)
        #expect(try await store.insertMessages(folderID: folder.id, [.sample(uid: 5)]) == 0)
        #expect(try await store.messageCount(folderID: folder.id) == 1)
    }

    @Test func bodyIsCompressedAndRoundTrips() async throws {
        let (store, _, folder) = try await setUp()
        try await store.insertMessages(folderID: folder.id, [.sample(uid: 1)])
        let id = try #require(try await store.messagesNeedingText(folderID: folder.id, limit: 1).first?.messageID)
        let text = String(repeating: "本周完成了报销系统的上线。", count: 200)
        let html = "<p>" + text + "</p>"
        try await store.saveText(messageID: id, text: text, html: html, state: .complete)
        let body = try await store.body(messageID: id)
        #expect(body.text == text)
        #expect(body.html == html)
        #expect(try await store.storedBodyBytes(messageID: id) < text.utf8.count / 4)
    }

    @Test func attachmentsMetadataAndFlag() async throws {
        let (store, _, folder) = try await setUp()
        try await store.insertMessages(folderID: folder.id, [.sample(uid: 1, layout: pdfLayout), .sample(uid: 2)])
        let page = try await store.page(scope: .allInboxes, query: "", offset: 0, limit: 10)
        let withPDF = try #require(page.items.first { $0.subject == "Hello" && $0.hasAttachments })
        let atts = try await store.attachments(messageID: withPDF.id)
        #expect(atts.map(\.filename) == ["发票.pdf", "logo.png"])
        #expect(atts.map(\.isInline) == [false, true])
        #expect(atts[1].contentID == "logo@x")
        #expect(page.items.filter(\.hasAttachments).count == 1)
    }

    @Test func bodyStateDrivesPendingList() async throws {
        let (store, _, folder) = try await setUp()
        try await store.insertMessages(folderID: folder.id, [.sample(uid: 1), .sample(uid: 2), .sample(uid: 3)])
        let pending = try await store.messagesNeedingText(folderID: folder.id, limit: 10)
        #expect(pending.map(\.uid) == [3, 2, 1]) // 从新到旧
        try await store.saveText(messageID: pending[0].messageID, text: "a", html: nil, state: .complete)
        try await store.saveText(messageID: pending[1].messageID, text: "b", html: nil, state: .truncated)
        #expect(try await store.messagesNeedingText(folderID: folder.id, limit: 10).map(\.uid) == [1])
        #expect(try await store.message(id: pending[1].messageID)?.bodyState == .truncated)
    }

    @Test func searchIndexFollowsWritesAndDeletes() async throws {
        let (store, _, folder) = try await setUp()
        try await store.insertMessages(folderID: folder.id, [.sample(uid: 1, subject: "项目周报", layout: pdfLayout)])
        let id = try #require(try await store.messagesNeedingText(folderID: folder.id, limit: 1).first?.messageID)
        #expect(try await store.ftsRowIDs(matching: "项目周") == [id])
        #expect(try await store.ftsRowIDs(matching: "发票.pdf") == [id]) // 附件名可搜
        #expect(try await store.ftsRowIDs(matching: "报销系").isEmpty)

        try await store.saveText(messageID: id, text: "报销系统上线", html: nil, state: .complete)
        #expect(try await store.ftsRowIDs(matching: "报销系") == [id])
        #expect(try await store.ftsRowIDs(matching: "项目周") == [id]) // 重写索引后主题仍可搜
        #expect(try await store.bigramRowIDs(matching: "报销") == [id])

        try await store.deleteMessages(folderID: folder.id, uids: [1])
        #expect(try await store.ftsRowIDs(matching: "报销系").isEmpty)
        #expect(try await store.bigramRowIDs(matching: "报销").isEmpty)
        #expect(try await store.rowCount("attachment") == 0)
    }

    @Test func flagsAndUnreadCounts() async throws {
        let (store, account, folder) = try await setUp()
        let sent = try await store.upsertFolder(accountID: account.id, role: .sent, path: "[Gmail]/Sent Mail", displayName: "已发送")
        try await store.insertMessages(folderID: folder.id, [.sample(uid: 1), .sample(uid: 2), .sample(uid: 3, seen: true)])
        try await store.insertMessages(folderID: sent.id, [.sample(uid: 9)])
        var counts = try await store.unreadCounts()
        #expect(counts.total == 2) // 只统计收件箱
        #expect(counts.byAccount[account.id] == 2)
        try await store.applyFlags(folderID: folder.id, seen: [1: true, 3: false])
        counts = try await store.unreadCounts()
        #expect(counts.total == 2)
        let unseen = try await store.page(scope: .allInboxes, query: "", offset: 0, limit: 10).items.filter { !$0.seen }
        #expect(Set(unseen.map(\.subject)).count == 1)
    }

    @Test func pagingNewestFirst() async throws {
        let (store, _, folder) = try await setUp()
        let base = Date(timeIntervalSince1970: 1_765_000_000)
        try await store.insertMessages(folderID: folder.id, (1...5).map {
            .sample(uid: UInt32($0), subject: "m\($0)", date: base.addingTimeInterval(Double($0) * 60))
        })
        let p1 = try await store.page(scope: .allInboxes, query: "", offset: 0, limit: 2)
        #expect(p1.items.map(\.subject) == ["m5", "m4"])
        #expect(p1.hasMore)
        let p3 = try await store.page(scope: .allInboxes, query: "", offset: 4, limit: 2)
        #expect(p3.items.map(\.subject) == ["m1"])
        #expect(!p3.hasMore)
    }

    @Test func folderStateRoundTripAndReset() async throws {
        let (store, _, folder) = try await setUp()
        var f = folder
        f.uidValidity = 42
        f.maxUID = 10
        f.oldestSyncedUID = 3
        f.phase = .backfilling
        f.serverCount = 99
        f.highestModSeq = 7
        try await store.saveFolderState(f)
        try await store.insertMessages(folderID: f.id, [.sample(uid: 10)])
        let loaded = try #require(try await store.folder(id: f.id))
        #expect(loaded.uidValidity == 42 && loaded.maxUID == 10 && loaded.oldestSyncedUID == 3)
        #expect(loaded.phase == .backfilling && loaded.serverCount == 99 && loaded.highestModSeq == 7)

        try await store.resetFolder(id: f.id, uidValidity: 43)
        let reset = try #require(try await store.folder(id: f.id))
        #expect(reset.uidValidity == 43 && reset.maxUID == 0 && reset.oldestSyncedUID == nil && reset.phase == .new)
        #expect(try await store.messageCount(folderID: f.id) == 0)
    }
}
