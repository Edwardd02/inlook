import Testing
@testable import MyMailCore

@Suite("添加账号")
struct AddAccountTests {
    @Test func idIsSentBeforeLogin() async throws {
        let server = FakeIMAPServer(options: .init(style: .netease, requireIDBeforeLogin: true))
        let h = try ServiceHarness(server)
        try await h.addAccount(server, provider: "163", host: "imap.163.com")
        let log = server.log
        let id = try #require(log.firstIndex { $0.hasPrefix("ID") })
        let login = try #require(log.firstIndex { $0.hasPrefix("LOGIN") })
        #expect(id < login)
    }

    @Test func unsafeLoginIsRetriedOnce() async throws {
        let server = FakeIMAPServer(options: .init(style: .netease, unsafeLoginOnce: true))
        let h = try ServiceHarness(server)
        try await h.addAccount(server, provider: "163", host: "imap.163.com")
        #expect(server.commands("SELECT").count >= 2)
        #expect(server.commands("ID").count >= 2)
        #expect(await h.service.accounts().count == 1)
    }

    @Test func wrongPasswordIsNotSaved() async throws {
        let server = FakeIMAPServer()
        let h = try ServiceHarness(server)
        await #expect(throws: MailError.authenticationFailed(serverMessage: "[AUTHENTICATIONFAILED] Invalid credentials (Failure)", provider: "gmail")) {
            _ = try await h.service.addAccount(AccountDraft(email: "user@example.com", providerID: "gmail", host: "imap.gmail.com"),
                                               password: "my-google-password", startSync: false)
        }
        #expect(await h.service.accounts().isEmpty)
        #expect(try await h.store.rowCount("folder") == 0)
    }

    @Test func imapDisabledIsRecognised() async throws {
        var o = FakeIMAPServer.Options()
        o.authFailureText = "[ALERT] Your account is not enabled for IMAP use."
        o.password = "different"
        let server = FakeIMAPServer(options: o)
        let h = try ServiceHarness(server)
        await #expect(throws: MailError.imapDisabled(provider: "gmail")) {
            _ = try await h.service.addAccount(AccountDraft(email: "user@example.com", providerID: "gmail", host: "imap.gmail.com"),
                                               password: "app-password", startSync: false)
        }
    }

    @Test func successSavesAccountFoldersAndCredentials() async throws {
        let server = FakeIMAPServer()
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        #expect(await h.service.accounts().map(\.id) == [account.id])
        #expect(h.credentials.password(for: account.id) == "app-password")
        let folders = try await h.store.folders(accountID: account.id)
        #expect(Set(folders.map(\.role)) == [.inbox, .sent, .junk]) // 002: junk folder added too
        #expect(folders.first { $0.role == .sent }?.path == "[Gmail]/Sent Mail")
    }

    @Test func unreachableServer() async throws {
        let server = FakeIMAPServer(options: .init(refuseConnections: true))
        let h = try ServiceHarness(server)
        await #expect(throws: MailError.self) {
            _ = try await h.addAccount(server)
        }
        #expect(await h.service.accounts().isEmpty)
    }

    @Test func sameAccountTwiceIsRejected() async throws {
        let server = FakeIMAPServer()
        let h = try ServiceHarness(server)
        try await h.addAccount(server)
        await #expect(throws: MailError.invalidAccount("这个邮箱已经添加过了")) {
            _ = try await h.addAccount(server)
        }
    }
}
