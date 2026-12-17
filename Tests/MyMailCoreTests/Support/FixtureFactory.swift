import Foundation
import Testing
@testable import MyMailCore

/// Generates variant emails: charset × header encoding × transfer encoding × structure (T013, SC-004).
enum FixtureFactory {
    struct Variant: Sendable, CustomTestStringConvertible {
        var name: String
        var raw: [UInt8]
        var subject: String
        var fromName: String
        var bodyText: String
        var attachmentName: String?
        var testDescription: String { name }
    }

    private static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    private static let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.big5.rawValue)))

    private static func encode(_ s: String, _ charset: String) -> [UInt8] {
        switch charset {
        case "utf-8": return Array(s.utf8)
        case "big5": return [UInt8](s.data(using: big5)!)
        default: return [UInt8](s.data(using: gb18030)!)
        }
    }

    private static func b64(_ b: [UInt8]) -> String { Data(b).base64EncodedString() }

    private static func qEncode(_ b: [UInt8]) -> String {
        b.map { c -> String in
            if c == 0x20 { return "_" }
            if (33...126).contains(c) && c != 0x3D && c != 0x3F && c != 0x5F { return String(UnicodeScalar(c)) }
            return String(format: "=%02X", c)
        }.joined()
    }

    /// Header value with two encoded words; the split falls inside a multi-byte character.
    private static func encodedHeader(_ s: String, charset: String, mode: String) -> String {
        let b = encode(s, charset)
        let cut = 3 // always inside the second character for 2- and 3-byte encodings
        let parts = [Array(b[..<cut]), Array(b[cut...])]
        return parts.map { p in
            mode == "B" ? "=?\(charset)?B?\(b64(p))?=" : "=?\(charset)?Q?\(qEncode(p))?="
        }.joined(separator: "\r\n ")
    }

    private static func encodeBody(_ b: [UInt8], _ transfer: String) -> [UInt8] {
        switch transfer {
        case "base64":
            let s = b64(b)
            var out = ""
            var i = s.startIndex
            while i < s.endIndex {
                let j = s.index(i, offsetBy: 76, limitedBy: s.endIndex) ?? s.endIndex
                out += s[i..<j] + "\r\n"
                i = j
            }
            return Array(out.utf8)
        case "quoted-printable":
            var out = ""
            for (n, c) in b.enumerated() {
                if n > 0 && n % 25 == 0 { out += "=\r\n" }
                if c == 0x0D || c == 0x0A { out += String(UnicodeScalar(c)); continue }
                out += (33...126).contains(c) && c != 0x3D ? String(UnicodeScalar(c)) : String(format: "=%02X", c)
            }
            return Array(out.utf8)
        default:
            return b
        }
    }

    static func variants() -> [Variant] {
        var out: [Variant] = []
        let charsets = ["utf-8", "gbk", "gb2312", "gb18030", "big5"]
        for charset in charsets {
            let traditional = charset == "big5"
            let subject = traditional ? "專案週報：報銷單與發票" : "项目周报：报销单与发票"
            let name = traditional ? "陳大文" : "王小明"
            let text = traditional ? "請在週五前提交報銷單。" : "请在周五前提交报销单。"
            let fileName = traditional ? "報銷單.pdf" : "报销单.pdf"
            for headerMode in ["B", "Q"] {
                for transfer in ["base64", "quoted-printable", "8bit"] {
                    for structure in ["plain", "mixed"] {
                        var h = [
                            "From: \(encodedHeader(name, charset: charset, mode: headerMode)) <sender@example.com>",
                            "To: me@example.com",
                            "Subject: \(encodedHeader(subject, charset: charset, mode: headerMode))",
                            "Date: Tue, 15 Dec 2026 09:30:00 +0800",
                            "MIME-Version: 1.0",
                        ]
                        var body: [UInt8] = []
                        let textPart = encodeBody(encode(text + "\r\n", charset), transfer)
                        if structure == "plain" {
                            h += ["Content-Type: text/plain; charset=\"\(charset)\"", "Content-Transfer-Encoding: \(transfer)"]
                            body = textPart
                        } else {
                            h += ["Content-Type: multipart/mixed; boundary=\"=_b_\(charset)\""]
                            let fileHeader = headerMode == "B"
                                ? "filename=\"=?\(charset)?B?\(b64(encode(fileName, charset)))?=\""
                                : "filename*=\(charset)''" + encode(fileName, charset).map { String(format: "%%%02X", $0) }.joined()
                            body = Array("--=_b_\(charset)\r\nContent-Type: text/plain; charset=\(charset)\r\nContent-Transfer-Encoding: \(transfer)\r\n\r\n".utf8)
                                + textPart
                                + Array("\r\n--=_b_\(charset)\r\nContent-Type: application/pdf\r\nContent-Disposition: attachment; \(fileHeader)\r\nContent-Transfer-Encoding: base64\r\n\r\nJVBERi0=\r\n--=_b_\(charset)--\r\n".utf8)
                        }
                        let raw = Array((h.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
                        out.append(Variant(name: "\(charset)-\(headerMode)-\(transfer)-\(structure)", raw: raw,
                                           subject: subject, fromName: name, bodyText: text,
                                           attachmentName: structure == "mixed" ? fileName : nil))
                    }
                }
            }
        }
        return out
    }
}
