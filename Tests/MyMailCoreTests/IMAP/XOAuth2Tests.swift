import Foundation
import Testing
@testable import MyMailCore

/// research.md R205
@Suite("IMAP XOAUTH2 登录")
struct XOAuth2Tests {
    @Test func saslStringFormat() {
        let encoded = IMAPConnection.xoauth2(user: "someone@gmail.com", accessToken: "ya29.token")
        let decoded = String(decoding: Data(base64Encoded: encoded)!, as: UTF8.self)
        #expect(decoded == "user=someone@gmail.com\u{1}auth=Bearer ya29.token\u{1}\u{1}")
    }

    private func connection(_ server: FakeIMAPServer, log: XOAuthLog) async throws -> IMAPConnection {
        let c = IMAPConnection(transport: server.transportFactory()("fake", 993), defaultTimeout: .seconds(5)) { log.append($0) }
        try await c.open()
        return c
    }

    @Test func acceptedTokenAuthenticates() async throws {
        let server = FakeIMAPServer(options: .init(username: "someone@gmail.com", validTokens: ["good-token"]))
        let log = XOAuthLog()
        let c = try await connection(server, log: log)
        try await c.authenticateXOAUTH2(user: "someone@gmail.com", accessToken: "good-token")
        _ = try await c.list() // authenticated commands work
        #expect(!log.lines.joined().contains("good-token"))
        #expect(log.lines.contains { $0.contains("AUTHENTICATE XOAUTH2 ***") })
    }

    @Test func challengeIsAnsweredAndRefusalReported() async throws {
        let server = FakeIMAPServer(options: .init(username: "someone@gmail.com", validTokens: ["good-token"]))
        let log = XOAuthLog()
        let c = try await connection(server, log: log)
        await #expect(throws: IMAPError.authChallenge(status: "400", text: "[AUTHENTICATIONFAILED] Invalid credentials (Failure)")) {
            try await c.authenticateXOAUTH2(user: "someone@gmail.com", accessToken: "stale-token")
        }
        #expect(server.log.contains("(empty reply to challenge)"))
        // The connection is still usable for another attempt.
        try await c.authenticateXOAUTH2(user: "someone@gmail.com", accessToken: "good-token")
        #expect(!log.lines.joined().contains("stale-token"))
    }

    @Test func immediateRefusalWithoutChallenge() async throws {
        let text = "[ALERT] IMAP access is disabled for your domain. Please contact your domain administrator (Failure)"
        let server = FakeIMAPServer(options: .init(username: "a@x.edu", validTokens: ["t"], oauthNoText: text))
        let c = try await connection(server, log: XOAuthLog())
        await #expect(throws: IMAPError.authChallenge(status: nil, text: text)) {
            try await c.authenticateXOAUTH2(user: "a@x.edu", accessToken: "t")
        }
    }
}

final class XOAuthLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _lines: [String] = []
    func append(_ s: String) { lock.withLock { _lines.append(s) } }
    var lines: [String] { lock.withLock { _lines } }
}
