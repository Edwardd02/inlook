import Testing
@testable import MyMailCore

@Suite("字符集与传输编码")
struct DecodingTests {
    @Test(arguments: [
        ([0xD6, 0xD0, 0xCE, 0xC4] as [UInt8], "gb2312", "中文"),
        ([0xB1, 0xA8, 0xCF, 0xFA], "GBK", "报销"),
        ([0xB1, 0xA8, 0xCF, 0xFA], "gb18030", "报销"),
        ([0xB1, 0xA8, 0xCF, 0xFA], "x-gbk", "报销"),
        ([0xA4, 0xA4, 0xA4, 0xE5], "big5", "中文"),
        ([0xE4, 0xB8, 0xAD, 0xE6, 0x96, 0x87], "UTF-8", "中文"),
        ([0xE4, 0xB8, 0xAD, 0xE6, 0x96, 0x87], "\"utf-8\"", "中文"),
        ([0x43, 0x61, 0x66, 0xE9], "iso-8859-1", "Café"),
        ([0x68, 0x69], "us-ascii", "hi"),
    ])
    func charsets(input: [UInt8], charset: String, expected: String) {
        #expect(Charset.decode(input, charset: charset) == expected)
    }

    @Test func unknownCharsetFallsBackToUTF8() {
        #expect(Charset.decode(bytes("中文"), charset: "x-made-up") == "中文")
        #expect(Charset.decode(bytes("中文"), charset: nil) == "中文")
    }

    @Test func mislabeledGBKFallsBackToGB18030() {
        // 声称 UTF-8 实际是 GBK：不应变成乱码
        #expect(Charset.decode([0xB1, 0xA8, 0xCF, 0xFA], charset: "utf-8") == "报销")
    }

    @Test func unlabeledHeaderBytes() {
        #expect(Charset.decodeUnlabeled(bytes("标题")) == "标题")
        #expect(Charset.decodeUnlabeled([0xB1, 0xA8, 0xCF, 0xFA]) == "报销")
    }

    @Test func base64IsLenient() {
        #expect(TransferDecoding.base64(bytes("5Lit\r\n5paH")) == bytes("中文"))
        #expect(TransferDecoding.base64(bytes("5Lit5paH!!@@")) == bytes("中文"))
        #expect(TransferDecoding.base64(bytes("aGk")) == bytes("hi")) // 缺少补位
        #expect(TransferDecoding.base64(bytes("aGk=\r\n")) == bytes("hi"))
        #expect(TransferDecoding.base64([]) == [])
    }

    @Test func quotedPrintable() {
        #expect(TransferDecoding.quotedPrintable(bytes("Caf=E9 =\r\nau lait")) == [0x43, 0x61, 0x66, 0xE9, 0x20, 0x61, 0x75, 0x20, 0x6C, 0x61, 0x69, 0x74])
        #expect(TransferDecoding.quotedPrintable(bytes("a=\nb")) == bytes("ab"))
        #expect(TransferDecoding.quotedPrintable(bytes("=e4=b8=ad")) == [0xE4, 0xB8, 0xAD])
        #expect(TransferDecoding.quotedPrintable(bytes("x=ZZy")) == bytes("x=ZZy"))
        #expect(TransferDecoding.quotedPrintable(bytes("end=")) == bytes("end="))
    }

    @Test func decodeByEncodingName() {
        #expect(TransferDecoding.decode(bytes("aGk="), encoding: "BASE64") == bytes("hi"))
        #expect(TransferDecoding.decode(bytes("a=3Db"), encoding: "Quoted-Printable") == bytes("a=b"))
        #expect(TransferDecoding.decode(bytes("raw"), encoding: "8bit") == bytes("raw"))
        #expect(TransferDecoding.decode(bytes("raw"), encoding: nil) == bytes("raw"))
    }
}
