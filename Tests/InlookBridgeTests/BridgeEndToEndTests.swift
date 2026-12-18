import Foundation
import Testing
import Darwin
@testable import InlookBridge

private final class Marker {}

/// Waits for a child process without `waitUntilExit` (which can hang after an await on another thread).
private final class Exit: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?
    private var waiter: CheckedContinuation<Int32, Never>?

    func finish(_ s: Int32) {
        lock.lock()
        if let w = waiter { waiter = nil; lock.unlock(); w.resume(returning: s); return }
        status = s
        lock.unlock()
    }

    func value() async -> Int32 {
        await withCheckedContinuation { c in
            lock.lock()
            if let s = status { lock.unlock(); c.resume(returning: s); return }
            waiter = c
            lock.unlock()
        }
    }
}

/// Reads stdout lines of the helper on a background thread.
private final class LineReader: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var framer = LineFramer()

    init(_ handle: FileHandle) {
        Thread.detachNewThread { [self] in
            while true {
                let d = handle.availableData
                if d.isEmpty { return }
                lock.lock()
                for item in framer.append(d) { if case .line(let l) = item { lines.append(String(decoding: l, as: UTF8.self)) } }
                lock.unlock()
            }
        }
    }

    private func take() -> String? {
        lock.withLock { lines.isEmpty ? nil : lines.removeFirst() }
    }

    func next(timeout: TimeInterval = 10) async -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let l = take() { return l }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}

@Suite("inlook-mcp 端到端", .serialized)
struct BridgeEndToEndTests {
    private var helper: URL {
        Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("inlook-mcp")
    }

    private func shortDirectory() -> URL {
        let url = URL(fileURLWithPath: "/tmp/inlook-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func start(dataDir: URL, extra: [String: String] = [:]) throws -> (Process, FileHandle, LineReader, Exit) {
        let p = Process()
        p.executableURL = helper
        var env = ProcessInfo.processInfo.environment
        env["MYMAIL_DATA_DIR"] = dataDir.path
        env["INLOOK_MCP_NO_LAUNCH"] = "1"
        for (k, v) in extra { env[k] = v }
        p.environment = env
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        let exit = Exit()
        p.terminationHandler = { exit.finish($0.terminationStatus) }
        try p.run()
        return (p, input.fileHandleForWriting, LineReader(output.fileHandleForReading), exit)
    }

    @Test func forwardsRequestsAndRepliesBothWays() async throws {
        #expect(FileManager.default.isExecutableFile(atPath: helper.path))
        let dir = shortDirectory()
        let listener = try BridgeListener(path: BridgePath.socketPath(dataDirectory: dir))
        defer { listener.close() }
        // An echo server: replies to each request with its id and method.
        Thread.detachNewThread {
            guard let c = listener.accept() else { return }
            #expect(c.peerUID == getuid())
            var framer = LineFramer()
            while true {
                let d = c.read()
                if d.isEmpty { return }
                for item in framer.append(d) {
                    guard case .line(let l) = item,
                          let o = try? JSONSerialization.jsonObject(with: l) as? [String: Any], let id = o["id"] else { continue }
                    let reply = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": ["echo": o["method"] ?? ""]])
                    c.writeLine(reply)
                }
            }
        }
        let (_, stdin, out, exit) = try start(dataDir: dir)
        stdin.write(Data(#"{"jsonrpc":"2.0","id":7,"method":"server/discover","params":{}}"#.utf8 + [0x0A]))
        stdin.write(Data(#"{"jsonrpc":"2.0","id":"x","method":"tools/list","params":{"q":"邮件"}}"#.utf8 + [0x0A]))
        let first = try #require(await out.next())
        let second = try #require(await out.next())
        let a = try #require(try JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any])
        let b = try #require(try JSONSerialization.jsonObject(with: Data(second.utf8)) as? [String: Any])
        #expect(a["id"] as? Int == 7)
        #expect((a["result"] as? [String: Any])?["echo"] as? String == "server/discover")
        #expect(b["id"] as? String == "x")
        stdin.closeFile()
        #expect(await exit.value() == 0)
    }

    @Test func noAppListeningFailsTheRequestAfterTheTimeout() async throws {
        let dir = shortDirectory()
        let (_, stdin, out, exit) = try start(dataDir: dir, extra: ["INLOOK_MCP_CONNECT_TIMEOUT": "0.5"])
        stdin.write(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8 + [0x0A]))
        let line = try #require(await out.next())
        let o = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(o["id"] as? Int == 1)
        #expect((o["error"] as? [String: Any])?["code"] as? Int == -32603)
        // Notifications get no reply.
        stdin.write(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8 + [0x0A]))
        stdin.closeFile()
        #expect(await exit.value() == 0)
        #expect(await out.next(timeout: 0.3) == nil)
    }

    @Test func appQuittingFailsUnansweredRequests() async throws {
        let dir = shortDirectory()
        let listener = try BridgeListener(path: BridgePath.socketPath(dataDirectory: dir))
        Thread.detachNewThread {
            guard let c = listener.accept() else { return }
            _ = c.read()      // receive the request, then go away without answering
            c.close()
            listener.close()
        }
        let (_, stdin, out, exit) = try start(dataDir: dir, extra: ["INLOOK_MCP_CONNECT_TIMEOUT": "0.5"])
        stdin.write(Data(#"{"jsonrpc":"2.0","id":42,"method":"tools/call","params":{}}"#.utf8 + [0x0A]))
        let line = try #require(await out.next())
        #expect(line.contains(#""id":42"#) && line.contains("-32603"))
        stdin.closeFile()
        #expect(await exit.value() == 0)
    }

    @Test func listenerRefusesToReplaceALiveSocketButReplacesAStaleOne() throws {
        let dir = shortDirectory()
        let path = BridgePath.socketPath(dataDirectory: dir)
        let live = try BridgeListener(path: path)
        #expect(throws: BridgeSocketError.alreadyListening) { try BridgeListener(path: path) }
        live.close()
        // A leftover file from a crash: nobody listens, so it is replaced.
        FileManager.default.createFile(atPath: path, contents: Data())
        let again = try BridgeListener(path: path)
        var info = stat()
        #expect(stat(path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
        again.close()
        #expect(!FileManager.default.fileExists(atPath: path))
    }
}
