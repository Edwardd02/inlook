import Foundation

/// One `* n FETCH (...)` response.
public struct FetchItem: Sendable {
    public var sequence: Int
    public var uid: UInt32?
    public var flags: [String]?
    public var internalDate: String?
    public var size: Int?
    public var modseq: UInt64?
    public var bodyStructure: IMAPValue?
    /// Body sections keyed by the text inside the brackets, uppercased, without the partial origin:
    /// `""` for BODY[], `"HEADER.FIELDS (FROM TO)"`, `"1.2"`.
    public var sections: [String: [UInt8]] = [:]

    public var isSeen: Bool {
        flags?.contains { $0.caseInsensitiveCompare(#"\Seen"#) == .orderedSame } ?? false
    }

    public func section(_ key: String) -> [UInt8]? { sections[key.uppercased()] }

    public var headerFields: [UInt8]? {
        sections.first { $0.key.hasPrefix("HEADER") }?.value
    }

    public static func parse(_ line: [UInt8]) -> FetchItem? {
        var t = IMAPTokenizer(line)
        guard case .atom("*")? = t.next(),
              case .atom(let n)? = t.next(), let seq = Int(n),
              case .atom(let kw)? = t.next(), kw.uppercased() == "FETCH",
              case .list(let items)? = t.next() else { return nil }
        var f = FetchItem(sequence: seq)
        var k = 0
        while k + 1 < items.count {
            guard case .atom(let rawKey) = items[k] else { k += 1; continue }
            let value = items[k + 1]
            k += 2
            let key = rawKey.uppercased()
            switch key {
            case "UID":
                f.uid = value.asString.flatMap { UInt32($0) }
            case "FLAGS":
                f.flags = value.asList?.compactMap(\.asString) ?? []
            case "INTERNALDATE":
                f.internalDate = value.asString
            case "RFC822.SIZE":
                f.size = value.asString.flatMap { Int($0) }
            case "MODSEQ":
                f.modseq = value.asList?.first?.asString.flatMap { UInt64($0) }
            case "BODYSTRUCTURE", "BODY":
                if value.asList != nil { f.bodyStructure = value }
            case "RFC822":
                f.sections[""] = value.asBytes ?? []
            case "RFC822.HEADER":
                f.sections["HEADER"] = value.asBytes ?? []
            default:
                if key.hasPrefix("BODY["), let open = key.firstIndex(of: "["), let close = key.lastIndex(of: "]") {
                    let inner = String(key[key.index(after: open)..<close])
                    f.sections[inner] = value.asBytes ?? []
                }
            }
        }
        return f
    }
}
