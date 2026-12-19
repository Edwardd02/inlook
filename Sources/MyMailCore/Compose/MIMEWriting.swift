import Foundation

/// Header encodings shared by outgoing mail (spec 004) and messages rebuilt from .olm archives (spec 009 R904).
enum MIMEWriting {
    /// An address for a header: the bare address, or an encoded display name followed by `<address>`.
    static func address(name: String, email: String) -> String {
        guard !name.isEmpty else { return email }
        return "\(words(name)) <\(email)>"
    }

    /// RFC 2047 encoded words. Each word fits on one line and is independently decodable.
    static func words(_ value: String) -> String {
        var words: [String] = []
        var bytes = Data()
        func flush() {
            guard !bytes.isEmpty else { return }
            words.append("=?UTF-8?B?\(bytes.base64EncodedString())?=")
            bytes.removeAll(keepingCapacity: true)
        }
        for scalar in value.unicodeScalars {
            if bytes.count + scalar.utf8.count > 42 { flush() }
            bytes.append(contentsOf: scalar.utf8)
        }
        flush()
        return words.joined(separator: "\r\n ")
    }

    /// RFC 2231 `filename*` parameter. Continuations never split a percent escape.
    static func filenameParameter(_ filename: String, name: String = "filename") -> String {
        var pieces: [String] = []
        var part = "UTF-8''"
        for byte in filename.utf8 {
            let token: String
            switch byte {
            case 65...90, 97...122, 48...57, 45, 46, 95: token = String(UnicodeScalar(byte))
            default: token = String(format: "%%%02X", byte)
            }
            if part.utf8.count + token.utf8.count > 60 {
                pieces.append(part)
                part = ""
            }
            part += token
        }
        if pieces.isEmpty { return "\(name)*=" + part }
        pieces.append(part)
        return pieces.enumerated().map { "\(name)*\($0.offset)*=\($0.element)" }.joined(separator: ";\r\n ")
    }

    /// Base64 in 76-character lines, CRLF-terminated.
    static func base64Lines(_ data: some Collection<UInt8>) -> String {
        let encoded = Data(data).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return encoded.isEmpty ? "" : encoded + "\r\n"
    }

    /// RFC 5322 date in the given time zone (UTC by default).
    static func date(_ date: Date, timeZone: TimeZone = TimeZone(identifier: "UTC")!) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f.string(from: date)
    }
}
