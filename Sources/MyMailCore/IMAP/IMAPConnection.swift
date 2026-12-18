import Foundation

public enum IMAPError: Error, Equatable, Sendable {
    case no(String)
    case bad(String)
    case timeout
    case closed
    case cannotConnect(String)
    case protocolError(String)
    /// AUTHENTICATE XOAUTH2 was refused. `status` comes from Gmail's "+" challenge JSON (e.g. "400"), when sent.
    case authChallenge(status: String?, text: String)
}

/// A mailbox from LIST / XLIST. `path` is the raw (modified UTF-7) name used in commands.
public struct MailboxInfo: Sendable, Equatable {
    public var path: String
    public var delimiter: String?
    public var attributes: [String]

    public func hasAttribute(_ a: String) -> Bool {
        attributes.contains { $0.caseInsensitiveCompare(a) == .orderedSame }
    }
}

public struct SelectedMailbox: Sendable, Equatable {
    public var exists = 0
    public var uidValidity: UInt32 = 0
    public var uidNext: UInt32?
    public var highestModSeq: UInt64?
}

/// A verbatim atom, a quoted or literal string, or a file streamed as a literal.
enum IMAPArg: Equatable {
    case atom(String)
    case string(String)
    case file(URL)
}

/// One IMAP session over a transport. Commands run one at a time (actor isolation); each has a watchdog
/// that closes the transport when it fires, so a silent server can never hang the app (research.md R9).
struct UIDCopyMapping: Sendable, Equatable {
    let validity: UInt32
    let source: UInt32
    let destination: UInt32
}

actor IMAPConnection {
    private let transport: any Transport
    private let logger: (@Sendable (String) -> Void)?
    private var buffer: [UInt8] = []
    private var start = 0
    private var tagCounter = 0
    private(set) var capabilities: Set<String> = []
    private(set) var selected: String?
    private(set) var selectedValidity: UInt32?
    private(set) var isClosed = false
    private let defaultTimeout: Duration
    private var idleActive = false
    private var idleDone = false
    private var copyMapping: UIDCopyMapping?

    init(transport: any Transport, defaultTimeout: Duration = .seconds(60), logger: (@Sendable (String) -> Void)? = nil) {
        self.transport = transport
        self.defaultTimeout = defaultTimeout
        self.logger = logger
    }

    // MARK: Lifecycle

    func open(timeout: Duration = .seconds(20)) async throws {
        let greeting: [UInt8]
        do {
            greeting = try await withWatchdog(timeout) {
                try await self.transport.connect()
                return try await self.readResponse()
            }
        } catch let e as TransportError {
            isClosed = true
            switch e {
            case .cannotConnect(let s): throw IMAPError.cannotConnect(s)
            case .timeout: throw IMAPError.timeout
            case .closed: throw IMAPError.closed
            }
        }
        let text = String(decoding: greeting, as: UTF8.self)
        if text.uppercased().hasPrefix("* BYE") {
            close()
            throw IMAPError.cannotConnect(text)
        }
        absorbCapabilities(from: text)
        logger?("S: greeting")
    }

    func close() {
        isClosed = true
        transport.close()
    }

    func logout() async {
        guard !isClosed else { return }
        _ = try? await command("LOGOUT", timeout: .seconds(5))
        close()
    }

    // MARK: Commands

    @discardableResult
    func command(_ raw: String, timeout: Duration? = nil) async throws -> [[UInt8]] {
        try await command([.atom(raw)], timeout: timeout)
    }

    @discardableResult
    func command(_ args: [IMAPArg], timeout: Duration? = nil) async throws -> [[UInt8]] {
        guard !isClosed else { throw IMAPError.closed }
        guard !idleActive else { throw IMAPError.protocolError(L10n.tr("监听连接不能同时执行命令")) }
        copyMapping = nil
        tagCounter += 1
        let tag = "A\(tagCounter)"
        return try await withWatchdog(timeout ?? defaultTimeout) { try await self.run(tag: tag, args: args) }
    }

    private func run(tag: String, args: [IMAPArg]) async throws -> [[UInt8]] {
        var untagged: [[UInt8]] = []
        var current = Array(tag.utf8)
        let verb: String
        if case .atom(let command) = args.first {
            verb = command.split(separator: " ").first.map(String.init) ?? "command"
        } else {
            verb = "command"
        }
        for arg in args {
            current.append(0x20)
            switch arg {
            case .atom(let a):
                current += Array(a.utf8)
            case .file(let url):
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                var remaining = try file.seekToEnd()
                try file.seek(toOffset: 0)
                current += Array("{\(remaining)}\r\n".utf8)
                try await sendRaw(current)
                try await awaitContinuation(tag: tag, collecting: &untagged)
                current.removeAll()
                do {
                    while remaining > 0 {
                        let count = Int(min(remaining, 64 * 1024))
                        guard let data = try file.read(upToCount: count), !data.isEmpty else {
                            throw IMAPError.protocolError(L10n.tr("邮件文件不完整"))
                        }
                        try await sendRaw(Array(data))
                        remaining -= UInt64(data.count)
                    }
                } catch {
                    // The server would consume subsequent commands as the rest of this literal.
                    close()
                    throw error
                }
            case .string(let s):
                if Self.needsLiteral(s) {
                    let data = Array(s.utf8)
                    current += Array("{\(data.count)}\r\n".utf8)
                    try await sendRaw(current)
                    try await awaitContinuation(tag: tag, collecting: &untagged)
                    current = data
                } else {
                    let q = Self.quote(s)
                    current += Array(q.utf8)
                }
            }
        }
        current += [13, 10]
        try await sendRaw(current)
        logger?("C: \(tag) \(verb)" + (verb == "LOGIN" ? " *** ***" : ""))

        let tagPrefix = Array((tag + " ").utf8)
        while true {
            let line = try await readResponse()
            if line.starts(with: tagPrefix) {
                let rest = String(decoding: line.dropFirst(tagPrefix.count), as: UTF8.self)
                logger?("S: \(tag) " + (rest.hasPrefix("OK ") ? "OK" : "response"))
                let upper = rest.uppercased()
                if upper == "OK" || upper.hasPrefix("OK ") {
                    absorbCapabilities(from: rest)
                    captureCopyMapping(rest)
                    return untagged
                }
                if upper.hasPrefix("NO") { throw IMAPError.no(Self.statusText(rest, word: "NO")) }
                throw IMAPError.bad(Self.statusText(rest, word: "BAD"))
            }
            if line.first == UInt8(ascii: "+") { continue }
            noteUntagged(line)
            captureCopyMapping(String(decoding: line, as: UTF8.self))
            untagged.append(line)
        }
    }

    private func awaitContinuation(tag: String, collecting untagged: inout [[UInt8]]) async throws {
        let tagPrefix = Array((tag + " ").utf8)
        while true {
            let line = try await readResponse()
            if line.first == UInt8(ascii: "+") { return }
            if line.starts(with: tagPrefix) {
                let rest = String(decoding: line.dropFirst(tagPrefix.count), as: UTF8.self)
                if rest.uppercased().hasPrefix("NO") { throw IMAPError.no(Self.statusText(rest, word: "NO")) }
                throw IMAPError.bad(Self.statusText(rest, word: "BAD"))
            }
            noteUntagged(line)
            untagged.append(line)
        }
    }

    /// Dedicated listener only. DONE is sent only after the server accepts IDLE; the tagged
    /// completion is fully consumed before the next command. Quiet sessions renew before 29 min.
    func idle(for duration: Duration = .seconds(25 * 60)) async throws -> Bool {
        guard !isClosed, !idleActive else { throw IMAPError.closed }
        idleActive = true; idleDone = false
        defer { idleActive = false }
        tagCounter += 1
        let tag = "A\(tagCounter)"
        let transport = self.transport
        return try await withTaskCancellationHandler {
            try await withWatchdog(duration + defaultTimeout) {
                try await self.sendRaw(Array("\(tag) IDLE\r\n".utf8))
                var changed = false
                while true {
                    let line = String(decoding: try await self.readResponse(), as: UTF8.self)
                    if line.hasPrefix("+") { break }
                    if line.hasPrefix(tag + " ") { throw IMAPError.no(L10n.tr("服务器未接受即时监听")) }
                    if line.uppercased().hasPrefix("* BYE") { throw IMAPError.closed }
                    changed = changed || Self.isMailboxChange(line)
                }
                let timer = Task { [weak self] in
                    do { try await Task.sleep(for: duration); try await self?.finishIdle() } catch {}
                }
                defer { timer.cancel() }
                if changed { try await self.finishIdle() }
                while true {
                    let line = String(decoding: try await self.readResponse(), as: UTF8.self)
                    if line.hasPrefix(tag + " ") {
                        guard line.uppercased().hasPrefix(tag + " OK") else { throw IMAPError.no(L10n.tr("即时监听已被服务器关闭")) }
                        return changed
                    }
                    if line.uppercased().hasPrefix("* BYE") { throw IMAPError.closed }
                    if Self.isMailboxChange(line) { changed = true; try await self.finishIdle() }
                }
            }
        } onCancel: { transport.close() }
    }

    private func finishIdle() async throws {
        guard idleActive, !idleDone, !isClosed else { return }
        idleDone = true
        try await sendRaw(Array("DONE\r\n".utf8))
    }

    private static func isMailboxChange(_ line: String) -> Bool {
        let words = line.uppercased().split(separator: " ")
        return words.count >= 3 && words[0] == "*" && ["EXISTS", "EXPUNGE", "FETCH"].contains(words[2])
    }

    // MARK: Convenience commands

    func login(username: String, password: String) async throws {
        try await command([.atom("LOGIN"), .string(username), .string(password)])
    }

    /// AUTHENTICATE XOAUTH2 with SASL-IR (research.md R205). On failure Gmail first sends a "+" challenge
    /// carrying a base64 JSON status; the client must answer with an empty line before the tagged NO arrives.
    /// The command line is never logged with its argument.
    func authenticateXOAUTH2(user: String, accessToken: String) async throws {
        guard !isClosed else { throw IMAPError.closed }
        guard !idleActive else { throw IMAPError.protocolError(L10n.tr("监听连接不能同时执行命令")) }
        tagCounter += 1
        let tag = "A\(tagCounter)"
        let sasl = Self.xoauth2(user: user, accessToken: accessToken)
        try await withWatchdog(defaultTimeout) { try await self.runXOAUTH2(tag: tag, sasl: sasl) }
    }

    static func xoauth2(user: String, accessToken: String) -> String {
        Data("user=\(user)\u{1}auth=Bearer \(accessToken)\u{1}\u{1}".utf8).base64EncodedString()
    }

    private func runXOAUTH2(tag: String, sasl: String) async throws {
        try await sendRaw(Array("\(tag) AUTHENTICATE XOAUTH2 \(sasl)\r\n".utf8))
        logger?("C: \(tag) AUTHENTICATE XOAUTH2 ***")
        let tagPrefix = Array((tag + " ").utf8)
        var status: String?
        while true {
            let line = try await readResponse()
            if line.starts(with: tagPrefix) {
                let rest = String(decoding: line.dropFirst(tagPrefix.count), as: UTF8.self)
                let upper = rest.uppercased()
                if upper == "OK" || upper.hasPrefix("OK ") {
                    logger?("S: \(tag) OK")
                    absorbCapabilities(from: rest)
                    return
                }
                logger?("S: \(tag) refused")
                let word = upper.hasPrefix("NO") ? "NO" : "BAD"
                throw IMAPError.authChallenge(status: status, text: Self.statusText(rest, word: word))
            }
            if line.first == UInt8(ascii: "+") {
                let payload = String(decoding: line.dropFirst(), as: UTF8.self).trimmingCharacters(in: .whitespaces)
                if let data = Data(base64Encoded: payload),
                   let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    status = (json["status"] as? String) ?? (json["status"] as? NSNumber)?.stringValue
                }
                try await sendRaw([13, 10])
                continue
            }
            noteUntagged(line)
        }
    }

    /// RFC 2971 ID. Required by 163/126 before they allow SELECT; failures are ignored.
    func identify() async throws {
        do {
            try await command(#"ID ("name" "inlook" "version" "0.1" "vendor" "inlook")"#)
        } catch IMAPError.no, IMAPError.bad {
            // not supported: fine
        }
    }

    func refreshCapabilities() async throws {
        try await command("CAPABILITY")
    }

    func list(xlist: Bool = false) async throws -> [MailboxInfo] {
        let name = xlist ? "XLIST" : "LIST"
        let lines = try await command([.atom(name), .string(""), .string("*")])
        return lines.compactMap { line in
            var t = IMAPTokenizer(line)
            guard case .atom("*")? = t.next(), let kw = t.next()?.asString, kw.uppercased() == name,
                  case .list(let attrs)? = t.next() else { return nil }
            let delimiter = t.next()?.asString
            guard let path = t.next()?.asString else { return nil }
            return MailboxInfo(path: path, delimiter: delimiter, attributes: attrs.compactMap(\.asString))
        }
    }

    func select(_ path: String, condstore: Bool = false) async throws -> SelectedMailbox {
        var args: [IMAPArg] = [.atom("SELECT"), .string(path)]
        if condstore { args.append(.atom("(CONDSTORE)")) }
        selected = nil
        selectedValidity = nil
        let lines = try await command(args)
        var m = SelectedMailbox()
        var hasCount = false
        for raw in lines {
            let line = String(decoding: raw, as: UTF8.self)
            let parts = line.split(separator: " ")
            if parts.count >= 3, parts[2].uppercased() == "EXISTS", let n = Int(parts[1]), n >= 0 {
                m.exists = n
                hasCount = true
            }
            if let v = Self.code("UIDVALIDITY", in: line) { m.uidValidity = UInt32(v) ?? 0 }
            if let v = Self.code("UIDNEXT", in: line) { m.uidNext = UInt32(v) }
            if let v = Self.code("HIGHESTMODSEQ", in: line) { m.highestModSeq = UInt64(v) }
        }
        guard hasCount else { throw IMAPError.protocolError(L10n.tr("服务器未返回邮件数量")) }
        guard m.uidValidity != 0 else { throw IMAPError.protocolError(L10n.tr("服务器未提供有效的 UIDVALIDITY")) }
        selected = path
        selectedValidity = m.uidValidity
        return m
    }

    func fetch(_ set: String, _ items: String, byUID: Bool, changedSince: UInt64? = nil,
               timeout: Duration = .seconds(120)) async throws -> [FetchItem] {
        var text = "\(byUID ? "UID " : "")FETCH \(set) \(items)"
        if let cs = changedSince { text += " (CHANGEDSINCE \(cs))" }
        return try await command(text, timeout: timeout).compactMap(FetchItem.parse)
    }

    func searchUIDs(_ criteria: String, timeout: Duration? = nil) async throws -> [UInt32] {
        let lines = try await command("UID SEARCH \(criteria)", timeout: timeout)
        var out: [UInt32] = []
        var found = false
        for raw in lines {
            let parts = String(decoding: raw, as: UTF8.self).split(separator: " ")
            guard parts.count >= 2, parts[0] == "*", parts[1].uppercased() == "SEARCH" else { continue }
            found = true
            for token in parts.dropFirst(2) {
                guard let uid = UInt32(token), uid > 0 else {
                    throw IMAPError.protocolError(L10n.tr("服务器返回了无效的邮件编号"))
                }
                out.append(uid)
            }
        }
        guard found else { throw IMAPError.protocolError(L10n.tr("服务器未返回 SEARCH 结果")) }
        return out
    }

    func storeSeen(uid: UInt32, _ seen: Bool) async throws {
        try await command("UID STORE \(uid) \(seen ? "+" : "-")FLAGS.SILENT (\\Seen)")
    }

    func appendSeen(_ file: URL, to path: String) async throws {
        try await command([.atom("APPEND"), .string(path), .atom(#"(\Seen)"#), .file(file)])
    }

    /// Read flag for a whole UID set at once (“全部标为已读”, batched write-back).
    func storeSeen(set: String, _ seen: Bool) async throws {
        try await command("UID STORE \(set) \(seen ? "+" : "-")FLAGS.SILENT (\\Seen)", timeout: .seconds(120))
    }

    @discardableResult
    func move(uids set: String, to path: String) async throws -> UIDCopyMapping? {
        try await command([.atom("UID MOVE \(set)"), .string(path)])
        return copyMapping
    }

    @discardableResult
    func copy(uids set: String, to path: String) async throws -> UIDCopyMapping? {
        try await command([.atom("UID COPY \(set)"), .string(path)])
        return copyMapping
    }

    private func captureCopyMapping(_ line: String) {
        guard let begin = line.range(of: "[COPYUID ", options: .caseInsensitive),
              let end = line[begin.upperBound...].firstIndex(of: "]") else { return }
        let parts = line[begin.upperBound..<end].split(separator: " ")
        guard parts.count == 3, let validity = UInt32(parts[0]), let source = UInt32(parts[1]),
              let destination = UInt32(parts[2]), validity > 0, source > 0, destination > 0 else { return }
        copyMapping = UIDCopyMapping(validity: validity, source: source, destination: destination)
    }

    func markDeleted(uids set: String) async throws {
        try await command("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")
    }

    /// Removes only the given messages (UIDPLUS), never other \\Deleted mail in the folder.
    func expunge(uids set: String) async throws {
        try await command("UID EXPUNGE \(set)")
    }

    // MARK: Helpers

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func needsLiteral(_ s: String) -> Bool {
        s.utf8.contains { $0 > 0x7E || $0 < 0x20 }
    }

    private static func statusText(_ rest: String, word: String) -> String {
        rest.count > word.count ? String(rest.dropFirst(word.count)).trimmingCharacters(in: .whitespaces) : ""
    }

    private static func code(_ name: String, in line: String) -> Substring? {
        guard let r = line.range(of: "[\(name) ", options: .caseInsensitive) else { return nil }
        return line[r.upperBound...].prefix { $0.isNumber }
    }

    private func noteUntagged(_ line: [UInt8]) {
        guard line.count < 4096 else { return }
        let text = String(decoding: line, as: UTF8.self)
        let upper = text.uppercased()
        if upper.hasPrefix("* CAPABILITY ") {
            capabilities = Set(text.dropFirst("* CAPABILITY ".count).split(separator: " ").map { $0.uppercased() })
        } else {
            absorbCapabilities(from: text)
        }
    }

    private func absorbCapabilities(from text: String) {
        guard let r = text.range(of: "[CAPABILITY ", options: .caseInsensitive),
              let end = text[r.upperBound...].firstIndex(of: "]") else { return }
        capabilities = Set(text[r.upperBound..<end].split(separator: " ").map { $0.uppercased() })
    }

    private func sendRaw(_ data: [UInt8]) async throws {
        do {
            try await transport.send(data)
        } catch {
            isClosed = true
            throw IMAPError.closed
        }
    }

    private func fill() async throws {
        do {
            buffer += try await transport.receive()
        } catch {
            isClosed = true
            throw IMAPError.closed
        }
    }

    /// Reads one response line; literals it announces are read and kept inline.
    private func readResponse() async throws -> [UInt8] {
        var scan = start
        while true {
            if let crlf = findCRLF(from: scan) {
                if let n = literalLength(lineEnd: crlf) {
                    let need = crlf + 2 + n
                    while buffer.count < need { try await fill() }
                    scan = need
                    continue
                }
                let line = Array(buffer[start..<crlf])
                start = crlf + 2
                if start >= 1 << 16 || start == buffer.count {
                    buffer.removeFirst(start)
                    start = 0
                }
                return line
            }
            scan = max(scan, buffer.count - 1)
            try await fill()
        }
    }

    private func findCRLF(from: Int) -> Int? {
        var i = max(start, from)
        let n = buffer.count
        while i + 1 < n {
            if buffer[i] == 13 && buffer[i + 1] == 10 { return i }
            i += 1
        }
        return nil
    }

    private func literalLength(lineEnd: Int) -> Int? {
        guard lineEnd > start, buffer[lineEnd - 1] == UInt8(ascii: "}") else { return nil }
        var j = lineEnd - 2
        if j >= start, buffer[j] == UInt8(ascii: "+") { j -= 1 }
        var value = 0
        var place = 1
        var digits = 0
        while j >= start, (48...57).contains(buffer[j]) {
            guard digits < 11 else { return nil }
            value += Int(buffer[j] - 48) * place
            place *= 10
            digits += 1
            j -= 1
        }
        guard digits > 0, digits < 12, j >= start, buffer[j] == UInt8(ascii: "{") else { return nil }
        return value
    }

    private func withWatchdog<T>(_ timeout: Duration, _ body: () async throws -> T) async throws -> T {
        let fired = OnceFlag()
        let transport = self.transport
        let dog = Task {
            try await Task.sleep(for: timeout)
            if fired.set() { transport.close() }
        }
        defer { dog.cancel() }
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await body()
            } onCancel: { transport.close() }
        } catch {
            if Task.isCancelled { isClosed = true; throw CancellationError() }
            if fired.isSet {
                isClosed = true
                throw IMAPError.timeout
            }
            throw error
        }
    }
}
