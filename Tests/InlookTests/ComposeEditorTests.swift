import Testing
import MyMailCore
@testable import inlook

@Suite("写信输入")
struct ComposeEditorTests {
    @Test func initialFocus() {
        #expect(ComposeField.initial(for: .new) == .to)
        #expect(ComposeField.initial(for: .forward) == .to)
        #expect(ComposeField.initial(for: .reply) == .body)
        #expect(ComposeField.initial(for: .replyAll) == .body)
    }

    @Test func validationFocus() {
        #expect(ComposeField(rawValue: "收件人") == .to)
        #expect(ComposeField(rawValue: "抄送") == .cc)
        #expect(ComposeField(rawValue: "密送") == .bcc)
        #expect(ComposeField(rawValue: "主题") == .subject)
    }

    @Test func returnCompletesOneAddressAndPreservesNames() {
        let value = #""Chen, Li" <li@example.org>"#
        let completed = ComposeField.completingAddress(value)
        #expect(completed == value + ", ")
        #expect(ComposeField.completingAddress(completed) == completed)
        #expect(ComposeField.completingAddress(value + "；") == value + "；")
        #expect(ComposeField.completingAddress("") == "")
    }
}
