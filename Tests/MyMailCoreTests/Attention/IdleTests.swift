import Foundation
import Testing
@testable import MyMailCore

struct IdleTests {
    @Test func idleWaitsForContinuationSendsDoneAndConsumesCompletion() async throws {
        let transport = ScriptedTransport { text, t in
            if text.contains(" IDLE") { t.deliver("+ idling\r\n* 4 EXISTS\r\n") }
            else if text == "DONE\r\n" { t.deliver("* 3 EXPUNGE\r\nA1 OK idle finished\r\n") }
            else if text.contains(" NOOP") { t.deliver("A2 OK done\r\n") }
        }
        let conn = IMAPConnection(transport: transport)
        try await conn.open()
        #expect(try await conn.idle(for: .seconds(1)))
        try await conn.command("NOOP")
        #expect(transport.sent.filter { $0 == "DONE\r\n" }.count == 1)
        await conn.close()
    }
    @Test func idleRenewsQuietConnectionWithoutTreatingItAsNewMail() async throws {
        let t = ScriptedTransport { text, t in
            if text.contains(" IDLE") { t.deliver("+ ready\r\n") }
            if text == "DONE\r\n" { t.deliver("A1 OK complete\r\n") }
        }
        let c = IMAPConnection(transport: t)
        try await c.open()
        #expect(try await c.idle(for: .milliseconds(25)) == false)
        await c.close()
    }
    @Test func serverRejectsIdleWithoutSendingDone() async throws {
        let t = ScriptedTransport { text, t in t.deliver("A1 NO unsupported\r\n") }
        let c = IMAPConnection(transport: t)
        try await c.open()
        await #expect(throws: IMAPError.self) { try await c.idle(for: .seconds(1)) }
        #expect(!t.sent.contains("DONE\r\n"))
        await c.close()
    }
}
