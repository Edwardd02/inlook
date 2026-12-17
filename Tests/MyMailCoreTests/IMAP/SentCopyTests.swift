import Foundation
import Testing
@testable import MyMailCore

@Suite("已发送副本")
struct SentCopyTests {
    @Test func appendStreamsTheUnchangedFileAsOneSeenLiteral() async throws {
        let t = ScriptedTransport { sent, t in
            if sent.hasPrefix("A1 APPEND ") { t.deliver("* 1 EXISTS\r\n+ continue\r\n") }
            if sent == "\r\n" { t.deliver("A1 OK saved\r\n") }
        }
        let conn = IMAPConnection(transport: t, defaultTimeout: .seconds(2))
        try await conn.open()
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("wire.eml")
        let wire = "Subject: 材料\r\n\r\n.test\r\n" + String(repeating: "a", count: 200_000) + "\r\n"
        try Data(wire.utf8).write(to: file)
        try await conn.appendSeen(file, to: "Sent Messages")
        #expect(t.sentText == "A1 APPEND \"Sent Messages\" (\\Seen) {\(wire.utf8.count)}\r\n" + wire + "\r\n")
        #expect(t.sent.count >= 5)
    }

    @Test func refusalBeforeContinuationDoesNotUpload() async throws {
        let t = ScriptedTransport { _, t in t.deliver("A1 NO over quota\r\n") }
        let conn = IMAPConnection(transport: t)
        try await conn.open()
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("wire.eml")
        try Data("private".utf8).write(to: file)
        await #expect(throws: IMAPError.no("over quota")) { try await conn.appendSeen(file, to: "Sent") }
        #expect(t.sent.count == 1)
        #expect(!t.sentText.contains("private"))
    }
}

extension SentCopyTests {
    @Test func onlyClientSavedMailIsAppendedAndOnlyOnce() async throws {
        let server = FakeIMAPServer(options: .init(style: .qq))
        let h = try ServiceHarness(server)
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let account = try await h.addAccount(server, provider: "qq", host: "imap.qq.com")
        server.addMessage(to: server.sentPath, MessageSpec(subject: "Old"))
        let file = h.directory.appendingPathComponent("message.eml")
        let mid = "<new@example.com>"
        try Data("Message-ID: \(mid)\r\nSubject: New\r\n\r\nBody\r\n".utf8).write(to: file)
        func save(_ policy: SentCopyPolicy) async -> Bool {
            await h.service.saveSentCopy(accountID: account.id, messageID: mid, file: file, policy: policy)
        }
        #expect(await save(.automatic))
        #expect(server.commands("UID SEARCH").isEmpty)
        #expect(await !save(.unknown))
        #expect(server.commands("APPEND").isEmpty)
        #expect(await save(.append))
        #expect(await save(.append))
        #expect(await save(.unknown))
        #expect(server.commands("APPEND").count == 1)
        #expect(server.subjects(in: server.sentPath) == ["Old", "New"])
        #expect(server.isSeen(uid: 2, in: server.sentPath))
    }

    @Test func disconnectedSearchOrAppendNeverRetries() async throws {
        for command in ["SEARCH", "APPEND"] {
            let server = FakeIMAPServer(options: .init(dropOnCommand: command))
            let h = try ServiceHarness(server)
            defer { try? FileManager.default.removeItem(at: h.directory) }
            let account = try await h.addAccount(server)
            let file = h.directory.appendingPathComponent("message.eml")
            let mid = "<test@example.com>"
            try Data("Message-ID: \(mid)\r\n\r\nBody\r\n".utf8).write(to: file)
            let saved = await h.service.saveSentCopy(accountID: account.id, messageID: mid, file: file, policy: .append)
            #expect(!saved)
            #expect(server.commands("APPEND").count == (command == "SEARCH" ? 0 : 1))
        }
    }
}
