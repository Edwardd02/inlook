import Testing
@testable import MyMailCore

@Suite("修改版 UTF-7")
struct ModifiedUTF7Tests {
    @Test(arguments: [
        ("&XfJT0ZAB-", "已发送"),
        ("[Gmail]/&XfJT0ZCuTvY-", "[Gmail]/已发邮件"),
        ("Hello &ZeVnLIqe-", "Hello 日本語"),
        ("&-", "&"),
        ("A&-B", "A&B"),
        ("INBOX", "INBOX"),
        ("Sent Messages", "Sent Messages"),
    ])
    func decodes(raw: String, expected: String) {
        #expect(ModifiedUTF7.decode(raw) == expected)
    }

    @Test func malformedInputIsKeptReadable() {
        #expect(ModifiedUTF7.decode("&abc") == "&abc")
        #expect(ModifiedUTF7.decode("&!!-") == "&!!-")
    }
}
