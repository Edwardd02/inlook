import Foundation
import Testing
@testable import MyMailCore

@Suite("阅读邮件")
struct ReadMessageTests {
    private func synced(_ specs: [MessageSpec]) async throws -> (ServiceHarness, FakeIMAPServer, Account) {
        let server = FakeIMAPServer()
        for s in specs { server.addMessage(s) }
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        return (h, server, account)
    }

    @Test func detailHasHeadersTextAndVisibleAttachmentsOnly() async throws {
        let (h, _, _) = try await synced([MessageSpec(
            subject: "报告", to: "me@example.com", text: "请查收", html: "<p>请查收</p><img src=\"cid:logo.png\">",
            attachments: [FakeAttachment(name: "季度报告.pdf", mime: "application/pdf", data: Array("PDF".utf8))],
            inlineImages: [FakeAttachment(name: "logo.png", mime: "image/png", data: [0x89, 0x50, 0x4E, 0x47])])])
        let item = try #require(try await h.inboxPage().first)
        let d = try await h.service.message(item.id)
        #expect(d.summary.subject == "报告")
        #expect(d.to == "me@example.com")
        #expect(d.text == "请查收")
        #expect(d.attachments.map(\.filename) == ["季度报告.pdf"])
        #expect(d.html?.contains("data:image/png;base64,iVBORw==") == true)
        #expect(d.html?.contains("cid:") == false)
        #expect(!d.hasRemoteContent)
    }

    @Test func truncatedBodyIsCompletedOnOpen() async throws {
        let long = String(repeating: "长", count: 300_000)
        let (h, server, _) = try await synced([MessageSpec(subject: "大邮件", text: long)])
        let item = try #require(try await h.inboxPage().first)
        let d = try await h.service.message(item.id)
        #expect(d.text == long)
        #expect(try await h.store.message(id: item.id)?.bodyState == .complete)
        #expect(server.commands("UID FETCH").contains { $0.hasSuffix("(UID BODY.PEEK[1])") })
    }

    @Test func remoteContentIsDetected() async throws {
        let (h, _, _) = try await synced([MessageSpec(subject: "营销", text: nil, html: "<img src=\"https://tracker.example/p.gif\">")])
        let item = try #require(try await h.inboxPage().first)
        #expect(try await h.service.message(item.id).hasRemoteContent)
    }

    @Test func attachmentIsDownloadedOnDemandWithSafeName() async throws {
        let data = Array("%PDF-1.4 content".utf8)
        let (h, server, _) = try await synced([MessageSpec(
            subject: "附件", attachments: [FakeAttachment(name: "a/b:c.pdf", mime: "application/pdf", data: data)])])
        #expect(!server.commands("UID FETCH").contains { $0.contains("BODY.PEEK[2]") }) // 同步时不下载附件
        let item = try #require(try await h.inboxPage().first)
        let att = try #require(try await h.service.message(item.id).attachments.first)
        let url = try await h.service.attachmentFile(att.id)
        #expect(url.lastPathComponent == "a_b_c.pdf")
        #expect([UInt8](try Data(contentsOf: url)) == data)
    }

    @Test func setSeenUpdatesLocallyAndOnServer() async throws {
        let (h, server, _) = try await synced([MessageSpec(subject: "未读", seen: false)])
        let item = try #require(try await h.inboxPage().first)
        let uid = server.uids().first!
        await h.service.setSeen(item.id, true)
        #expect(try await h.inboxPage().first?.seen == true)
        #expect(server.isSeen(uid: uid))
        await h.service.setSeen(item.id, false)
        #expect(!server.isSeen(uid: uid))
        #expect(await h.service.unreadCounts().total == 1)
    }

    @Test func onlySeenFlagIsEverWrittenToServer() async throws {
        let (h, server, _) = try await synced([MessageSpec(subject: "x", attachments: [FakeAttachment(name: "f.txt", mime: "text/plain", data: [65])])])
        let item = try #require(try await h.inboxPage().first)
        _ = try await h.service.message(item.id)
        await h.service.setSeen(item.id, true)
        let writes = server.log.filter { line in
            ["STORE", "EXPUNGE", "MOVE", "COPY", "APPEND", "DELETE", "RENAME", "CREATE"].contains { line.uppercased().contains($0) }
        }
        #expect(!writes.isEmpty)
        #expect(writes.allSatisfy { $0.hasPrefix("UID STORE") && $0.hasSuffix(#"FLAGS.SILENT (\Seen)"#) })
    }
}

extension ReadMessageTests {
    @Test func readWhileOfflineIsRetriedAfterRestart() async throws {
        let (h, server, account) = try await synced([MessageSpec()])
        let item = try #require(try await h.inboxPage().first)
        server.options = .init(dropOnMatch: "UID STORE")
        await h.service.setSeen(item.id, true)
        #expect(!server.isSeen(uid: 1))
        #expect(try await h.inboxPage().first?.seen == true)
        #expect(await h.service.status(account.id).state == .failed(.connectionLost))
        let reopened = try MailService(directory: h.directory, environment: h.service.env)
        await reopened.syncNow(account.id)
        #expect(server.isSeen(uid: 1))
        #expect(try await h.inboxPage().first?.seen == true)
        server.setSeen(uid: 1, false)
        await reopened.syncNow(account.id)
        #expect(try await h.inboxPage().first?.seen == false)
    }

    @Test func newMailboxMustNotReceiveOldReadFlag() async throws {
        let (h, server, account) = try await synced([MessageSpec()])
        let item = try #require(try await h.inboxPage().first)
        server.changeUIDValidity()
        await h.service.setSeen(item.id, true)
        await h.service.syncNow(account.id)
        #expect(server.commands("UID STORE").isEmpty)
        #expect(!server.isSeen(uid: 1))
    }
}

extension ReadMessageTests {
    @Test func cachedPartRemainsReadableWhenFullBodyCannotDownload() async throws {
        let (h, server, _) = try await synced([MessageSpec(text: String(repeating: "离线", count: 100_000))])
        let item = try #require(try await h.inboxPage().first)
        server.options = .init(refuseConnections: true)
        let detail = try await h.service.message(item.id)
        #expect(detail.text?.hasPrefix("离线") == true)
        #expect(try await h.store.message(id: item.id)?.bodyState == .truncated)
    }
}
