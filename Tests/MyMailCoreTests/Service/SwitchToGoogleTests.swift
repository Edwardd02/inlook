import Foundation
import Testing
@testable import MyMailCore

/// US4: app passwords stay available; a password account can move to Google sign-in (FR-217–FR-219).
@Suite("改用 Google 登录")
struct SwitchToGoogleTests {
    @Test func passwordAccountMovesToGoogleKeepingMail() async throws {
        let server = FakeIMAPServer(options: .init(username: "me@gmail.com"))
        server.addMessages(count: 3)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        #expect(account.auth == .password)
        let firstID = try #require(try await h.inboxPage().first?.id)
        await h.service.setSeen(firstID, true)

        try await h.service.reauthorize(account.id, with: h.google.authorization(email: "me@gmail.com"))
        await h.service.syncNow(account.id)

        #expect(try await h.store.accounts().first?.auth == .google)  // data-model.md Account.auth
        #expect(h.credentials.password(for: account.id) == nil)        // old app password removed
        #expect(h.grants.grant(for: account.id)?.email == "me@gmail.com")
        let page = try await h.inboxPage()
        #expect(page.count == 3)
        #expect(page.first { $0.id == firstID }?.seen == true)
        #expect(server.commands("AUTHENTICATE").count >= 1)
        if case .failed(let e) = await h.service.status(account.id).state { Issue.record("\(e)") }
    }

    @Test func mismatchChangesNothing() async throws {
        let server = FakeIMAPServer(options: .init(username: "me@gmail.com"))
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await #expect(throws: MailError.invalidAccount("你登录的是 other@gmail.com，不是 me@gmail.com")) {
            try await h.service.reauthorize(account.id, with: h.google.authorization(email: "other@gmail.com"))
        }
        #expect(try await h.store.accounts().first?.auth == .password)
        #expect(h.credentials.password(for: account.id) == "app-password")
        #expect(h.grants.grant(for: account.id) == nil)
    }

    @Test func passwordAccountsKeepWorking() async throws {
        let server = FakeIMAPServer(options: .init(username: "me@gmail.com"))
        server.addMessages(count: 2)
        let h = try ServiceHarness(server)
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)
        #expect(try await h.inboxPage().count == 2)
        #expect(server.commands("AUTHENTICATE").isEmpty)
        #expect(h.google.requests.isEmpty)
    }
}
