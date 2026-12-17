import Foundation
import Network

/// Byte stream to a mail server. Production uses `NetworkTransport` (TLS); tests use in-memory fakes.
public protocol Transport: Sendable {
    func connect() async throws
    func send(_ data: [UInt8]) async throws
    /// Returns the next chunk of bytes (possibly empty). Throws `TransportError.closed` once the stream ends.
    func receive() async throws -> [UInt8]
    func close()
}

public enum TransportError: Error, Sendable, Equatable {
    case closed
    case cannotConnect(String)
    case timeout
}

public typealias TransportFactory = @Sendable (_ host: String, _ port: Int) -> any Transport

/// Runs a closure at most once, from any thread.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    var isSet: Bool { lock.withLock { fired } }
    /// Returns true the first time only.
    func set() -> Bool {
        lock.withLock {
            if fired { return false }
            fired = true
            return true
        }
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let c = components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) / 1e18
    }
}

/// TLS connection built on the Network framework (research.md R3, R9).
public final class NetworkTransport: Transport, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "mymail.transport")
    private let connectTimeout: Duration
    private let closed = OnceFlag()

    public init(host: String, port: Int, connectTimeout: Duration = .seconds(20)) {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 60
        let params = NWParameters(tls: NWProtocolTLS.Options(), tcp: tcp)
        connection = NWConnection(host: NWEndpoint.Host(host),
                                  port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 993,
                                  using: params)
        self.connectTimeout = connectTimeout
    }

    public static let factory: TransportFactory = { host, port in NetworkTransport(host: host, port: port) }

    public func connect() async throws {
        let once = OnceFlag()
        let connection = self.connection
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.set() { cont.resume() }
                case .failed(let e):
                    if once.set() { cont.resume(throwing: TransportError.cannotConnect(e.localizedDescription)) }
                case .waiting(let e):
                    if once.set() { cont.resume(throwing: TransportError.cannotConnect(e.localizedDescription)) }
                    connection.cancel()
                case .cancelled:
                    if once.set() { cont.resume(throwing: TransportError.timeout) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + connectTimeout.timeInterval) {
                if !once.isSet { connection.cancel() }
            }
        }
    }

    public func send(_ data: [UInt8]) async throws {
        if closed.isSet { throw TransportError.closed }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(data), completion: .contentProcessed { error in
                if error != nil { c.resume(throwing: TransportError.closed) } else { c.resume() }
            })
        }
    }

    public func receive() async throws -> [UInt8] {
        if closed.isSet { throw TransportError.closed }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<[UInt8], Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    c.resume(returning: [UInt8](data))
                } else if error != nil || isComplete {
                    c.resume(throwing: TransportError.closed)
                } else {
                    c.resume(returning: [])
                }
            }
        }
    }

    public func close() {
        if closed.set() { connection.cancel() }
    }
}
