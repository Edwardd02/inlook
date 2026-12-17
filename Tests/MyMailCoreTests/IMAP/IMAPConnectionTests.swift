import Foundation
import Testing
@testable import MyMailCore

private final class LogBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ s: String) { lock.withLock { lines.append(s) } }
    var all: String { lock.withLock { lines.joined(separator: "\n") } }
}

@Suite("IMAP 连接")
struct IMAPConnectionTests {
    @Test func greetingCapabilitiesAreRecorded() async throws {
        let t = ScriptedTransport(greeting: ["* OK [CAPABILITY IMAP4rev1 ID XLIST] hi\r\n"]) { _, _ in }
        let c = IMAPConnection(transport: t)
        try await c.open()
        let caps = await c.capabilities
        #expect(caps.contains("ID"))
        #expect(caps.contains("XLIST"))
    }

    @Test func taggedOKReturnsUntaggedLines() async throws {
        let t = ScriptedTransport { sent, t in
            let tag = ScriptedTransport.tag(of: sent)
            t.deliver("* CAPABILITY IMAP4rev1 ID CONDSTORE\r\n\(tag) OK done\r\n")
        }
        let c = IMAPConnection(transport: t)
        try await c.open()
        try await c.refreshCapabilities()
        #expect(await c.capabilities.contains("CONDSTORE"))
    }

    @Test func noAndBadThrow() async throws {
        let t = ScriptedTransport { sent, t in
            let tag = ScriptedTransport.tag(of: sent)
            if sent.contains("SELECT") {
                t.deliver("\(tag) NO [NONEXISTENT] Unknown Mailbox\r\n")
            } else {
                t.deliver("\(tag) BAD Command syntax error\r\n")
            }
        }
        let c = IMAPConnection(transport: t)
        try await c.open()
        await #expect(throws: IMAPError.no("[NONEXISTENT] Unknown Mailbox")) {
            _ = try await c.select("Nope")
        }
        await #expect(throws: IMAPError.bad("Command syntax error")) {
            _ = try await c.command("FOO")
        }
    }

    @Test func literalSplitAcrossChunks() async throws {
        let t = ScriptedTransport { sent, t in
            let tag = ScriptedTransport.tag(of: sent)
            t.deliver("* 1 FETCH (UID 7 BODY[] {10}\r\n01234")
            Task {
                try? await Task.sleep(for: .milliseconds(30))
                t.deliver("56789)\r\n\(tag) OK done\r\n")
            }
        }
        let c = IMAPConnection(transport: t)
        try await c.open()
        let items = try await c.fetch("7", "(UID BODY.PEEK[])", byUID: true)
        #expect(items.count == 1)
        #expect(items[0].section("") == bytes("0123456789"))
    }

    @Test func commandTimesOut() async throws {
        let t = ScriptedTransport { _, _ in } // server never answers
        let c = IMAPConnection(transport: t)
        try await c.open()
        let start = ContinuousClock.now
        await #expect(throws: IMAPError.timeout) {
            _ = try await c.command("NOOP", timeout: .milliseconds(200))
        }
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func closedConnectionThrowsClosed() async throws {
        let t = ScriptedTransport { _, t in t.close() }
        let c = IMAPConnection(transport: t)
        try await c.open()
        await #expect(throws: IMAPError.closed) {
            _ = try await c.command("NOOP")
        }
    }

    @Test func loginIsRedactedInLogs() async throws {
        let log = LogBox()
        let t = ScriptedTransport { sent, t in
            t.deliver("\(ScriptedTransport.tag(of: sent)) OK logged in\r\n")
        }
        let c = IMAPConnection(transport: t, logger: { log.append($0) })
        try await c.open()
        try await c.login(username: "me@gmail.com", password: "abcd efgh ijkl mnop")
        #expect(log.all.contains("LOGIN *** ***"))
        #expect(!log.all.contains("abcd efgh"))
        #expect(t.sentText.contains(#"LOGIN "me@gmail.com" "abcd efgh ijkl mnop""#))
    }

    @Test func nonASCIIPasswordIsSentAsLiteral() async throws {
        let t = ScriptedTransport { sent, t in
            if sent.hasSuffix("}\r\n") {
                t.deliver("+ go ahead\r\n")
            } else if sent.hasSuffix("\r\n") {
                t.deliver("A1 OK logged in\r\n")
            }
        }
        let c = IMAPConnection(transport: t)
        try await c.open()
        try await c.login(username: "u", password: "密码")
        #expect(t.sentText.contains("{6}\r\n"))
        #expect(t.sentText.contains("密码"))
    }

    @Test func quotingEscapesSpecialCharacters() {
        #expect(IMAPConnection.quote(#"a"b\c"#) == #""a\"b\\c""#)
    }
}

extension IMAPConnectionTests {
    @Test(arguments: ["", "* SEARCH 8 bogus 10\r\n", "* SEARCH 0\r\n"])
    func incompleteSearchCannotAuthorizeDeletion(_ reply: String) async throws {
        let t = ScriptedTransport { sent, t in
            t.deliver(reply + "\(ScriptedTransport.tag(of: sent)) OK done\r\n")
        }
        let c = IMAPConnection(transport: t)
        try await c.open()
        await #expect(throws: IMAPError.self) { _ = try await c.searchUIDs("ALL") }
    }

    @Test func missingValidityCannotResetMailbox() async throws {
        let t = ScriptedTransport { sent, t in
            t.deliver("* 1 EXISTS\r\n\(ScriptedTransport.tag(of: sent)) OK selected\r\n")
        }
        let c = IMAPConnection(transport: t)
        try await c.open()
        await #expect(throws: IMAPError.self) { _ = try await c.select("INBOX") }
    }

    @Test func serverEchoStaysOutOfLogs() async throws {
        let log = LogBox()
        let t = ScriptedTransport { sent, t in
            t.deliver("\(ScriptedTransport.tag(of: sent)) NO rejected my-secret\r\n")
        }
        let c = IMAPConnection(transport: t, logger: { log.append($0) })
        try await c.open()
        try? await c.login(username: "test", password: "my-secret")
        #expect(!log.all.contains("my-secret"))
    }
}

extension IMAPConnectionTests {
    @Test func noGreetingTimesOut() async throws {
        let c = IMAPConnection(transport: ScriptedTransport(greeting: []) { _, _ in })
        await #expect(throws: IMAPError.timeout) { try await c.open(timeout: .milliseconds(60)) }
    }

    @Test func selectWithoutCountCannotCommitEmptyFolder() async throws {
        let t = ScriptedTransport { sent, t in
            t.deliver("* OK [UIDVALIDITY 1] valid\r\n\(ScriptedTransport.tag(of: sent)) OK selected\r\n")
        }
        let c = IMAPConnection(transport: t)
        try await c.open()
        await #expect(throws: IMAPError.self) { _ = try await c.select("INBOX") }
    }
}
