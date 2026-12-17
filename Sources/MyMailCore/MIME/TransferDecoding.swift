import Foundation

/// Content-Transfer-Encoding decoders. Both are lenient: bad input yields best-effort output, never a crash.
public enum TransferDecoding {
    public static func decode(_ bytes: [UInt8], encoding: String?) -> [UInt8] {
        switch encoding?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "base64": return base64(bytes)
        case "quoted-printable": return quotedPrintable(bytes)
        default: return bytes
        }
    }

    private static func isBase64Char(_ c: UInt8) -> Bool {
        (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 43 || c == 47
    }

    /// Ignores characters outside the alphabet, tolerates missing padding, and decodes concatenated
    /// chunks (padding in the middle) piece by piece.
    public static func base64(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count * 3 / 4)
        var chunk: [UInt8] = []
        chunk.reserveCapacity(bytes.count)
        func flush() {
            guard !chunk.isEmpty else { return }
            let usable = chunk.count - (chunk.count % 4 == 1 ? 1 : 0)
            var piece = Array(chunk[0..<usable])
            while piece.count % 4 != 0 { piece.append(61) }
            if let d = Data(base64Encoded: Data(piece)) { out += d }
            chunk.removeAll(keepingCapacity: true)
        }
        for c in bytes {
            if isBase64Char(c) {
                chunk.append(c)
            } else if c == 61 { // '=' ends a chunk
                flush()
            }
        }
        flush()
        return out
    }

    private static func hex(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }

    public static func quotedPrintable(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            if c == 61 {
                if i + 2 < bytes.count, bytes[i + 1] == 13, bytes[i + 2] == 10 { i += 3; continue }
                if i + 1 < bytes.count, bytes[i + 1] == 10 { i += 2; continue }
                if i + 2 < bytes.count, let h = hex(bytes[i + 1]), let l = hex(bytes[i + 2]) {
                    out.append(h << 4 | l)
                    i += 3
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }
}
