import Testing
@testable import MyMailCore

@Suite("邮件头解码")
struct HeaderDecodingTests {
    @Test func base64Word() {
        #expect(HeaderDecoding.decodeEncodedWords("=?UTF-8?B?5Lit5paH?=") == "中文")
    }

    @Test func qWord() {
        #expect(HeaderDecoding.decodeEncodedWords("=?utf-8?Q?Caf=C3=A9_au_lait?=") == "Café au lait")
    }

    @Test func multibyteCharacterSplitAcrossWords() {
        #expect(HeaderDecoding.decodeEncodedWords("=?UTF-8?B?5Lit5g==?= =?UTF-8?B?loc=?=") == "中文")
        #expect(HeaderDecoding.decodeEncodedWords("=?GB2312?Q?=BB=E1=D2=E9=BC?=\r\n =?GB2312?Q?=CD=D2=AA?=") == "会议纪要")
    }

    @Test func mixedPlainAndEncoded() {
        #expect(HeaderDecoding.decodeEncodedWords("Re: =?UTF-8?B?5Lit5paH?= report") == "Re: 中文 report")
        #expect(HeaderDecoding.decodeEncodedWords("=?UTF-8?B?5Lit?= =?UTF-8?B?5paH?=") == "中文")
    }

    @Test func differentCharsetsAreDecodedSeparately() {
        #expect(HeaderDecoding.decodeEncodedWords("=?GBK?B?sajP+g==?= =?UTF-8?B?5Lit5paH?=") == "报销中文")
    }

    @Test func plainTextIsUntouched() {
        #expect(HeaderDecoding.decodeEncodedWords("Hello world") == "Hello world")
        #expect(HeaderDecoding.decodeEncodedWords("") == "")
    }

    @Test func parameterizedValueAndQuotes() {
        let r = HeaderDecoding.parseParameterized(#"TEXT/Plain; name="a;b.txt"; Charset=GBK"#)
        #expect(r.value == "text/plain")
        #expect(r.parameters["name"] == "a;b.txt")
        #expect(r.parameters["charset"] == "GBK")
    }

    @Test func rfc2231Continuation() {
        let r = HeaderDecoding.parseParameterized("attachment;\r\n\tfilename*0*=utf-8''%E6%8A%A5;\r\n\tfilename*1*=%E5%91%8A.pdf")
        #expect(r.value == "attachment")
        #expect(r.parameters["filename"] == "报告.pdf")
    }

    @Test func rfc2231WithCharset() {
        #expect(HeaderDecoding.parseParameterized("attachment; filename*=GBK''%B1%A8%B8%E6.pdf").parameters["filename"] == "报告.pdf")
    }

    @Test func rfc2047InsideQuotedFilename() {
        #expect(HeaderDecoding.parseParameterized(#"attachment; filename="=?GBK?B?sai45i5wZGY=?=""#).parameters["filename"] == "报告.pdf")
    }

    @Test func boundaryIsNotDecoded() {
        let r = HeaderDecoding.parseParameterized(#"multipart/mixed; boundary="----=_NextPart_000_0001""#)
        #expect(r.parameters["boundary"] == "----=_NextPart_000_0001")
    }

    @Test(arguments: [
        (#""张三" <zhang@example.com>"#, "张三", "zhang@example.com"),
        ("zhang@example.com", "", "zhang@example.com"),
        ("<a@b.com>", "", "a@b.com"),
        ("Zhang San <a@b>", "Zhang San", "a@b"),
        ("", "", ""),
    ])
    func addresses(input: String, name: String, address: String) {
        let r = HeaderDecoding.parseAddress(input)
        #expect(r.name == name)
        #expect(r.address == address)
    }
}
