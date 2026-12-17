import Foundation
import Testing
@testable import MyMailCore

final class DiskSpace: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64
    init(_ bytes: Int64) { self.bytes = bytes }
    var value: Int64 {
        get { lock.withLock { bytes } }
        set { lock.withLock { bytes = newValue } }
    }
}

@Suite("磁盘保护")
struct DiskGuardTests {
    @Test func pausesWhenSpaceIsLowAndResumesLater() async throws {
        let disk = DiskSpace(100 * 1024 * 1024)
        let server = FakeIMAPServer()
        server.addMessages(count: 20)
        let h = try ServiceHarness(server, disk: { _ in disk.value })
        let account = try await h.addAccount(server)
        await h.service.syncNow(account.id)

        guard case .paused(.diskFull) = await h.service.status(account.id).state else {
            Issue.record("磁盘不足时应暂停同步")
            return
        }
        #expect(try await h.store.messageCount(folderID: h.folder(account, .inbox).id) == 0)

        disk.value = 50 * 1024 * 1024 * 1024
        await h.service.syncNow(account.id)
        #expect(await h.service.status(account.id).state == .idle)
        #expect(try await h.store.messageCount(folderID: h.folder(account, .inbox).id) == 20)
    }

    @Test func databaseFullRollsBackTheBatch() async throws {
        let store = try MailStore(directory: makeTempDirectory())
        let account = try AccountDraft(email: "me@gmail.com", providerID: "gmail", host: "imap.gmail.com").validated()
        try await store.insertAccount(account)
        let inbox = try await store.upsertFolder(accountID: account.id, role: .inbox, path: "INBOX", displayName: "收件箱")
        try await store.insertMessages(folderID: inbox.id, (1...10).map { NewMessage.sample(uid: UInt32($0)) })
        try await store.limitDatabaseGrowth(extraPages: 2)

        let big = (11...3000).map { NewMessage.sample(uid: UInt32($0), subject: String(repeating: "大", count: 400)) }
        await #expect(throws: MailError.diskFull(availableBytes: 0)) {
            try await store.insertMessages(folderID: inbox.id, big)
        }
        #expect(try await store.messageCount(folderID: inbox.id) == 10)
        #expect(try await store.page(scope: .allInboxes, query: "", offset: 0, limit: 50).items.count == 10)
    }
}
