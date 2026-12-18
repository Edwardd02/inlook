import Foundation
import Testing
@testable import MyMailCore

@Suite("AI 起草")
struct AIDraftTests {
    @Test func createsANewDraftOnlyLocally() async throws {
        let t = try await AIHarness([])
        let r = try await t.call("create_draft", ["kind": "new", "account": .string(t.account.id), "to": ["王老师 <wang@school.edu>"],
                                                  "subject": "请假申请", "body": "王老师您好：\n明天请假一天。"])
        let id = try #require(r["draft_id"]?.string.flatMap(UUID.init))
        #expect(r["state"] == "created")
        let draft = try #require(try await t.h.service.draft(id: id))
        #expect(draft.to == "王老师 <wang@school.edu>")
        #expect(draft.subject == "请假申请")
        #expect(draft.body.hasPrefix("王老师您好：\n明天请假一天。"))
        #expect(try await t.store.aiDraftMark(id)?.client == "Test AI")
        #expect(try await t.h.service.drafts().contains { $0.id == id })
        // Nothing went to a server.
        #expect(t.server.log.allSatisfy { !$0.contains("APPEND") })
        let batch = try #require(try await t.store.aiActivity().first)
        #expect(batch.kind == .draft && batch.items.first?.state == .created && batch.items.first?.draftID == id)
    }

    @Test func replyKeepsQuoteAndRecipientsFromInlook() async throws {
        let t = try await AIHarness([MessageSpec(subject: "周五开会", fromName: "老板", fromAddress: "boss@work.com", text: "周五下午三点开会。")])
        let source = try await t.id("周五开会")
        let r = try await t.call("create_draft", ["kind": "reply", "source_id": .int(source), "body": "收到，我会准时参加。"])
        let id = try #require(r["draft_id"]?.string.flatMap(UUID.init))
        let draft = try #require(try await t.h.service.draft(id: id))
        #expect(draft.to.contains("boss@work.com"))
        #expect(draft.subject.hasPrefix("Re:") || draft.subject.hasPrefix("回复"))
        #expect(draft.body.hasPrefix("收到，我会准时参加。"))
        #expect(draft.body.contains("周五下午三点开会。"))
        #expect(draft.kind == .reply)
    }

    @Test func updatesUntilTheUserOpensIt() async throws {
        let t = try await AIHarness([MessageSpec(subject: "问题", fromAddress: "friend@x.com", text: "原文")])
        let r = try await t.call("create_draft", ["kind": "reply", "source_id": .int(try await t.id("问题")), "body": "第一版"])
        let idText = try #require(r["draft_id"]?.string)
        let id = try #require(UUID(uuidString: idText))
        let u = try await t.call("update_draft", ["draft_id": .string(idText), "body": "第二版"])
        #expect(u["state"] == "updated")
        var draft = try #require(try await t.h.service.draft(id: id))
        #expect(draft.body.hasPrefix("第二版") && !draft.body.contains("第一版"))
        #expect(draft.body.contains("原文")) // the quote stays
        await t.h.service.lockAIDraft(id)
        #expect(await t.failure("update_draft", ["draft_id": .string(idText), "body": "第三版"]) == "draft_locked")
        draft = try #require(try await t.h.service.draft(id: id))
        #expect(draft.body.hasPrefix("第二版"))
        let states = try await t.store.aiActivity().flatMap(\.items).map(\.state)
        #expect(states.contains(.userEdited))
    }

    @Test func userDraftsAreInvisibleToAI() async throws {
        let t = try await AIHarness([])
        var mine = try await t.h.service.compose(kind: .new, accountID: t.account.id)
        mine.body = "我自己的草稿"
        try await t.h.service.saveDraft(mine)
        #expect(await t.failure("update_draft", ["draft_id": .string(mine.id.uuidString), "body": "改掉"]) == "not_found")
        #expect(await t.failure("update_draft", ["draft_id": "not-a-uuid", "body": "x"]) == "not_found")
        #expect(try await t.h.service.draft(id: mine.id)?.body == "我自己的草稿")
    }

    @Test func validatesInput() async throws {
        let t = try await AIHarness([MessageSpec(subject: "a")])
        let account = JSONValue.string(t.account.id)
        #expect(await t.failure("create_draft", ["kind": "new", "account": account, "to": ["不是地址"], "subject": "s", "body": "b"]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("create_draft", ["kind": "new", "account": account, "subject": "s", "body": "b"]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("create_draft", ["kind": "new", "account": account, "to": ["a@b.com"], "subject": "a\r\nBcc: x@y.com", "body": "b"]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("create_draft", ["kind": "new", "account": account, "to": ["a@b.com"], "subject": "s",
                                                 "body": .string(String(repeating: "长", count: 100_001))]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("create_draft", ["kind": "send", "body": "b"]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("create_draft", ["kind": "reply", "body": "b"]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("create_draft", ["kind": "reply", "source_id": 999_999, "body": "b"]) == "not_found")
        #expect(await t.failure("create_draft", ["kind": "new", "account": "nope", "to": ["a@b.com"], "subject": "s", "body": "b"]) == "not_found")
        #expect(try await t.h.service.drafts().isEmpty)
    }

    @Test func needsTheDraftPermissionAndAnOpenAccount() async throws {
        let t = try await AIHarness([MessageSpec(subject: "a")], draft: false)
        let args: [String: JSONValue] = ["kind": "new", "account": .string(t.account.id), "to": ["a@b.com"], "subject": "s", "body": "b"]
        #expect(await t.failure("create_draft", args) == "permission_denied")
        try await t.store.setAIAccess(enabled: true, canRead: true, canDraft: true, canMoveJunk: false)
        try await t.store.setAIAccount(t.account.id, open: false)
        #expect(await t.failure("create_draft", args) == "not_found")
    }

    @Test func discardingMarksTheRecord() async throws {
        let t = try await AIHarness([])
        let r = try await t.call("create_draft", ["kind": "new", "account": .string(t.account.id), "to": ["a@b.com"], "subject": "s", "body": "b"])
        let id = try #require(r["draft_id"]?.string.flatMap(UUID.init))
        try await t.h.service.discardDraft(id: id)
        #expect(try await t.store.aiActivity().first?.items.first?.state == .discarded)
        #expect(await t.failure("update_draft", ["draft_id": .string(id.uuidString), "body": "x"]) == "not_found")
    }
}
