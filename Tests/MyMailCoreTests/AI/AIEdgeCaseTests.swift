import Foundation
import Testing
@testable import MyMailCore

private func items(_ list: [(Int64, String, String)]) -> JSONValue {
    .array(list.map { ["id": .int($0.0), "category": .string($0.1), "reason": .string($0.2)] })
}

/// Cases from tasks T017, T023, T029, T030 and T037 beyond the main suites.
@Suite("AI 细节")
struct AIEdgeCaseTests {
    @Test func undoFindsTheCopyByMessageIDWhenThereIsNoMapping() async throws {
        let t = try await AIHarness([MessageSpec(subject: "周报", fromAddress: "team@work.com")])
        _ = try await t.call("move_to_junk", ["items": items([(try await t.id("周报"), "marketing", "x")])])
        #expect(try await t.eventually { try await t.subjects(.other(nil)) == ["周报"] })
        // As if the server had not answered with COPYUID.
        let db = try SQLiteDatabase(path: t.store.path)
        try db.run("UPDATE ai_item SET dest_validity = NULL, dest_uid = NULL")
        let item = try #require(try await t.store.aiActivity().first?.items.first)
        let undo = try await t.ai.undoJunk([item.id], removeRules: true)
        #expect(undo.restored == 1)
        #expect(t.server.subjects(in: "INBOX") == ["周报"])
    }

    @Test func undoSyncsFirstWhenTheCopyIsNotDownloadedYet() async throws {
        let t = try await AIHarness([MessageSpec(subject: "周报", fromAddress: "team@work.com")])
        _ = try await t.call("move_to_junk", ["items": items([(try await t.id("周报"), "marketing", "x")])])
        // Undo right away, possibly before the background refresh brought the copy in.
        let item = try #require(try await t.store.aiActivity().first?.items.first)
        let undo = try await t.ai.undoJunk([item.id], removeRules: false)
        #expect(undo.restored == 1)
        #expect(t.server.subjects(in: "INBOX") == ["周报"])
    }

    @Test func partialUndoInABatchKeepsTheSharedRule() async throws {
        let t = try await AIHarness([
            MessageSpec(subject: "促销一", fromAddress: "promo@shop.com"),
            MessageSpec(subject: "促销二", fromAddress: "promo@shop.com"),
        ], confirm: false)
        let first = try await t.id("促销一")
        let second = try await t.id("促销二")
        let r = try await t.call("move_to_junk", ["items": items([(first, "marketing", "x"), (second, "marketing", "x")])])
        // One rule for the sender, however many of their messages were moved.
        #expect(r["sender_rules_added"]?.array?.compactMap(\.string) == ["promo@shop.com"])
        let batch = try #require(try await t.store.aiActivity().first)
        #expect(batch.items.filter(\.ruleAdded).count == 1)
        let one = try #require(batch.items.first { $0.subject == "促销一" })
        #expect(try await t.store.aiDefaultRemovesRules([one.id]) == false)
        #expect(try await t.store.aiDefaultRemovesRules(batch.items.map(\.id)) == true)
    }

    @Test func concurrentDuplicateRequestsMoveOnce() async throws {
        let t = try await AIHarness([MessageSpec(subject: "广告", fromAddress: "ads@shop.com")])
        let id = try await t.id("广告")
        async let a = t.call("move_to_junk", ["items": items([(id, "spam", "x")])])
        async let b = t.call("move_to_junk", ["items": items([(id, "spam", "x")])])
        let statuses = try await [a, b].compactMap { $0["results"]?[0]?["status"]?.string }.sorted()
        #expect(statuses == ["moved", "skipped"])
        #expect(t.server.commands("UID MOVE").count == 1)
    }

    @Test func getMessageDownloadsATruncatedBodyWithPeek() async throws {
        let long = String(repeating: "长", count: 300_000)
        let t = try await AIHarness([MessageSpec(subject: "大邮件", text: long)])
        let id = try await t.id("大邮件")
        #expect(try await t.store.message(id: id)?.bodyState == .truncated)
        let r = try await t.call("get_message", ["id": .int(id)])
        #expect(r["body_length"]?.int == 300_000)
        #expect(r["partial"] == false)
        #expect(t.server.commands("UID FETCH").contains { $0.contains("BODY.PEEK[1]") })
        #expect(t.server.log.allSatisfy { !$0.contains("STORE") })
        #expect(try await t.store.message(id: id)?.summary.seen == false)
    }

    @Test func inlineImagesAreNotPassedAlong() async throws {
        let t = try await AIHarness([
            MessageSpec(subject: "图文", text: nil, html: "<p>见图</p><img src=\"cid:logo\">",
                        inlineImages: [FakeAttachment(name: "logo", mime: "image/png", data: [1, 2, 3])]),
        ])
        let r = try await t.call("get_message", ["id": .int(try await t.id("图文"))])
        let body = try #require(r["untrusted"]?["body"]?.string)
        #expect(body.contains("见图") && !body.contains("cid:") && !body.contains("data:"))
        #expect(r["attachments"]?.array?.isEmpty == true)
    }

    @Test func clientNamesAreCleaned() async throws {
        let t = try await AIHarness([MessageSpec(subject: "a")])
        let long = MCPClient(name: String(repeating: "很长的名字", count: 30) + "\n\u{7}")
        #expect(long.name.count <= 64)
        #expect(!long.name.contains("\n"))
        _ = try await t.ai.callTool("search_messages", arguments: [:], client: long)
        #expect(try await t.store.aiRecentAccess().contains { $0.clientName == long.name })
        #expect(MCPClient(json: nil).name == MCPClient.unknown.name)
    }

    @Test func forwardAndReplyAllDraftsFollowInlookRules() async throws {
        let t = try await AIHarness([MessageSpec(subject: "方案", fromAddress: "boss@work.com", to: "user@example.com, peer@work.com",
                                                 text: "请看方案。", attachments: [FakeAttachment(name: "方案.pdf", mime: "application/pdf", data: [1, 2, 3])])])
        let source = try await t.id("方案")
        let all = try await t.call("create_draft", ["kind": "reply_all", "source_id": .int(source), "body": "大家好"])
        let allID = try #require(all["draft_id"]?.string.flatMap(UUID.init))
        let replyAll = try #require(try await t.h.service.draft(id: allID))
        #expect(replyAll.to.contains("boss@work.com"))
        #expect((replyAll.to + replyAll.cc).contains("peer@work.com"))
        #expect(!(replyAll.to + replyAll.cc).contains("user@example.com"))
        let manual = try await t.h.service.compose(kind: .replyAll, accountID: t.account.id, sourceID: source)
        #expect(replyAll.subject == manual.subject && replyAll.to == manual.to && replyAll.cc == manual.cc)

        let fwd = try await t.call("create_draft", ["kind": "forward", "source_id": .int(source), "to": ["colleague@work.com"], "body": "转给你"])
        let fwdID = try #require(fwd["draft_id"]?.string.flatMap(UUID.init))
        let forward = try #require(try await t.h.service.draft(id: fwdID))
        #expect(forward.to == "colleague@work.com")
        #expect(forward.body.hasPrefix("转给你"))
        #expect(forward.body.contains("请看方案。"))
        #expect(forward.subject.lowercased().hasPrefix("fwd") || forward.subject.hasPrefix("转发"))
    }

    @Test func settingsChangesApplyToTheNextCall() async throws {
        let t = try await AIHarness([MessageSpec(subject: "a")])
        _ = try await t.call("search_messages")
        try await t.store.setAIAccess(enabled: false, canRead: true, canDraft: true, canMoveJunk: true)
        #expect(await t.failure("search_messages") == "access_disabled")
        try await t.store.setAIAccess(enabled: true, canRead: true, canDraft: true, canMoveJunk: true)
        _ = try await t.call("search_messages")
    }
}
