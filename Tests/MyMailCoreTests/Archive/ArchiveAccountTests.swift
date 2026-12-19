import Foundation
import Testing
@testable import MyMailCore

@Suite("存档账号与日常账号隔离")
struct ArchiveAccountTests {
    @Test func archivesNeverSyncSendOrNotify() async throws {
        let h = try ArchiveHarness()
        h.server.addMessage(MessageSpec(subject: "日常邮件"))
        let daily = try await h.harness.addAccount(h.server)
        await h.service.syncNow(daily.id)
        try await h.service.setNotificationDelivery(true)
        let dir = h.file("旧")
        try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "存档未读", id: "x@y", extraHeaders: ["Status: O"]).utf8),
                                  to: dir.appendingPathComponent("收件箱/a.eml"))
        let connectionsBefore = h.server.connectionCount
        let id = try await h.importArchive([dir])
        let archive = try #require(await h.service.accounts().first { $0.id == id })
        #expect(archive.isArchive && !archive.canSend && archive.host.isEmpty && archive.port == 0)
        #expect(h.harness.credentials.password(for: id) == nil)

        // Sync, refresh and the timer leave the archive alone, and no connection is made for it.
        await h.service.syncNow(id)
        await h.service.refreshAutomatically()
        #expect(await h.service.status(id) == SyncStatus())
        await #expect(throws: MailError.archiveReadOnly) { _ = try await h.service.session(for: id) }
        #expect(h.server.connectionCount - connectionsBefore <= 1) // only the daily account's refresh

        // Not in 主要, unread counts, the Dock total or notifications.
        let inbox = try await h.harness.inboxPage()
        #expect(inbox.map(\.subject) == ["日常邮件"])
        let unread = await h.service.unreadCounts()
        #expect(unread.byAccount[id] == nil && unread.otherByAccount[id] == nil && unread.total == 1)
        #expect(try await h.service.takeNotifications().allSatisfy { $0.accountID != id })
    }

    @Test func archiveNamesAreTrimmedAndBounded() async throws {
        let h = try ArchiveHarness()
        let dir = h.file("名")
        try ArchiveFixtures.write(Array(ArchiveFixtures.message(subject: "a", id: "a@b").utf8), to: dir.appendingPathComponent("a.eml"))
        let id = try await h.importArchive([dir], name: "  学校邮箱  ")
        #expect(await h.service.accounts().first { $0.id == id }?.displayName == "学校邮箱")
        await #expect(throws: MailError.self) { try await h.service.renameArchive(id, to: "   ") }
        await #expect(throws: MailError.self) { try await h.service.renameArchive(id, to: String(repeating: "长", count: 101)) }
        try await h.service.renameArchive(id, to: "大学")
        #expect(await h.service.accounts().first { $0.id == id }?.displayName == "大学")
    }
}
