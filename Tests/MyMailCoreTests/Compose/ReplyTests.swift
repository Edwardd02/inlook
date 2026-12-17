import Foundation
import Testing
@testable import MyMailCore

private extension MailStore {
    func simulateLegacyMail() throws {
        try db.run("UPDATE message SET reply_context = NULL")
    }
}

@Suite("回复与转发")
struct ReplyTests {
    private func setup(_ spec: MessageSpec) async throws -> (ServiceHarness, FakeIMAPServer, MessageSummary) {
        let server = FakeIMAPServer()
        server.addMessage(spec)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        return (h, server, try #require(try await h.inboxPage().first))
    }

    @Test func cachedReplyUsesRecipientsAndQuoteFromOriginalAccount() async throws {
        let (h, server, m) = try await setup(MessageSpec(
            subject: "re: 小组", fromName: "老师", to: "user@example.com, team@example.com, me@example.org",
            cc: "team@example.com, helper@example.com", replyTo: "group@example.com", references: "<first@local>",
            text: "上周\r\n资料", html: "<p>ignore this</p>",
            attachments: [.init(name: "file.pdf", mime: "application/pdf", data: [7])]))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        server.options.username = "me@example.org"
        let other = try await h.addAccount(server)
        let before = server.log.count
        let reply = try await h.service.prepareReply(.init(accountID: other.id, kind: .reply), sourceID: m.id)
        #expect(reply.accountID == m.accountID)
        #expect(reply.to == "group@example.com")
        #expect(reply.cc.isEmpty && reply.bcc.isEmpty)
        #expect(reply.subject == "re: 小组")
        #expect(reply.body.hasPrefix("\n\n"))
        #expect(reply.body.contains("老师"))
        #expect(reply.body.contains("sender@example.com"))
        #expect(reply.body.contains("2025"))
        #expect(reply.body.contains("> 上周\n> 资料"))
        #expect(!reply.body.contains("ignore this"))
        #expect(reply.attachments.isEmpty)
        #expect(reply.source?.messageID == "<1.2@fake.example>")
        #expect(reply.source?.references == ["<first@local>"])
        let all = try await h.service.prepareReply(.init(accountID: other.id, kind: .replyAll), sourceID: m.id)
        #expect(all.to == "group@example.com, team@example.com")
        #expect(all.cc == "helper@example.com")
        #expect(server.log.count == before)
    }

    @Test func forwardConvertsHTMLAndOnlyIncludesVisibleAttachments() async throws {
        let (h, _, m) = try await setup(MessageSpec(
            subject: "FWD: 附件", text: nil, html: "<p>资料</p>",
            attachments: [.init(name: "报告.pdf", mime: "application/pdf", data: [5, 7, 9])],
            inlineImages: [.init(name: "logo", mime: "image/png", data: [2])]))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        var draft = try await h.service.prepareReply(.init(accountID: "other", kind: .forward), sourceID: m.id)
        #expect(draft.accountID == m.accountID)
        #expect(draft.subject == "FWD: 附件")
        #expect(draft.to.isEmpty && draft.cc.isEmpty && draft.bcc.isEmpty)
        #expect(draft.body.contains("资料"))
        #expect(!draft.body.contains("<p>"))
        #expect(draft.attachments.map(\.filename) == ["报告.pdf"])
        let item = try #require(draft.attachments.first)
        #expect(item.state == .preparing)
        draft.accountID = "other"
        #expect(await h.service.originalID(for: draft) == m.id)
        let copy = await h.service.prepareForwardAttachment(item, draft: draft)
        #expect(copy.state == .ready)
        let path = h.directory.appendingPathComponent("Drafts/\(draft.id.uuidString)/\(item.id.uuidString)")
        #expect(try Data(contentsOf: path) == Data([5, 7, 9]))
        draft.source?.uidValidity += 1
        #expect(await h.service.originalID(for: draft) == nil)
        #expect(await h.service.prepareForwardAttachment(item, draft: draft).state == .failed)
    }

    @Test func originalIdentityChecksAccountFolderValidityAndUID() async throws {
        let (h, _, m) = try await setup(MessageSpec())
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let draft = try await h.service.prepareReply(.init(accountID: "other", kind: .reply), sourceID: m.id)
        #expect(draft.subject == "Re: Hello")
        #expect(await h.service.originalID(for: draft) == m.id)
        var relocated = draft
        relocated.source?.id = -1
        #expect(await h.service.originalID(for: relocated) == m.id)
        var changed = draft
        changed.source?.accountID = "other"
        #expect(await h.service.originalID(for: changed) == nil)
        changed = draft
        changed.source?.folderPath = "Sent"
        #expect(await h.service.originalID(for: changed) == nil)
        changed = draft
        changed.source?.uid += 1
        #expect(await h.service.originalID(for: changed) == nil)
        try await h.store.deleteMessage(id: m.id)
        #expect(await h.service.originalID(for: draft) == nil)
    }

    @Test func legacyHeaderFetchRefusesChangedValidity() async throws {
        let (h, server, m) = try await setup(MessageSpec(replyTo: "school@example.org"))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        try await h.store.simulateLegacyMail()
        server.changeUIDValidity()
        let start = server.log.count
        let draft = try await h.service.compose(kind: .reply, sourceID: m.id)
        #expect(draft.missingReplyAddress && draft.to.isEmpty)
        #expect(!server.log.dropFirst(start).contains { $0.contains("UID FETCH") })
    }

    @Test func forwardCompletesTruncatedText() async throws {
        let text = String(repeating: "x", count: FolderSync.partialLimit) + "文末"
        let (h, _, m) = try await setup(MessageSpec(text: text))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        #expect(try await h.store.message(id: m.id)?.bodyState == .truncated)
        let draft = try await h.service.compose(kind: .forward, sourceID: m.id)
        #expect(!draft.incompleteBody)
        #expect(draft.body.hasSuffix(text))
    }

    @Test func missingExpectedTextCannotBeForwardedSilently() async throws {
        let (h, _, m) = try await setup(MessageSpec())
        defer { try? FileManager.default.removeItem(at: h.directory) }
        // A successful FETCH can omit a requested section, leaving no decoded body.
        try await h.store.saveText(messageID: m.id, text: nil, html: nil, state: .complete)
        let draft = try await h.service.compose(kind: .forward, sourceID: m.id)
        #expect(draft.incompleteBody)
    }

    @Test func legacyReplyFetchesHeadersOnceWithoutMarkingSeen() async throws {
        let (h, server, m) = try await setup(MessageSpec(replyTo: "school@example.org"))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        try await h.store.simulateLegacyMail()
        let start = server.log.count
        for _ in 0..<2 {
            let reply = try await h.service.prepareReply(.init(accountID: "", kind: .reply), sourceID: m.id)
            #expect(reply.to == "school@example.org")
            #expect(!reply.missingReplyAddress)
        }
        #expect(server.log.dropFirst(start).filter { $0.contains("BODY.PEEK[HEADER.FIELDS") }.count == 1)
        #expect(!server.isSeen(uid: 1))
    }

    @Test func legacyReplyOfflineNeverGuessesAndForwardMarksPartialText() async throws {
        let (h, server, m) = try await setup(MessageSpec(replyTo: "school@example.org"))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        try await h.store.simulateLegacyMail()
        try await h.store.markBodyState(messageID: m.id, .truncated)
        server.options.refuseConnections = true
        let reply = try await h.service.prepareReply(.init(accountID: "", kind: .reply), sourceID: m.id)
        #expect(reply.missingReplyAddress && reply.to.isEmpty)
        let fwd = try await h.service.prepareReply(.init(accountID: "", kind: .forward), sourceID: m.id)
        #expect(fwd.incompleteBody)
        #expect(fwd.subject == "Fwd: Hello")
        #expect(fwd.body.contains("Hello body"))
        #expect(fwd.body.hasSuffix("[原文未完整下载]"))
    }
}
