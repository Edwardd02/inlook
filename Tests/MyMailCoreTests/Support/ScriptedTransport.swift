import Foundation
@testable import MyMailCore

/// In-memory transport whose server side is a closure: every chunk the client sends is passed to
/// `responder`, which answers by calling `deliver`.
final class ScriptedTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UInt8] = []
    private var waiter: CheckedContinuation<[UInt8], Error>?
    private var isClosed = false
    private var _sent: [String] = []
    private let greeting: [String]
    private let responder: @Sendable (String, ScriptedTransport) -> Void

    init(greeting: [String] = ["* OK ready\r\n"],
         responder: @escaping @Sendable (String, ScriptedTransport) -> Void) {
        self.greeting = greeting
        self.responder = responder
    }

    var sent: [String] { lock.withLock { _sent } }
    var sentText: String { sent.joined() }

    func connect() async throws {
        for g in greeting { deliver(g) }
    }

    func send(_ data: [UInt8]) async throws {
        let text = String(decoding: data, as: UTF8.self)
        try lock.withLock {
            if isClosed { throw TransportError.closed }
            _sent.append(text)
        }
        responder(text, self)
    }

    func receive() async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<[UInt8], Error>) in
            lock.lock()
            if !pending.isEmpty {
                let p = pending
                pending = []
                lock.unlock()
                c.resume(returning: p)
            } else if isClosed {
                lock.unlock()
                c.resume(throwing: TransportError.closed)
            } else {
                waiter = c
                lock.unlock()
            }
        }
    }

    func close() {
        lock.lock()
        isClosed = true
        let w = waiter
        waiter = nil
        lock.unlock()
        w?.resume(throwing: TransportError.closed)
    }

    func deliver(_ s: String) { deliver(Array(s.utf8)) }

    func deliver(_ b: [UInt8]) {
        lock.lock()
        if let w = waiter {
            waiter = nil
            lock.unlock()
            w.resume(returning: b)
        } else {
            pending += b
            lock.unlock()
        }
    }

    static func tag(of sent: String) -> String { String(sent.prefix { $0 != " " }) }
}
