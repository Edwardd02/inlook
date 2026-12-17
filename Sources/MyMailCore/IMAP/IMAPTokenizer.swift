import Foundation

/// One value from an IMAP response: atom, string (quoted or literal), parenthesized list, or NIL.
public enum IMAPValue: Equatable, Sendable {
    case atom(String)
    case string([UInt8])
    case list([IMAPValue])
    case `nil`

    /// Atom text or decoded string; nil for NIL and lists.
    public var asString: String? {
        switch self {
        case .atom(let s): return s
        case .string(let b): return String(decoding: b, as: UTF8.self)
        default: return nil
        }
    }

    public var asBytes: [UInt8]? {
        switch self {
        case .atom(let s): return Array(s.utf8)
        case .string(let b): return b
        default: return nil
        }
    }

    public var asList: [IMAPValue]? {
        if case .list(let l) = self { return l }
        return nil
    }
}

/// Splits an IMAP response line (with literals already inlined) into values.
struct IMAPTokenizer {
    private let b: [UInt8]
    private(set) var position = 0

    init(_ bytes: [UInt8]) { b = bytes }

    private static let space: UInt8 = 0x20, lparen: UInt8 = 0x28, rparen: UInt8 = 0x29
    private static let quote: UInt8 = 0x22, backslash: UInt8 = 0x5C, lbrace: UInt8 = 0x7B, rbrace: UInt8 = 0x7D
    private static let tilde: UInt8 = 0x7E, lbracket: UInt8 = 0x5B, rbracket: UInt8 = 0x5D, cr: UInt8 = 13, lf: UInt8 = 10

    private mutating func skipSeparators() {
        while position < b.count, b[position] == Self.space || b[position] == Self.cr || b[position] == Self.lf {
            position += 1
        }
    }

    var isAtEnd: Bool {
        var p = position
        while p < b.count, b[p] == Self.space { p += 1 }
        return p >= b.count
    }

    /// The rest of the line as text (e.g. the human-readable part of a status response).
    mutating func rest() -> String {
        skipSeparators()
        defer { position = b.count }
        return String(decoding: b[min(position, b.count)...], as: UTF8.self)
    }

    mutating func next() -> IMAPValue? { next(depth: 0) }

    private mutating func next(depth: Int) -> IMAPValue? {
        guard depth < 128 else { position = b.count; return nil }
        skipSeparators()
        guard position < b.count else { return nil }
        let c = b[position]
        switch c {
        case Self.lparen:
            position += 1
            var items: [IMAPValue] = []
            while true {
                skipSeparators()
                if position >= b.count { break }
                if b[position] == Self.rparen { position += 1; break }
                guard let v = next(depth: depth + 1) else { break }
                items.append(v)
            }
            return .list(items)
        case Self.rparen:
            position += 1
            return nil
        case Self.quote:
            position += 1
            var out: [UInt8] = []
            while position < b.count {
                let ch = b[position]
                if ch == Self.backslash, position + 1 < b.count {
                    out.append(b[position + 1])
                    position += 2
                    continue
                }
                position += 1
                if ch == Self.quote { break }
                out.append(ch)
            }
            return .string(out)
        case Self.lbrace:
            if let v = literal() { return v }
            return atom()
        case Self.tilde where position + 1 < b.count && b[position + 1] == Self.lbrace:
            let save = position
            position += 1
            if let v = literal() { return v }
            position = save
            return atom()
        default:
            return atom()
        }
    }

    /// `{n}\r\n` followed by n bytes (also `{n+}`).
    private mutating func literal() -> IMAPValue? {
        var p = position + 1
        var n = 0
        var digits = 0
        while p < b.count, (48...57).contains(b[p]) {
            n = n &* 10 &+ Int(b[p] - 48)
            p += 1
            digits += 1
        }
        guard digits > 0, n >= 0 else { return nil }
        if p < b.count, b[p] == UInt8(ascii: "+") { p += 1 }
        guard p < b.count, b[p] == Self.rbrace else { return nil }
        p += 1
        if p < b.count, b[p] == Self.cr { p += 1 }
        if p < b.count, b[p] == Self.lf { p += 1 }
        let end = p + min(b.count - p, n)
        position = end
        return .string(Array(b[p..<end]))
    }

    private mutating func atom() -> IMAPValue {
        let start = position
        var depth = 0
        while position < b.count {
            let ch = b[position]
            if depth == 0 && (ch == Self.space || ch == Self.lparen || ch == Self.rparen || ch == Self.cr || ch == Self.lf) {
                break
            }
            if ch == Self.lbracket { depth += 1 }
            if ch == Self.rbracket { depth = max(0, depth - 1) }
            position += 1
        }
        if position == start { position += 1 } // always make progress
        let text = String(decoding: b[start..<position], as: UTF8.self)
        if text.caseInsensitiveCompare("NIL") == .orderedSame { return .nil }
        return .atom(text)
    }
}
