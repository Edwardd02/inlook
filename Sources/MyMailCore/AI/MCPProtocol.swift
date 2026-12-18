import Foundation

/// MCP protocol constants and JSON-RPC error codes (spec 008 contracts/mcp-server.md §1–2, research R801).
public enum MCP {
    /// The modern revision: no handshake, version and capabilities in every request's `_meta`.
    public static let modernVersion = "2026-07-28"
    /// Revisions that start with `initialize`.
    public static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    public static var supportedVersions: [String] { [modernVersion] + legacyVersions }

    public static let metaProtocolVersion = "io.modelcontextprotocol/protocolVersion"
    public static let metaClientCapabilities = "io.modelcontextprotocol/clientCapabilities"
    public static let metaClientInfo = "io.modelcontextprotocol/clientInfo"
    public static let metaServerInfo = "io.modelcontextprotocol/serverInfo"

    /// How long clients may cache list results (`CacheableResult`).
    public static let listTTL: Int64 = 60_000

    public enum Code {
        public static let parseError = -32700
        public static let invalidRequest = -32600
        public static let methodNotFound = -32601
        public static let invalidParams = -32602
        public static let internalError = -32603
        public static let unsupportedProtocolVersion = -32022
    }
}

/// A protocol-level failure, sent as a JSON-RPC `error`.
public struct MCPError: Error, Equatable, Sendable {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(_ code: Int, _ message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public static func invalidParams(_ message: String) -> MCPError { MCPError(MCP.Code.invalidParams, message) }
}

/// A tool that ran but could not do what was asked; returned as a result with `isError: true`
/// so the model can read why (contracts/mcp-server.md §2).
public struct AIToolFailure: Error, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case accessDisabled = "access_disabled"
        case permissionDenied = "permission_denied"
        case notFound = "not_found"
        case reauthRequired = "reauth_required"
        case draftLocked = "draft_locked"
        case invalid = "invalid"
        case unsupported = "unsupported"
        case unavailable = "unavailable"
    }

    public var kind: Kind
    public var message: String
    public var extra: [String: JSONValue]

    public init(_ kind: Kind, _ message: String, extra: [String: JSONValue] = [:]) {
        self.kind = kind
        self.message = message
        self.extra = extra
    }

    public var structured: JSONValue {
        var o = extra
        o["error"] = .string(kind.rawValue)
        o["message"] = .string(message)
        return .object(o)
    }
}

/// Who is asking. The name is self-reported and only shown to the user (research R805).
public struct MCPClient: Sendable, Equatable {
    public var name: String
    public var version: String

    public init(name: String, version: String = "") {
        self.name = MCPClient.clean(name)
        self.version = MCPClient.clean(version)
    }

    /// data-model.md AIActivityBatch.client_name: at most 64 characters, no control characters.
    static func clean(_ s: String) -> String {
        let visible = s.unicodeScalars.filter { $0.properties.generalCategory != .control }
        let text = String(String.UnicodeScalarView(visible)).trimmingCharacters(in: .whitespaces)
        return String(text.prefix(64))
    }

    public static let unknown = MCPClient(name: L10n.tr("未知 AI 客户端"))

    init(json: JSONValue?) {
        let name = json?["name"]?.string ?? ""
        self.init(name: name.isEmpty ? MCPClient.unknown.name : name, version: json?["version"]?.string ?? "")
    }
}

/// What a tool returns: the structured value, also sent as one JSON text block for older clients.
public struct MCPToolResult: Sendable, Equatable {
    public var structured: JSONValue
    public var isError: Bool

    public init(_ structured: JSONValue, isError: Bool = false) {
        self.structured = structured
        self.isError = isError
    }

    var json: JSONValue {
        ["content": [["type": "text", "text": .string(structured.encodedString)]],
         "structuredContent": structured,
         "isError": .bool(isError)]
    }
}

/// The server's features: what tools and prompts exist and how calls are answered.
public protocol MCPBackend: Sendable {
    func instructions() async -> String
    func toolDefinitions() async -> [JSONValue]
    /// Throws `MCPError` for protocol problems (unknown tool, bad arguments); `AIToolFailure` becomes an error result.
    func callTool(_ name: String, arguments: [String: JSONValue], client: MCPClient) async throws -> MCPToolResult
    func promptDefinitions() async -> [JSONValue]
    func prompt(_ name: String, arguments: [String: String]) async throws -> JSONValue
}
