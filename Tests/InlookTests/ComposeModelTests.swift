import Testing
import Foundation
import MyMailCore
@testable import inlook

@MainActor
struct ComposeModelTests {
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
}
