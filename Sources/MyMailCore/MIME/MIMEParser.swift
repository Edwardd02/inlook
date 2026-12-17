import Foundation

public struct ParsedHeaders: Sendable, Equatable {
    public var subject = ""
    public var fromName = ""
    public var fromAddress = ""
    public var to = ""
    public var cc = ""
    public var date: Date?
    public var messageID: String?
    var replyContext = ReplyContext()
    public var contentType = "text/plain"
}

public struct ParsedAttachment: Sendable {
    public var partID: String
    public var filename: String
    public var mimeType: String
    public var data: [UInt8]
    public var contentID: String?
    public var isInline: Bool
    public var encoding: String

    public var partInfo: BodyPartInfo {
        let mt = mimeType.split(separator: "/", maxSplits: 1).map(String.init)
        return BodyPartInfo(partID: partID, type: mt.first ?? "application", subtype: mt.count > 1 ? mt[1] : "octet-stream",
                            parameters: [:], contentID: contentID, encoding: encoding, size: data.count,
                            disposition: isInline ? "inline" : "attachment", filename: filename)
    }
}

public struct ParsedMessage: Sendable {
    public var headers = ParsedHeaders()
    public var text: String?
    /// HTML with `cid:` references already replaced by data URIs.
    public var html: String?
    /// HTML as sent (with `cid:` references).
    public var rawHTML: String?
    public var attachments: [ParsedAttachment] = []

    public var bodyText: String {
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        return rawHTML.map(HTMLText.toPlainText) ?? ""
    }
}

struct MIMEHeaders {
    var fields: [(name: String, value: String)] = []
    subscript(_ name: String) -> String? { fields.first { $0.name == name }?.value }
}

/// Parses complete RFC 822 messages (fallback path and tests) and header blocks.
public enum MIMEParser {
    public static func parse(_ raw: [UInt8]) -> ParsedMessage {
        let data = normalizeNewlines(raw)
        let (h, body) = splitHeaderBody(data)
        var m = ParsedMessage()
        m.headers = headerInfo(h)
        walk(h, body, partID: nil, &m, depth: 0)
        m.rawHTML = m.html
        if var html = m.html {
            for a in m.attachments {
                guard let cid = a.contentID else { continue }
                html = html.replacingOccurrences(of: "cid:\(cid)",
                                                 with: "data:\(a.mimeType);base64,\(Data(a.data).base64EncodedString())")
            }
            m.html = html
        }
        return m
    }

    /// Accepts a header block alone (BODY.PEEK[HEADER.FIELDS ...]) or a whole message.
    public static func parseHeaders(_ raw: [UInt8]) -> ParsedHeaders {
        let data = normalizeNewlines(raw)
        let (h, _) = splitHeaderBody(data + [13, 10, 13, 10])
        return headerInfo(h)
    }

    private static func headerInfo(_ h: MIMEHeaders) -> ParsedHeaders {
        var p = ParsedHeaders()
        p.subject = HeaderDecoding.decodeEncodedWords(h["subject"] ?? "")
        let from = HeaderDecoding.parseAddress(HeaderDecoding.decodeEncodedWords(h["from"] ?? ""))
        p.fromName = from.name
        p.fromAddress = from.address
        p.to = HeaderDecoding.decodeEncodedWords(h["to"] ?? "")
        p.cc = HeaderDecoding.decodeEncodedWords(h["cc"] ?? "")
        p.date = h["date"].flatMap(DateParsing.rfc2822)
        p.messageID = h["message-id"]?.trimmingCharacters(in: .whitespaces)
        p.replyContext = ReplyContext(headers: h)
        let ct = HeaderDecoding.parseParameterized(h["content-type"] ?? "text/plain").value
        p.contentType = ct.isEmpty ? "text/plain" : ct
        return p
    }

    private static func walk(_ h: MIMEHeaders, _ body: [UInt8], partID: String?, _ m: inout ParsedMessage, depth: Int) {
        guard depth < 30 else { return }
        let ct = HeaderDecoding.parseParameterized(h["content-type"] ?? "text/plain")
        let ctype = ct.value.isEmpty ? "text/plain" : ct.value
        if ctype.hasPrefix("multipart/") {
            guard let boundary = ct.parameters["boundary"], !boundary.isEmpty else { return }
            for (i, part) in splitMultipart(body, boundary: boundary).enumerated() {
                let (ph, pb) = splitHeaderBody(part)
                walk(ph, pb, partID: partID.map { "\($0).\(i + 1)" } ?? "\(i + 1)", &m, depth: depth + 1)
            }
            return
        }
        let id = partID ?? "1"
        let disposition = h["content-disposition"].map(HeaderDecoding.parseParameterized)
        let encoding = h["content-transfer-encoding"]?.trimmingCharacters(in: .whitespaces).lowercased() ?? "7bit"
        let decoded = TransferDecoding.decode(body, encoding: encoding)
        let filename = disposition?.parameters["filename"] ?? ct.parameters["name"]
        var cid = h["content-id"]?.trimmingCharacters(in: .whitespaces)
        if let c = cid, c.hasPrefix("<"), c.hasSuffix(">") { cid = String(c.dropFirst().dropLast()) }
        if cid?.isEmpty == true { cid = nil }

        let info = BodyPartInfo(partID: id, type: String(ctype.split(separator: "/").first ?? "text"),
                                subtype: String(ctype.split(separator: "/").dropFirst().first ?? "plain"),
                                parameters: ct.parameters, contentID: cid, encoding: encoding, size: body.count,
                                disposition: disposition?.value, filename: filename)
        if info.isTextBody {
            let s = Charset.decode(decoded, charset: ct.parameters["charset"])
            if info.subtype == "plain" {
                m.text = m.text.map { $0 + "\n\n" + s } ?? s
            } else {
                m.html = m.html.map { $0 + "<hr>" + s } ?? s
            }
            return
        }
        m.attachments.append(ParsedAttachment(
            partID: id,
            filename: (filename?.isEmpty ?? true) ? BodyPartInfo.defaultFilename(forMimeType: ctype) : filename!,
            mimeType: ctype, data: decoded, contentID: cid, isInline: info.isInline, encoding: encoding))
    }

    static func splitMultipart(_ body: [UInt8], boundary: String) -> [[UInt8]] {
        let data: [UInt8] = [13, 10] + body
        let sep: [UInt8] = [13, 10] + Array(("--" + boundary).utf8)
        func nextDelimiter(from: Int) -> Int? {
            var from = from
            while let p = indexOf(data, sep, from: from) {
                let after = p + sep.count
                if after >= data.count { return p }
                let c = data[after]
                if c == 13 || c == 10 || c == 32 || c == 9 || c == 45 { return p }
                from = p + 1
            }
            return nil
        }
        guard var p = nextDelimiter(from: 0) else { return [] }
        var parts: [[UInt8]] = []
        while true {
            var start = p + sep.count
            if start + 1 < data.count && data[start] == 45 && data[start + 1] == 45 { break }
            guard let eol = indexOf(data, [13, 10], from: start) else { break }
            start = eol + 2
            if let next = nextDelimiter(from: start) {
                parts.append(Array(data[start..<next]))
                p = next
            } else {
                if start < data.count { parts.append(Array(data[start...])) }
                break
            }
        }
        return parts
    }

    static func splitHeaderBody(_ bytes: [UInt8]) -> (MIMEHeaders, [UInt8]) {
        if bytes.starts(with: [13, 10]) { return (MIMEHeaders(), Array(bytes.dropFirst(2))) }
        let headerBytes: [UInt8]
        let body: [UInt8]
        if let i = indexOf(bytes, [13, 10, 13, 10]) {
            headerBytes = Array(bytes[0..<i])
            body = Array(bytes[(i + 4)...])
        } else {
            headerBytes = bytes
            body = []
        }
        var h = MIMEHeaders()
        var name: String?
        var value = ""
        for line in Charset.decodeUnlabeled(headerBytes).components(separatedBy: "\r\n") {
            if let first = line.first, first == " " || first == "\t" {
                if name != nil { value += " " + line.trimmingCharacters(in: .whitespaces) }
                continue
            }
            if let n = name { h.fields.append((n, value)) }
            name = nil
            guard let colon = line.firstIndex(of: ":") else { continue }
            name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if let n = name { h.fields.append((n, value)) }
        return (h, body)
    }

    static func normalizeNewlines(_ raw: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(raw.count + raw.count / 32)
        var prev: UInt8 = 0
        for b in raw {
            if b == 10 && prev != 13 { out.append(13) }
            out.append(b)
            prev = b
        }
        return out
    }

    static func indexOf(_ hay: [UInt8], _ needle: [UInt8], from: Int = 0) -> Int? {
        guard !needle.isEmpty, hay.count >= needle.count else { return nil }
        let first = needle[0]
        let last = hay.count - needle.count
        var i = max(0, from)
        while i <= last {
            if hay[i] == first {
                var j = 1
                while j < needle.count && hay[i + j] == needle[j] { j += 1 }
                if j == needle.count { return i }
            }
            i += 1
        }
        return nil
    }
}
