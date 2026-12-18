import Foundation
import Testing
@testable import MyMailCore

@Suite("AI 访问判定")
struct AIAccessPolicyTests {
    private func kind(_ body: () throws -> Void) -> AIToolFailure.Kind? {
        do { try body(); return nil } catch let f as AIToolFailure { return f.kind } catch { return nil }
    }

    @Test func offByDefaultRefusesEverything() {
        let p = AIAccessPolicy(AIAccessSettings())
        #expect(kind { try p.require(.read) } == .accessDisabled)
        #expect(kind { try p.require(.draft) } == .accessDisabled)
        #expect(kind { try p.require(.moveJunk) } == .accessDisabled)
        #expect(!p.allows(account: "a"))
    }

    @Test func eachPermissionIsSeparate() {
        let p = AIAccessPolicy(AIAccessSettings(enabled: true, accounts: ["a"]))
        #expect(kind { try p.require(.read) } == nil)
        #expect(kind { try p.require(.draft) } == .permissionDenied)
        #expect(kind { try p.require(.moveJunk) } == .permissionDenied)
        let all = AIAccessPolicy(AIAccessSettings(enabled: true, canDraft: true, canMoveJunk: true))
        #expect(kind { try all.require(.draft) } == nil)
        #expect(kind { try all.require(.moveJunk) } == nil)
    }

    @Test func writesNeedReading() {
        let p = AIAccessPolicy(AIAccessSettings(enabled: true, canRead: false, canDraft: true, canMoveJunk: true))
        #expect(kind { try p.require(.read) } == .permissionDenied)
        #expect(kind { try p.require(.draft) } == .permissionDenied)
        #expect(kind { try p.require(.moveJunk) } == .permissionDenied)
    }

    @Test func closedAccountsLookLikeMissingOnes() throws {
        let p = AIAccessPolicy(AIAccessSettings(enabled: true, accounts: ["open"]))
        #expect(p.allows(account: "open"))
        #expect(!p.allows(account: "closed"))
        #expect(kind { try p.requireAccount("closed") } == .notFound)
        #expect(kind { try p.requireAccount("open") } == nil)
        // Same text for a closed account and a message that does not exist.
        var closed = ""
        do { try p.requireAccount("closed") } catch let f as AIToolFailure { closed = f.message }
        #expect(closed == AIAccessPolicy.notFound().message)
    }

    @Test func settingsRoundTripAndApplyImmediately() async throws {
        let store = try MailStore(directory: makeTempDirectory())
        var a = try AccountDraft(email: "me@x.com", providerID: "custom", host: "imap.x.com").validated()
        a.id = "acct"
        try await store.insertAccount(a)
        try await store.setAIAccess(enabled: true, canRead: true, canDraft: true, canMoveJunk: false)
        try await store.setAIAccount("acct", open: true)
        var s = try await store.aiAccessSettings()
        #expect(s.enabled && s.canDraft && !s.canMoveJunk && s.accounts == ["acct"] && s.everEnabled)
        // Turning reading off turns off the writes too.
        try await store.setAIAccess(enabled: true, canRead: false, canDraft: true, canMoveJunk: true)
        s = try await store.aiAccessSettings()
        #expect(!s.canRead && !s.canDraft && !s.canMoveJunk)
        try await store.setAIAccess(enabled: false, canRead: true, canDraft: false, canMoveJunk: false)
        s = try await store.aiAccessSettings()
        #expect(!s.enabled && s.everEnabled)
        try await store.setAIAccount("acct", open: false)
        #expect(try await store.aiAccessSettings().accounts.isEmpty)
    }
}
