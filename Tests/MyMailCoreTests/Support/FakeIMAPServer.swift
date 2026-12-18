import Foundation
@testable import MyMailCore

struct FakeAttachment: Sendable {
    var name: String
    var mime: String
    var data: [UInt8]
}

struct MessageSpec: Sendable {
    var subject = "Hello"
    var fromName = "Sender"
    var fromAddress = "sender@example.com"
    var to = "user@example.com"
    var cc: String?
    var replyTo: String?
    var references: String?
    var date = Date(timeIntervalSince1970: 1_765_000_000)
    var seen = false
    var text: String? = "Hello body"
    var html: String?
    var attachments: [FakeAttachment] = []
    var inlineImages: [FakeAttachment] = [] // name is used as Content-ID
    var brokenStructure = false
}

/// In-memory IMAP server implementing contracts/imap-subset.md (T018).
final class FakeIMAPServer: @unchecked Sendable {
    enum FolderStyle: Sendable { case gmail, gmailLocalized, qq, netease, icloud }

    struct Options: Sendable {
        var username = "user@example.com"
        var password = "app-password"
        var style: FolderStyle = .gmail
        var condstore = false
        var authFailureText = "[AUTHENTICATIONFAILED] Invalid credentials (Failure)"
        var unsafeLoginOnce = false
        var requireIDBeforeLogin = false
        var refuseConnections = false
        var stallCommand: String?
        var dropOnCommand: String?
        /// Drop the connection at the (dropAfterMatches + 1)-th command whose text contains this, once.
        var dropOnMatch: String?
        var dropAfterMatches = 0
        /// No junk folder at all.
        var noJunk = false
        /// Withhold the MOVE capability (forces COPY + EXPUNGE).
        var noMove = false
        /// Access tokens accepted by AUTHENTICATE XOAUTH2.
        var validTokens: Set<String> = []
        /// Answer AUTHENTICATE with this NO right away (e.g. IMAP disabled by the domain's admin).
        var oauthNoText: String?
    }

    final class Mailbox {
        var path: String
        var listAttributes: [String]
        var xlistAttributes: [String]
        var uidValidity: UInt32 = 1000
        var uidNext: UInt32 = 1
        var highestModSeq: UInt64 = 1
        var messages: [Stored] = []
        init(path: String, list: [String], xlist: [String]) {
            self.path = path
            listAttributes = list
            xlistAttributes = xlist
        }
    }

    struct Stored {
        var uid: UInt32
        var flags: Set<String>
        var internalDate: Date
        var modseq: UInt64
        var header: [UInt8]
        var raw: [UInt8]
        var bodyStructure: String
        var sections: [String: [UInt8]]
    }

    final class Session {
        var buffer: [UInt8] = []
        var scanFrom = 0
        var ackedLiterals = Set<Int>()
        var authenticated = false
        var selected: Mailbox?
        var idBeforeLogin = false
        /// Tag of an AUTHENTICATE waiting for the client's empty reply to the "+" challenge.
        var pendingAuthTag: String?
    }

    private let lock = NSLock()
    private var _options: Options
    private var mailboxes: [Mailbox] = []
    private var _log: [String] = []
    private var _connections = 0
    private var unsafePending: Bool

    init(options: Options = Options()) {
        _options = options
        unsafePending = options.unsafeLoginOnce
        let inbox = Mailbox(path: "INBOX", list: [#"\HasNoChildren"#], xlist: [#"\Inbox"#])
        switch options.style {
        case .gmail:
            mailboxes = [inbox,
                         Mailbox(path: "[Gmail]", list: [#"\Noselect"#, #"\HasChildren"#], xlist: [#"\Noselect"#]),
                         Mailbox(path: "[Gmail]/All Mail", list: [#"\All"#], xlist: [#"\AllMail"#]),
                         Mailbox(path: "[Gmail]/Sent Mail", list: [#"\HasNoChildren"#, #"\Sent"#], xlist: [#"\Sent"#])]
        case .gmailLocalized:
            mailboxes = [inbox, Mailbox(path: "[Gmail]/&XfJT0ZCuTvY-", list: [#"\HasNoChildren"#, #"\Sent"#], xlist: [#"\Sent"#])]
        case .qq:
            mailboxes = [inbox,
                         Mailbox(path: "Sent Messages", list: [], xlist: [#"\Sent"#]),
                         Mailbox(path: "Drafts", list: [], xlist: [#"\Drafts"#])]
        case .netease:
            mailboxes = [inbox,
                         Mailbox(path: "&g0l6P3ux-", list: [#"\Drafts"#], xlist: [#"\Drafts"#]),
                         Mailbox(path: "&XfJT0ZAB-", list: [#"\Sent"#], xlist: [#"\Sent"#])]
        case .icloud:
            mailboxes = [inbox, Mailbox(path: "Sent Messages", list: [], xlist: [])]
        }
        if !options.noJunk {
            switch options.style {
            case .gmail: mailboxes.append(Mailbox(path: "[Gmail]/Spam", list: [#"\HasNoChildren"#, #"\Junk"#], xlist: [#"\Spam"#]))
            case .gmailLocalized: mailboxes.append(Mailbox(path: "[Gmail]/&V4NXPpCuTvY-", list: [#"\Junk"#], xlist: [#"\Spam"#]))
            case .qq: mailboxes.append(Mailbox(path: "Junk", list: [], xlist: [#"\Spam"#]))
            case .netease: mailboxes.append(Mailbox(path: "&V4NXPpCuTvY-", list: [#"\Junk"#], xlist: [#"\Spam"#]))
            case .icloud: mailboxes.append(Mailbox(path: "Junk", list: [], xlist: []))
            }
        }
    }

    var junkPath: String? {
        lock.withLock { mailboxes.first { $0.listAttributes.contains(#"\Junk"#) || $0.xlistAttributes.contains(#"\Spam"#) || $0.path == "Junk" }?.path }
    }

    func subjects(in path: String) -> [String] {
        lock.withLock {
            mailbox(path)!.messages.map { m in
                let h = MIMEParser.parseHeaders(m.header)
                return h.subject
            }
        }
    }

    // MARK: Test-facing API

    var options: Options {
        get { lock.withLock { _options } }
        set { lock.withLock { _options = newValue } }
    }

    var log: [String] { lock.withLock { _log } }
    var connectionCount: Int { lock.withLock { _connections } }

    var sentPath: String {
        lock.withLock { mailboxes.first { $0.xlistAttributes.contains(#"\Sent"#) || $0.path == "Sent Messages" }!.path }
    }

    var capabilities: [String] {
        let o = options
        var caps = ["IMAP4rev1", "ID", "UIDPLUS"]
        switch o.style {
        case .gmail, .gmailLocalized: caps += ["XLIST", "X-GM-EXT-1", "IDLE", "MOVE"]
        case .qq: caps += ["XLIST", "IDLE", "MOVE"]
        case .netease: caps += ["XLIST", "SPECIAL-USE"]
        case .icloud: break
        }
        if o.condstore { caps.append("CONDSTORE") }
        if o.noMove { caps.removeAll { $0 == "MOVE" } }
        return caps
    }

    private var idleSinks: [UUID: @Sendable ([UInt8]) -> Void] = [:]
    var activeIdleCount: Int { lock.withLock { idleSinks.count } }
    func beginIdle(_ id: UUID, sink: @escaping @Sendable ([UInt8]) -> Void) {
        lock.withLock { idleSinks[id] = sink; _log.append("IDLE") }
    }
    func endIdle(_ id: UUID) { _ = lock.withLock { idleSinks.removeValue(forKey: id) } }
    func interruptIdle() {
        let sinks = lock.withLock { Array(idleSinks.values) }
        for sink in sinks { sink(Array("* BYE disconnect\r\n".utf8)) }
    }
    private func signalArrival() {
        let sinks = lock.withLock { Array(idleSinks.values) }
        for sink in sinks { sink(Array("* 1 EXISTS\r\n".utf8)) }
    }

    func transportFactory() -> TransportFactory {
        { [self] _, _ in FakeServerTransport(server: self) }
    }

    func commands(_ name: String) -> [String] {
        log.filter { $0.uppercased().hasPrefix(name.uppercased()) }
    }

    @discardableResult
    func addMessage(to path: String = "INBOX", _ spec: MessageSpec = MessageSpec()) -> UInt32 {
        let uid = lock.withLock {
            let box = mailbox(path)!
            let uid = box.uidNext
            box.uidNext += 1
            box.highestModSeq += 1
            box.messages.append(Self.build(spec, uid: uid, modseq: box.highestModSeq))
            return uid
        }
        if path == "INBOX" { signalArrival() }
        return uid
    }

    func addMessages(to path: String = "INBOX", count: Int, _ make: (Int) -> MessageSpec = { MessageSpec(subject: "Message \($0)") }) {
        for i in 1...count { addMessage(to: path, make(i)) }
    }

    func remove(uid: UInt32, from path: String = "INBOX") {
        lock.withLock { mailbox(path)!.messages.removeAll { $0.uid == uid } }
    }

    func removeAll(in path: String) {
        lock.withLock { mailbox(path)!.messages.removeAll() }
    }

    func setSeen(uid: UInt32, in path: String = "INBOX", _ seen: Bool) {
        lock.withLock {
            let box = mailbox(path)!
            guard let i = box.messages.firstIndex(where: { $0.uid == uid }) else { return }
            if seen { box.messages[i].flags.insert(#"\Seen"#) } else { box.messages[i].flags.remove(#"\Seen"#) }
            box.highestModSeq += 1
            box.messages[i].modseq = box.highestModSeq
        }
    }

    func isSeen(uid: UInt32, in path: String = "INBOX") -> Bool {
        lock.withLock { mailbox(path)!.messages.first { $0.uid == uid }?.flags.contains(#"\Seen"#) ?? false }
    }

    func changeUIDValidity(path: String = "INBOX") {
        lock.withLock { mailbox(path)!.uidValidity += 1 }
    }

    func uids(in path: String = "INBOX") -> [UInt32] {
        lock.withLock { mailbox(path)!.messages.map(\.uid) }
    }

    // MARK: Protocol handling (called by FakeServerTransport)

    func connectionOpened() throws -> [UInt8] {
        try lock.withLock {
            if _options.refuseConnections { throw TransportError.cannotConnect("connection refused") }
            _connections += 1
        }
        return Array("* OK [CAPABILITY IMAP4rev1 ID] Fake IMAP ready\r\n".utf8)
    }

    enum Reply { case output([UInt8]), outputThenClose([UInt8]), silence }

    /// Feeds client bytes into the session and returns what the server writes back.
    func receive(_ data: [UInt8], session: Session) -> (output: [UInt8], close: Bool) {
        session.buffer += data
        var out: [UInt8] = []
        while true {
            guard let crlf = Self.find(session.buffer, from: session.scanFrom) else { break }
            if let n = Self.literalLength(session.buffer, lineEnd: crlf) {
                let isPlus = session.buffer[crlf - 2] == UInt8(ascii: "+")
                if !isPlus && !session.ackedLiterals.contains(crlf) {
                    session.ackedLiterals.insert(crlf)
                    out += Array("+ Ready for literal\r\n".utf8)
                }
                let need = crlf + 2 + n
                if session.buffer.count < need { break }
                session.scanFrom = need
                continue
            }
            let line = Array(session.buffer[0..<crlf])
            session.buffer.removeFirst(crlf + 2)
            session.scanFrom = 0
            session.ackedLiterals = []
            switch handle(line, session) {
            case .output(let o): out += o
            case .outputThenClose(let o): return (out + o, true)
            case .silence: break
            }
        }
        return (out, false)
    }

    /// Lets the fake accept a token issued by FakeGoogleAuthServer.
    func acceptToken(_ token: String) {
        lock.withLock { _options.validTokens.insert(token) }
    }

    func revokeAllTokens() {
        lock.withLock { _options.validTokens = [] }
    }

    private func handle(_ line: [UInt8], _ s: Session) -> Reply {
        // Gmail-style XOAUTH2 failure: after the "+" challenge the client sends an empty line, then gets NO.
        if let tag = s.pendingAuthTag {
            s.pendingAuthTag = nil
            lock.withLock { _log.append("(empty reply to challenge)") }
            return .output(Array("\(tag) NO [AUTHENTICATIONFAILED] Invalid credentials (Failure)\r\n".utf8))
        }
        var t = IMAPTokenizer(line)
        guard let tag = t.next()?.asString, var name = t.next()?.asString?.uppercased() else {
            return .output(Array("* BAD parse error\r\n".utf8))
        }
        var byUID = false
        if name == "UID" {
            byUID = true
            name = t.next()?.asString?.uppercased() ?? ""
        }
        var args: [IMAPValue] = []
        while let v = t.next() { args.append(v) }
        let o = options
        let command = line.dropFirst(tag.count + 1)
        let text = String(decoding: name == "APPEND" ? command.prefix { $0 != 13 } : command, as: UTF8.self)
        lock.withLock { _log.append(text) }
        if o.dropOnCommand == name { return .outputThenClose([]) }
        if let m = o.dropOnMatch, text.contains(m) {
            let drop = lock.withLock { () -> Bool in
                if _options.dropAfterMatches > 0 { _options.dropAfterMatches -= 1; return false }
                _options.dropOnMatch = nil
                return true
            }
            if drop { return .outputThenClose([]) }
        }
        if o.stallCommand == name { return .silence }

        func ok(_ untagged: [String] = [], _ text: String = "completed") -> Reply {
            .output(Array((untagged.map { $0 + "\r\n" }.joined() + "\(tag) OK \(text)\r\n").utf8))
        }
        func no(_ text: String) -> Reply { .output(Array("\(tag) NO \(text)\r\n".utf8)) }
        func bad(_ text: String) -> Reply { .output(Array("\(tag) BAD \(text)\r\n".utf8)) }

        switch name {
        case "CAPABILITY":
            return ok(["* CAPABILITY " + capabilities.joined(separator: " ")])
        case "ID":
            if !s.authenticated { s.idBeforeLogin = true }
            return ok([#"* ID ("name" "FakeIMAP")"#])
        case "NOOP":
            return ok()
        case "LOGIN":
            guard args.count >= 2 else { return bad("LOGIN needs 2 arguments") }
            if args[0].asString == o.username && args[1].asString == o.password {
                s.authenticated = true
                return ok([], "LOGIN completed")
            }
            return no(o.authFailureText)
        case "AUTHENTICATE":
            guard args.count >= 2, args[0].asString?.uppercased() == "XOAUTH2",
                  let encoded = args[1].asString, let raw = Data(base64Encoded: encoded) else {
                return bad("unsupported AUTHENTICATE")
            }
            if let refusal = o.oauthNoText { return no(refusal) }
            let fields = String(decoding: raw, as: UTF8.self).split(separator: "\u{1}").map(String.init)
            let user = fields.first { $0.hasPrefix("user=") }.map { String($0.dropFirst(5)) } ?? ""
            let token = fields.first { $0.hasPrefix("auth=Bearer ") }.map { String($0.dropFirst(12)) } ?? ""
            if user.lowercased() == o.username.lowercased() && o.validTokens.contains(token) {
                s.authenticated = true
                return ok([], "AUTHENTICATE completed")
            }
            s.pendingAuthTag = tag
            let challenge = Data(#"{"status":"400","schemes":"Bearer","scope":"https://mail.google.com/"}"#.utf8).base64EncodedString()
            return .output(Array("+ \(challenge)\r\n".utf8))
        case "LOGOUT":
            return .outputThenClose(Array("* BYE logging out\r\n\(tag) OK LOGOUT completed\r\n".utf8))
        case "LIST", "XLIST":
            guard s.authenticated else { return bad("not authenticated") }
            if name == "XLIST" && !capabilities.contains("XLIST") { return bad("unknown command") }
            let lines = lock.withLock {
                mailboxes.map { box in
                    let attrs = name == "XLIST" ? box.xlistAttributes : box.listAttributes
                    return "* \(name) (\(attrs.joined(separator: " "))) \"/\" \"\(box.path)\""
                }
            }
            return ok(lines)
        case "SELECT", "EXAMINE":
            guard s.authenticated else { return bad("not authenticated") }
            let unsafe = lock.withLock { () -> Bool in
                if o.requireIDBeforeLogin && !s.idBeforeLogin { return true }
                if unsafePending { unsafePending = false; return true }
                return false
            }
            if unsafe { return no("SELECT Unsafe Login. Please contact kefu@188.com for help") }
            guard let path = args.first?.asString, let box = lock.withLock({ mailbox(path) }) else {
                return no("[NONEXISTENT] Unknown Mailbox")
            }
            s.selected = box
            let (exists, validity, next, modseq) = lock.withLock { (box.messages.count, box.uidValidity, box.uidNext, box.highestModSeq) }
            var lines = [#"* FLAGS (\Answered \Flagged \Draft \Deleted \Seen)"#,
                         "* \(exists) EXISTS", "* 0 RECENT",
                         "* OK [UIDVALIDITY \(validity)] UIDs valid", "* OK [UIDNEXT \(next)] Predicted next UID"]
            if o.condstore { lines.append("* OK [HIGHESTMODSEQ \(modseq)] Highest") }
            return ok(lines, "[READ-WRITE] SELECT completed")
        case "FETCH":
            guard let box = s.selected, args.count >= 2, let set = args[0].asString else { return bad("FETCH syntax") }
            var changedSince: UInt64?
            if args.count >= 3, case .list(let mods) = args[2], mods.count >= 2,
               mods[0].asString?.uppercased() == "CHANGEDSINCE" { changedSince = UInt64(mods[1].asString ?? "") }
            let items: [String]
            switch args[1] {
            case .list(let l): items = l.compactMap(\.asString)
            default: items = [args[1].asString ?? ""]
            }
            return .output(lock.withLock { fetch(box, set: set, byUID: byUID, items: items, changedSince: changedSince, tag: tag) })
        case "SEARCH":
            guard let box = s.selected else { return bad("no mailbox selected") }
            let uids: [UInt32] = lock.withLock {
                if args.count == 3, args[0].asString?.uppercased() == "HEADER",
                   args[1].asString?.uppercased() == "MESSAGE-ID", let mid = args[2].asString {
                    return box.messages.filter { MIMEParser.parseHeaders($0.header).messageID == mid }.map(\.uid)
                }
                let all = box.messages.map(\.uid)
                if args.count >= 2, args[0].asString?.uppercased() == "UID", let set = args[1].asString {
                    let wanted = Self.parseSet(set, max: all.last ?? 0)
                    return all.filter { wanted.contains($0) }
                }
                return all
            }
            return ok(["* SEARCH" + uids.map { " \($0)" }.joined()])
        case "APPEND":
            guard s.authenticated, args.count == 3, let path = args[0].asString,
                  let box = lock.withLock({ mailbox(path) }), let flags = args[1].asList,
                  case .string(let raw) = args[2],
                  let split = Data(raw).range(of: Data("\r\n\r\n".utf8)) else { return bad("APPEND syntax") }
            lock.withLock {
                box.highestModSeq += 1
                box.messages.append(Stored(uid: box.uidNext, flags: Set(flags.compactMap(\.asString)), internalDate: Date(),
                                           modseq: box.highestModSeq, header: Array(raw[..<split.upperBound]),
                                           raw: raw, bodyStructure: #"("X")"#, sections: [:]))
                box.uidNext += 1
            }
            return ok()
        case "STORE":
            guard let box = s.selected, args.count >= 3, let set = args[0].asString, let op = args[1].asString,
                  case .list(let flags) = args[2] else { return bad("STORE syntax") }
            lock.withLock {
                let wanted = Self.parseSet(set, max: box.messages.last?.uid ?? 0)
                for i in box.messages.indices where wanted.contains(box.messages[i].uid) {
                    for f in flags.compactMap(\.asString) {
                        if op.hasPrefix("+") { box.messages[i].flags.insert(f) } else { box.messages[i].flags.remove(f) }
                    }
                    box.highestModSeq += 1
                    box.messages[i].modseq = box.highestModSeq
                }
            }
            return ok()
        case "COPY", "MOVE":
            guard let source = s.selected, args.count >= 2, let set = args[0].asString, let path = args[1].asString else {
                return bad("\(name) syntax")
            }
            if name == "MOVE" && !capabilities.contains("MOVE") { return bad("unknown command MOVE") }
            var copyCode = "completed"
            let result: [String]? = lock.withLock {
                guard let target = mailbox(path) else { return nil }
                let wanted = Self.parseSet(set, max: source.messages.last?.uid ?? 0)
                var lines: [String] = []
                for (index, m) in source.messages.enumerated().reversed() where wanted.contains(m.uid) {
                    var copy = m
                    copy.uid = target.uidNext
                    copyCode = "[COPYUID \(target.uidValidity) \(m.uid) \(copy.uid)] completed"
                    target.uidNext += 1
                    target.highestModSeq += 1
                    copy.modseq = target.highestModSeq
                    copy.flags.remove(#"\Deleted"#)
                    target.messages.append(copy)
                    if name == "MOVE" {
                        source.messages.remove(at: index)
                        lines.append("* \(index + 1) EXPUNGE")
                    }
                }
                return lines
            }
            guard let result else { return no("[TRYCREATE] No such mailbox") }
            return ok(result, copyCode)
        case "EXPUNGE":
            guard let box = s.selected else { return bad("no mailbox selected") }
            let lines: [String] = lock.withLock {
                let wanted = byUID && !args.isEmpty ? Self.parseSet(args[0].asString ?? "", max: box.messages.last?.uid ?? 0) : nil
                var out: [String] = []
                for (index, m) in box.messages.enumerated().reversed()
                    where m.flags.contains(#"\Deleted"#) && (wanted?.contains(m.uid) ?? true) {
                    box.messages.remove(at: index)
                    out.append("* \(index + 1) EXPUNGE")
                }
                return out
            }
            return ok(lines)
        default:
            return bad("unknown command \(name)")
        }
    }

    private func mailbox(_ path: String) -> Mailbox? {
        mailboxes.first { $0.path == path || ($0.path == "INBOX" && path.uppercased() == "INBOX") }
    }

    private func fetch(_ box: Mailbox, set: String, byUID: Bool, items: [String], changedSince: UInt64?, tag: String) -> [UInt8] {
        var out: [UInt8] = []
        let maxValue = byUID ? (box.messages.last?.uid ?? 0) : UInt32(box.messages.count)
        let wanted = Self.parseSet(set, max: maxValue)
        for (index, m) in box.messages.enumerated() {
            let seq = index + 1
            guard wanted.contains(byUID ? m.uid : UInt32(seq)) else { continue }
            if let cs = changedSince, m.modseq <= cs { continue }
            var parts: [[UInt8]] = []
            var didUID = false
            if byUID || items.contains(where: { $0.uppercased() == "UID" }) {
                parts.append(Array("UID \(m.uid)".utf8))
                didUID = true
            }
            for raw in items {
                let item = raw.uppercased()
                switch item {
                case "UID": if !didUID { parts.append(Array("UID \(m.uid)".utf8)) }
                case "FLAGS": parts.append(Array("FLAGS (\(m.flags.sorted().joined(separator: " ")))".utf8))
                case "INTERNALDATE": parts.append(Array("INTERNALDATE \"\(Self.internalDateFormatter.string(from: m.internalDate))\"".utf8))
                case "RFC822.SIZE": parts.append(Array("RFC822.SIZE \(m.raw.count)".utf8))
                case "BODYSTRUCTURE": parts.append(Array("BODYSTRUCTURE \(m.bodyStructure)".utf8))
                case "MODSEQ": parts.append(Array("MODSEQ (\(m.modseq))".utf8))
                default:
                    guard item.hasPrefix("BODY"), let open = raw.firstIndex(of: "["), let close = raw.lastIndex(of: "]") else { continue }
                    let inner = String(raw[raw.index(after: open)..<close])
                    var data: [UInt8]
                    let upper = inner.uppercased()
                    if upper.isEmpty { data = m.raw }
                    else if upper == "HEADER" { data = m.header }
                    else if upper == "TEXT" { data = m.sections["TEXT"] ?? [] }
                    else if upper.hasPrefix("HEADER.FIELDS") { data = Self.filterHeader(m.header, fields: upper) }
                    else { data = m.sections[inner] ?? [] }
                    var key = "BODY[\(inner)]"
                    let tail = raw[raw.index(after: close)...]
                    if tail.hasPrefix("<"), let dot = tail.firstIndex(of: "."), let end = tail.firstIndex(of: ">"),
                       let origin = Int(tail[tail.index(after: tail.startIndex)..<dot]),
                       let length = Int(tail[tail.index(after: dot)..<end]) {
                        let lo = min(origin, data.count)
                        data = Array(data[lo..<min(data.count, lo + length)])
                        key += "<\(origin)>"
                    }
                    parts.append(Array("\(key) {\(data.count)}\r\n".utf8) + data)
                }
            }
            if changedSince != nil && !items.contains(where: { $0.uppercased() == "MODSEQ" }) {
                parts.append(Array("MODSEQ (\(m.modseq))".utf8))
            }
            out += Array("* \(seq) FETCH (".utf8)
            for (i, p) in parts.enumerated() {
                if i > 0 { out.append(0x20) }
                out += p
            }
            out += Array(")\r\n".utf8)
        }
        out += Array("\(tag) OK FETCH completed\r\n".utf8)
        return out
    }

    // MARK: Helpers

    static let internalDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "dd-MMM-yyyy HH:mm:ss Z"
        return f
    }()

    static let rfc2822Formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        return f
    }()

    static func parseSet(_ s: String, max: UInt32) -> Set<UInt32> {
        var out = Set<UInt32>()
        for piece in s.split(separator: ",") {
            let ends = piece.split(separator: ":").map { $0 == "*" ? max : (UInt32($0) ?? 0) }
            if ends.count == 1 { out.insert(ends[0]) }
            else if ends.count == 2 {
                let lo = Swift.min(ends[0], ends[1]), hi = Swift.max(ends[0], ends[1])
                if hi >= lo && hi - lo < 1_000_000 { for v in lo...hi { out.insert(v) } }
            }
        }
        return out
    }

    private static func find(_ b: [UInt8], from: Int) -> Int? {
        var i = max(0, from)
        while i + 1 < b.count {
            if b[i] == 13 && b[i + 1] == 10 { return i }
            i += 1
        }
        return nil
    }

    private static func literalLength(_ b: [UInt8], lineEnd: Int) -> Int? {
        guard lineEnd > 0, b[lineEnd - 1] == UInt8(ascii: "}") else { return nil }
        var j = lineEnd - 2
        if j >= 0, b[j] == UInt8(ascii: "+") { j -= 1 }
        var digits = ""
        while j >= 0, (48...57).contains(b[j]) { digits = String(UnicodeScalar(b[j])) + digits; j -= 1 }
        guard j >= 0, b[j] == UInt8(ascii: "{"), let n = Int(digits) else { return nil }
        return n
    }

    private static func filterHeader(_ header: [UInt8], fields spec: String) -> [UInt8] {
        let names: Set<String> = {
            guard let open = spec.firstIndex(of: "("), let close = spec.lastIndex(of: ")") else { return [] }
            return Set(spec[spec.index(after: open)..<close].split(separator: " ").map { $0.uppercased() })
        }()
        let text = String(decoding: header, as: UTF8.self)
        var out = ""
        var keep = false
        for line in text.components(separatedBy: "\r\n") where !line.isEmpty {
            if line.first == " " || line.first == "\t" {
                if keep { out += line + "\r\n" }
                continue
            }
            let name = line.split(separator: ":", maxSplits: 1).first.map { $0.uppercased() } ?? ""
            keep = names.contains(name)
            if keep { out += line + "\r\n" }
        }
        return Array((out + "\r\n").utf8)
    }

    // MARK: Message construction

    private struct Leaf {
        var type: String, subtype: String
        var params: [(String, String)]
        var content: [UInt8]
        var disposition: String?
        var filename: String?
        var contentID: String?
    }

    private indirect enum Node { case leaf(Leaf), multi(String, [Node]) }

    private static func encodeWord(_ s: String) -> String {
        s.allSatisfy(\.isASCII) ? s : "=?UTF-8?B?\(Data(s.utf8).base64EncodedString())?="
    }

    private static func base64Lines(_ b: [UInt8]) -> String {
        let s = Data(b).base64EncodedString()
        var lines: [Substring] = []
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 76, limitedBy: s.endIndex) ?? s.endIndex
            lines.append(s[i..<j])
            i = j
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Renders a node: content headers, body, BODYSTRUCTURE text and part sections.
    private static func render(_ node: Node, partID: String, sections: inout [String: [UInt8]]) -> (headers: [String], body: String, structure: String) {
        switch node {
        case .leaf(let l):
            var ct = "Content-Type: \(l.type)/\(l.subtype)"
            for (k, v) in l.params { ct += "; \(k)=\"\(v)\"" }
            var headers = [ct, "Content-Transfer-Encoding: base64"]
            if let d = l.disposition {
                headers.append("Content-Disposition: \(d)" + (l.filename.map { "; filename=\"\(encodeWord($0))\"" } ?? ""))
            }
            if let cid = l.contentID { headers.append("Content-ID: <\(cid)>") }
            let body = base64Lines(l.content)
            sections[partID] = Array(body.utf8)
            let params = l.params.isEmpty ? "NIL" : "(" + l.params.map { "\"\($0.0.uppercased())\" \"\($0.1)\"" }.joined(separator: " ") + ")"
            let cid = l.contentID.map { "\"<\($0)>\"" } ?? "NIL"
            let lines = l.type == "text" ? " \(body.components(separatedBy: "\r\n").count - 1)" : ""
            let disp = l.disposition.map { d in
                "(\"\(d.uppercased())\" " + (l.filename.map { "(\"FILENAME\" \"\(encodeWord($0))\")" } ?? "NIL") + ")"
            } ?? "NIL"
            let structure = "(\"\(l.type.uppercased())\" \"\(l.subtype.uppercased())\" \(params) \(cid) NIL \"BASE64\" \(body.utf8.count)\(lines) NIL \(disp) NIL NIL)"
            return (headers, body, structure)
        case .multi(let subtype, let children):
            let boundary = "b_\(partID.isEmpty ? "0" : partID)_\(subtype)"
            var body = ""
            var structure = "("
            for (i, child) in children.enumerated() {
                let childID = partID.isEmpty ? "\(i + 1)" : "\(partID).\(i + 1)"
                let r = render(child, partID: childID, sections: &sections)
                body += "--\(boundary)\r\n" + r.headers.joined(separator: "\r\n") + "\r\n\r\n" + r.body + "\r\n"
                structure += r.structure
            }
            body += "--\(boundary)--\r\n"
            structure += " \"\(subtype.uppercased())\" (\"BOUNDARY\" \"\(boundary)\") NIL NIL NIL)"
            return (["Content-Type: multipart/\(subtype.lowercased()); boundary=\"\(boundary)\""], body, structure)
        }
    }

    static func build(_ spec: MessageSpec, uid: UInt32, modseq: UInt64) -> Stored {
        func textLeaf(_ subtype: String, _ s: String) -> Leaf {
            Leaf(type: "text", subtype: subtype, params: [("charset", "utf-8")], content: Array(s.utf8))
        }
        var node: Node
        switch (spec.text, spec.html) {
        case let (t?, h?): node = .multi("alternative", [.leaf(textLeaf("plain", t)), .leaf(textLeaf("html", h))])
        case let (t?, nil): node = .leaf(textLeaf("plain", t))
        case let (nil, h?): node = .leaf(textLeaf("html", h))
        case (nil, nil): node = .leaf(textLeaf("plain", ""))
        }
        if !spec.inlineImages.isEmpty {
            let parts = spec.inlineImages.map { img -> Node in
                let mt = img.mime.split(separator: "/")
                return .leaf(Leaf(type: String(mt[0]), subtype: String(mt[1]), params: [("name", img.name)], content: img.data,
                                  disposition: "inline", filename: img.name, contentID: img.name))
            }
            node = .multi("related", [node] + parts)
        }
        if !spec.attachments.isEmpty {
            let parts = spec.attachments.map { a -> Node in
                let mt = a.mime.split(separator: "/")
                return .leaf(Leaf(type: String(mt[0]), subtype: String(mt[1]), params: [], content: a.data,
                                  disposition: "attachment", filename: a.name))
            }
            node = .multi("mixed", [node] + parts)
        }
        var sections: [String: [UInt8]] = [:]
        let isLeaf: Bool
        if case .leaf = node { isLeaf = true } else { isLeaf = false }
        let r = render(node, partID: isLeaf ? "1" : "", sections: &sections)
        var extra: [String] = []
        if let cc = spec.cc { extra.append("Cc: \(cc)") }
        if let replyTo = spec.replyTo { extra.append("Reply-To: \(replyTo)") }
        if let references = spec.references { extra.append("References: \(references)") }
        let header = ([
            "From: \(encodeWord(spec.fromName)) <\(spec.fromAddress)>",
            "To: \(spec.to)",
            "Subject: \(encodeWord(spec.subject))",
            "Date: \(rfc2822Formatter.string(from: spec.date))",
            "Message-ID: <\(uid).\(modseq)@fake.example>",
            "MIME-Version: 1.0",
        ] + extra + r.headers).joined(separator: "\r\n") + "\r\n\r\n"
        let headerBytes = Array(header.utf8)
        sections["TEXT"] = Array(r.body.utf8)
        return Stored(uid: uid, flags: spec.seen ? [#"\Seen"#] : [], internalDate: spec.date, modseq: modseq,
                      header: headerBytes, raw: headerBytes + Array(r.body.utf8),
                      bodyStructure: spec.brokenStructure ? #"("X")"# : r.structure, sections: sections)
    }
}

/// Client-side transport connected to a FakeIMAPServer session.
final class FakeServerTransport: Transport, @unchecked Sendable {
    private let server: FakeIMAPServer
    private let idleID = UUID()
    private var idleTag: String?
    private let session = FakeIMAPServer.Session()
    private let lock = NSLock()
    private var pending: [UInt8] = []
    private var waiter: CheckedContinuation<[UInt8], Error>?
    private var isClosed = false

    init(server: FakeIMAPServer) { self.server = server }

    func connect() async throws {
        deliver(try server.connectionOpened())
    }

    func send(_ data: [UInt8]) async throws {
        if lock.withLock({ isClosed }) { throw TransportError.closed }
        let text = String(decoding: data, as: UTF8.self)
        if text.hasSuffix(" IDLE\r\n") {
            lock.withLock { idleTag = String(text.prefix { $0 != " " }) }
            server.beginIdle(idleID) { [weak self] bytes in self?.deliver(bytes) }
            deliver(Array("+ idling\r\n".utf8))
            return
        }
        if text == "DONE\r\n", let tag = lock.withLock({ idleTag }) {
            server.endIdle(idleID)
            lock.withLock { idleTag = nil }
            deliver(Array("\(tag) OK IDLE finished\r\n".utf8))
            return
        }
        let r = lock.withLock { server.receive(data, session: session) }
        if !r.output.isEmpty { deliver(r.output) }
        if r.close { close() }
    }

    func receive() async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<[UInt8], Error>) in
            lock.lock()
            if !pending.isEmpty {
                let p = pending
                pending = []
                lock.unlock()
                c.resume(returning: p)
            } else if isClosed {
                lock.unlock()
                c.resume(throwing: TransportError.closed)
            } else {
                waiter = c
                lock.unlock()
            }
        }
    }

    func close() {
        server.endIdle(idleID)
        lock.lock()
        isClosed = true
        let w = waiter
        waiter = nil
        lock.unlock()
        w?.resume(throwing: TransportError.closed)
    }

    private func deliver(_ b: [UInt8]) {
        lock.lock()
        if let w = waiter {
            waiter = nil
            lock.unlock()
            w.resume(returning: b)
        } else {
            pending += b
            lock.unlock()
        }
    }
}
