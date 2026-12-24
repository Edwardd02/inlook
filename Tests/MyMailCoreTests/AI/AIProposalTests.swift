import Foundation
import Testing
@testable import MyMailCore

@Suite("AI 批量移动先确认")
struct AIProposalTests {
    private func items(_ ids: [Int64]) -> JSONValue {
        .array(ids.map { ["id": .int($0), "category": "marketing", "reason": "广告"] })
    }

    private func world() async throws -> AIHarness {
        try await AIHarness([
            MessageSpec(subject: "大促一", fromAddress: "Promo@shop.com"),
            MessageSpec(subject: "大促二", fromAddress: "promo@shop.com"),
            MessageSpec(subject: "中奖", fromAddress: "scam@x.com"),
            MessageSpec(subject: "朋友", fromAddress: "friend@x.com"),
        ])
    }

    @Test func batchChangesNothingUntilConfirmed() async throws {
        let t = try await world()
        let one = try await t.id("大促一"), scam = try await t.id("中奖")
        let r = try await t.call("move_to_junk", ["items": items([one, scam, 424_242])])
        #expect(r["awaiting_confirmation"] == true && r["batch"] == .null)
        #expect(r["results"]?.array?.map { $0["status"]?.string ?? "" } == ["awaiting_confirmation", "awaiting_confirmation", "skipped"])
        #expect(t.server.commands("UID MOVE").isEmpty)
        #expect(try await t.store.aiActivity().isEmpty)
        #expect(try await t.store.rowCount("spam_sender") == 0)
        #expect(try await t.store.rowCount("pending_move") == 0)

        let p = try #require(await t.ai.junkProposals().first)
        #expect(p.id < 0 && p.clientName == "Test AI")
        let all = p.impact(of: [one, scam])
        #expect(all.messages == 2 && all.byAccount == [t.account.id: 2])
        #expect(all.newSenders == ["promo@shop.com", "scam@x.com"])
        // “大促二” is not requested, but its sender's rule files it under 其它 too.
        #expect(all.alsoFiled == 1)
        #expect(p.impact(of: [scam]) == .init(messages: 1, byAccount: [t.account.id: 1], newSenders: ["scam@x.com"], alsoFiled: 0))

        // Asking again adds nothing.
        _ = try await t.call("move_to_junk", ["items": items([scam, one])])
        #expect(await t.ai.junkProposals().count == 1)

        let done = try await t.ai.approveJunk(p.id, messages: [one, scam])
        #expect(done.moved == 2 && done.skipped == 0)
        #expect(Set(t.server.subjects(in: "[Gmail]/Spam")) == ["大促一", "中奖"])
        #expect(await t.ai.junkProposals().isEmpty)
        let batch = try #require(try await t.store.aiActivity().first)
        #expect(batch.id == done.batch && batch.clientName == "Test AI" && batch.items.map(\.state) == [.done, .done])
        let undo = try await t.ai.undoJunk(batch.items.map(\.id), removeRules: true)
        #expect(undo.restored == 2)
        // A second click does nothing.
        #expect(try await t.ai.approveJunk(p.id, messages: [one]) == AIJunkApproval())
    }

    @Test func uncheckedMailStaysAndUncheckedSiblingsCountAsFiled() async throws {
        let t = try await world()
        let one = try await t.id("大促一"), two = try await t.id("大促二")
        _ = try await t.call("move_to_junk", ["items": items([one, two])])
        let p = try #require(await t.ai.junkProposals().first)
        #expect(p.impact(of: [one, two]).alsoFiled == 0)
        #expect(p.impact(of: [one]).alsoFiled == 1)
        #expect(try await t.ai.approveJunk(p.id, messages: [one]).moved == 1)
        #expect(t.server.subjects(in: "[Gmail]/Spam") == ["大促一"])
    }

    @Test func decliningMovesNothing() async throws {
        let t = try await world()
        _ = try await t.call("move_to_junk", ["items": items([try await t.id("大促一"), try await t.id("中奖")])])
        await t.ai.declineJunk(try #require(await t.ai.junkProposals().first).id)
        #expect(await t.ai.junkProposals().isEmpty)
        #expect(t.server.commands("UID MOVE").isEmpty)
        #expect(try await t.store.aiActivity().isEmpty)
    }

    @Test func movingOneByOneIsAskedAboutToo() async throws {
        let t = try await world()
        let first = try await t.call("move_to_junk", ["items": items([try await t.id("中奖")])])
        #expect(first["results"]?[0]?["status"] == "moved")
        let second = try await t.call("move_to_junk", ["items": items([try await t.id("大促一")])])
        #expect(second["awaiting_confirmation"] == true)
        #expect(t.server.subjects(in: "[Gmail]/Spam") == ["中奖"])
    }

    @Test func confirmingChecksEverythingAgain() async throws {
        let t = try await world()
        let one = try await t.id("大促一"), scam = try await t.id("中奖")
        _ = try await t.call("move_to_junk", ["items": items([one, scam])])
        let p = try #require(await t.ai.junkProposals().first)
        try await t.store.setAIAccess(enabled: true, canRead: true, canDraft: false, canMoveJunk: false)
        await #expect(throws: AIToolFailure.self) { try await t.ai.approveJunk(p.id, messages: [one, scam]) }
        #expect(await t.ai.junkProposals().count == 1) // still there to decide later
        #expect(t.server.commands("UID MOVE").isEmpty)

        try await t.store.setAIAccess(enabled: true, canRead: true, canDraft: false, canMoveJunk: true)
        try await t.store.setPinned(one, true)
        let done = try await t.ai.approveJunk(p.id, messages: [one, scam])
        #expect(done.moved == 1 && done.skipped == 1)
        #expect(t.server.subjects(in: "[Gmail]/Spam") == ["中奖"])
    }

    @Test func waitingRequestsAreLimited() async throws {
        let t = try await AIHarness((0..<22).map { MessageSpec(subject: "广告\($0)", fromAddress: "ads\($0)@shop.com") })
        let ids = try await t.store.page(scope: .allInboxes, query: "", offset: 0, limit: 50).items.map(\.id)
        for i in 0..<AIJunkService.maxProposals { _ = try await t.call("move_to_junk", ["items": items([ids[i], ids[i + 1]])]) }
        #expect(await t.failure("move_to_junk", ["items": items([ids[20], ids[21]])]) == "unavailable")
        #expect(await t.ai.junkProposals().count == AIJunkService.maxProposals)
    }
}
