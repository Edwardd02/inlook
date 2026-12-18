import Foundation
import Testing
@testable import MyMailCore

/// A backend that records calls; `slow` waits until cancelled.
private actor FakeBackend: MCPBackend {
    var calls: [(String, [String: JSONValue], MCPClient)] = []

    func instructions() async -> String { "说明文字" }
    func toolDefinitions() async -> [JSONValue] { [["name": "echo"], ["name": "slow"], ["name": "fail"]] }
    func promptDefinitions() async -> [JSONValue] { [["name": "hello"]] }

    func prompt(_ name: String, arguments: [String: String]) async throws -> JSONValue {
        guard name == "hello" else { throw MCPError.invalidParams("unknown") }
        return ["messages": [["role": "user", "content": ["type": "text", "text": .string("hi \(arguments["who"] ?? "")")]]]]
    }

    func callTool(_ name: String, arguments: [String: JSONValue], client: MCPClient) async throws -> MCPToolResult {
        calls.append((name, arguments, client))
        switch name {
        case "echo": return MCPToolResult(.object(arguments))
        case "slow":
            try await Task.sleep(for: .seconds(30))
            return MCPToolResult(["done": true])
        case "fail": throw AIToolFailure(.permissionDenied, "未授予权限")
        default: throw MCPError.invalidParams("未知工具")
        }
    }
}

private let modernMeta: JSONValue = [
    MCP.metaProtocolVersion: .string(MCP.modernVersion),
    MCP.metaClientCapabilities: [:],
    MCP.metaClientInfo: ["name": "Test Client", "version": "1.0"],
]

private func request(_ id: Int, _ method: String, _ params: [String: JSONValue] = [:], modern: Bool = true) -> JSONValue {
    var p = params
    if modern { p["_meta"] = modernMeta }
    return ["jsonrpc": "2.0", "id": .int(Int64(id)), "method": .string(method), "params": .object(p)]
}

private func send(_ server: MCPServer, _ message: JSONValue) async throws -> JSONValue? {
    guard let data = await server.handle(message.encoded()) else { return nil }
    #expect(!data.contains(0x0A)) // one line per message
    return try JSONValue.parse(data)
}

@Suite("MCP 协议")
struct MCPProtocolTests {
    @Test func discoverDescribesTheServer() async throws {
        let server = MCPServer(backend: FakeBackend(), serverVersion: "9.9")
        let r = try #require(try await send(server, request(1, "server/discover")))
        let result = try #require(r["result"])
        #expect(r["id"] == 1)
        #expect(result["resultType"] == "complete")
        #expect(result["supportedVersions"]?.array?.compactMap(\.string) == MCP.supportedVersions)
        #expect(result["capabilities"]?["tools"]?.object != nil)
        #expect(result["capabilities"]?["prompts"]?.object != nil)
        #expect(result["instructions"] == "说明文字")
        #expect(result["ttlMs"]?.int == MCP.listTTL)
        #expect(result["cacheScope"] == "private")
        #expect(result["_meta"]?[MCP.metaServerInfo]?["name"] == "inlook")
        #expect(result["_meta"]?[MCP.metaServerInfo]?["version"] == "9.9")
    }

    @Test func modernRequestsNeedMetaAndASupportedVersion() async throws {
        let server = MCPServer(backend: FakeBackend())
        let missing = try #require(try await send(server, request(1, "tools/list", modern: false)))
        #expect(missing["error"]?["code"]?.int == Int64(MCP.Code.invalidParams))

        var meta = modernMeta.object!
        meta[MCP.metaProtocolVersion] = "2099-01-01"
        let wrong = try #require(try await send(server, ["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": ["_meta": .object(meta)]]))
        #expect(wrong["error"]?["code"]?.int == Int64(MCP.Code.unsupportedProtocolVersion))
        #expect(wrong["error"]?["data"]?["requested"] == "2099-01-01")
        #expect(wrong["error"]?["data"]?["supported"]?.array?.compactMap(\.string) == MCP.supportedVersions)

        meta = modernMeta.object!
        meta[MCP.metaClientCapabilities] = nil
        let noCaps = try #require(try await send(server, ["jsonrpc": "2.0", "id": 3, "method": "tools/list", "params": ["_meta": .object(meta)]]))
        #expect(noCaps["error"]?["code"]?.int == Int64(MCP.Code.invalidParams))
    }

    @Test func toolsListAndCallInModernEra() async throws {
        let backend = FakeBackend()
        let server = MCPServer(backend: backend)
        let list = try #require(try await send(server, request(1, "tools/list")))
        #expect(list["result"]?["tools"]?.array?.count == 3)
        #expect(list["result"]?["ttlMs"] != nil)

        let call = try #require(try await send(server, request(2, "tools/call", ["name": "echo", "arguments": ["q": "发票"]])))
        let result = try #require(call["result"])
        #expect(result["isError"] == false)
        #expect(result["structuredContent"]?["q"] == "发票")
        let text = try #require(result["content"]?[0]?["text"]?.string)
        #expect(try JSONValue.parse(Data(text.utf8))["q"] == "发票")
        #expect(result["ttlMs"] == nil) // tool results are not cacheable
        #expect(await backend.calls.first?.2.name == "Test Client")
    }

    @Test func toolFailuresAreResultsNotProtocolErrors() async throws {
        let server = MCPServer(backend: FakeBackend())
        let r = try #require(try await send(server, request(1, "tools/call", ["name": "fail"])))
        #expect(r["error"] == nil)
        #expect(r["result"]?["isError"] == true)
        #expect(r["result"]?["structuredContent"]?["error"] == "permission_denied")
        #expect(r["result"]?["structuredContent"]?["message"] == "未授予权限")
        let bad = try #require(try await send(server, request(2, "tools/call", ["name": "echo", "arguments": "x"])))
        #expect(bad["error"]?["code"]?.int == Int64(MCP.Code.invalidParams))
    }

    @Test func legacyInitializeEchoesOrFallsBack() async throws {
        for (asked, expected) in [("2025-06-18", "2025-06-18"), ("2024-11-05", MCP.legacyVersions[0])] {
            let backend = FakeBackend()
            let server = MCPServer(backend: backend)
            let r = try #require(try await send(server, request(1, "initialize", [
                "protocolVersion": .string(asked), "capabilities": [:], "clientInfo": ["name": "Old Client", "version": "0.1"],
            ], modern: false)))
            let result = try #require(r["result"])
            #expect(result["protocolVersion"]?.string == expected)
            #expect(result["serverInfo"]?["name"] == "inlook")
            #expect(result["instructions"] == "说明文字")
            #expect(result["capabilities"]?["tools"]?.object != nil)
            #expect(try await send(server, ["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
            let ping = try #require(try await send(server, request(2, "ping", modern: false)))
            #expect(ping["result"]?.object?.isEmpty == true)
            let call = try #require(try await send(server, request(3, "tools/call", ["name": "echo"], modern: false)))
            #expect(call["result"]?["resultType"] == nil) // legacy results stay plain
            #expect(await backend.calls.first?.2.name == "Old Client")
        }
    }

    @Test func unknownMethodsAndBadMessages() async throws {
        let server = MCPServer(backend: FakeBackend())
        let unknown = try #require(try await send(server, request(1, "resources/list")))
        #expect(unknown["error"]?["code"]?.int == Int64(MCP.Code.methodNotFound))
        let parse = try #require(try JSONValue.parse(try #require(await server.handle(Data("{nope".utf8)))))
        #expect(parse["error"]?["code"]?.int == Int64(MCP.Code.parseError))
        #expect(parse["id"] == .null)
        let notObject = try #require(try await send(server, [1, 2]))
        #expect(notObject["error"]?["code"]?.int == Int64(MCP.Code.invalidRequest))
        #expect(try await send(server, ["jsonrpc": "2.0", "id": 5, "result": [:]]) == nil) // responses get no answer
    }

    @Test func promptsListAndGet() async throws {
        let server = MCPServer(backend: FakeBackend())
        let list = try #require(try await send(server, request(1, "prompts/list")))
        #expect(list["result"]?["prompts"]?[0]?["name"] == "hello")
        let get = try #require(try await send(server, request(2, "prompts/get", ["name": "hello", "arguments": ["who": "我"]])))
        #expect(get["result"]?["messages"]?[0]?["content"]?["text"] == "hi 我")
        let bad = try #require(try await send(server, request(3, "prompts/get", ["name": "hello", "arguments": ["who": 1]])))
        #expect(bad["error"]?["code"]?.int == Int64(MCP.Code.invalidParams))
    }

    @Test func cancellationSuppressesTheReply() async throws {
        let backend = FakeBackend()
        let server = MCPServer(backend: backend)
        let replies = Replies()
        await server.receive(request(7, "tools/call", ["name": "slow"]).encoded()) { replies.add($0) }
        await server.receive(request(8, "tools/call", ["name": "echo", "arguments": ["a": 1]]).encoded()) { replies.add($0) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await server.isBusy)
        await server.receive(JSONValue.object(["jsonrpc": "2.0", "method": "notifications/cancelled",
                                                "params": ["requestId": 7, "_meta": modernMeta]]).encoded()) { replies.add($0) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await !server.isBusy)
        let ids = try replies.all.map { try JSONValue.parse($0)["id"] }
        #expect(ids == [8])
    }
}

private final class Replies: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [Data] = []
    func add(_ d: Data) { lock.withLock { lines.append(d) } }
    var all: [Data] { lock.withLock { lines } }
}
