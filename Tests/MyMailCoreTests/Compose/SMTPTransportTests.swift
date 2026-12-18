import Foundation
import Testing
@testable import MyMailCore

@Suite("SMTP 提交", .serialized)
struct SMTPTransportTests {
    @Test(arguments: [
        ("gmail", "smtp.gmail.com", 465), ("icloud", "smtp.mail.me.com", 587),
        ("qq", "smtp.qq.com", 465), ("exmail", "smtp.exmail.qq.com", 465),
        ("163", "smtp.163.com", 465), ("126", "smtp.126.com", 465)
    ])
    func requiresMatchingPreset(provider: String, host: String, port: Int) throws {
        let preset = try #require(Provider.find(id: provider))
        var account = try AccountDraft(email: "user@example.org", providerID: provider,
                                       host: preset.host.uppercased()).validated()
        let endpoint = try #require(SMTPEndpoint(account: account))
        #expect(endpoint.host == host)
        #expect(endpoint.port == port)
        #expect(endpoint.copy == (provider == "gmail" ? .automatic : .unknown))
        account.port = 999
        #expect(SMTPEndpoint(account: account) == nil)
        account.port = preset.port
        account.host += ".example.org"
        #expect(SMTPEndpoint(account: account) == nil)
        account.host = preset.host
        account.provider = "custom"
        #expect(SMTPEndpoint(account: account) == nil)
    }

    @Test(arguments: ["password", "oauth", "noTLS", "untrusted", "wrongHost", "badAuth",
                      "badRecipient", "beforeBody", "midBody", "lostReply", "finalReject", "noAuth", "verify", "verifyStartTLS"])
    func scriptedTLS(scenario: String) async throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("message.eml")
        var content = Data("Subject: test\r\n\r\n.\r\n.after\r\n".utf8)
        if scenario == "midBody" { content.append(Data(repeating: 65, count: 1 << 20)) }
        try content.write(to: file)
        let script = try #require(Bundle.module.url(forResource: "smtp", withExtension: "py", subdirectory: "Fixtures"))
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = [script.path, dir.path, scenario]
        // A local socket pair needs no DNS, listening port or sandbox network permission.
        var sockets: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        let client = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
        let peer = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
        server.standardInput = peer
        let ready = Pipe()
        server.standardOutput = ready
        let exit = ProcessExit()
        server.terminationHandler = { exit.finish($0.terminationStatus) }
        try server.run()
        defer { if server.isRunning { server.terminate() } }
        try peer.close()
        try #require(ready.fileHandleForReading.readData(ofLength: 1) == Data([1]))
        let startTLS = ["password", "noTLS", "verifyStartTLS"].contains(scenario)
        let account = try AccountDraft(email: "sender@example.org", providerID: startTLS ? "icloud" : "gmail",
                                       host: startTLS ? "imap.mail.me.com" : "imap.gmail.com").validated()
        let endpoint = try #require(SMTPEndpoint(account: account))
        let transport = CurlSMTP(testSocket: client.fileDescriptor,
                                 certificate: scenario == "untrusted" ? nil : dir.appendingPathComponent("cert.pem"))
        let request = SMTPRequest(endpoint: endpoint, username: "sender@example.org", secret: "test-only",
                                  oauth: scenario == "oauth", from: "sender@example.org",
                                  recipients: ["first@example.org", "second@example.org"], file: file)
        let result = scenario.hasPrefix("verify") ? await transport.verify(request) : await transport.submit(request)
        try client.close()
        #expect(await exit.status() == 0)
        #expect(try Data(contentsOf: file) == content)
        switch scenario {
        case "password", "oauth", "verify", "verifyStartTLS": #expect(result == .accepted)
        case "lostReply": #expect(result == .uncertain)
        default:
            guard case let .rejected(message) = result else {
                Issue.record("Unexpected submission outcome: \(result)")
                return
            }
            #expect(!message.isEmpty)
            #expect(!message.contains("example.org"))
            #expect(!message.contains("test-only"))
        }
    }
}

/// `waitUntilExit()` can miss the exit when the awaiting code resumes on a different thread
/// from the one that launched the process, so the test would hang. The termination handler
/// runs on its own queue regardless of which thread is waiting.
private final class ProcessExit: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Int32?
    private var waiter: CheckedContinuation<Int32, Never>?

    func finish(_ status: Int32) {
        lock.lock()
        result = status
        let waiting = waiter
        waiter = nil
        lock.unlock()
        waiting?.resume(returning: status)
    }

    func status() async -> Int32 {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }
}
