import Foundation
import Testing
@testable import MyMailCore

@Suite("邮件写出")
struct ComposeMIMETests {
    private let sender = Account(id: "a", email: "me@example.com", displayName: "李四",
                                 provider: "custom", host: "example.com", port: 993,
                                 username: "me", createdAt: Date())

    private func encode(_ draft: ComposeDraft, data: [Data] = []) throws -> String {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (attachment, content) in zip(draft.attachments, data) {
            try content.write(to: directory.appending(path: attachment.id.uuidString))
        }
        let file = directory.appending(path: "message.eml")
        let id = try OutgoingMIME.write(draft, sender: sender, recipients: Recipients(draft),
                                        directory: directory, file: file)
        let message = try String(contentsOf: file, encoding: .ascii)
        #expect(message.contains("Message-ID: \(id)\r\n"))
        #expect(message.hasSuffix("\r\n"))
        #expect(message.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 998 })
        return message
    }

    @Test func chineseAndRepeatedFilenamesRoundTrip() throws {
        var draft = ComposeDraft(accountID: sender.id)
        draft.to = #""张三, 三" <a@domain.test>"#
        draft.cc = "b@domain.test, a@domain.test"
        draft.bcc = "secret@example.com"
        draft.subject = String(repeating: "课程作业 🙂 ", count: 80) + "结束"
        draft.body = "第一行\n.\r\n.正文\rend"
        let data = [Data((0..<130001).map { UInt8(truncatingIfNeeded: $0) }), Data()]
        let filename = String(repeating: "中文", count: 20) + " 1;%#.dat"
        draft.attachments = data.map { DraftAttachment(filename: filename, size: Int64($0.count), state: .ready) }
        let raw = try encode(draft, data: data)
        #expect(!raw.lowercased().contains("bcc:"))
        #expect(!raw.contains("secret@example.com"))
        let parsed = MIMEParser.parse(Array(raw.utf8))
        #expect(parsed.headers.fromName == sender.displayName)
        #expect(parsed.headers.fromAddress == sender.email)
        #expect(parsed.headers.date != nil)
        #expect(parsed.headers.subject == draft.subject)
        #expect(parsed.headers.replyContext.to == [draft.to])
        #expect(parsed.headers.cc == "b@domain.test")
        #expect(parsed.text == "第一行\r\n.\r\n.正文\r\nend")
        #expect(parsed.attachments.map(\.filename) == [filename, filename])
        #expect(parsed.attachments.map { Data($0.data) } == data)
    }

    @Test func bccOnlyEmptySubjectAndUniqueID() throws {
        var draft = ComposeDraft(accountID: sender.id)
        draft.bcc = "hidden@example.com"
        let raw = try encode(draft)
        #expect(!raw.contains("hidden@example.com"))
        #expect(!raw.lowercased().contains("bcc:"))
        #expect(MIMEParser.parseHeaders(Array(raw.utf8)).subject.isEmpty)
        #expect(try encode(draft) != raw)
    }

    @Test func onlyRepliesInheritValidIDs() throws {
        var draft = ComposeDraft(accountID: sender.id, kind: .reply)
        draft.to = "target@example.com"
        draft.source = ComposeSource(id: 1, accountID: sender.id, folderPath: "INBOX", uidValidity: 1, uid: 1,
                                     messageID: "<parent@local>", references: ["<first@local>", "junk\nX: bad"])
        let raw = try encode(draft)
        #expect(raw.contains("In-Reply-To: <parent@local>"))
        #expect(MIMEParser.parseHeaders(Array(raw.utf8)).replyContext.references == ["<first@local>", "<parent@local>"])
        #expect(!raw.contains("X: bad"))
        draft.kind = .forward
        #expect(try !encode(draft).contains("In-Reply-To:"))
        #expect(try !encode(draft).contains("References:"))
        draft.kind = .replyAll
        draft.source?.messageID = "<parent@local>\r\nX: bad"
        #expect(try !encode(draft).contains("In-Reply-To:"))
    }

    @Test func missingAndUnsafeFields() {
        var draft = ComposeDraft(accountID: sender.id)
        draft.to = "target@example.com"
        draft.subject = "ok\r\nBcc: bad"
        #expect(throws: ComposeError.invalidField("主题")) { try encode(draft) }
        draft.subject = ""
        draft.attachments = [DraftAttachment(filename: "bad\nX: malicious", state: .ready)]
        #expect(throws: ComposeError.self) { try encode(draft, data: [Data()]) }
        draft.attachments = [DraftAttachment(filename: "bad", mimeType: "text/plain\r\nX: malicious", state: .ready)]
        #expect(throws: ComposeError.missingAttachment("bad")) { try encode(draft, data: [Data()]) }
        draft.attachments = [DraftAttachment(filename: "missing", size: 5, state: .ready)]
        #expect(throws: ComposeError.missingAttachment("missing")) { try encode(draft) }
        #expect(throws: ComposeError.missingAttachment("missing")) { try encode(draft, data: [Data()]) }
    }
}
