import Testing
@testable import MyMailCore

@Suite("MIME 解析")
struct MIMEParserTests {
    @Test(arguments: Fixtures.names())
    func handCraftedFixture(name: String) throws {
        let expected = try #require(try Fixtures.manifest()[name])
        let m = MIMEParser.parse(try Fixtures.raw(name))
        #expect(m.headers.subject == expected.subject)
        #expect(m.headers.fromName == expected.fromName)
        #expect(m.headers.fromAddress == expected.fromAddress)
        #expect(m.attachments.filter { !$0.isInline }.map(\.filename) == expected.attachments)
        #expect(m.attachments.filter(\.isInline).count == expected.inline)
        if let text = expected.text {
            #expect(m.bodyText.contains(text), "正文应包含「\(text)」")
        }
        if let html = expected.html {
            #expect((m.html ?? "").contains(html), "HTML 应包含「\(html)」")
        }
    }

    @Test func factoryProducesAtLeastFiftyVariants() {
        #expect(FixtureFactory.variants().count >= 50)
    }

    @Test(arguments: FixtureFactory.variants())
    func generatedVariant(v: FixtureFactory.Variant) {
        let m = MIMEParser.parse(v.raw)
        #expect(m.headers.subject == v.subject)
        #expect(m.headers.fromName == v.fromName)
        #expect(m.bodyText.contains(v.bodyText))
        #expect(m.attachments.map(\.filename) == (v.attachmentName.map { [$0] } ?? []))
    }

    @Test func partIDsFollowIMAPNumbering() throws {
        let m = MIMEParser.parse(try Fixtures.raw("outlook_related_inline.eml"))
        // mixed → [related → [alternative → [1.1.1, 1.1.2], 1.2], 2]
        #expect(m.attachments.map(\.partID) == ["1.2", "2"])
    }

    @Test func inlineImagesBecomeDataURIs() throws {
        let m = MIMEParser.parse(try Fixtures.raw("nested_alternative_related.eml"))
        #expect(!(m.html ?? "").contains("cid:chart@local"))
        #expect((m.html ?? "").contains("data:image/gif;base64,"))
    }

    @Test func headersOnly() throws {
        let raw = try Fixtures.raw("qq_gbk_mixed.eml")
        let h = MIMEParser.parseHeaders(raw)
        #expect(h.subject == "发票已开具，请查收")
        #expect(h.contentType == "multipart/mixed")
        #expect(h.date != nil)
    }

    @Test func fuzzedInputNeverCrashes() throws {
        var rng = SplitMix64(seed: 2026)
        var corpus = try Fixtures.names().map { try Fixtures.raw($0) }
        corpus += FixtureFactory.variants().prefix(10).map(\.raw)
        for raw in corpus {
            for _ in 0..<25 {
                var mutated = raw
                if !mutated.isEmpty {
                    mutated = Array(mutated.prefix(Int.random(in: 0...mutated.count, using: &rng)))
                }
                for _ in 0..<5 where !mutated.isEmpty {
                    mutated[Int.random(in: 0..<mutated.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
                }
                _ = MIMEParser.parse(mutated)
                _ = MIMEParser.parseHeaders(mutated)
            }
        }
    }

    @Test func emptyInput() {
        let m = MIMEParser.parse([])
        #expect(m.headers.subject == "")
        #expect(m.bodyText == "")
    }
}
