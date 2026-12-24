import Testing
import Foundation
import MyMailCore
@testable import inlook

@MainActor
struct ComposeModelTests {
    @Test func removingIncompleteForwardPreservesWrittenTextAndSignature() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let service = try MailService(directory: url)
        var draft = ComposeDraft(accountID: "test", kind: .forward)
        draft.body = "\n\n---------- 转发邮件 ----------\n原文不完整"
        draft.incompleteBody = true
        draft.applySignature("签名")
        draft.body = "我的说明" + draft.body
        let editor = ComposeModel(draft: draft, service: service)
        editor.removeIncompleteQuote()
        #expect(editor.draft.body == "我的说明\n\n签名")
        #expect(editor.draft.signatureTail == "")
        #expect(!editor.draft.incompleteBody)
    }

    @Test func unopenedTemplateDoesNotSaveAndFailedCloseKeepsText() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let service = try MailService(directory: url)
        let editor = ComposeModel(draft: ComposeDraft(accountID: "missing"), service: service)
        #expect(await editor.flush())
        #expect(try await service.drafts().isEmpty)
        editor.draft.body = "未保存的内容"
        editor.draft.to = "尚未输完"
        #expect(editor.draft.revision == 2)
        #expect(await editor.flush() == false)
        #expect(editor.error != nil)
        #expect(editor.draft.body == "未保存的内容")
        #expect(!editor.finished)
    }

    @Test(arguments: ["zh-Hans", "en", "ja"])
    func removingIncompleteOldForwardRecognisesEveryLanguage(language: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let service = try MailService(directory: url)
        let marker = L10n.render("---------- 转发邮件 ----------", language: language)
        var draft = ComposeDraft(accountID: "test", kind: .forward)
        draft.body = "My note\n\n\(marker)\nOld message"
        draft.incompleteBody = true
        let editor = ComposeModel(draft: draft, service: service)

        editor.removeIncompleteQuote()

        #expect(editor.draft.body == "My note\n\n")
        #expect(!editor.draft.incompleteBody)
    }

    @Test(arguments: ["收件人", "To", "宛先"])
    func composeFieldMatchesStableAndTranslatedNames(name: String) {
        #expect(ComposeField.matching(name) == .to)
    }
}

@Suite("写信保存状态")
@MainActor struct ComposeSaveStateTests {
    @Test func failureIsNotCalledSaved() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let service = try MailService(directory: url)
        let editor = ComposeModel(draft: ComposeDraft(accountID: "missing"), service: service)
        #expect(editor.saveState == .untouched)
        editor.draft.body = "内容"
        #expect(editor.saveState == .saving)
        #expect(await editor.flush() == false)
        #expect(editor.saveState == .failed)
        editor.draft.body = "再改"
        #expect(editor.saveState == .saving)
        let restored = ComposeDraft(accountID: "missing")
        #expect(ComposeModel(draft: restored, service: service, restored: true).saveState == .saved(restored.updatedAt))
    }

    @Test func recipientsMayBeInAnyField() {
        var d = ComposeDraft(accountID: "a")
        #expect(!d.hasRecipients)
        d.to = " , ；"
        #expect(!d.hasRecipients)
        d.bcc = "x@y.z"
        #expect(d.hasRecipients)
    }

    @Test func discardingAnEditedDraftOffersUndo() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let service = try MailService(directory: url)
        let model = AppModel(service: service)
        let editor = ComposeModel(draft: ComposeDraft(accountID: "missing"), service: service)
        editor.owner = model
        await editor.discard()
        #expect(model.discardedDrafts.isEmpty) // nothing was written
        let second = ComposeModel(draft: ComposeDraft(accountID: "missing"), service: service)
        second.owner = model
        second.draft.subject = "主题"
        await second.discard()
        #expect(second.finished && model.discardedDrafts.map(\.subject) == ["主题"])
    }
}
