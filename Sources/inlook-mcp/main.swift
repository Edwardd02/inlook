import Foundation
import Darwin
import InlookBridge

// inlook-mcp: started by an AI client over stdio. Forwards each JSON-RPC line to the running inlook
// through its local socket, starting inlook in the background when needed (spec 008 contracts/bridge.md).
// stdout carries only MCP messages; diagnostics go to stderr and never contain mail content.

let environment = ProcessInfo.processInfo.environment
let socketPath = BridgePath.socketPath(dataDirectory: BridgePath.dataDirectory(environment: environment))
let connectTimeout = Double(environment["INLOOK_MCP_CONNECT_TIMEOUT"] ?? "") ?? 15

enum Messages {
    static let language: String = {
        for code in Locale.preferredLanguages {
            if code.hasPrefix("zh") { return "zh" }
            if code.hasPrefix("ja") { return "ja" }
            if code.hasPrefix("en") { return "en" }
        }
        return "en"
    }()

    static var cannotStart: String {
        switch language {
        case "zh": return "无法启动 inlook，请手动打开 inlook 后重试"
        case "ja": return "inlook を起動できません。inlook を手動で開いてから再試行してください"
        default: return "Could not start inlook. Open inlook and try again."
        }
    }

    static var exited: String {
        switch language {
        case "zh": return "inlook 已退出，请重试"
        case "ja": return "inlook が終了しました。再試行してください"
        default: return "inlook quit. Please try again."
        }
    }

    static var tooLong: String {
        switch language {
        case "zh": return "消息过长"
        case "ja": return "メッセージが長すぎます"
        default: return "Message too long"
        }
    }
}

func log(_ text: String) {
    FileHandle.standardError.write(Data(("inlook-mcp: " + text + "\n").utf8))
}

/// Serializes writes to stdout so forwarded responses and local errors never interleave.
final class Output: @unchecked Sendable {
    private let lock = NSLock()
    func write(_ line: Data) {
        lock.lock()
        defer { lock.unlock() }
        var data = line
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}

/// The JSON-RPC id of a message, re-encoded so it can be echoed back exactly.
func requestID(_ line: Data) -> (id: Data, isRequest: Bool)? {
    guard let object = try? JSONSerialization.jsonObject(with: line, options: [.fragmentsAllowed]) as? [String: Any],
          let id = object["id"], !(id is NSNull),
          let encoded = try? JSONSerialization.data(withJSONObject: id, options: [.fragmentsAllowed]) else { return nil }
    return (encoded, object["method"] != nil)
}

func errorLine(id: Data, code: Int, message: String) -> Data {
    let text = (try? JSONSerialization.data(withJSONObject: message, options: [.fragmentsAllowed])) ?? Data("\"\"".utf8)
    var line = Data(#"{"jsonrpc":"2.0","id":"#.utf8)
    line.append(id)
    line.append(Data(#","error":{"code":\#(code),"message":"#.utf8))
    line.append(text)
    line.append(Data("}}".utf8))
    return line
}

/// The `.app` this executable lives in (…/inlook.app/Contents/MacOS/inlook-mcp), if any.
func enclosingApp() -> URL? {
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let resolved = Bundle.main.executableURL?.resolvingSymlinksInPath() ?? exe
    let app = resolved.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}

/// Starts inlook without activating it or showing its window (research R804).
func launchApp() {
    guard environment["INLOOK_MCP_NO_LAUNCH"] == nil, let app = enclosingApp() else { return }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    var arguments = ["-g", "-j"]
    if let dir = environment["MYMAIL_DATA_DIR"], !dir.isEmpty {
        // A separate data folder means a separate instance: without -n, `open` would only bring forward
        // an inlook already running on the default data.
        arguments += ["-n", "--env", "MYMAIL_DATA_DIR=\(dir)"]
    }
    open.arguments = arguments + [app.path]
    open.standardOutput = FileHandle.nullDevice
    open.standardError = FileHandle.nullDevice
    do { try open.run(); open.waitUntilExit() } catch { log("open failed: \(error)") }
}

final class Bridge: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: BridgeConnection?
    private var pending = Set<Data>()
    let output = Output()

    private func current() -> BridgeConnection? {
        lock.lock()
        defer { lock.unlock() }
        return connection
    }

    /// Connects, starting inlook once if nobody is listening; nil after the timeout.
    func ensureConnected() -> BridgeConnection? {
        if let c = current() { return c }
        if let c = try? BridgeConnection.connect(path: socketPath) { return adopt(c) }
        launchApp()
        let deadline = Date().addingTimeInterval(connectTimeout)
        while Date() < deadline {
            usleep(250_000)
            if let c = try? BridgeConnection.connect(path: socketPath) { return adopt(c) }
        }
        log("no inlook listening at the bridge socket")
        return nil
    }

    private func adopt(_ c: BridgeConnection) -> BridgeConnection {
        lock.lock()
        connection = c
        lock.unlock()
        Thread.detachNewThread { [self] in readLoop(c) }
        return c
    }

    func track(_ id: Data) {
        lock.lock()
        pending.insert(id)
        lock.unlock()
    }

    private func answered(_ id: Data) {
        lock.lock()
        pending.remove(id)
        lock.unlock()
    }

    /// Forwards inlook's replies to stdout; when inlook goes away, fails what it left unanswered.
    private func readLoop(_ c: BridgeConnection) {
        var framer = LineFramer()
        while true {
            let chunk = c.read()
            if chunk.isEmpty { break }
            for item in framer.append(chunk) {
                guard case .line(let line) = item else { continue }
                if let r = requestID(line), !r.isRequest { answered(r.id) }
                output.write(line)
            }
        }
        lock.lock()
        if connection === c { connection = nil }
        let lost = Array(pending)
        pending.removeAll()
        lock.unlock()
        c.close()
        for id in lost { output.write(errorLine(id: id, code: -32603, message: Messages.exited)) }
    }

    func send(_ line: Data) {
        let request = requestID(line)
        guard let c = ensureConnected() else {
            if let r = request, r.isRequest {
                output.write(errorLine(id: r.id, code: -32603, message: Messages.cannotStart))
            }
            return
        }
        if let r = request, r.isRequest { track(r.id) }
        if !c.writeLine(line), let r = request, r.isRequest {
            answered(r.id)
            output.write(errorLine(id: r.id, code: -32603, message: Messages.exited))
        }
    }

    func close() {
        current()?.close()
    }
}

signal(SIGPIPE, SIG_IGN)
let bridge = Bridge()
var framer = LineFramer()
let stdin = FileHandle.standardInput
while true {
    let chunk = stdin.availableData
    if chunk.isEmpty { break }  // EOF: the client closed our input (stdio shutdown)
    for item in framer.append(chunk) {
        switch item {
        case .line(let line):
            if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) { continue }
            bridge.send(line)
        case .overflow:
            bridge.output.write(errorLine(id: Data("null".utf8), code: -32600, message: Messages.tooLong))
        }
    }
}
bridge.close()
exit(0)
