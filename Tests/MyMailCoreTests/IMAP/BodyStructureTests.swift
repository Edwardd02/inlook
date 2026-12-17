import Testing
@testable import MyMailCore

private func layout(_ s: String) -> MessageLayout? {
    var t = IMAPTokenizer(Array(s.utf8))
    guard let v = t.next() else { return nil }
    return BodyStructure.parse(v)
}

@Suite("BODYSTRUCTURE 解析")
struct BodyStructureTests {
    @Test func singleTextPart() throws {
        let l = try #require(layout(#"("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "QUOTED-PRINTABLE" 1234 20 NIL NIL NIL NIL)"#))
        #expect(l.textParts.count == 1)
        let p = l.textParts[0]
        #expect(p.partID == "1")
        #expect(p.mimeType == "text/plain")
        #expect(p.charset == "UTF-8")
        #expect(p.encoding == "quoted-printable")
        #expect(p.size == 1234)
        #expect(l.attachments.isEmpty)
    }

    @Test func gmailMixedWithAlternativeAndAttachment() throws {
        let s = #"((("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "BASE64" 100 2 NIL NIL NIL NIL)("TEXT" "HTML" ("CHARSET" "UTF-8") NIL NIL "BASE64" 300 5 NIL NIL NIL NIL) "ALTERNATIVE" ("BOUNDARY" "b1") NIL NIL NIL)("APPLICATION" "PDF" ("NAME" "report.pdf") NIL NIL "BASE64" 20000 NIL ("ATTACHMENT" ("FILENAME" "report.pdf")) NIL NIL) "MIXED" ("BOUNDARY" "b0") NIL NIL NIL)"#
        let l = try #require(layout(s))
        #expect(l.textParts.map(\.partID) == ["1.1", "1.2"])
        #expect(l.textParts.map(\.mimeType) == ["text/plain", "text/html"])
        #expect(l.attachments.count == 1)
        let a = l.attachments[0]
        #expect(a.partID == "2")
        #expect(a.mimeType == "application/pdf")
        #expect(a.filename == "report.pdf")
        #expect(a.disposition == "attachment")
        #expect(!a.isInline)
    }

    @Test func rfc2231AndRfc2047FilenamesAreDecoded() throws {
        let s = #"(("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 5 1 NIL NIL NIL NIL)("APPLICATION" "PDF" NIL NIL NIL "BASE64" 10 NIL ("ATTACHMENT" ("FILENAME*" "utf-8''%E6%8A%A5%E5%91%8A.pdf")) NIL NIL)("APPLICATION" "PDF" ("NAME" "=?GBK?B?sai45i5wZGY=?=") NIL NIL "BASE64" 10 NIL NIL NIL NIL) "MIXED" ("BOUNDARY" "x") NIL NIL NIL)"#
        let l = try #require(layout(s))
        #expect(l.attachments.map(\.filename) == ["报告.pdf", "报告.pdf"])
    }

    @Test func relatedInlineImage() throws {
        let s = #"(("TEXT" "HTML" ("CHARSET" "utf-8") NIL NIL "7BIT" 50 2 NIL NIL NIL NIL)("IMAGE" "PNG" ("NAME" "logo.png") "<logo@x>" NIL "BASE64" 400 NIL ("INLINE" ("FILENAME" "logo.png")) NIL NIL) "RELATED" ("TYPE" "text/html" "BOUNDARY" "r") NIL NIL NIL)"#
        let l = try #require(layout(s))
        #expect(l.textParts.map(\.partID) == ["1"])
        #expect(l.attachments.count == 1)
        #expect(l.attachments[0].partID == "2")
        #expect(l.attachments[0].contentID == "logo@x")
        #expect(l.attachments[0].isInline)
    }

    @Test func inlineImageWithoutContentIDIsAnAttachment() throws {
        // Apple Mail 把用户插入的照片标为 inline，但没有 Content-ID，用户期望它出现在附件栏
        let s = #"(("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 5 1 NIL NIL NIL NIL)("IMAGE" "JPEG" ("NAME" "photo.jpg") NIL NIL "BASE64" 400 NIL ("INLINE" ("FILENAME" "photo.jpg")) NIL NIL) "MIXED" ("BOUNDARY" "r") NIL NIL NIL)"#
        let l = try #require(layout(s))
        #expect(l.attachments.count == 1)
        #expect(!l.attachments[0].isInline)
    }

    @Test func messageRfc822IsAnAttachmentAndNotDescended() throws {
        let s = #"(("TEXT" "PLAIN" ("CHARSET" "us-ascii") NIL NIL "7BIT" 10 1 NIL NIL NIL NIL)("MESSAGE" "RFC822" NIL NIL NIL "7BIT" 500 ("Mon, 1 Jan 2026 00:00:00 +0000" "Fwd" NIL NIL NIL NIL NIL NIL NIL NIL) ("TEXT" "PLAIN" ("CHARSET" "us-ascii") NIL NIL "7BIT" 20 1 NIL NIL NIL NIL) 12 NIL NIL NIL NIL) "MIXED" ("BOUNDARY" "x") NIL NIL NIL)"#
        let l = try #require(layout(s))
        #expect(l.textParts.map(\.partID) == ["1"])
        #expect(l.attachments.map(\.partID) == ["2"])
        #expect(l.attachments[0].mimeType == "message/rfc822")
    }

    @Test func textPartMarkedAsAttachmentIsNotBody() throws {
        let s = #"(("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 5 1 NIL NIL NIL NIL)("TEXT" "PLAIN" ("CHARSET" "utf-8" "NAME" "notes.txt") NIL NIL "BASE64" 30 1 NIL ("ATTACHMENT" ("FILENAME" "notes.txt")) NIL NIL) "MIXED" ("BOUNDARY" "x") NIL NIL NIL)"#
        let l = try #require(layout(s))
        #expect(l.textParts.map(\.partID) == ["1"])
        #expect(l.attachments.map(\.filename) == ["notes.txt"])
    }

    @Test func lowercaseTypesAreAccepted() throws {
        let l = try #require(layout(#"("text" "html" ("charset" "gbk") NIL NIL "base64" 99 3 NIL NIL NIL NIL)"#))
        #expect(l.textParts.first?.mimeType == "text/html")
        #expect(l.textParts.first?.charset == "gbk")
        #expect(l.textParts.first?.encoding == "base64")
    }

    @Test func malformedReturnsNilWithoutCrashing() {
        #expect(layout(#"("TEXT")"#) == nil)
        #expect(layout("NIL") == nil)
        #expect(layout("(((") == nil)
    }
}
