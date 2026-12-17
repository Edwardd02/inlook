import Testing
@testable import MyMailCore

@Suite("FETCH 响应解析")
struct FetchResponseTests {
    @Test func parsesAllCommonItems() throws {
        let header = "From: a@b.c\r\nSubject: Hi\r\n\r\n"
        let line = bytes(#"* 3 FETCH (UID 1201 FLAGS (\Seen \Flagged) INTERNALDATE "17-Jul-2026 02:44:25 -0700" RFC822.SIZE 4286 MODSEQ (77) BODY[HEADER.FIELDS (FROM SUBJECT)] {\#(header.utf8.count)}"# + "\r\n" + header + ")")
        let f = try #require(FetchItem.parse(line))
        #expect(f.sequence == 3)
        #expect(f.uid == 1201)
        #expect(f.flags == [#"\Seen"#, #"\Flagged"#])
        #expect(f.isSeen)
        #expect(f.internalDate == "17-Jul-2026 02:44:25 -0700")
        #expect(f.size == 4286)
        #expect(f.modseq == 77)
        #expect(f.headerFields == bytes(header))
    }

    @Test func itemOrderDoesNotMatter() throws {
        let f = try #require(FetchItem.parse(bytes("* 1 FETCH (BODY[1]<0> {3}\r\nabc UID 9)")))
        #expect(f.uid == 9)
        #expect(f.section("1") == bytes("abc"))
    }

    @Test func unsolicitedFlagsOnly() throws {
        let f = try #require(FetchItem.parse(bytes("* 5 FETCH (FLAGS ())")))
        #expect(f.uid == nil)
        #expect(f.flags == [])
        #expect(!f.isSeen)
    }

    @Test func nonFetchLinesAreIgnored() {
        #expect(FetchItem.parse(bytes("* 5 EXISTS")) == nil)
        #expect(FetchItem.parse(bytes("* OK [UIDVALIDITY 1] ok")) == nil)
        #expect(FetchItem.parse(bytes("A1 OK done")) == nil)
    }

    @Test func bodyStructureIsCaptured() throws {
        let f = try #require(FetchItem.parse(bytes(#"* 1 FETCH (UID 2 BODYSTRUCTURE ("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 5 1 NIL NIL NIL NIL))"#)))
        #expect(f.bodyStructure != nil)
    }

    @Test func fullBodySection() throws {
        let f = try #require(FetchItem.parse(bytes("* 1 FETCH (UID 4 BODY[] {3}\r\nabc)")))
        #expect(f.section("") == bytes("abc"))
    }

    @Test func sectionKeysAreCaseInsensitive() throws {
        let f = try #require(FetchItem.parse(bytes("* 1 FETCH (UID 4 body[header.fields (from)] {2}\r\n\r\n)")))
        #expect(f.headerFields == bytes("\r\n"))
    }
}
