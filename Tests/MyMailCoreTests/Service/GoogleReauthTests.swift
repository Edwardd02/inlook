import Foundation
import Testing
@testable import MyMailCore

/// US2: staying signed in, and signing in again without losing anything (FR-209–FR-214).
@Suite("Google 登录：失效与重新登录")
struct GoogleReauthTests {
    private func failure(_ h: ServiceHarness, _ id: String) async -> MailError? {
        if case .failed(let e) = await h.service.status(id).state { return e }
        return nil
    }

    @Test func rejectedTokenIsRenewedOnceAndSyncContinues() async throws {
        let server = FakeIMAPServer(options: .init(username: "a@gmail.com"))
        server.addMessages(count: 2)
        let h = try ServiceHarness(server)
        let account = try await h.addGoogleAccount(server)
        await h.service.syncNow(account.id)
        #expect(try await h.inboxPage().count == 2)

        // Google stops accepting the current token (e.g. it expired early); a renewal fixes it.
        server.revokeAllTokens()
        server.addMessage(MessageSpec(subject: "new"))
        await h.service.engine.resetSession(account.id)
        await h.service.syncNow(account.id)
        #expect(await failure(h, account.id) == nil)
        #expect(try await h.inboxPage().count == 3)
    }

    @Test func stillRejectedMeansSignInAgain() async throws {
        let server = FakeIMAPServer(options: .init(username: "a@gmail.com"))
        let h = try ServiceHarness(server)
        let account = try await h.addGoogleAccount(server)
        h.google.onIssue = nil // new tokens are no longer accepted by IMAP
        server.revokeAllTokens()
        await h.service.syncNow(account.id)
        let e = try #require(await failure(h, account.id))
        if case .reauthRequired(.rejectedByServer, _) = e {} else { Issue.record("\(e)") }
        #expect(e.needsUserAction)
    }

    @Test func revokedGrantShowsSignInAgainAndKeepsMailReadable() async throws {
        let server = FakeIMAPServer(options: .init(username: "a@gmail.com"))
        server.addMessages(count: 4)
        let h = try ServiceHarness(server)
        let account = try await h.addGoogleAccount(server)
        await h.service.syncNow(account.id)

        h.google.refreshBehavior = .oauthError(status: 400, error: "invalid_grant", description: "Token has been expired or revoked.")
        await h.service.engine.resetSession(account.id)
        await h.service.syncNow(account.id)
        let e = try #require(await failure(h, account.id))
        #expect(e == .reauthRequired(.revoked, detail: "invalid_grant: Token has been expired or revoked."))
        // FR-214: cached mail is still there and searchable.
        #expect(try await h.inboxPage().count == 4)
        #expect(await h.service.messages(in: .allInboxes, matching: "Message", page: PageRequest(offset: 0, limit: 50)).items.count == 4)
    }

    @Test func automaticRefreshLeavesAccountsWaitingForTheUser() async throws {
        let server = FakeIMAPServer(options: .init(username: "a@gmail.com"))
        let h = try ServiceHarness(server)
        let account = try await h.addGoogleAccount(server)
        h.google.refreshBehavior = .oauthError(status: 400, error: "invalid_grant")
        await h.service.syncNow(account.id)
        #expect(await h.service.engine.needsUserAction(account.id))
        let refreshes = h.google.count(grantType: "refresh_token")
        await h.service.refreshAutomatically()
        #expect(h.google.count(grantType: "refresh_token") == refreshes) // Google is not asked again
        await h.service.syncNow(account.id)                             // ⌘R still tries
        #expect(h.google.count(grantType: "refresh_token") == refreshes + 1)
    }

    @Test func reauthorizeRestoresSyncWithoutDownloadingAgain() async throws {
        let server = FakeIMAPServer(options: .init(username: "a@gmail.com"))
        server.addMessages(count: 3)
        let h = try ServiceHarness(server)
        let account = try await h.addGoogleAccount(server)
        await h.service.syncNow(account.id)
        let firstID = try #require(try await h.inboxPage().first?.id)
        await h.service.setSeen(firstID, true)

        h.google.refreshBehavior = .oauthError(status: 400, error: "invalid_grant")
        await h.service.engine.resetSession(account.id)
        await h.service.syncNow(account.id)
        #expect(await failure(h, account.id) != nil)

        let logBefore = server.log.count
        h.google.refreshBehavior = .issue
        try await h.service.reauthorize(account.id, with: h.google.authorization(email: "A@gmail.com"))
        await h.service.syncNow(account.id)
        #expect(await failure(h, account.id) == nil)
        let page = try await h.inboxPage()
        #expect(page.count == 3)
        #expect(page.first { $0.id == firstID }?.seen == true)
        #expect(h.grants.grant(for: account.id) != nil)
        // Only the light "anything new?" checks ran; no message was downloaded again.
        // Only the light "anything newer than #3?" check ran: no body fetches, and no header fetch of known UIDs.
        let fetches = server.log.dropFirst(logBefore).filter { $0.hasPrefix("UID FETCH") }
        #expect(!fetches.contains { $0.contains("BODY") && !$0.contains("HEADER.FIELDS") })
        #expect(!fetches.contains { $0.hasPrefix("UID FETCH 1:3") && $0.contains("BODY") })
    }

    @Test func reauthorizeWithAnotherAccountIsRefused() async throws {
        let server = FakeIMAPServer(options: .init(username: "a@gmail.com"))
        let h = try ServiceHarness(server)
        let account = try await h.addGoogleAccount(server)
        let before = h.grants.grant(for: account.id)
        await #expect(throws: MailError.invalidAccount("你登录的是 b@gmail.com，不是 a@gmail.com")) {
            try await h.service.reauthorize(account.id, with: h.google.authorization(email: "b@gmail.com"))
        }
        #expect(h.grants.grant(for: account.id) == before)
    }

    @Test func missingGrantIsSignInAgainNotMissingPassword() async throws {
        let server = FakeIMAPServer(options: .init(username: "a@gmail.com"))
        let h = try ServiceHarness(server)
        let account = try await h.addGoogleAccount(server)
        h.grants.deleteGrant(for: account.id)
        await h.service.engine.resetSession(account.id)
        await h.service.syncNow(account.id)
        let e = try #require(await failure(h, account.id))
        if case .reauthRequired(.revoked, _) = e {} else { Issue.record("\(e)") }
    }
}
