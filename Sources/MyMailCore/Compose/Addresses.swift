import Foundation

struct ReplyContext: Codable, Sendable, Equatable {
    var from: [String] = []
    var replyTo: [String] = []
    var to: [String] = []
    var cc: [String] = []
    var references: [String] = []
}

extension ReplyContext {
    init(headers: MIMEHeaders) {
        func addresses(_ key: String) -> [String] {
            headers.fields.filter { $0.name == key }.flatMap {
                Mailbox.list($0.value, incoming: true)?.map(\.editable) ?? []
            }
        }
        from = addresses("from")
        replyTo = addresses("reply-to")
        to = addresses("to")
        cc = addresses("cc")
        references = (headers["references"] ?? "").split(whereSeparator: \.isWhitespace)
            .map(String.init).filter(Self.validID)
        if references.isEmpty, let parent = headers["in-reply-to"], Self.validID(parent) {
            references = [parent]
        }
    }

    static func validID(_ id: String) -> Bool {
        guard id.hasPrefix("<"), id.hasSuffix(">"), id.utf8.count < 980 else { return false }
        let parts = id.dropFirst().dropLast().split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy(Mailbox.dotAtom)
    }
}

struct Mailbox: Sendable {
    let name: String
    let email: String

    static func safeHeader(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control && !CharacterSet.newlines.contains($0) }
    }

    static func dotAtom(_ text: Substring) -> Bool {
        !text.isEmpty && !text.hasPrefix(".") && !text.hasSuffix(".") && !text.contains("..")
            && text.utf8.allSatisfy { byte in
                switch byte {
                case 65...90, 97...122, 48...57: true
                default: "!#$%&'*+-./=?^_`{|}~".utf8.contains(byte)
                }
            }
    }

    // Only ASCII dot-atom mailboxes. No SMTPUTF8 negotiation or quoted local parts.
    static func validEmail(_ email: String) -> Bool {
        guard email.utf8.count <= 254 else { return false }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].utf8.count <= 64, dotAtom(parts[0]) else { return false }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return labels.count > 1 && labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private static let specials = CharacterSet(charactersIn: "\",;，；\\<>@:")
    var editable: String {
        guard !name.isEmpty else { return email }
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let display = name.rangeOfCharacter(from: Self.specials) == nil ? name : "\"\(escaped)\""
        return "\(display) <\(email)>"
    }

    private static func parse(_ value: String, incoming: Bool) -> Mailbox? {
        let value = value.trimmingCharacters(in: .whitespaces)
        if validEmail(value) { return Mailbox(name: "", email: value) }
        guard value.hasSuffix(">"), let lt = value.lastIndex(of: "<") else { return nil }
        let email = value[value.index(after: lt)...].dropLast().trimmingCharacters(in: .whitespaces)
        guard validEmail(email) else { return nil }
        var name = value[..<lt].trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 {
            var unquoted = ""
            var escaped = false
            for ch in name.dropFirst().dropLast() {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true; continue }
                else if ch == "\"" { return nil }
                unquoted.append(ch)
            }
            guard !escaped else { return nil }
            name = unquoted
        } else if name.rangeOfCharacter(from: specials) != nil {
            return nil
        }
        if incoming { name = HeaderDecoding.decodeEncodedWords(name) }
        return Mailbox(name: safeHeader(name) ? name : "", email: email)
    }

    // Tokenize before decoding RFC 2047. A comma from an encoded name is never a separator.
    static func list(_ value: String, incoming: Bool = false) -> [Mailbox]? {
        let value = value.replacingOccurrences(of: "\t", with: " ")
        guard safeHeader(value) else { return nil }
        var result: [Mailbox] = []
        var part = ""
        var quoted = false
        var escaped = false
        for ch in value {
            if escaped { escaped = false }
            else if quoted && ch == "\\" { escaped = true }
            else if ch == "\"" { quoted.toggle() }
            else if !quoted && ",;，；".contains(ch) {
                guard let address = parse(part, incoming: incoming) else { return nil }
                result.append(address)
                part = ""
                continue
            }
            part.append(ch)
        }
        guard !quoted else { return nil }
        // Return in the editor completes the previous address with a trailing comma.
        if !part.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let address = parse(part, incoming: incoming) else { return nil }
            result.append(address)
        }
        return result
    }
}

struct Recipients: Sendable {
    let to: [Mailbox]
    let cc: [Mailbox]
    let envelope: [String]

    init(_ draft: ComposeDraft) throws {
        var seen = Set<String>()
        func read(_ value: String, _ field: String) throws -> [Mailbox] {
            guard let list = Mailbox.list(value) else { throw ComposeError.invalidField(field) }
            return list.filter { seen.insert($0.email.lowercased()).inserted }
        }
        to = try read(draft.to, L10n.tr("收件人"))
        cc = try read(draft.cc, L10n.tr("抄送"))
        let bcc = try read(draft.bcc, L10n.tr("密送"))
        envelope = (to + cc + bcc).map(\.email)
        guard !envelope.isEmpty else { throw ComposeError.invalidField(L10n.tr("收件人")) }
    }

    static func replies(_ context: ReplyContext, all: Bool, excluding: [String]) -> (to: String, cc: String) {
        var seen = Set(all ? excluding.map { $0.lowercased() } : [])
        func parse(_ values: [String]) -> [Mailbox] { values.flatMap { Mailbox.list($0) ?? [] } }
        func unique(_ list: [Mailbox]) -> String {
            list.filter { seen.insert($0.email.lowercased()).inserted }.map(\.editable).joined(separator: ", ")
        }
        let reply = parse(context.replyTo)
        let targets = reply.isEmpty ? parse(context.from) : reply
        let to = unique(targets + (all ? parse(context.to) : []))
        return (to, all ? unique(parse(context.cc)) : "")
    }
}
