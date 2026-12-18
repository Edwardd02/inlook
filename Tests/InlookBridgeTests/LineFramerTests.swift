import Foundation
import Testing
@testable import InlookBridge

@Suite("行帧与套接字路径")
struct LineFramerTests {
    private func lines(_ items: [LineFramer.Item]) -> [String] {
        items.compactMap { if case .line(let d) = $0 { String(decoding: d, as: UTF8.self) } else { nil } }
    }

    @Test func splitsOnNewlineAndStripsCarriageReturn() {
        var f = LineFramer()
        #expect(lines(f.append(Data("{\"a\":1}\n{\"b\":2}\r\n".utf8))) == [#"{"a":1}"#, #"{"b":2}"#])
        #expect(f.pendingCount == 0)
    }

    @Test func joinsAcrossReads() {
        var f = LineFramer()
        #expect(f.append(Data("{\"text\":\"你".utf8)).isEmpty)
        #expect(lines(f.append(Data("好\"}\n".utf8))) == [#"{"text":"你好"}"#])
    }

    @Test func chineseSplitInsideAMultibyteCharacterStaysIntact() {
        var f = LineFramer()
        let bytes = Array("邮件\n".utf8)
        _ = f.append(Data(bytes[0..<2]))
        #expect(lines(f.append(Data(bytes[2...]))) == ["邮件"])
    }

    @Test func overlongLineIsReportedOnceAndDropped() {
        var f = LineFramer(maxLine: 8)
        #expect(f.append(Data("0123456789".utf8)) == [.overflow])
        #expect(f.append(Data("abc".utf8)).isEmpty)
        #expect(lines(f.append(Data("\nok\n".utf8))) == ["ok"])
    }

    @Test func overlongCompleteLineInOneRead() {
        var f = LineFramer(maxLine: 4)
        let items = f.append(Data("123456\nab\n".utf8))
        #expect(items.first == .overflow)
        #expect(lines(items) == ["ab"])
    }

    @Test func defaultLimitIsFourMebibytes() {
        #expect(LineFramer().maxLine == 4 * 1024 * 1024)
    }

    @Test func socketLivesNextToTheDatabase() {
        let dir = URL(fileURLWithPath: "/Users/someone/Library/Application Support/MyMail", isDirectory: true)
        #expect(BridgePath.socketPath(dataDirectory: dir) == dir.path + "/mcp.sock")
    }

    @Test func longFolderFallsBackToStableTemporaryName() {
        let dir = URL(fileURLWithPath: "/" + String(repeating: "很长的文件夹/", count: 12), isDirectory: true)
        let a = BridgePath.socketPath(dataDirectory: dir, temporaryDirectory: "/tmp/x/", uid: 501)
        let b = BridgePath.socketPath(dataDirectory: dir, temporaryDirectory: "/tmp/x", uid: 501)
        #expect(a == b)
        #expect(a.hasPrefix("/tmp/x/inlook-501-") && a.hasSuffix(".sock"))
        #expect(a.utf8.count <= BridgePath.maxPathBytes)
        let other = BridgePath.socketPath(dataDirectory: dir.appendingPathComponent("b"), temporaryDirectory: "/tmp/x", uid: 501)
        #expect(other != a)
    }

    @Test func dataDirectoryFollowsEnvironmentOverride() {
        #expect(BridgePath.dataDirectory(environment: ["MYMAIL_DATA_DIR": "/tmp/demo"]).path == "/tmp/demo")
        #expect(BridgePath.dataDirectory(environment: [:]).lastPathComponent == "MyMail")
    }
}
