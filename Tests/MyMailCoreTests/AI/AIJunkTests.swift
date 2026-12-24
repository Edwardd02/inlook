import Foundation
import Testing
@testable import MyMailCore

private func items(_ list: [(Int64, String, String)]) -> JSONValue {
    .array(list.map { ["id": .int($0.0), "category": .string($0.1), "reason": .string($0.2)] })
}

@Suite("AI 移入垃圾箱与撤销")
struct AIJunkTests {
    @Test func movesToServerJunkAndRemembersSenders() async throws {
        let t = try await AIHarness([
            MessageSpec(subject: "大促", fromAddress: "promo@shop.com"),
            MessageSpec(subject: "又一封大促", fromAddress: "promo@shop.com"),
            MessageSpec(subject: "中奖", fromAddress: "scam@x.com"),
            MessageSpec(subject: "朋友", fromAddress: "friend@x.com"),
        ], confirm: false)
        let r = try await t.call("move_to_junk", ["items": items([
            (try await t.id("大促"), "marketing", "促销广告"), (try await t.id("中奖"), "spam", "诈骗"),
        ])])
        #expect(r["results"]?.array?.map { $0["status"]?.string ?? "" } == ["moved", "moved"])
        #expect(Set(r["sender_rules_added"]?.array?.compactMap(\.string) ?? []) == ["promo@shop.com", "scam@x.com"])
        #expect(r["batch"]?.int != nil)
        #expect(Set(t.server.subjects(in: "[Gmail]/Spam")) == ["大促", "中奖"])
        // The other mail from the same sender now goes to “其它” as with “标为垃圾”.
        #expect(try await t.subjects(.allInboxes) == ["朋友"])
        let batch = try #require(try await t.store.aiActivity().first)
        #expect(batch.clientName == "Test AI" && batch.kind == .junk)
        #expect(batch.items.map(\.state) == [.done, .done])
        #expect(batch.items.map(\.reason) == ["促销广告", "诈骗"])
        #expect(try await t.store.aiNewActivityCount() == 1)
    }

    @Test func skipsPinnedNonInboxMissingAndClosed() async throws {
        let t = try await AIHarness([MessageSpec(subject: "置顶的", fromAddress: "a@x.com"), MessageSpec(subject: "普通", fromAddress: "b@x.com")],
                                    junk: [MessageSpec(subject: "早就在垃圾箱", fromAddress: "c@x.com")])
        let pinned = try await t.id("置顶的")
        try await t.store.setPinned(pinned, true, at: .now)
        let r = try await t.call("move_to_junk", ["items": items([
            (pinned, "spam", "x"), (try await t.id("早就在垃圾箱"), "spam", "x"), (424_242, "spam", "x"),
        ])])
        #expect(r["results"]?.array?.map { $0["reason"]?.string ?? "" } == ["pinned", "not_in_inbox", "not_found"])
        #expect(r["batch"] == .null)
        #expect(t.server.commands("UID MOVE").isEmpty)
        #expect(try await t.store.aiActivity().isEmpty)
        let normal = try await t.id("普通")
        try await t.store.setAIAccount(t.account.id, open: false)
        let closed = try await t.call("move_to_junk", ["items": items([(normal, "spam", "x")])])
        #expect(closed["results"]?[0]?["reason"] == "not_found")
    }

    @Test func validatesItems() async throws {
        let t = try await AIHarness([MessageSpec(subject: "a")])
        let id = try await t.id("a")
        #expect(await t.failure("move_to_junk", ["items": []]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("move_to_junk", ["items": items((0..<51).map { (Int64($0), "spam", "x") })]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("move_to_junk", ["items": items([(id, "phishing", "x")])]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("move_to_junk", ["items": [["id": .int(id), "category": "spam", "reason": "x", "extra": 1]]]) == "mcp\(MCP.Code.invalidParams)")
        try await t.store.setAIAccess(enabled: true, canRead: true, canDraft: false, canMoveJunk: false)
        #expect(await t.failure("move_to_junk", ["items": items([(id, "spam", "x")])]) == "permission_denied")
        #expect(t.server.subjects(in: "INBOX") == ["a"])
    }

    @Test func offlineMoveIsPendingThenCompletesAtSync() async throws {
        var o = FakeIMAPServer.Options()
        o.dropOnMatch = "UID MOVE"
        let t = try await AIHarness([MessageSpec(subject: "广告", fromAddress: "ads@shop.com")], options: o)
        let r = try await t.call("move_to_junk", ["items": items([(try await t.id("广告"), "marketing", "广告")])])
        #expect(r["results"]?[0]?["status"] == "pending")
        #expect(try await t.store.aiActivity().first?.items.first?.state == .pending)
        // Repeating the request while it waits does not queue it twice.
        let again = try await t.call("move_to_junk", ["items": items([(try await t.id("广告"), "marketing", "广告")])])
        #expect(again["results"]?[0]?["reason"] == "in_progress")
        await t.h.service.syncNow(t.account.id)
        #expect(t.server.subjects(in: "[Gmail]/Spam") == ["广告"])
        #expect(try await t.store.aiActivity().last?.items.first?.state == .done)
    }

    @Test func accountWithoutJunkFolderOnlyRemembersTheSender() async throws {
        var o = FakeIMAPServer.Options()
        o.noJunk = true
        let t = try await AIHarness([MessageSpec(subject: "推广", fromAddress: "ads@shop.com")], options: o)
        let r = try await t.call("move_to_junk", ["items": items([(try await t.id("推广"), "marketing", "推广")])])
        #expect(r["results"]?[0]?["status"] == "sender_rule_only")
        #expect(t.server.subjects(in: "INBOX") == ["推广"])
        #expect(try await t.subjects(.other(nil)) == ["推广"])
        let item = try #require(try await t.store.aiActivity().first?.items.first)
        let undo = try await t.ai.undoJunk([item.id], removeRules: true)
        #expect(undo.restored == 1 && undo.rulesRemoved == ["ads@shop.com"])
        #expect(try await t.subjects(.allInboxes) == ["推广"])
    }

    @Test func undoMovesBackAndOptionallyRemovesTheRule() async throws {
        let t = try await AIHarness([
            MessageSpec(subject: "周报", fromAddress: "team@work.com"),
            MessageSpec(subject: "推销", fromAddress: "ads@shop.com"),
        ], confirm: false)
        _ = try await t.call("move_to_junk", ["items": items([
            (try await t.id("周报"), "marketing", "看起来像群发"), (try await t.id("推销"), "marketing", "推销"),
        ])])
        #expect(try await t.eventually { try await t.subjects(.other(nil)).count == 2 })
        let batch = try #require(try await t.store.aiActivity().first)
        let wrong = try #require(batch.items.first { $0.subject == "周报" })
        #expect(try await t.store.aiDefaultRemovesRules([wrong.id]))
        let undo = try await t.ai.undoJunk([wrong.id], removeRules: true)
        #expect(undo.restored == 1 && undo.unrecoverable == 0)
        #expect(undo.rulesRemoved == ["team@work.com"])
        #expect(t.server.subjects(in: "INBOX") == ["周报"])
        #expect(t.server.subjects(in: "[Gmail]/Spam") == ["推销"])
        // The background refresh after undo may still be running; wait for the moved copy to arrive.
        let inbox = try await t.eventually { try await t.subjects(.allInboxes) == ["周报"] }
        #expect(inbox)
        #expect(await t.h.service.spamSenders().map(\.address) == ["ads@shop.com"])
        let states = try await t.store.aiActivity().first?.items.map(\.state)
        #expect(states == [.undone, .done])
        // Undoing again does nothing.
        let twice = try await t.ai.undoJunk([wrong.id], removeRules: true)
        #expect(twice.restored == 0)
    }

    @Test func undoKeepsARuleTheUserAlreadyHad() async throws {
        let t = try await AIHarness([MessageSpec(subject: "广告", fromAddress: "ads@shop.com")])
        try await t.store.addSpamSender("ads@shop.com", at: .now)
        let id = try #require(try await t.store.page(scope: .other(nil), query: "", offset: 0, limit: 10).items.first?.id)
        let r = try await t.call("move_to_junk", ["items": items([(id, "marketing", "广告")])])
        #expect(r["sender_rules_added"]?.array?.isEmpty == true)
        let item = try #require(try await t.store.aiActivity().first?.items.first)
        #expect(!item.ruleAdded)
        #expect(try await t.store.aiDefaultRemovesRules([item.id]) == false)
    }

    @Test func messageDeletedOnServerIsUnrecoverable() async throws {
        let t = try await AIHarness([MessageSpec(subject: "广告", fromAddress: "ads@shop.com")])
        _ = try await t.call("move_to_junk", ["items": items([(try await t.id("广告"), "spam", "x")])])
        t.server.removeAll(in: "[Gmail]/Spam")
        await t.h.service.syncNow(t.account.id)
        let item = try #require(try await t.store.aiActivity().first?.items.first)
        let undo = try await t.ai.undoJunk([item.id], removeRules: false)
        #expect(undo.unrecoverable == 1 && undo.restored == 0)
        #expect(try await t.store.aiActivity().first?.items.first?.state == .unrecoverable)
    }

    @Test func notSpamInInlookCountsAsUndo() async throws {
        let t = try await AIHarness([MessageSpec(subject: "误判", fromAddress: "boss@work.com")])
        _ = try await t.call("move_to_junk", ["items": items([(try await t.id("误判"), "spam", "x")])])
        #expect(try await t.eventually { try await t.subjects(.other(nil)) == ["误判"] })
        let copy = try #require(try await t.store.page(scope: .other(nil), query: "", offset: 0, limit: 10).items.first)
        try await t.h.service.markNotSpam(copy.id)
        let item = try #require(try await t.store.aiActivity().first?.items.first)
        #expect(item.state == .undone && !item.ruleAdded)
        #expect(t.server.subjects(in: "INBOX") == ["误判"])
    }

    @Test func notSpamCancelsAQueuedJunkMove() async throws {
        var o = FakeIMAPServer.Options()
        o.dropOnMatch = "UID MOVE"
        let t = try await AIHarness([MessageSpec(subject: "周报", fromAddress: "team@work.com")], options: o)
        let id = try await t.id("周报")
        _ = try await t.call("move_to_junk", ["items": items([(id, "spam", "x")])])
        #expect(try await t.store.pendingMoves(accountID: t.account.id).count == 1)
        try await t.h.service.markNotSpam(id)
        #expect(try await t.store.pendingMoves(accountID: t.account.id).isEmpty)
        await t.h.service.syncNow(t.account.id)
        #expect(t.server.subjects(in: "INBOX") == ["周报"])
        #expect(try await t.store.aiActivity().first?.items.first?.state == .undone)
    }

    @Test func removingTheRuleInSettingsStopsUndoFromTouchingIt() async throws {
        let t = try await AIHarness([MessageSpec(subject: "广告", fromAddress: "ads@shop.com")])
        _ = try await t.call("move_to_junk", ["items": items([(try await t.id("广告"), "spam", "x")])])
        await t.h.service.removeSpamSender("ads@shop.com")
        let item = try #require(try await t.store.aiActivity().first?.items.first)
        #expect(!item.ruleAdded && item.state == .done)
    }

    @Test func clearingRecordsKeepsMailAndRules() async throws {
        let t = try await AIHarness([MessageSpec(subject: "广告", fromAddress: "ads@shop.com")])
        _ = try await t.call("move_to_junk", ["items": items([(try await t.id("广告"), "spam", "x")])])
        try await t.h.service.clearAIRecords()
        #expect(try await t.store.aiActivity().isEmpty)
        #expect(t.server.subjects(in: "[Gmail]/Spam") == ["广告"])
        #expect(await t.h.service.spamSenders().map(\.address) == ["ads@shop.com"])
    }

    @Test func oldRecordsArePruned() async throws {
        let t = try await AIHarness([MessageSpec(subject: "广告", fromAddress: "ads@shop.com")])
        _ = try await t.call("move_to_junk", ["items": items([(try await t.id("广告"), "spam", "x")])])
        try await t.store.pruneAIRecords(now: Date().addingTimeInterval(89 * 86_400))
        #expect(try await t.store.aiActivity().count == 1)
        try await t.store.pruneAIRecords(now: Date().addingTimeInterval(91 * 86_400))
        #expect(try await t.store.aiActivity().isEmpty)
        #expect(try await t.store.aiRecentAccess(now: Date().addingTimeInterval(91 * 86_400)).isEmpty)
    }
}
