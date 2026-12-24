import Foundation
import Testing
@testable import MyMailCore

@Suite("丢弃草稿与撤销")
struct DiscardedDraftTests {
    private func world() async throws -> (h: ServiceHarness, account: Account) {
        let server = FakeIMAPServer()
        let h = try ServiceHarness(server)
        return (h, try await h.addAccount(server))
    }

    private func draftWithFile(_ h: ServiceHarness) async throws -> ComposeDraft {
        var d = try await h.service.compose(kind: .new)
        d.to = "a@example.org"
        d.bcc = "b@example.org"
        d.subject = "预算"
        d.body = "正文\n第二行"
        d.revision = 3
        let file = makeTempDirectory().appendingPathComponent("表格.txt")
        try Data("内容".utf8).write(to: file)
        d.attachments = [await h.service.importAttachment(file, draftID: d.id)]
        #expect(d.attachments[0].state == .ready)
        try await h.service.saveDraft(d)
        return try #require(try await h.service.draft(id: d.id))
    }

    private func attachment(_ h: ServiceHarness, _ d: ComposeDraft, _ root: String) -> URL {
        h.directory.appendingPathComponent("\(root)/\(d.id.uuidString)/\(d.attachments[0].id.uuidString)")
    }

    @Test func undoBringsEverythingBack() async throws {
        let (h, _) = try await world()
        let d = try await draftWithFile(h)
        let held = try #require(try await h.service.discardDraft(id: d.id))
        #expect(held.subject == "预算")
        #expect(try await h.service.drafts().isEmpty)
        await #expect(throws: ComposeError.staleDraft) { try await h.service.saveDraft(d) }
        try await h.service.restoreDraft(id: d.id)
        #expect(try await h.service.draft(id: d.id) == d)
        #expect(try Data(contentsOf: attachment(h, d, "Drafts")) == Data("内容".utf8))
        var edited = d
        edited.revision += 1
        edited.body = "继续写"
        try await h.service.saveDraft(edited)
        await #expect(throws: ComposeError.staleDraft) { try await h.service.restoreDraft(id: d.id) }
    }

    @Test func keepsUnsavedEditsAndSkipsEmptyEditors() async throws {
        let (h, _) = try await world()
        var d = try await draftWithFile(h)
        d.revision += 1
        d.body = "还没保存的修改"
        try await h.service.discardDraft(id: d.id, latest: d)
        try await h.service.restoreDraft(id: d.id)
        #expect(try await h.service.draft(id: d.id)?.body == "还没保存的修改")
        #expect(try await h.service.discardDraft(id: UUID()) == nil)
    }

    @Test func uncertainSubmissionStaysUncertain() async throws {
        let (h, _) = try await world()
        var d = try await draftWithFile(h)
        d.submissionState = .uncertain
        try await h.service.saveDraft(d)
        var open = d
        open.submissionState = .editable
        try await h.service.discardDraft(id: d.id, latest: open)
        try await h.service.restoreDraft(id: d.id)
        #expect(try await h.service.draft(id: d.id)?.submissionState == .uncertain)
    }

    @Test func dismissingRestartingOrRemovingTheAccountErasesIt() async throws {
        let (h, account) = try await world()
        let fm = FileManager.default
        let first = try await draftWithFile(h)
        try await h.service.discardDraft(id: first.id)
        #expect(fm.fileExists(atPath: attachment(h, first, "Discarded").path))
        await h.service.purgeDiscarded([first.id])
        #expect(!fm.fileExists(atPath: attachment(h, first, "Discarded").path))
        await #expect(throws: ComposeError.staleDraft) { try await h.service.restoreDraft(id: first.id) }

        let second = try await draftWithFile(h)
        try await h.service.discardDraft(id: second.id)
        _ = try MailService(directory: h.directory, environment: h.service.env)
        #expect(!fm.fileExists(atPath: attachment(h, second, "Discarded").path))

        let third = try await draftWithFile(h)
        try await h.service.discardDraft(id: third.id)
        await h.service.removeAccount(account.id)
        #expect(!fm.fileExists(atPath: attachment(h, third, "Discarded").path))
        await #expect(throws: ComposeError.self) { try await h.service.restoreDraft(id: third.id) }
    }

    @Test func aiMarkAndRecordReturn() async throws {
        let t = try await AIHarness([])
        let r = try await t.call("create_draft", ["kind": "new", "account": .string(t.account.id), "to": ["a@b.com"], "subject": "s", "body": "b"])
        let id = try #require(r["draft_id"]?.string.flatMap(UUID.init))
        try await t.h.service.discardDraft(id: id)
        #expect(try await t.store.aiActivity().first?.items.first?.state == .discarded)
        try await t.h.service.restoreDraft(id: id)
        #expect(try await t.store.aiActivity().first?.items.first?.state == .created)
        #expect(await t.h.service.aiDraftClients()[id] == "Test AI")
        #expect(try await t.store.aiDraftMark(id)?.editable == true)
    }
}
