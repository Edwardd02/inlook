import Foundation
import Testing
@testable import MyMailCore

struct ConvenienceTests {
    @Test func signatureOnlyChangesOwnedBlock() {
        var draft = ComposeDraft(accountID: "a", kind: .reply)
        draft.body = "\n\n> 原信里的落款"
        draft.applySignature("学校签名")
        #expect(draft.body == "\n\n学校签名\n\n> 原信里的落款")
        draft.body = "你好" + draft.body
        draft.applySignature("个人签名")
        #expect(draft.body == "你好\n\n个人签名\n\n> 原信里的落款")
        draft.body = draft.body.replacingOccurrences(of: "个人签名", with: "手动修改")
        draft.applySignature("新签名")
        #expect(draft.body.contains("手动修改"))
        #expect(!draft.body.contains("新签名"))
    }

    @Test func deletedSignatureDoesNotReturn() {
        var draft = ComposeDraft(accountID: "a")
        draft.applySignature("落款")
        draft.body = "正文"
        draft.applySignature("另一落款")
        #expect(draft.body == "正文")
    }

    @Test func settingsPersistAndCredentialsStayOutOfDatabase() async throws {
        let h = try ServiceHarness(FakeIMAPServer())
        let a = try await h.addAccount(FakeIMAPServer())
        try await h.service.setSignature("中文\n签名", accountID: a.id)
        #expect(try await h.service.signature(accountID: a.id) == "中文\n签名")
        let config = SMTPSettings(host: "smtp.example.com", port: 587, security: .startTLS, username: "user", useAccountPassword: false, copy: .unknown)
        try config.validate()
        try await h.store.setSMTPSettings(config, accountID: a.id)
        let reopened = try MailStore(directory: h.directory)
        #expect(try await reopened.smtpSettings(accountID: a.id) == config)
        #expect(try await reopened.signature(accountID: a.id) == "中文\n签名")
        try await h.store.deleteAccount(a.id)
        #expect(try await h.store.smtpSettings(accountID: a.id) == nil)
    }

    @Test func unsafeHostAndInvalidPortRejected() {
        for host in ["smtp://example.com", "example.com/path", "example.com\nMAIL FROM:x", "-", "a b"] {
            #expect(throws: ComposeError.self) { try SMTPSettings(host: host, port: 465, security: .tls, username: "u", useAccountPassword: true, copy: .unknown).validate() }
        }
        #expect(throws: ComposeError.self) { try SMTPSettings(host: "smtp.example.com", port: 0, security: .tls, username: "u", useAccountPassword: true, copy: .unknown).validate() }
    }

    @Test func supplementaryUnicodeInRecipientDoesNotCrash() {
        let text = "👩🏽‍💻王"
        let edit = AddressCompletion.replacing(text, selection: NSRange(location: (text as NSString).length, length: 0), with: "王 <wang@example.com>")
        #expect(edit.text == "王 <wang@example.com>, ")
    }

    @Test func completionReplacesOnlyCaretAddress() {
        let text = "First <first@example.com>, 王, last@example.com"
        let caret = (text as NSString).range(of: "王").location + 1
        let edit = AddressCompletion.replacing(text, selection: NSRange(location: caret, length: 0), with: "王老师 <teacher@example.com>")
        #expect(edit.text == "First <first@example.com>, 王老师 <teacher@example.com>, last@example.com")
    }
}

private actor SMTPVerifier: MailSubmitting {
    var verifications: [SMTPRequest] = []
    var submissions: [SMTPRequest] = []
    var result: SMTPResult = .accepted
    func verify(_ request: SMTPRequest) async -> SMTPResult { verifications.append(request); return result }
    func submit(_ request: SMTPRequest) async -> SMTPResult { submissions.append(request); return .accepted }
    func fail() { result = .rejected("认证失败") }
}

struct ConvenienceServiceTests {
    @Test func verificationNeverSendsAndFailurePreservesConfiguration() async throws {
        let server = FakeIMAPServer(), smtp = SMTPVerifier()
        let h = try ServiceHarness(server, submitter: smtp)
        let a = try await h.addAccount(server, provider: "custom", host: "imap.example.com")
        let settings = SMTPSettings(host: "smtp.example.com", port: 587, security: .startTLS, username: "different", useAccountPassword: false, copy: .automatic)
        try await h.service.verifyAndSaveSMTP(settings, password: "separate-secret", accountID: a.id)
        #expect(await smtp.submissions.isEmpty)
        #expect(await smtp.verifications.first?.username == "different")
        #expect(await h.service.accounts().first?.canSend == true)
        await smtp.fail()
        var changed = settings; changed.host = "another.example.com"
        do { try await h.service.verifyAndSaveSMTP(changed, password: "new-secret", accountID: a.id); Issue.record("Expected rejection") } catch {}
        #expect(try await h.store.smtpSettings(accountID: a.id) == settings)
        #expect(h.credentials.password(for: "SMTP." + a.id) == "separate-secret")
        var draft = try await h.service.compose(kind: .new, accountID: a.id)
        draft.to = "recipient@example.com"
        #expect(try await h.service.send(draft) == .accepted)
        #expect(await smtp.submissions.first?.username == "different")
        #expect(await smtp.submissions.first?.secret == "separate-secret")
        await h.service.removeAccount(a.id)
        #expect(h.credentials.password(for: "SMTP." + a.id) == nil)
    }

    @Test func signatureRoundTripAndEmptySignatureSwitchPreserveTypedReply() async throws {
        let server = FakeIMAPServer(), h = try ServiceHarness(server)
        let a = try await h.addAccount(server)
        try await h.service.setSignature("中文落款", accountID: a.id)
        var draft = try await h.service.compose(kind: .new)
        draft.to = "recipient@example.com"
        draft.body = "您好" + draft.body
        try await h.service.saveDraft(draft)
        var saved = try #require(try await h.service.draft(id: draft.id))
        saved.applySignature("另一落款")
        #expect(saved.body == "您好\n\n另一落款")
        var reply = ComposeDraft(accountID: a.id, kind: .reply)
        reply.body = "\n\n> 引用"
        reply.applySignature("")
        reply.body = "回复内容" + reply.body
        reply.applySignature("落款")
        #expect(reply.body == "回复内容\n\n落款\n\n> 引用")
        reply.applySignature("")
        #expect(reply.body == "回复内容\n\n> 引用")
    }

    @Test func suggestionsExcludeSensitiveSourcesAndFollowAccountRemoval() async throws {
        let server = FakeIMAPServer(), h = try ServiceHarness(server)
        let a = try await h.addAccount(server)
        let folder = try await h.folder(a, .inbox)
        try await h.store.insertMessages(folderID: folder.id, [NewMessage(uid: 99, messageID: "<99@test>", date: Date(), fromName: "王老师", fromAddress: "teacher@example.com", to: a.email, cc: "王同学 <student@example.com>", subject: "主题", seen: true, size: 100, layout: nil, contentType: "text/plain")])
        let found = try await h.store.addressSuggestions("王", accountID: a.id)
        #expect(Set(found.map(\.address)) == ["teacher@example.com", "student@example.com"])
        var draft = ComposeDraft(accountID: a.id)
        draft.to = "Normal <normal@example.com>"; draft.bcc = "hidden@example.com"
        try await h.store.recordSentAddresses(draft, messageID: "<sent@test>", at: Date())
        #expect(try await h.store.addressSuggestions("hidden", accountID: a.id).isEmpty)
        #expect(try await h.store.addressSuggestions("normal", accountID: a.id).count == 1)
        let id = try #require(try await h.store.idsForUIDs(folderID: folder.id, [99])[99])
        try await h.service.markSpam(id)
        #expect(try await h.store.addressSuggestions("王", accountID: a.id).isEmpty)
        await h.service.removeAccount(a.id)
        #expect(try await h.store.addressSuggestions("normal", accountID: a.id).isEmpty)
    }

    @Test func addressQueryAtTenThousandContacts() async throws {
        let server = FakeIMAPServer(), h = try ServiceHarness(server)
        let a = try await h.addAccount(server)
        let folder = try await h.folder(a, .inbox)
        var rows: [NewMessage] = []
        for i in 1...10_000 {
            rows.append(NewMessage(uid: UInt32(i), messageID: nil, date: Date(timeIntervalSince1970: Double(i)), fromName: "联系人\(i)", fromAddress: "person\(i)@example.com", to: a.email, cc: "", subject: "地址测试", seen: true, size: 100, layout: nil, contentType: "text/plain"))
        }
        try await h.store.insertMessages(folderID: folder.id, rows)
        for query in ["联系人", "person42", "PERSON", "missing"] {
            var samples: [Duration] = []
            for _ in 0..<20 {
                let start = ContinuousClock.now
                let found = try await h.store.addressSuggestions(query, accountID: a.id)
                samples.append(ContinuousClock.now - start)
                #expect(found.count <= 10)
            }
            samples.sort()
            print("地址建议 \(query) p95: \(samples[18])")
            #expect(samples[18] < .milliseconds(150))
        }
    }
}
