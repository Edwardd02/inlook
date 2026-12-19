import Foundation
import Testing
@testable import MyMailCore

@Suite("OLM 邮件转换")
struct OLMMessageTests {
    func build(_ m: ArchiveFixtures.OLMMail, attachments: [String: [UInt8]] = [:]) throws -> (OLMMessage, ParsedMessage, [String]) {
        let urls = m.attachments.enumerated().map { "att/\($0.offset)" }
        let xml = ArchiveFixtures.olmXML(m, attachmentURLs: urls)
        let message = try #require(try OLMMessage.parse(Array(xml.utf8)))
        var files: [String: [UInt8]] = [:]
        for (i, a) in m.attachments.enumerated() { if let d = a.3 { files["att/\(i)"] = d } }
        let built = message.rfc822 { files[$0] }
        return (message, MIMEParser.parse(built.raw), built.missing)
    }

    @Test func mapsHeadersAndReadsTimesAsUTC() throws {
        var m = ArchiveFixtures.OLMMail(folders: ["Inbox"], subject: "关于毕业论文 & 答辩", messageID: "<abc@school.edu>")
        m.cc = [("李同学", "li@school.edu")]
        let (message, parsed, missing) = try build(m)
        #expect(missing.isEmpty)
        #expect(parsed.headers.subject == "关于毕业论文 & 答辩")
        #expect(parsed.headers.fromName == "王老师" && parsed.headers.fromAddress == "teacher@school.edu")
        #expect(parsed.headers.to.contains("me@school.edu") && parsed.headers.cc.contains("li@school.edu"))
        #expect(parsed.headers.messageID == "<abc@school.edu>")
        #expect(parsed.headers.date == Date(timeIntervalSince1970: 1_622_051_740)) // 2021-05-26T17:55:40Z
        #expect(message.isRead == true && !message.isFlagged)
        #expect(parsed.text == "正文")
    }

    @Test func fallsBackToReceivedTimeAndSenderAddress() throws {
        var m = ArchiveFixtures.OLMMail(folders: [], subject: "x")
        m.sent = nil
        m.received = "2020-01-02T03:04:05.123Z"
        m.from = nil
        let xml = ArchiveFixtures.olmXML(m, attachmentURLs: [])
            .replacingOccurrences(of: "<OPFMessageCopySubject>", with:
                "<OPFMessageCopySenderAddress><emailAddress OPFContactEmailAddressAddress=\"s@x.com\" OPFContactEmailAddressName=\"S\"/></OPFMessageCopySenderAddress><OPFMessageCopySubject>")
        let message = try #require(try OLMMessage.parse(Array(xml.utf8)))
        let parsed = MIMEParser.parse(message.rfc822 { _ in nil }.raw)
        #expect(parsed.headers.date == Date(timeIntervalSince1970: 1_577_934_245))
        #expect(parsed.headers.fromAddress == "s@x.com")
    }

    @Test func htmlInlineImagesAndAttachments() throws {
        var m = ArchiveFixtures.OLMMail(folders: ["Inbox"], subject: "图片")
        m.text = "纯文本"
        m.html = "<p>见图 <img src=\"cid:logo1\"></p>"
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 1, 2, 3]
        let pdf = Array("%PDF-1.4 测试".utf8)
        m.attachments = [("logo.png", "image/png", "logo1", png), ("成绩单 2021.pdf", "application/pdf", "", pdf)]
        let (_, parsed, _) = try build(m)
        #expect(parsed.text == "纯文本")
        #expect(parsed.rawHTML?.contains("cid:logo1") == true)
        #expect(parsed.html?.contains("data:image/png;base64,") == true) // shown inline when reading
        let inline = try #require(parsed.attachments.first { $0.isInline })
        #expect(inline.data == png && inline.contentID == "logo1")
        let file = try #require(parsed.attachments.first { !$0.isInline })
        #expect(file.filename == "成绩单 2021.pdf" && file.data == pdf && file.mimeType == "application/pdf")
    }

    @Test func readAndFlagValues() throws {
        for (value, expected) in [("1", true), ("TRUE", true), ("yes", true), ("0", false), ("false", false), ("maybe", nil), (nil, nil)] as [(String?, Bool?)] {
            var m = ArchiveFixtures.OLMMail(folders: [], subject: "x")
            m.read = value
            #expect(try build(m).0.isRead == expected)
        }
        for (value, expected) in [("1", true), ("2", true), ("0", false), ("", false), (nil, false)] as [(String?, Bool)] {
            var m = ArchiveFixtures.OLMMail(folders: [], subject: "x")
            m.flag = value
            #expect(try build(m).0.isFlagged == expected)
        }
    }

    @Test func missingAttachmentIsNotedButTheMessageIsKept() throws {
        var m = ArchiveFixtures.OLMMail(folders: [], subject: "缺附件")
        m.attachments = [("丢失.docx", "application/msword", "", nil)]
        let (_, parsed, missing) = try build(m)
        #expect(missing == ["丢失.docx"])
        #expect(parsed.text?.contains("丢失.docx") == true)
        #expect(parsed.attachments.isEmpty)
    }

    @Test func headerInjectionIsIgnored() throws {
        var m = ArchiveFixtures.OLMMail(folders: [], subject: "a\nBcc: evil@x.com")
        m.from = ("Evil\r\nBcc: x@y", "a@b.com")
        let (message, parsed, _) = try build(m)
        #expect(parsed.headers.subject == "a Bcc: evil@x.com")
        #expect(parsed.headers.fromAddress == "a@b.com")
        // No line of the rebuilt message starts a Bcc header (XML turns line breaks in attributes into spaces).
        let raw = String(decoding: message.rfc822 { _ in nil }.raw, as: UTF8.self)
        #expect(!raw.contains("\r\nBcc:") && !raw.contains("\nBcc:"))
    }

    @Test func nonMessageDocumentsAreRecognized() throws {
        #expect(try OLMMessage.parse(Array("<contacts><contact/></contacts>".utf8)) == nil)
        #expect(throws: (any Error).self) { try OLMMessage.parse(Array("<emails><email>".utf8)) }
    }
}
