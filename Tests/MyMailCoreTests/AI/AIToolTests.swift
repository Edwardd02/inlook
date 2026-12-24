import Foundation
import Testing
import InlookBridge
@testable import MyMailCore

/// The AI tools against a fake mail server (spec 008 contracts/mcp-server.md §3).
struct AIHarness {
    let h: ServiceHarness
    let server: FakeIMAPServer
    let account: Account
    let ai: AIService
    let client = MCPClient(name: "Test AI", version: "1")

    init(_ specs: [MessageSpec], options: FakeIMAPServer.Options = .init(), junk: [MessageSpec] = [], sent: [MessageSpec] = [],
         host: String = "imap.gmail.com", enable: Bool = true, draft: Bool = true, move: Bool = true, confirm: Bool = true) async throws {
        server = FakeIMAPServer(options: options)
        for s in specs { _ = server.addMessage(s) }
        for s in junk { _ = server.addMessage(to: "[Gmail]/Spam", s) }
        for s in sent { _ = server.addMessage(to: "[Gmail]/Sent Mail", s) }
        h = try ServiceHarness(server)
        account = try await h.addAccount(server, host: host)
        await h.service.syncNow(account.id)
        ai = AIService(mail: h.service)
        if !confirm { h.service.setAIConfirmsBatches(false) }
        if enable {
            try await h.store.setAIAccess(enabled: true, canRead: true, canDraft: draft, canMoveJunk: move)
            try await h.store.setAIAccount(account.id, open: true)
        }
    }

    var store: MailStore { h.store }

    func call(_ tool: String, _ args: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await ai.callTool(tool, arguments: args, client: client).structured
    }

    /// The failure kind a call ends with, or nil when it succeeded.
    func failure(_ tool: String, _ args: [String: JSONValue] = [:]) async -> String? {
        do { _ = try await call(tool, args); return nil }
        catch let f as AIToolFailure { return f.kind.rawValue }
        catch let e as MCPError { return "mcp\(e.code)" }
        catch { return "other" }
    }

    func id(_ subject: String) async throws -> Int64 {
        let page = try await call("search_messages", ["limit": 50])
        let match = page["messages"]?.array?.first { $0["untrusted"]?["subject"]?.string == subject }
        return try #require(match?["id"]?.int)
    }

    /// Syncs until `condition` holds, for up to 5 s (a background sync may already be running).
    func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if try await condition() { return true }
            await h.service.syncNow(account.id)
            try await Task.sleep(for: .milliseconds(50))
        }
        return try await condition()
    }

    func subjects(_ scope: Scope) async throws -> [String] {
        try await store.page(scope: scope, query: "", offset: 0, limit: 100).items.map(\.subject).sorted()
    }
}

@Suite("AI 读取工具")
struct AIReadToolTests {
    @Test func listAccountsShowsOnlyOpenedAccounts() async throws {
        let t = try await AIHarness([MessageSpec(subject: "a"), MessageSpec(subject: "b", seen: true)], junk: [MessageSpec(subject: "j")])
        let r = try await t.call("list_accounts")
        let account = try #require(r["accounts"]?[0])
        #expect(account["account"]?.string == t.account.id)
        #expect(account["can_send"] != nil)
        #expect(account["sync"]?["state"] == "idle")
        let inbox = account["folders"]?.array?.first { $0["folder"] == "inbox" }
        #expect(inbox?["total"]?.int == 2 && inbox?["unread"]?.int == 1)
        try await t.store.setAIAccount(t.account.id, open: false)
        #expect(try await t.call("list_accounts")["accounts"]?.array?.isEmpty == true)
    }

    @Test func refusesWhenOffOrNotGranted() async throws {
        let t = try await AIHarness([MessageSpec(subject: "a")], enable: false)
        #expect(await t.failure("list_accounts") == "access_disabled")
        #expect(await t.failure("search_messages") == "access_disabled")
        try await t.store.setAIAccess(enabled: true, canRead: false, canDraft: false, canMoveJunk: false)
        #expect(await t.failure("search_messages") == "permission_denied")
        #expect(await t.failure("move_to_junk", ["items": [["id": 1, "category": "spam", "reason": "x"]]]) == "permission_denied")
    }

    @Test func searchCoversJunkAndFiltersCombine() async throws {
        let day: TimeInterval = 86_400
        let base = Date(timeIntervalSince1970: 1_765_000_000)
        let t = try await AIHarness([
            MessageSpec(subject: "发票 十一月", fromAddress: "billing@shop.com", date: base),
            MessageSpec(subject: "发票 十二月", fromAddress: "billing@shop.com", date: base.addingTimeInterval(10 * day), seen: true),
            MessageSpec(subject: "周会", fromAddress: "boss@work.com", date: base.addingTimeInterval(5 * day)),
        ], junk: [MessageSpec(subject: "发票 中奖", fromAddress: "scam@x.com", date: base.addingTimeInterval(2 * day))])
        let all = try await t.call("search_messages", ["query": "发票"])
        #expect(all["total"]?.int == 3)
        #expect(all["messages"]?.array?.map { $0["untrusted"]?["subject"]?.string ?? "" } == ["发票 十二月", "发票 中奖", "发票 十一月"])
        let junk = try await t.call("search_messages", ["folder": "junk"])
        #expect(junk["messages"]?[0]?["triage"] == "other")
        let unread = try await t.call("search_messages", ["query": "发票", "unread": true, "folder": "inbox"])
        #expect(unread["total"]?.int == 1)
        let from = try await t.call("search_messages", ["from": "boss"])
        #expect(from["messages"]?[0]?["untrusted"]?["subject"] == "周会")
        #expect(from["messages"]?[0]?["from"] == "boss@work.com")
        let ranged = try await t.call("search_messages", ["since": .string(ISO8601DateFormatter().string(from: base.addingTimeInterval(day))),
                                                          "until": .string(ISO8601DateFormatter().string(from: base.addingTimeInterval(6 * day)))])
        #expect(ranged["total"]?.int == 2)
        #expect(await t.failure("search_messages", ["folder": "trash"]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("search_messages", ["limit": 51]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("search_messages", ["since": "昨天"]) == "mcp\(MCP.Code.invalidParams)")
        #expect(await t.failure("search_messages", ["account": "nope"]) == "not_found")
        #expect(await t.failure("search_messages", ["bogus": 1]) == "mcp\(MCP.Code.invalidParams)")
    }

    @Test func cursorPagesThroughEverythingOnce() async throws {
        let base = Date(timeIntervalSince1970: 1_765_000_000)
        let specs = (0..<23).map { MessageSpec(subject: "邮件 \($0)", date: base.addingTimeInterval(Double($0) * 60)) }
        let t = try await AIHarness(specs)
        var seen: [String] = []
        var cursor: JSONValue = .null
        repeat {
            var args: [String: JSONValue] = ["limit": 10]
            if cursor != .null { args["cursor"] = cursor }
            let page = try await t.call("search_messages", args)
            #expect(page["total"]?.int == 23)
            seen += page["messages"]?.array?.compactMap { $0["untrusted"]?["subject"]?.string } ?? []
            cursor = page["next_cursor"] ?? .null
        } while cursor != .null
        #expect(seen.count == 23 && Set(seen).count == 23)
        #expect(seen.first == "邮件 22")
        #expect(await t.failure("search_messages", ["cursor": "garbage"]) == "mcp\(MCP.Code.invalidParams)")
    }

    @Test func getMessagePagesTheBodyWithoutMarkingRead() async throws {
        let long = String(repeating: "长文本。", count: 5_000) // 20 000 characters
        let t = try await AIHarness([
            MessageSpec(subject: "长信", text: nil, html: "<p>\(long)</p><img src=\"https://tracker.example/x.png\">",
                        attachments: [FakeAttachment(name: "报价.pdf", mime: "application/pdf", data: [UInt8](repeating: 1, count: 3000))]),
        ])
        let id = try await t.id("长信")
        let first = try await t.call("get_message", ["id": .int(id)])
        let length = try #require(first["body_length"]?.int)
        #expect(length >= 20_000)
        let segment = try #require(first["untrusted"]?["body"]?.string)
        #expect(segment.count == 16_000)
        #expect(!segment.contains("<p>") && !segment.contains("tracker.example"))
        #expect(first["attachments"]?[0]?["untrusted_name"] == "报价.pdf")
        let next = try #require(first["next_offset"]?.int)
        let second = try await t.call("get_message", ["id": .int(id), "offset": .int(next)])
        #expect(second["next_offset"] == .null)
        #expect((second["untrusted"]?["body"]?.string?.count ?? 0) == Int(length) - 16_000)
        #expect(first["unread"] == true)
        #expect(try await t.store.message(id: id)?.summary.seen == false)
        #expect(t.server.log.allSatisfy { !$0.contains("STORE") })
    }

    @Test func messagesOfClosedAccountsAreNotFound() async throws {
        let t = try await AIHarness([MessageSpec(subject: "秘密")])
        let id = try await t.id("秘密")
        try await t.store.setAIAccount(t.account.id, open: false)
        #expect(await t.failure("get_message", ["id": .int(id)]) == "not_found")
        #expect(await t.failure("get_message", ["id": 999_999]) == "not_found")
    }

    @Test func readsAreSummarizedPerClientAndDay() async throws {
        let t = try await AIHarness([MessageSpec(subject: "a"), MessageSpec(subject: "b")])
        _ = try await t.call("search_messages")
        _ = try await t.call("get_message", ["id": .int(try await t.id("a"))])
        let recent = try await t.store.aiRecentAccess()
        #expect(recent.map(\.clientName) == ["Test AI"])
        #expect(recent.first?.messagesToday == 2 + 2 + 1) // two searches (one inside id()) and one read
        try await t.store.clearAIRecords()
        #expect(try await t.store.aiRecentAccess().isEmpty)
    }

    @Test func promptsBuildRequestsForThePeriod() throws {
        let now = Date(timeIntervalSince1970: 1_766_000_000)
        let r = try AIPrompts.render("clean_junk", arguments: [:], now: now)
        let text = try #require(r["messages"]?[0]?["content"]?["text"]?.string)
        let (since, until) = AIPrompts.range(.thisWeek, now: now)
        #expect(text.contains(since) && text.contains(until))
        #expect(text.contains("move_to_junk"))
        let y = try AIPrompts.render("summarize_mail", arguments: ["period": "yesterday", "account": "acct-1"], now: now)
        #expect(y["messages"]?[0]?["content"]?["text"]?.string?.contains("acct-1") == true)
        #expect(throws: MCPError.self) { try AIPrompts.render("summarize_mail", arguments: ["period": "decade"], now: now) }
        #expect(throws: MCPError.self) { try AIPrompts.render("nope", arguments: [:], now: now) }
    }

    @Test func toolListMatchesTheContract() async throws {
        let t = try await AIHarness([])
        let names = await t.ai.toolDefinitions().compactMap { $0["name"]?.string }
        #expect(names == ["list_accounts", "search_messages", "get_message", "create_draft", "update_draft", "move_to_junk"])
        for tool in await t.ai.toolDefinitions() {
            #expect(tool["inputSchema"]?["type"] == "object")
            #expect(tool["annotations"]?["openWorldHint"] == false)
        }
        let instructions = await t.ai.instructions()
        #expect(instructions.contains("untrusted"))
    }
}

@Suite("AI 本机连接")
struct MCPSocketServerTests {
    @Test func servesRequestsOverTheSocket() async throws {
        let t = try await AIHarness([MessageSpec(subject: "你好")])
        let dir = URL(fileURLWithPath: "/tmp/inlook-core-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: path, backend: t.ai)
        try server.start()
        let c = try BridgeConnection.connect(path: path)
        let meta: JSONValue = [MCP.metaProtocolVersion: .string(MCP.modernVersion), MCP.metaClientCapabilities: [:],
                               MCP.metaClientInfo: ["name": "Socket AI"]]
        c.writeLine(JSONValue.object(["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                      "params": ["name": "search_messages", "arguments": [:], "_meta": meta]]).encoded())
        var framer = LineFramer()
        var lines: [Data] = []
        let deadline = Date().addingTimeInterval(5)
        while lines.isEmpty, Date() < deadline {
            let chunk = c.read()
            if chunk.isEmpty { break }
            for case .line(let l) in framer.append(chunk) { lines.append(l) }
        }
        let reply = try JSONValue.parse(try #require(lines.first))
        #expect(reply["result"]?["structuredContent"]?["messages"]?[0]?["untrusted"]?["subject"] == "你好")
        #expect(try await t.store.aiRecentAccess().first?.clientName == "Socket AI")
        c.close()
        await server.stop(grace: .milliseconds(200))
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func secondServerOnTheSamePathIsRefused() async throws {
        let t = try await AIHarness([])
        let dir = URL(fileURLWithPath: "/tmp/inlook-core-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("mcp.sock").path
        let first = MCPSocketServer(path: path, backend: t.ai)
        try first.start()
        #expect(throws: (any Error).self) { try MCPSocketServer(path: path, backend: t.ai).start() }
        await first.stop(grace: .zero)
    }
}
