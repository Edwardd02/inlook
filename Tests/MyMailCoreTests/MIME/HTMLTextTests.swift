import Testing
@testable import MyMailCore

@Suite("HTML 转文本与摘要")
struct HTMLTextTests {
    @Test func paragraphsBecomeLines() {
        #expect(HTMLText.toPlainText("<p>Hello</p><p>World</p>") == "Hello\nWorld")
        #expect(HTMLText.toPlainText("a<br>b<BR/>c") == "a\nb\nc")
    }

    @Test func styleScriptAndHeadAreRemoved() {
        let html = "<html><head><title>T</title><style>p{color:red}</style></head><body><script>alert(1)</script><p>正文</p></body></html>"
        #expect(HTMLText.toPlainText(html) == "正文")
    }

    @Test func entities() {
        #expect(HTMLText.toPlainText("a&nbsp;b &amp; &lt;c&gt; &#20013;&#x6587; &quot;q&quot;") == "a b & <c> 中文 \"q\"")
    }

    @Test func blankLinesAreCollapsed() {
        #expect(HTMLText.toPlainText("<p>a</p><p></p><p></p><p></p><p>b</p>") == "a\n\nb")
    }

    @Test func snippetCollapsesWhitespaceAndLimitsLength() {
        #expect(HTMLText.snippet(from: "a  \n\t b") == "a b")
        let long = String(repeating: "字", count: 300)
        #expect(HTMLText.snippet(from: long).count == 160)
    }

    @Test func escapeAndLinkify() {
        let s = HTMLText.linkify(HTMLText.escape("see <https://x.com/a?b=1&c=2> now"))
        #expect(s.contains(#"<a href="https://x.com/a?b=1&amp;c=2">"#))
        #expect(s.hasPrefix("see &lt;"))
    }
}
