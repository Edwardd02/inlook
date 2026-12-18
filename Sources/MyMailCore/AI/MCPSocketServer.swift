import Foundation
import Darwin
import InlookBridge

/// Accepts `inlook-mcp` connections on the local socket and gives each its own `MCPServer`
/// (spec 008 contracts/bridge.md “主应用一侧”). Only the current user may connect; nothing listens on the network.
public final class MCPSocketServer: @unchecked Sendable {
    public static let maxConnections = 8

    public let path: String
    private let backend: any MCPBackend
    private let lock = NSLock()
    private var listener: BridgeListener?
    private var connections: [ObjectIdentifier: (BridgeConnection, MCPServer)] = [:]
    private var stopped = false

    public init(path: String, backend: any MCPBackend) {
        self.path = path
        self.backend = backend
    }

    /// Starts listening. Throws when the socket cannot be created or another inlook already listens there.
    public func start() throws {
        let listener = try BridgeListener(path: path)
        lock.withLock { self.listener = listener }
        Thread.detachNewThread { [self] in acceptLoop(listener) }
    }

    public var connectionCount: Int { lock.withLock { connections.count } }

    private func acceptLoop(_ listener: BridgeListener) {
        while let connection = listener.accept() {
            guard connection.peerUID == getuid() else { connection.close(); continue }
            let accepted: MCPServer? = lock.withLock {
                guard !stopped, connections.count < Self.maxConnections else { return nil }
                let server = MCPServer(backend: backend)
                connections[ObjectIdentifier(connection)] = (connection, server)
                return server
            }
            guard let server = accepted else {
                connection.writeLine(MCPServer.errorLine(id: .null, MCPError(MCP.Code.internalError, L10n.tr("同时连接的 AI 客户端过多，请关闭其他连接后重试"))))
                connection.close()
                continue
            }
            Thread.detachNewThread { [self] in serve(connection, server) }
        }
    }

    private func serve(_ connection: BridgeConnection, _ server: MCPServer) {
        var framer = LineFramer()
        let reply: @Sendable (Data) -> Void = { connection.writeLine($0) }
        // One consumer keeps lines in arrival order (a cancellation never overtakes its request);
        // the server still runs requests concurrently.
        let (lines, feed) = AsyncStream.makeStream(of: Data.self)
        let consumer = Task {
            for await line in lines { await server.receive(line, reply: reply) }
        }
        while true {
            let chunk = connection.read()
            if chunk.isEmpty { break }
            for item in framer.append(chunk) {
                switch item {
                case .line(let line):
                    guard !line.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) else { continue }
                    feed.yield(line)
                case .overflow:
                    reply(MCPServer.errorLine(id: .null, MCPError(MCP.Code.invalidRequest, L10n.tr("消息过长"))))
                }
            }
        }
        feed.finish()
        lock.withLock { connections[ObjectIdentifier(connection)] = nil }
        connection.close()
        Task {
            await consumer.value
            await server.cancelAll()
        }
    }

    /// Stops accepting, lets running requests finish for up to `grace`, then closes every connection.
    public func stop(grace: Duration = .seconds(5)) async {
        let listener: BridgeListener? = lock.withLock {
            stopped = true
            let l = self.listener
            self.listener = nil
            return l
        }
        listener?.close()
        let deadline = ContinuousClock.now + grace
        while ContinuousClock.now < deadline, await busy() {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let open = lock.withLock { () -> [(BridgeConnection, MCPServer)] in
            let all = Array(connections.values)
            connections.removeAll()
            return all
        }
        for (connection, server) in open {
            await server.cancelAll()
            connection.close()
        }
    }

    private func busy() async -> Bool {
        let servers = lock.withLock { connections.values.map(\.1) }
        for server in servers where await server.isBusy { return true }
        return false
    }
}
