import Foundation
import CryptoKit

/// Dedupe keys and date checks for imported mail (spec 009 research R906, R908; data-model.md ArchiveMessage).
enum ArchiveDedupe {
    static let maxKeyLength = 1000

    /// `m:` + Message-ID when there is one; `h:` + a hash of sender, date, subject and the start of the text when
    /// those are known; otherwise `r:` + the original's hash, so only byte-identical copies are treated as the same.
    static func key(messageID: String?, fromAddress: String, date: Date?, subject: String, text: String, rawHash: String) -> String {
        let id = (messageID ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
            .filter { !$0.isWhitespace }
        if !id.isEmpty, id.count + 2 <= maxKeyLength { return "m:" + id }
        let from = fromAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let date, !from.isEmpty || !id.isEmpty {
            let seconds = Int64(date.timeIntervalSince1970.rounded(.down))
            let body = String(text.filter { !$0.isWhitespace }.prefix(4096))
            let material = [id, from, String(seconds), subject.trimmingCharacters(in: .whitespacesAndNewlines), body]
                .joined(separator: "\u{1F}")
            return "h:" + hex(SHA256.hash(data: Data(material.utf8)))
        }
        return "r:" + rawHash
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The earliest plausible date; older ones come from broken clocks or empty fields.
    static let earliest = Date(timeIntervalSince1970: 315_532_800) // 1980-01-01

    static func plausible(_ date: Date?, importedAt now: Date) -> Bool {
        guard let date else { return false }
        return date >= earliest && date <= now.addingTimeInterval(2 * 86_400)
    }

    /// Picks the message date: the header date when plausible, else the first plausible fallback, else the import
    /// time. `uncertain` is true whenever the header date was not used.
    static func resolveDate(header: Date?, fallbacks: [Date?], importedAt now: Date) -> (date: Date, uncertain: Bool) {
        if plausible(header, importedAt: now) { return (header!, false) }
        for f in fallbacks where plausible(f, importedAt: now) { return (f!, true) }
        return (now, true)
    }

    /// Date of the newest `Received:` header (the first one in the message), if any.
    static func receivedDate(_ raw: [UInt8]) -> Date? {
        let headerEnd = MIMEParser.indexOf(raw, [13, 10, 13, 10]) ?? MIMEParser.indexOf(raw, [10, 10]) ?? min(raw.count, 64 * 1024)
        let text = String(decoding: raw[0..<min(headerEnd, raw.count)], as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        var lines: [String] = []
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" }) {
            let l = line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
            if let first = l.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += " " + l.trimmingCharacters(in: .whitespaces)
            } else {
                lines.append(l)
            }
        }
        guard let received = lines.first(where: { $0.lowercased().hasPrefix("received:") }),
              let semicolon = received.lastIndex(of: ";") else { return nil }
        return DateParsing.rfc2822(String(received[received.index(after: semicolon)...]).trimmingCharacters(in: .whitespaces))
    }
}
