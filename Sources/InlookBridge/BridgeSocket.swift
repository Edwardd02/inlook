import Foundation
import Darwin

/// Where the app listens and the helper connects (spec 008 contracts/bridge.md, research R805).
public enum BridgePath {
    /// `sockaddr_un.sun_path` holds 104 bytes including the terminating NUL.
    public static let maxPathBytes = 103
    public static let socketName = "mcp.sock"

    /// The app's data folder: `MYMAIL_DATA_DIR` when set (development and demos), else Application Support/MyMail.
    public static func dataDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = environment["MYMAIL_DATA_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("MyMail", isDirectory: true)
    }

    /// The socket next to the database, or a per-folder name in the temporary folder when that path is too long.
    public static func socketPath(dataDirectory: URL, temporaryDirectory: String = NSTemporaryDirectory(), uid: uid_t = getuid()) -> String {
        let preferred = dataDirectory.appendingPathComponent(socketName).path
        if preferred.utf8.count <= maxPathBytes { return preferred }
        let tmp = temporaryDirectory.hasSuffix("/") ? temporaryDirectory : temporaryDirectory + "/"
        return tmp + "inlook-\(uid)-\(fnv1a(dataDirectory.standardizedFileURL.path)).sock"
    }

    /// Stable short hash, so the app and the helper compute the same fallback name.
    static func fnv1a(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }
}

public enum BridgeSocketError: Error, Equatable, CustomStringConvertible {
    case pathTooLong
    case system(String, Int32)
    case alreadyListening

    public var description: String {
        switch self {
        case .pathTooLong: return "socket path too long"
        case .system(let call, let code): return "\(call) failed: \(String(cString: strerror(code)))"
        case .alreadyListening: return "another process is already listening"
        }
    }
}

/// One connected stream socket. Reads block the calling thread; writes are serialized.
public final class BridgeConnection: @unchecked Sendable {
    public let fd: Int32
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var closed = false

    public init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { close() }

    /// The connecting process's user id (`getpeereid`), or nil when it cannot be read.
    public var peerUID: uid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    /// Up to `max` bytes; empty at end of stream or after an error.
    public func read(max: Int = 65536) -> Data {
        var buffer = [UInt8](repeating: 0, count: max)
        while true {
            let n = Darwin.read(fd, &buffer, max)
            if n > 0 { return Data(buffer[0..<n]) }
            if n < 0 && errno == EINTR { continue }
            return Data()
        }
    }

    /// Writes all bytes; false when the peer is gone.
    @discardableResult
    public func write(_ data: Data) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        return data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let n = Darwin.write(fd, p, left)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                left -= n
                p += n
            }
            return true
        }
    }

    /// Writes one message followed by `\n`.
    @discardableResult
    public func writeLine(_ line: Data) -> Bool {
        var data = line
        data.append(0x0A)
        return write(data)
    }

    public func close() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !closed else { return }
        closed = true
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
    }

    /// Connects to a listening socket.
    public static func connect(path: String) throws -> BridgeConnection {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeSocketError.system("socket", errno) }
        var addr = try sockaddr(path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            let code = errno
            Darwin.close(fd)
            throw BridgeSocketError.system("connect", code)
        }
        return BridgeConnection(fd: fd)
    }

    static func sockaddr(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count <= BridgePath.maxPathBytes else { throw BridgeSocketError.pathTooLong }
        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            for (i, b) in bytes.enumerated() { dst[i] = b }
            dst[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }
}

/// A listening socket readable and writable only by the current user (research R805).
public final class BridgeListener: @unchecked Sendable {
    public let path: String
    private let fd: Int32
    private let lock = NSLock()
    private var closed = false

    /// Creates the parent folder (0700), replaces a stale socket file, binds and listens (file 0600).
    public init(path: String) throws {
        self.path = path
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        chmod(dir, 0o700)
        if FileManager.default.fileExists(atPath: path) {
            if let probe = try? BridgeConnection.connect(path: path) {
                probe.close()
                throw BridgeSocketError.alreadyListening
            }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeSocketError.system("socket", errno) }
        var addr = try BridgeConnection.sockaddr(path)
        let previous = umask(0o077)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previous)
        guard bound == 0 else {
            let code = errno
            Darwin.close(fd)
            throw BridgeSocketError.system("bind", code)
        }
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else {
            let code = errno
            Darwin.close(fd)
            unlink(path)
            throw BridgeSocketError.system("listen", code)
        }
        self.fd = fd
    }

    deinit { close() }

    /// Blocks until a client connects; nil once the listener is closed.
    public func accept() -> BridgeConnection? {
        // Closing a descriptor does not wake a thread blocked in accept(2) on Darwin, so poll and recheck.
        while true {
            lock.lock()
            let isClosed = closed
            lock.unlock()
            if isClosed { return nil }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&p, 1, 250)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            if ready < 0 { return nil }
            let client = Darwin.accept(fd, nil, nil)
            if client >= 0 { return BridgeConnection(fd: client) }
            if errno == EINTR { continue }
            if errno == ECONNABORTED { continue }
            return nil
        }
    }

    /// Stops accepting and removes the socket file.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
        unlink(path)
    }
}
