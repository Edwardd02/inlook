import Foundation

/// One AI client connection (spec 008 contracts/mcp-server.md, research R801).
///
/// Dual-era: a request whose `_meta` carries `io.modelcontextprotocol/protocolVersion` is served statelessly under
/// 2026-07-28; `initialize` switches this connection to the legacy (2025-xx) semantics for its lifetime.
public actor MCPServer {
    public enum Era: Sendable, Equatable {
        case modern
        case legacy(String)
    }

    private let backend: any MCPBackend
    private let serverVersion: String
    public private(set) var era: Era?
    private var legacyClient = MCPClient.unknown
    private var running: [JSONValue: Task<Void, Never>] = [:]
    private var cancelled = Set<JSONValue>()

    public init(backend: any MCPBackend, serverVersion: String = MCPServer.appVersion) {
        self.backend = backend
        self.serverVersion = serverVersion
    }

    public static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    private var serverInfo: JSONValue { ["name": "inlook", "version": .string(serverVersion)] }

    // MARK: Concurrency and cancellation

    /// Handles one incoming line. Requests run concurrently; `reply` receives each response line.
    /// A request cancelled by `notifications/cancelled` gets no reply (stdio transport rules).
    public func receive(_ line: Data, reply: @escaping @Sendable (Data) -> Void) {
        guard let message = try? JSONValue.parse(line) else {
            reply(Self.errorLine(id: .null, MCPError(MCP.Code.parseError, "Parse error")))
            return
        }
        if message["method"]?.string == "notifications/cancelled" {
            if let id = message["params"]?["requestId"] {
                cancelled.insert(id)
                running[id]?.cancel()
            }
            return
        }
        guard let id = message["id"], message["method"] != nil else {
            // Responses and other notifications need no answer.
            Task { _ = await self.handle(message) }
            return
        }
        let task = Task {
            let response = await self.handle(message)
            self.finish(id: id, response: response, reply: reply)
        }
        running[id] = task
    }

    private func finish(id: JSONValue, response: Data?, reply: @Sendable (Data) -> Void) {
        running[id] = nil
        if cancelled.remove(id) != nil { return }
        if let response { reply(response) }
    }

    /// Requests still running (used to let them finish before the app quits).
    public var isBusy: Bool { !running.isEmpty }

    /// Stops all work, e.g. when the connection closes.
    public func cancelAll() {
        for task in running.values { task.cancel() }
        running.removeAll()
    }

    // MARK: Dispatch

    /// Processes one parsed message and returns the response line (nil for notifications).
    public func handle(_ line: Data) async -> Data? {
        guard let message = try? JSONValue.parse(line) else {
            return Self.errorLine(id: .null, MCPError(MCP.Code.parseError, "Parse error"))
        }
        return await handle(message)
    }

    func handle(_ message: JSONValue) async -> Data? {
        guard case .object = message else {
            // JSON-RPC batches were removed from MCP in 2025-06-18.
            return Self.errorLine(id: .null, MCPError(MCP.Code.invalidRequest, "Invalid request"))
        }
        let id = message["id"]
        guard let method = message["method"]?.string else {
            if id == nil || message["result"] != nil || message["error"] != nil { return nil }
            return Self.errorLine(id: id ?? .null, MCPError(MCP.Code.invalidRequest, "Invalid request"))
        }
        let params = message["params"] ?? [:]
        // Notifications (no id), including notifications/initialized, get no answer.
        guard let id, !id.isNull else { return nil }
        do {
            let result = try await dispatch(method, params)
            return Self.resultLine(id: id, result)
        } catch let error as MCPError {
            return Self.errorLine(id: id, error)
        } catch {
            return Self.errorLine(id: id, MCPError(MCP.Code.internalError, L10n.tr("inlook 内部错误，请重试")))
        }
    }

    private func dispatch(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        if method == "initialize" { return await initialize(params) }
        if case .legacy = era {
            return try await serve(method, params, client: legacyClient, modern: false)
        }
        if params["_meta"]?[MCP.metaProtocolVersion] != nil || method == "server/discover" {
            let client = try validateModern(params)
            if era == nil { era = .modern }
            return try await serve(method, params, client: client, modern: true)
        }
        if method == "ping" { return [:] }
        throw MCPError.invalidParams(L10n.tr("请求缺少 _meta 中的 \(MCP.metaProtocolVersion) 与 \(MCP.metaClientCapabilities)"))
    }

    /// Modern requests must name a supported version and declare client capabilities.
    private func validateModern(_ params: JSONValue) throws -> MCPClient {
        let meta = params["_meta"]
        guard let version = meta?[MCP.metaProtocolVersion]?.string else {
            throw MCPError.invalidParams(L10n.tr("请求缺少 _meta 中的 \(MCP.metaProtocolVersion) 与 \(MCP.metaClientCapabilities)"))
        }
        guard version == MCP.modernVersion else {
            throw MCPError(MCP.Code.unsupportedProtocolVersion, L10n.tr("不支持的协议版本"),
                           data: ["supported": JSONValue(MCP.supportedVersions), "requested": .string(version)])
        }
        guard meta?[MCP.metaClientCapabilities]?.object != nil else {
            throw MCPError.invalidParams(L10n.tr("请求缺少 _meta 中的 \(MCP.metaProtocolVersion) 与 \(MCP.metaClientCapabilities)"))
        }
        return MCPClient(json: meta?[MCP.metaClientInfo])
    }

    private func initialize(_ params: JSONValue) async -> JSONValue {
        let requested = params["protocolVersion"]?.string ?? ""
        let version = MCP.legacyVersions.contains(requested) ? requested : MCP.legacyVersions[0]
        era = .legacy(version)
        legacyClient = MCPClient(json: params["clientInfo"])
        let instructions = await backend.instructions()
        return ["protocolVersion": .string(version),
                "capabilities": ["tools": [:], "prompts": [:]],
                "serverInfo": serverInfo,
                "instructions": .string(instructions)]
    }

    private func serve(_ method: String, _ params: JSONValue, client: MCPClient, modern: Bool) async throws -> JSONValue {
        let result: JSONValue
        var cacheable = false
        switch method {
        case "server/discover":
            result = ["supportedVersions": JSONValue(MCP.supportedVersions),
                      "capabilities": ["tools": [:], "prompts": [:]],
                      "instructions": .string(await backend.instructions())]
            cacheable = true
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": .array(await backend.toolDefinitions())]
            cacheable = true
        case "tools/call":
            guard let name = params["name"]?.string else { throw MCPError.invalidParams(L10n.tr("缺少工具名称")) }
            let arguments: [String: JSONValue]
            switch params["arguments"] {
            case nil, .null?: arguments = [:]
            case .object(let o)?: arguments = o
            default: throw MCPError.invalidParams(L10n.tr("工具参数必须是对象"))
            }
            do {
                result = try await backend.callTool(name, arguments: arguments, client: client).json
            } catch let failure as AIToolFailure {
                result = MCPToolResult(failure.structured, isError: true).json
            }
        case "prompts/list":
            result = ["prompts": .array(await backend.promptDefinitions())]
            cacheable = true
        case "prompts/get":
            guard let name = params["name"]?.string else { throw MCPError.invalidParams(L10n.tr("缺少提示模板名称")) }
            var arguments: [String: String] = [:]
            for (k, v) in params["arguments"]?.object ?? [:] {
                guard let s = v.string else { throw MCPError.invalidParams(L10n.tr("提示模板参数必须是文字")) }
                arguments[k] = s
            }
            result = try await backend.prompt(name, arguments: arguments)
        default:
            throw MCPError(MCP.Code.methodNotFound, L10n.tr("不支持的方法：\(method)"))
        }
        guard modern else { return result }
        var extra: [String: JSONValue] = ["resultType": "complete", "_meta": [MCP.metaServerInfo: serverInfo]]
        if cacheable {
            extra["ttlMs"] = .int(MCP.listTTL)
            extra["cacheScope"] = "private"
        }
        return result.merging(extra)
    }

    // MARK: Encoding

    static func resultLine(id: JSONValue, _ result: JSONValue) -> Data {
        JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).encoded()
    }

    static func errorLine(id: JSONValue, _ error: MCPError) -> Data {
        var e: [String: JSONValue] = ["code": .int(Int64(error.code)), "message": .string(error.message)]
        if let data = error.data { e["data"] = data }
        return JSONValue.object(["jsonrpc": "2.0", "id": id, "error": .object(e)]).encoded()
    }
}
