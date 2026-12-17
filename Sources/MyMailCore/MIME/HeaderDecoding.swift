import Foundation

/// RFC 2047 encoded words, RFC 2045/2231 parameters and address parsing.
public enum HeaderDecoding {
    private static let encodedWord = try! NSRegularExpression(
        pattern: #"=\?([^?\s]+)\?([BbQq])\?([^?\s]*)\?="#)

    /// Decodes encoded words. Adjacent words with the same charset are joined at the byte level before
    /// decoding, because Chinese mailers often split one multi-byte character across two words.
    public static func decodeEncodedWords(_ s: String) -> String {
        guard s.contains("=?") else { return collapseFolding(s) }
        let ns = s as NSString
        let matches = encodedWord.matches(in: s, range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty { return collapseFolding(s) }

        enum Segment { case plain(String), encoded(String, [UInt8]) }
        var segments: [Segment] = []
        var last = 0
        for m in matches {
            if m.range.location > last {
                segments.append(.plain(ns.substring(with: NSRange(location: last, length: m.range.location - last))))
            }
            var charset = ns.substring(with: m.range(at: 1)).lowercased()
            if let star = charset.firstIndex(of: "*") { charset = String(charset[..<star]) }
            let kind = ns.substring(with: m.range(at: 2)).uppercased()
            let payload = Array(ns.substring(with: m.range(at: 3)).utf8)
            let data = kind == "B"
                ? TransferDecoding.base64(payload)
                : TransferDecoding.quotedPrintable(payload.map { $0 == 0x5F ? 0x20 : $0 })
            segments.append(.encoded(charset, data))
            last = m.range.location + m.range.length
        }
        if last < ns.length { segments.append(.plain(ns.substring(from: last))) }

        var out = ""
        var pendingCharset: String?
        var pending: [UInt8] = []
        func flush() {
            if let cs = pendingCharset { out += Charset.decode(pending, charset: cs) }
            pendingCharset = nil
            pending = []
        }
        for (i, seg) in segments.enumerated() {
            switch seg {
            case .plain(let p):
                let onlySpace = p.allSatisfy { $0.isWhitespace }
                if onlySpace, i > 0, i < segments.count - 1,
                   case .encoded = segments[i - 1], case .encoded = segments[i + 1] {
                    continue // whitespace between encoded words is not displayed
                }
                flush()
                out += unfold(p)
            case .encoded(let cs, let data):
                if cs != pendingCharset { flush(); pendingCharset = cs }
                pending += data
            }
        }
        flush()
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func collapseFolding(_ s: String) -> String {
        unfold(s).trimmingCharacters(in: .whitespaces)
    }

    /// Removes header line folding (CRLF + whitespace) without trimming the ends.
    private static func unfold(_ s: String) -> String {
        guard s.contains("\r") || s.contains("\n") else { return s }
        return s.replacingOccurrences(of: #"\r?\n[ \t]*"#, with: " ", options: .regularExpression)
    }

    /// Parses `value; key=val; key*=charset''pct; key*0*=...` into a lowercased value and parameters.
    public static func parseParameterized(_ s: String) -> (value: String, parameters: [String: String]) {
        var pieces: [String] = []
        var current = ""
        var inQuote = false
        var escaped = false
        for ch in s {
            if escaped { current.append(ch); escaped = false; continue }
            if ch == "\\" && inQuote { current.append(ch); escaped = true; continue }
            if ch == "\"" { inQuote.toggle() }
            if ch == ";" && !inQuote {
                pieces.append(current)
                current = ""
                continue
            }
            current.append(ch)
        }
        pieces.append(current)
        let value = pieces.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        var pairs: [(String, String)] = []
        for piece in pieces.dropFirst() {
            guard let eq = piece.firstIndex(of: "=") else { continue }
            let key = piece[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
            var v = piece[piece.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if v.hasPrefix("\""), v.hasSuffix("\""), v.count >= 2 {
                v = String(v.dropFirst().dropLast())
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
            if !key.isEmpty { pairs.append((key, v)) }
        }
        return (value, decodeParameters(pairs))
    }

    /// Merges RFC 2231 continuations and decodes charsets; `name` and `filename` also get RFC 2047 decoding.
    public static func decodeParameters(_ pairs: [(String, String)]) -> [String: String] {
        var simple: [String: String] = [:]
        var extended: [String: [(index: Int, value: String, encoded: Bool)]] = [:]
        for (rawKey, value) in pairs {
            let key = rawKey.lowercased()
            if let star = key.firstIndex(of: "*") {
                let base = String(key[..<star])
                let rest = key[key.index(after: star)...]
                let encoded = rest.isEmpty || rest.hasSuffix("*")
                let index = Int(rest.replacingOccurrences(of: "*", with: "")) ?? 0
                extended[base, default: []].append((index, value, encoded))
            } else if simple[key] == nil {
                simple[key] = value
            }
        }
        for (base, parts) in extended {
            var charset = "utf-8"
            var data: [UInt8] = []
            for (i, p) in parts.sorted(by: { $0.index < $1.index }).enumerated() {
                var v = p.value
                if p.encoded {
                    if i == 0, let q1 = v.firstIndex(of: "'"),
                       let q2 = v[v.index(after: q1)...].firstIndex(of: "'") {
                        let cs = String(v[..<q1])
                        if !cs.isEmpty { charset = cs }
                        v = String(v[v.index(after: q2)...])
                    }
                    data += percentDecode(v)
                } else {
                    data += Array(v.utf8)
                }
            }
            simple[base] = Charset.decode(data, charset: charset)
        }
        for key in ["name", "filename"] {
            if let v = simple[key] { simple[key] = decodeEncodedWords(v) }
        }
        return simple
    }

    static func percentDecode(_ s: String) -> [UInt8] {
        let b = Array(s.utf8)
        var out: [UInt8] = []
        var i = 0
        while i < b.count {
            if b[i] == 37, i + 2 < b.count, let h = hexValue(b[i + 1]), let l = hexValue(b[i + 2]) {
                out.append(h << 4 | l)
                i += 3
            } else {
                out.append(b[i])
                i += 1
            }
        }
        return out
    }

    private static func hexValue(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }

    /// `"Name" <addr>` → (Name, addr); a bare address gives an empty name.
    public static func parseAddress(_ s: String) -> (name: String, address: String) {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let lt = trimmed.lastIndex(of: "<"), let gt = trimmed.lastIndex(of: ">"), lt < gt {
            var name = trimmed[..<lt].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 {
                name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
            }
            let address = trimmed[trimmed.index(after: lt)..<gt].trimmingCharacters(in: .whitespaces)
            return (name.trimmingCharacters(in: .whitespaces), address)
        }
        return ("", trimmed)
    }
}
