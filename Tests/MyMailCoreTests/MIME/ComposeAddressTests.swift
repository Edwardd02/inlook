import Foundation
import Testing
@testable import MyMailCore

@Suite("收件人与回复地址")
struct ComposeAddressTests {
    @Test func rawHeadersSplitBeforeDecoding() {
        let raw = """
        From: Author <author@example.com>
        Reply-To: =?utf-8?Q?Doe=2C_Jane?= <reply@example.com>
        To: me@example.com, REPLY@example.com,
            "Lee, L" <team@example.com>
        Cc: TEAM@example.com, other@example.com
        Cc: assistant@example.com
        Bcc: hidden@example.com
        References: <one@local>
          <two@local> garbage
        In-Reply-To: <unused@local>

        """
        let context = MIMEParser.parseHeaders(Array(raw.utf8)).replyContext
        #expect(context == MIMEParser.parse(Array(raw.utf8)).headers.replyContext)
        #expect(context.references == ["<one@local>", "<two@local>"])
        let reply = Recipients.replies(context, all: false, excluding: [])
        #expect(reply.to == #""Doe, Jane" <reply@example.com>"#)
        #expect(reply.cc.isEmpty)
        let all = Recipients.replies(context, all: true, excluding: ["ME@example.com", "other@example.com"])
        #expect(all.to == #""Doe, Jane" <reply@example.com>, "Lee, L" <team@example.com>"#)
        #expect(all.cc == "assistant@example.com")
    }

    @Test func malformedReplyToFallsBackToSender() {
        let raw = "From: a@example.com\r\nReply-To: invalid\r\nIn-Reply-To: <one@local>\r\n"
        let context = MIMEParser.parseHeaders(Array(raw.utf8)).replyContext
        #expect(context.references == ["<one@local>"])
        #expect(Recipients.replies(context, all: false, excluding: []).to == "a@example.com")
        #expect(Recipients.replies(context, all: true, excluding: ["a@example.com"]).to.isEmpty)
    }

    @Test func returnCompletesAddressAndErrorsIdentifyTheirField() throws {
        var draft = ComposeDraft(accountID: "a")
        draft.cc = "team@example.com, "
        #expect(try Recipients(draft).envelope == ["team@example.com"])
        draft.bcc = "bad"
        #expect(throws: ComposeError.invalidField("密送")) { try Recipients(draft) }
        draft.cc = "team@example.com, bad"
        #expect(throws: ComposeError.invalidField("抄送")) { try Recipients(draft) }
    }

    @Test func envelopeUsesFirstOccurrence() throws {
        var draft = ComposeDraft(accountID: "a")
        draft.to = #""Doe, \"Jane\"" <a+tag@example.com>, B@domain.test"#
        draft.cc = "A+Tag@example.com, 张三 <c@domain.test>"
        draft.bcc = "b@domain.test, hidden@domain.test"
        let addresses = try Recipients(draft)
        #expect(addresses.envelope == ["a+tag@example.com", "B@domain.test", "c@domain.test", "hidden@domain.test"])
    }

    @Test(arguments: ["", "a@local", "a..b@example.com", "a@example..com", "a@-example.com",
                      "bad <a@example.com> junk", "a@example.com <b@example.com>", "a@b.com, invalid",
                      "\"bad <a@example.com>", "a@example.com\r\nCc: leaked@example.com"])
    func rejectsInvalidRecipient(value: String) {
        var draft = ComposeDraft(accountID: "a")
        draft.to = value
        #expect(throws: ComposeError.invalidField("收件人")) { try Recipients(draft) }
    }
}
