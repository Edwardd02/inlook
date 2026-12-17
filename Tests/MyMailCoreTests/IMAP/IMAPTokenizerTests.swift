import Testing
@testable import MyMailCore

private func tokens(_ s: String) -> [IMAPValue] {
    var t = IMAPTokenizer(Array(s.utf8))
    var out: [IMAPValue] = []
    while let v = t.next() { out.append(v) }
    return out
}

@Suite("IMAP 分词")
struct IMAPTokenizerTests {
    @Test func atomsAndNumbers() {
        #expect(tokens("* 12 EXISTS") == [.atom("*"), .atom("12"), .atom("EXISTS")])
    }

    @Test func quotedStringWithEscapes() {
        #expect(tokens(#""a \"b\" \\c""#) == [.s(#"a "b" \c"#)])
    }

    @Test func literal() {
        #expect(tokens("{5}\r\nhello world") == [.s("hello"), .atom("world")])
    }

    @Test func binaryLiteral() {
        #expect(tokens("~{3}\r\nabc") == [.s("abc")])
    }

    @Test func literalContainingCRLFAndParens() {
        #expect(tokens("(X {6}\r\na)\r\n(b Y)") == [.list([.atom("X"), .s("a)\r\n(b"), .atom("Y")])])
    }

    @Test func nestedListsAndNil() {
        #expect(tokens("(A (B C) ((D)) NIL)") == [
            .list([.atom("A"), .list([.atom("B"), .atom("C")]), .list([.list([.atom("D")])]), .nil]),
        ])
    }

    @Test func nilIsCaseInsensitiveButQuotedNilIsAString() {
        #expect(tokens("nil \"NIL\"") == [.nil, .s("NIL")])
    }

    @Test func bracketSectionsStayWhole() {
        #expect(tokens("BODY[HEADER.FIELDS (FROM TO)] {3}\r\nabc") == [.atom("BODY[HEADER.FIELDS (FROM TO)]"), .s("abc")])
    }

    @Test func partialOriginStaysWithAtom() {
        #expect(tokens("BODY[1.2]<0> \"x\"") == [.atom("BODY[1.2]<0>"), .s("x")])
    }

    @Test func flagList() {
        #expect(tokens(#"(\Seen \Answered $Forwarded)"#) == [.list([.atom(#"\Seen"#), .atom(#"\Answered"#), .atom("$Forwarded")])])
    }

    @Test func asStringHelpers() {
        #expect(IMAPValue.atom("INBOX").asString == "INBOX")
        #expect(IMAPValue.s("已发送").asString == "已发送")
        #expect(IMAPValue.nil.asString == nil)
    }

    @Test func truncatedInputDoesNotCrash() {
        _ = tokens("(A \"bc")
        _ = tokens("{10}\r\nabc")
        _ = tokens("((((")
        _ = tokens(")))")
        _ = tokens("BODY[HEADER")
    }
}

extension IMAPTokenizerTests {
    @Test func excessiveNestingAndOverflowingLiteralAreBounded() {
        #expect(tokens("{9223372036854775807}\r\nabc") == [.s("abc")])
        _ = tokens(String(repeating: "(", count: 50000))
    }
}
