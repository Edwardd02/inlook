import Foundation

/// IMAP mailbox-name encoding (RFC 3501 §5.1.3): `&` + modified base64 of UTF-16BE + `-`.
enum ModifiedUTF7 {
    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            guard ch == "&" else {
                out.append(ch)
                i = s.index(after: i)
                continue
            }
            guard let dash = s[s.index(after: i)...].firstIndex(of: "-") else {
                out += s[i...] // unterminated: keep as is
                break
            }
            let encoded = s[s.index(after: i)..<dash]
            if encoded.isEmpty {
                out.append("&")
            } else if let text = decodeChunk(String(encoded)) {
                out += text
            } else {
                out += s[i...dash]
            }
            i = s.index(after: dash)
        }
        return out
    }

    private static func decodeChunk(_ chunk: String) -> String? {
        var b64 = chunk.replacingOccurrences(of: ",", with: "/")
        guard b64.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" }) else { return nil }
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), data.count % 2 == 0 else { return nil }
        return String(data: data, encoding: .utf16BigEndian)
    }
}
