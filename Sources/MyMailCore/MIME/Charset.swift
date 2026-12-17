import Foundation

/// Converts bytes in a declared charset to text (research.md R12).
public enum Charset {
    static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

    /// Maps a MIME charset label to an encoding. GB2312 and GBK are decoded with their superset GB18030.
    public static func encoding(for label: String?) -> String.Encoding? {
        guard var name = label?.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t\r\n")).lowercased(),
              !name.isEmpty else { return nil }
        if let star = name.firstIndex(of: "*") { name = String(name[..<star]) } // RFC 2231 language suffix
        switch name {
        case "utf-8", "utf8", "us-ascii", "ascii", "unicode-1-1-utf-8":
            return .utf8
        case "gb2312", "gbk", "gb18030", "x-gbk", "cp936", "euc-cn", "gb_2312-80", "x-euc-cn", "windows-936", "csgb2312":
            return gb18030
        case "latin1", "iso-8859-1", "iso8859-1":
            return .isoLatin1
        default:
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard cf != kCFStringEncodingInvalidId else { return nil }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        }
    }

    /// Decodes with the declared charset, then falls back to UTF-8, GB18030 and finally lossy UTF-8.
    public static func decode(_ bytes: [UInt8], charset: String?) -> String {
        if bytes.isEmpty { return "" }
        if let enc = encoding(for: charset), let s = String(bytes: bytes, encoding: enc) { return s }
        return decodeUnlabeled(bytes)
    }

    /// For bytes without a reliable label (8-bit headers, mislabeled parts).
    public static func decodeUnlabeled(_ bytes: [UInt8]) -> String {
        if let s = String(bytes: bytes, encoding: .utf8) { return s }
        if let s = String(bytes: bytes, encoding: gb18030) { return s }
        return String(decoding: bytes, as: UTF8.self)
    }
}
