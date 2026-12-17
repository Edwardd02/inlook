import Foundation
import Testing
@testable import MyMailCore

private actor RecordingSubmission: MailSubmitting {
    private(set) var requests: [SMTPRequest] = []
    var result: SMTPResult
    init(_ result: SMTPResult) { self.result = result }

    func submit(_ request: SMTPRequest) async -> SMTPResult {
        requests.append(request)
        try? await Task.sleep(for: .milliseconds(40))
        return result
    }
}

@Suite struct ComposeServiceTests {
    @Test(arguments: [true, false])
    func explicitSubmissionOnly(google: Bool) async throws {
        let server = FakeIMAPServer()
        let recorder = RecordingSubmission(.accepted)
        let h = try ServiceHarness(server, submitter: recorder)
        let a = try await google ? h.addGoogleAccount(server) : h.addAccount(server)
        var draft = try await h.service.compose(kind: .new)
        #expect(draft.accountID == a.id)
        draft.bcc = "hidden@example.org"
        draft.body = "你好"
        try await h.service.saveDraft(draft)
        #expect(await recorder.requests.isEmpty)
        let snapshot = draft
        async let first = try? h.service.send(snapshot)
        async let second = try? h.service.send(snapshot)
        let results = await [first, second].compactMap { $0 }
        #expect(results == [.accepted])
        #expect(try await h.service.drafts().isEmpty)
        await #expect(throws: ComposeError.staleDraft) { try await h.service.saveDraft(snapshot) }
        await #expect(throws: ComposeError.staleDraft) { _ = try await h.service.send(snapshot) }
        let requests = await recorder.requests
        #expect(requests.count == 1)
        let r = try #require(requests.first)
        #expect(r.oauth == google)
        #expect(r.recipients == ["hidden@example.org"])
        #expect(r.from == a.email)
        #expect(!FileManager.default.fileExists(atPath: r.file.path))
        #expect(server.commands("APPEND").isEmpty)
    }

    @Test(arguments: [SMTPResult.uncertain, .rejected("离线")])
    func preservesSnapshot(result: SMTPResult) async throws {
        let server = FakeIMAPServer()
        let recorder = RecordingSubmission(result)
        let h = try ServiceHarness(server, submitter: recorder)
        try await h.addAccount(server)
        var d = try await h.service.compose(kind: .new)
        d.to = "someone@example.org"
        let outcome = try await h.service.send(d)
        #expect(outcome == (result == .uncertain ? .uncertain : .rejected("离线")))
        let reopened = try MailService(directory: h.directory, environment: h.service.env)
        let saved = try #require(try await reopened.draft(id: d.id))
        #expect(saved.to == d.to)
        #expect(saved.submissionState == (result == .uncertain ? .uncertain : .editable))
        #expect(await recorder.requests.count == 1)
    }

    @Test func localFilesSurviveCacheAndAccountSwitch() async throws {
        let server = FakeIMAPServer()
        let recorder = RecordingSubmission(.accepted)
        let h = try ServiceHarness(server, submitter: recorder)
        let first = try await h.addAccount(server)
        let other = try await h.addAccount(server, provider: "icloud", host: "imap.mail.me.com")
        var d = try await h.service.compose(kind: .new, accountID: first.id)
        let source = h.directory.appendingPathComponent("材料.txt")
        try Data("附件".utf8).write(to: source)
        let a = await h.service.importAttachment(source, draftID: d.id)
        let b = await h.service.importAttachment(source, draftID: d.id)
        d.attachments = [a,b]
        try await h.service.saveDraft(d)
        try FileManager.default.removeItem(at: source)
        d.accountID = other.id
        d.revision += 1
        d.to = "test@example.org"
        d.attachments.removeFirst()
        try await h.service.saveDraft(d)
        await h.service.clearCache()
        await h.service.removeAccount(first.id)
        let dir = h.directory.appendingPathComponent("Drafts/\(d.id.uuidString)")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(a.id.uuidString).path))
        #expect(try Data(contentsOf: dir.appendingPathComponent(b.id.uuidString)) == Data("附件".utf8))
        #expect(try await h.service.send(d) == .acceptedCopyWarning)
        #expect(await recorder.requests.count == 1)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(try await h.service.drafts().isEmpty)
    }

    @Test func validationNeverSubmits() async throws {
        let server = FakeIMAPServer()
        let recorder = RecordingSubmission(.accepted)
        let h = try ServiceHarness(server, submitter: recorder)
        let a = try await h.addAccount(server)
        var d = try await h.service.compose(kind: .new)
        d.to = "bad"
        await #expect(throws: ComposeError.self) { _ = try await h.service.send(d) }
        d.revision += 1
        d.to = "ok@example.org"
        d.attachments = [await h.service.importAttachment(h.directory.appendingPathComponent("gone"), draftID: d.id)]
        await #expect(throws: ComposeError.missingAttachment("gone")) { _ = try await h.service.send(d) }
        try await h.service.saveDraft(d)
        await h.service.removeAccount(a.id)
        #expect(try await h.service.drafts().isEmpty)
        await #expect(throws: ComposeError.self) { _ = try await h.service.send(d) }
        #expect(await recorder.requests.isEmpty)
    }
}
