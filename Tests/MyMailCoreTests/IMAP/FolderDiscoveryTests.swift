import Testing
@testable import MyMailCore

@Suite("识别收件箱与已发送")
struct FolderDiscoveryTests {
    private func discover(_ style: FakeIMAPServer.FolderStyle) async throws -> (DiscoveredFolders, FakeIMAPServer) {
        let server = FakeIMAPServer(options: .init(style: style))
        let c = try await connectedClient(server)
        return (try await FolderDiscovery.discover(using: c), server)
    }

    @Test func gmailUsesSpecialUseAttribute() async throws {
        let (f, _) = try await discover(.gmail)
        #expect(f.inbox.path == "INBOX")
        #expect(f.sent?.path == "[Gmail]/Sent Mail")
        #expect(f.sent?.role == .sent)
    }

    @Test func localizedGmailNameIsDecoded() async throws {
        let (f, _) = try await discover(.gmailLocalized)
        #expect(f.sent?.path == "[Gmail]/&XfJT0ZCuTvY-")
        #expect(f.sent?.displayName == "已发邮件")
    }

    @Test func qqNeedsXLIST() async throws {
        let (f, server) = try await discover(.qq)
        #expect(f.sent?.path == "Sent Messages")
        #expect(!server.commands("XLIST").isEmpty)
    }

    @Test func neteaseSpecialUseWithChineseName() async throws {
        let (f, _) = try await discover(.netease)
        #expect(f.sent?.path == "&XfJT0ZAB-")
        #expect(f.sent?.displayName == "已发送")
    }

    @Test func icloudFallsBackToNameMatching() async throws {
        let (f, server) = try await discover(.icloud)
        #expect(f.sent?.path == "Sent Messages")
        #expect(server.commands("XLIST").isEmpty) // 服务器未公布 XLIST，不应发送
    }
}
