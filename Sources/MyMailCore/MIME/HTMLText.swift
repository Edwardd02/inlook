import Foundation

/// HTML → plain text for search and previews, plus escaping helpers for showing plain-text mail.
public enum HTMLText {
    private static let dropBlocks = try! NSRegularExpression(
        pattern: #"<(style|script|head|title)(\s[^>]*)?>.*?</\1\s*>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let comments = try! NSRegularExpression(
        pattern: "<!--.*?-->", options: [.dotMatchesLineSeparators])
    private static let breaks = try! NSRegularExpression(
        pattern: #"<br\s*/?>|</(p|div|tr|li|h[1-6]|table|blockquote)\s*>"#, options: [.caseInsensitive])
    private static let tags = try! NSRegularExpression(pattern: "<[^>]*>")
    private static let numeric = try! NSRegularExpression(pattern: "&#([xX]?)([0-9a-fA-F]{1,7});")
    private static let urls = try! NSRegularExpression(
        pattern: #"https?://(?:(?!&gt;|&lt;|&quot;)[^\s<>"])+"#)

    public static func toPlainText(_ html: String) -> String {
        var s = replace(comments, in: html, with: "")
        s = replace(dropBlocks, in: s, with: " ")
        s = replace(breaks, in: s, with: "\n")
        s = replace(tags, in: s, with: "")
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: "\u{00A0}", with: " ")
        s = s.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var s = input
        for (k, v) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
                       ("&apos;", "'"), ("&ldquo;", "“"), ("&rdquo;", "”"), ("&hellip;", "…"), ("&mdash;", "—")] {
            s = s.replacingOccurrences(of: k, with: v, options: .caseInsensitive)
        }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in numeric.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let isHex = m.range(at: 1).length > 0
            if let code = UInt32(ns.substring(with: m.range(at: 2)), radix: isHex ? 16 : 10),
               let scalar = Unicode.Scalar(code) {
                out.unicodeScalars.append(scalar)
            }
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out.replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
    }

    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Turns URLs in already-escaped text into links.
    public static func linkify(_ escaped: String) -> String {
        urls.stringByReplacingMatches(in: escaped, range: NSRange(escaped.startIndex..., in: escaped),
                                      withTemplate: "<a href=\"$0\">$0</a>")
    }

    /// First `limit` characters with all whitespace collapsed (data-model.md Message.snippet).
    public static func snippet(from text: String, limit: Int = 160) -> String {
        var out = ""
        var lastWasSpace = true
        var count = 0
        for ch in text {
            if ch.isWhitespace {
                if !lastWasSpace { out.append(" "); count += 1; lastWasSpace = true }
            } else {
                out.append(ch)
                count += 1
                lastWasSpace = false
            }
            if count >= limit { break }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func replace(_ re: NSRegularExpression, in s: String, with t: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: t)
    }
}
