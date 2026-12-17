import Testing
@testable import MyMailCore

@Suite("出错互不影响")
struct ErrorIsolationTests {
    private func twoAccounts(qq qqOptions: FakeIMAPServer.Options, timeout: Duration = .seconds(5))
        async throws -> (ServiceHarness, FakeIMAPServer, Account, Account) {
        let gmail = FakeIMAPServer()
        gmail.addMessages(count: 4)
        var o = qqOptions
        o.username = "me@qq.com"
        o.style = .qq
        let qq = FakeIMAPServer(options: FakeIMAPServer.Options(username: "me@qq.com", password: "auth-code", style: .qq))
        qq.addMessages(count: 3)
        let h = try ServiceHarness(gmail, servers: ["imap.qq.com": qq], commandTimeout: timeout)
        let a = try await h.addAccount(gmail)
        let b = try await h.service.addAccount(AccountDraft(email: "me@qq.com", providerID: "qq", host: "imap.qq.com"),
                                               password: "auth-code", startSync: false)
        o.password = qqOptions.password == FakeIMAPServer.Options().password ? "auth-code" : qqOptions.password
        qq.options = o
        return (h, qq, a, b)
    }

    private func syncBoth(_ h: ServiceHarness, _ a: Account, _ b: Account) async {
        async let x: Void = h.service.syncNow(a.id)
        async let y: Void = h.service.syncNow(b.id)
        _ = await (x, y)
    }

    @Test func changedPasswordOnOneAccount() async throws {
        let (h, _, a, b) = try await twoAccounts(qq: FakeIMAPServer.Options(password: "changed-on-web"))
        await syncBoth(h, a, b)
        #expect(try await h.store.messageCount(folderID: h.folder(a, .inbox).id) == 4)
        guard case .failed(let e) = await h.service.status(b.id).state else {
            Issue.record("QQ 账号应显示失败")
            return
        }
        #expect(e == .authenticationFailed(serverMessage: "[AUTHENTICATIONFAILED] Invalid credentials (Failure)", provider: "qq"))
        #expect(e.advice.contains("授权码"))
        #expect(await h.service.status(a.id).state == .idle)
    }

    @Test func silentServerTimesOutWithoutBlockingTheOther() async throws {
        var o = FakeIMAPServer.Options()
        o.stallCommand = "SELECT"
        let (h, _, a, b) = try await twoAccounts(qq: o, timeout: .milliseconds(500))
        await syncBoth(h, a, b)
        #expect(await h.service.status(b.id).state == .failed(.timeout))
        #expect(await h.service.status(a.id).state == .idle)
        #expect(try await h.store.messageCount(folderID: h.folder(a, .inbox).id) == 4)
    }

    @Test func droppedConnection() async throws {
        var o = FakeIMAPServer.Options()
        o.dropOnCommand = "SELECT"
        let (h, _, a, b) = try await twoAccounts(qq: o)
        await syncBoth(h, a, b)
        #expect(await h.service.status(b.id).state == .failed(.connectionLost))
        #expect(await h.service.status(a.id).state == .idle)
    }

    @Test func unreachableServer() async throws {
        var o = FakeIMAPServer.Options()
        o.refuseConnections = true
        let (h, _, a, b) = try await twoAccounts(qq: o)
        await syncBoth(h, a, b)
        guard case .failed(.cannotConnect(let host, _)) = await h.service.status(b.id).state else {
            Issue.record("应显示无法连接")
            return
        }
        #expect(host == "imap.qq.com")
        #expect(await h.service.status(a.id).state == .idle)
    }
}
