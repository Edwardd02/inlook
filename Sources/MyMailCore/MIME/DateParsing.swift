import Foundation

public enum DateParsing {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = format
        return f
    }

    private static let internalFormat = formatter("d-MMM-yyyy HH:mm:ss Z")
    private static let rfcFormats: [DateFormatter] = [
        "EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm Z", "d MMM yyyy HH:mm Z",
        "EEE, d MMM yyyy HH:mm:ss zzz", "d MMM yyyy HH:mm:ss zzz",
        "EEE, d MMM yy HH:mm:ss Z", "EEE d MMM yyyy HH:mm:ss Z",
    ].map(formatter)
    private static let comment = try! NSRegularExpression(pattern: #"\([^)]*\)"#)
    private static let lock = NSLock()

    /// IMAP INTERNALDATE, e.g. `17-Jul-1996 02:44:25 -0700` (day may be space-padded).
    public static func internalDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        let t = s.trimmingCharacters(in: .whitespaces)
        return lock.withLock { internalFormat.date(from: t) }
    }

    /// RFC 2822 Date header, tolerating comments like `(CST)` and common variations.
    public static func rfc2822(_ s: String) -> Date? {
        let cleaned = comment.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !cleaned.isEmpty else { return nil }
        return lock.withLock {
            for f in rfcFormats {
                if let d = f.date(from: cleaned) { return d }
            }
            return nil
        }
    }
}
